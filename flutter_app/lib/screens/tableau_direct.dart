import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/format.dart';
import '../core/theme.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/common.dart';

/// Tableau « en direct » de l'administrateur : chiffres du jour, chaque départ (gare, heure) avec son état,
/// recettes par trajet, et le rapport PDF de la journée.
class TableauDirect extends ConsumerStatefulWidget {
  const TableauDirect({super.key});
  @override
  ConsumerState<TableauDirect> createState() => _TableauDirectState();
}

class _TableauDirectState extends ConsumerState<TableauDirect> {
  DateTime _jour = DateTime.now();
  Timer? _minute;
  bool _tousLesDeparts = false;

  @override
  void initState() {
    super.initState();
    // Les états « à venir / heure passée » et les bordereaux délivrés changent sans mouvement de colis :
    // on relit chaque minute.
    _minute = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) ref.invalidate(tableauDirectProvider(dateIso(_jour)));
    });
  }

  @override
  void dispose() {
    _minute?.cancel();
    super.dispose();
  }

  bool get _aujourdhui => dateIso(_jour) == dateIso(DateTime.now());

  Future<void> _pdf() async {
    try {
      final lien = await Repo.rapportLien(_jour);
      await launchUrl(Uri.parse(lien), mode: LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errMsg(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(tableauDirectProvider(dateIso(_jour)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Jour précédent',
              onPressed: () => setState(() => _jour = _jour.subtract(const Duration(days: 1))),
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_aujourdhui) ...[
                    Container(
                      width: 9,
                      height: 9,
                      decoration: const BoxDecoration(color: Color(0xFF16A34A), shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 7),
                  ],
                  Flexible(
                    child: Text(
                      _aujourdhui ? 'En direct · aujourd\'hui' : dateFr(_jour),
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Jour suivant',
              onPressed: _aujourdhui ? null : () => setState(() => _jour = _jour.add(const Duration(days: 1))),
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        ),
        const SizedBox(height: 6),
        AsyncView<Map<String, dynamic>>(
          value: data,
          onRetry: () => ref.invalidate(tableauDirectProvider(dateIso(_jour))),
          loading: const Skeleton(height: 220),
          builder: (t) => _contenu(t),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _pdf,
          icon: const Icon(Icons.picture_as_pdf_rounded),
          label: Text(_aujourdhui ? 'Rapport complet de la journée (PDF)' : 'Rapport complet du ${dateFr(_jour)} (PDF)'),
        ),
      ],
    );
  }

  Widget _contenu(Map<String, dynamic> t) {
    final tot = Map<String, dynamic>.from(t['totaux'] as Map);
    final departs = [for (final d in t['departs'] as List) Map<String, dynamic>.from(d as Map)];
    final trajets = [for (final d in t['trajets'] as List) Map<String, dynamic>.from(d as Map)];
    num n(String k) => (tot[k] as num?) ?? 0;
    final actif = (Map<String, dynamic> d) =>
        (d['billets'] as num) > 0 || (d['colis'] as num) > 0 || d['bordereau_le'] != null;
    final visibles = _tousLesDeparts ? departs : departs.where(actif).toList();
    final parGare = <String, List<Map<String, dynamic>>>{};
    for (final d in visibles) {
      parGare.putIfAbsent(d['gare'] as String, () => []).add(d);
    }
    final hier = n('hier');
    final ecart = hier == 0 ? null : ((n('encaisse') - hier) * 100 / hier).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Les chiffres du jour
        LayoutBuilder(builder: (context, c) {
          final cols = c.maxWidth >= 700 ? 4 : 2;
          const gap = 10.0;
          final w = (c.maxWidth - gap * (cols - 1)) / cols;
          final cases = [
            _Case('Encaissé', fcfa(n('encaisse')),
                ecart == null ? 'Espèces ${nombre(n('especes'))} · OM ${nombre(n('orange_money'))}'
                    : 'Hier ${nombre(hier)} (${ecart >= 0 ? '+' : ''}$ecart %)',
                Icons.payments_rounded, const Color(0xFF16A34A)),
            _Case('Billets vendus', nombre(n('billets_vendus')), fcfa(n('billets_montant')),
                Icons.confirmation_number_rounded, const Color(0xFF2563EB)),
            _Case('Colis envoyés', nombre(n('colis_envoyes')), fcfa(n('colis_montant')),
                Icons.inventory_2_rounded, Brand.orange),
            _Case('Cars partis', '${nombre(n('cars_partis'))} / ${nombre(n('cars_actifs'))}',
                '${nombre(n('cars_arrives'))} arrivé(s) · ${nombre(n('embarques'))}/${nombre(n('passagers'))} passagers montés',
                Icons.directions_bus_rounded, const Color(0xFF7C3AED)),
          ];
          return Wrap(spacing: gap, runSpacing: gap, children: [
            for (var i = 0; i < cases.length; i++) SizedBox(width: w, child: cases[i].reveal(i)),
          ]);
        }),
        const SizedBox(height: 16),
        // 2. Les départs, gare par gare
        SectionCard(
          title: 'Départs par gare',
          icon: Icons.departure_board_rounded,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _Legende(),
              const SizedBox(height: 8),
              if (parGare.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Aucun billet ni colis pour un départ ce jour.', style: TextStyle(color: Brand.muted)),
                ),
              for (final e in parGare.entries) _GareDeparts(e.key, e.value, _jour),
              TextButton(
                onPressed: () => setState(() => _tousLesDeparts = !_tousLesDeparts),
                child: Text(_tousLesDeparts ? 'Masquer les départs sans activité' : 'Voir aussi les départs sans activité'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // 3. Par trajet
        SectionCard(
          title: 'Recette par trajet',
          icon: Icons.alt_route_rounded,
          child: trajets.isEmpty
              ? const Text('Aucune vente ce jour.', style: TextStyle(color: Brand.muted))
              : Column(children: [
                  for (final r in trajets.take(_tousLesTrajets ? trajets.length : 8)) _LigneTrajet(r),
                  if (trajets.length > 8)
                    TextButton(
                      onPressed: () => setState(() => _tousLesTrajets = !_tousLesTrajets),
                      child: Text(_tousLesTrajets ? 'Voir moins' : 'Voir les ${trajets.length} trajets'),
                    ),
                ]),
        ),
      ],
    );
  }

  bool _tousLesTrajets = false;
}

class _Case extends StatelessWidget {
  const _Case(this.titre, this.valeur, this.detail, this.icone, this.couleur);
  final String titre, valeur, detail;
  final IconData icone;
  final Color couleur;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icone, size: 18, color: couleur),
          const SizedBox(width: 6),
          Expanded(child: Text(titre, style: const TextStyle(color: Brand.muted, fontSize: 12.5))),
        ]),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(valeur, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
        ),
        const SizedBox(height: 2),
        Text(detail, style: const TextStyle(color: Brand.muted, fontSize: 11.5), maxLines: 2),
      ]),
    ),
  );
}

/// État d'un départ : libellé et couleur.
(String, Color) etatDepart(String e) => switch (e) {
  'arrive' => ('Arrivé', const Color(0xFF16A34A)),
  'parti' => ('Parti', const Color(0xFF2563EB)),
  'embarquement' => ('Embarquement', const Color(0xFFEA580C)),
  'heure_passee' => ('Heure passée', const Color(0xFF64748B)),
  _ => ('À venir', const Color(0xFF94A3B8)),
};

class _Legende extends StatelessWidget {
  const _Legende();
  @override
  Widget build(BuildContext context) => const Text(
    'Embarquement : billets vérifiés ou colis chargés · Parti : bordereau délivré · Arrivé : colis du car déchargés',
    style: TextStyle(color: Brand.muted, fontSize: 11.5),
  );
}

class _GareDeparts extends StatelessWidget {
  const _GareDeparts(this.gare, this.departs, this.jour);
  final String gare;
  final List<Map<String, dynamic>> departs;
  final DateTime jour;

  @override
  Widget build(BuildContext context) {
    final montant = departs.fold<num>(0, (a, d) => a + (d['montant'] as num));
    final pass = departs.fold<num>(0, (a, d) => a + (d['billets'] as num));
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(gare.replaceFirst('Gare ', ''),
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          ),
          Text('${nombre(pass)} pass. · ${fcfa(montant)}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
        ]),
        const Divider(height: 10),
        for (final d in departs) _LigneDepart(d, jour),
      ]),
    );
  }
}

class _LigneDepart extends StatelessWidget {
  const _LigneDepart(this.d, this.jour);
  final Map<String, dynamic> d;
  final DateTime jour;

  @override
  Widget build(BuildContext context) {
    final (lib, coul) = etatDepart(d['etat'] as String);
    final billets = d['billets'] as num, monte = d['embarques'] as num;
    final colis = d['colis'] as num, dech = d['colis_decharges'] as num;
    final details = [
      '${nombre(billets)} passager(s)${monte > 0 ? ' · ${nombre(monte)} monté(s)' : ''}',
      if (colis > 0) '${nombre(colis)} colis${dech > 0 ? ' (${nombre(dech)} déchargé(s))' : ''}',
      if ((d['chauffeur'] as String).isNotEmpty) 'Chauffeur ${d['chauffeur']}',
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => context.push(Uri(path: '/bordereau', queryParameters: {
        'gare': '${d['gare_id']}',
        'jour': dateIso(jour),
        'heure': d['heure'] as String,
      }).toString()),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 62,
            child: Text(d['heure'] as String,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text((d['destinations'] as String).replaceAll('Gare ', ''),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(details, style: const TextStyle(color: Brand.muted, fontSize: 12)),
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: coul.withValues(alpha: .13),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(lib, style: TextStyle(color: coul, fontWeight: FontWeight.w800, fontSize: 11.5)),
            ),
            const SizedBox(height: 4),
            Text(nombre(d['montant'] as num), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
          ]),
        ]),
      ),
    );
  }
}

class _LigneTrajet extends StatelessWidget {
  const _LigneTrajet(this.r);
  final Map<String, dynamic> r;
  @override
  Widget build(BuildContext context) {
    String nom(String k) => (r[k] as String).replaceFirst('Gare ', '');
    final b = r['billets'] as num, c = r['colis'] as num;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${nom('depart')} → ${nom('arrivee')}',
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
            Text([
              if (b > 0) '${nombre(b)} billet(s) ${nombre(r['billets_montant'] as num)}',
              if (c > 0) '${nombre(c)} colis ${nombre(r['colis_montant'] as num)}',
            ].join(' · '), style: const TextStyle(color: Brand.muted, fontSize: 12)),
          ]),
        ),
        Text(fcfa(r['total'] as num), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
      ]),
    );
  }
}
