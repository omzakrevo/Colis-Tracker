import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../core/format.dart';
import '../core/imprimante.dart';
import '../core/theme.dart';
import '../core/ticket_texte.dart';
import '../data/models.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/common.dart';
import 'receipt.dart' show pdfTexte;

/// Bordereau d'un départ : avant que le car parte, on voit les passagers (montés / pas encore montés,
/// d'après la vérification des billets) et les colis (chargés / manquants, d'après le scan d'embarquement).
class BordereauScreen extends ConsumerStatefulWidget {
  const BordereauScreen({super.key, this.gare, this.jour, this.heure});

  /// Ouvert depuis le tableau en direct : départ déjà choisi.
  final int? gare;
  final DateTime? jour;
  final String? heure;

  @override
  ConsumerState<BordereauScreen> createState() => _BordereauState();
}

class _BordereauState extends ConsumerState<BordereauScreen> {
  late DateTime _jour = widget.jour ?? DateTime.now();
  int? _gare; // administrateur : gare choisie ; les autres : leur gare (null)
  late String? _heure = widget.heure;
  int? _terminus; // destination finale choisie (id de gare) ; null = tout le départ
  String? _agent; // chef de gare : filtre « par agent » (vendeur_id) ; null = tous
  Future<List<Map<String, dynamic>>>? _departs;
  Future<Map<String, dynamic>>? _bord;

  /// Déplie un départ (une heure) en une entrée par destination finale.
  List<({String heure, int? termId, String? termNom, int pass})> _entrees(Map<String, dynamic> d) {
    final h = d['heure'] as String;
    final termini = _liste(d['termini']);
    if (termini.isEmpty) {
      return [(heure: h, termId: null, termNom: null, pass: (d['passagers'] as num?)?.toInt() ?? 0)];
    }
    return [
      for (final t in termini)
        (
          heure: h,
          termId: (t['terminus_id'] as num?)?.toInt(),
          termNom: t['terminus'] as String?,
          pass: (t['passagers'] as num?)?.toInt() ?? 0,
        ),
    ];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  Future<void> _init() async {
    final me = ref.read(profilProvider).value;
    if (me != null && me.voitToutLeReseau) {
      final gares = await ref.read(garesProvider.future).catchError((_) => <Gare>[]);
      if (!mounted) return;
      _gare = widget.gare ?? (gares.isEmpty ? null : gares.first.id);
    }
    _chargerDeparts();
  }

  void _chargerDeparts() {
    final f = Repo.departsJour(_gare, _jour);
    setState(() {
      _departs = f;
      _bord = null;
    });
    f.then((l) {
      if (!mounted || l.isEmpty) return;
      // Départ proposé : le prochain (heure ≥ maintenant), sinon le dernier de la journée.
      final maintenant = TimeOfDay.now();
      final m = '${maintenant.hour.toString().padLeft(2, '0')}:${maintenant.minute.toString().padLeft(2, '0')}';
      final heures = [for (final d in l) d['heure'] as String];
      final garde = _heure != null && heures.contains(_heure) ? _heure! : null;
      final prochain = heures.where((h) => h.compareTo(m) >= 0 && h != 'Sans heure').firstOrNull;
      final h = garde ?? prochain ?? heures.last;
      final d = l.firstWhere((e) => e['heure'] == h, orElse: () => l.first);
      final entrees = _entrees(d);
      // Si l'heure gardée a une destination déjà choisie, on la reprend ; sinon la première.
      final e = entrees.firstWhere((x) => x.termId == _terminus, orElse: () => entrees.first);
      _choisir(e.heure, e.termId);
    }).catchError((_) {});
  }

  void _choisir(String h, int? termId) => setState(() {
    _heure = h;
    _terminus = termId;
    _agent = null;
    _bord = Repo.bordereau(_gare, _jour, h, terminus: termId);
  });

  /// Sous-bordereau d'un seul agent : ne garde que ses billets et ses colis.
  Map<String, dynamic> _filtreAgent(Map<String, dynamic> full, String agentId) {
    final m = Map<String, dynamic>.from(full);
    m['passagers'] = [
      for (final p in _liste(full['passagers']))
        if ('${p['vendeur_id']}' == agentId) p,
    ];
    m['colis'] = [
      for (final c in _liste(full['colis']))
        if ('${c['agent_id']}' == agentId) c,
    ];
    return m;
  }

  Future<void> _date() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _jour,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 60)),
    );
    if (d == null) return;
    _jour = d;
    _chargerDeparts();
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(profilProvider).value;
    final gares = ref.watch(garesProvider).value ?? const <Gare>[];
    return RefreshIndicator(
      onRefresh: () async {
        if (_heure != null) _choisir(_heure!, _terminus);
        await _bord;
      },
      child: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          PageHeader(
            'Bordereau',
            subtitle: 'Passagers et colis d\'un départ, avant que le car parte.',
            actions: [
              IconButton(
                tooltip: 'Actualiser',
                onPressed: _heure == null ? _chargerDeparts : () => _choisir(_heure!, _terminus),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _date,
                icon: const Icon(Icons.event_rounded, size: 18),
                label: Text(dateFr(_jour)),
              ),
              if (me != null && me.voitToutLeReseau)
                SizedBox(
                  width: 240,
                  child: DropdownButtonFormField<int>(
                    key: ValueKey('g$_gare'),
                    initialValue: _gare,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Gare', isDense: true),
                    items: [
                      for (final g in gares) DropdownMenuItem(value: g.id, child: Text(g.nom)),
                    ],
                    onChanged: (v) {
                      _gare = v;
                      _heure = null;
                      _chargerDeparts();
                    },
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _departs,
            builder: (c, s) {
              if (s.hasError) return _Erreur(errMsg(s.error!));
              if (!s.hasData) return const LinearProgressIndicator();
              final l = s.data!;
              if (l.isEmpty) {
                return const EmptyState(
                  icon: Icons.directions_bus_rounded,
                  text: 'Aucun départ ce jour : pas de billet vendu ni d\'horaire de trajet.',
                );
              }
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final d in l)
                    for (final e in _entrees(d))
                      ChoiceChip(
                        selected: e.heure == _heure && e.termId == _terminus,
                        onSelected: (_) => _choisir(e.heure, e.termId),
                        selectedColor: Brand.orange.withValues(alpha: .18),
                        label: Text(
                          e.termNom == null
                              ? '${e.heure} · ${e.pass} pass.'
                              : '${e.heure} → ${gareCourt(e.termNom!)} · ${e.pass} pass.',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          if (_bord != null)
            FutureBuilder<Map<String, dynamic>>(
              future: _bord,
              builder: (c, s) {
                if (s.hasError) return _Erreur(errMsg(s.error!));
                if (!s.hasData) return const SkeletonList();
                final full = s.data!;
                final voitTout = full['voit_tout'] == true;
                final agents = _liste(full['agents']);
                final b = _agent == null ? full : _filtreAgent(full, _agent!);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (voitTout && agents.length > 1) ...[
                      const Text(
                        'Bordereau par agent',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Brand.muted),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ChoiceChip(
                            selected: _agent == null,
                            onSelected: (_) => setState(() => _agent = null),
                            selectedColor: Brand.orange.withValues(alpha: .18),
                            label: const Text('Tous', style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                          for (final a in agents)
                            ChoiceChip(
                              selected: _agent == '${a['id']}',
                              onSelected: (_) => setState(() => _agent = '${a['id']}'),
                              selectedColor: Brand.orange.withValues(alpha: .18),
                              label: Text(
                                '${a['nom'] ?? 'Agent'} · ${(a['nb'] as num?)?.toInt() ?? 0}',
                                style: const TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ] else if (!voitTout)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 10),
                        child: Text(
                          'Mon bordereau · mes ventes',
                          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Brand.muted),
                        ),
                      ),
                    _Contenu(
                      b: b,
                      onImprime: () {
                        if (_heure != null) _choisir(_heure!, _terminus);
                      },
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}

class _Erreur extends StatelessWidget {
  const _Erreur(this.message);
  final String message;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Text(message, style: const TextStyle(color: Colors.red)),
  );
}

List<Map<String, dynamic>> _liste(Object? o) => [
  for (final e in (o as List? ?? const [])) Map<String, dynamic>.from(e as Map),
];

/// Nom de gare raccourci pour l'affichage : « Gare Niankorodougou » → « Niankorodougou ».
String gareCourt(String nom) => nom.replaceFirst(RegExp(r'^\s*gare\s+', caseSensitive: false), '').trim();

class _Contenu extends ConsumerWidget {
  const _Contenu({required this.b, required this.onImprime});
  final Map<String, dynamic> b;
  final VoidCallback onImprime;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pass = _liste(b['passagers']);
    final colis = _liste(b['colis']);
    final montes = pass.where((p) => p['embarque'] == true).toList();
    final absents = pass.where((p) => p['embarque'] != true).toList();
    final charges = colis.where((c) => c['charge'] == true).toList();
    final manquants = colis.where((c) => c['charge'] != true).toList();
    final verifDemarree = montes.isNotEmpty;
    final wide = MediaQuery.sizeOf(context).width >= 700;
    final me = ref.watch(profilProvider).value;
    final peutValiderTous = (me?.isAdmin ?? false) && pass.isNotEmpty && montes.length < pass.length;

    Widget stat(String t, int n, Color c, IconData i) => Container(
      width: wide ? 170 : (MediaQuery.sizeOf(context).width - 32 - 10) / 2,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.withValues(alpha: .4)),
      ),
      child: Row(
        children: [
          Icon(i, color: c, size: 26),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$n', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: c)),
                Text(t, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          (b['terminus'] as String? ?? '').isNotEmpty
              ? '${b['gare']} · ${b['heure']} → ${gareCourt(b['terminus'] as String)}'
              : '${b['gare']} · ${b['heure']}${(b['destinations'] as String? ?? '').isEmpty ? '' : ' → ${b['destinations']}'}',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        if ((b['convoyeur'] as String? ?? '').isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Convoyeur : ${b['convoyeur']}${(b['chauffeur'] as String? ?? '').isEmpty ? '' : ' · Chauffeur : ${b['chauffeur']}'}',
              style: const TextStyle(fontWeight: FontWeight.w600, color: Brand.muted),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            stat('Passagers', pass.length, Brand.emerald, Icons.groups_rounded),
            stat('Montés', montes.length, const Color(0xFF16A34A), Icons.how_to_reg_rounded),
            stat('Pas montés', verifDemarree ? absents.length : 0, Colors.red, Icons.person_off_rounded),
            stat('Colis chargés', charges.length, const Color(0xFF16A34A), Icons.inventory_2_rounded),
            stat('Colis manquants', manquants.length, const Color(0xFFEA580C), Icons.report_problem_rounded),
          ],
        ),
        const SizedBox(height: 12),
        _Recap(ResumeDepart.de(b)),
        const SizedBox(height: 14),
        if (pass.isNotEmpty && !verifDemarree)
          _Alerte(
            couleur: Brand.orange,
            icone: Icons.info_rounded,
            texte: 'Aucun billet vérifié pour ce départ : scannez les billets à l\'embarquement pour savoir qui est monté.',
          )
        else if (verifDemarree && absents.isNotEmpty)
          _Alerte(
            couleur: Colors.red,
            icone: Icons.warning_rounded,
            texte: '${absents.length} passager${absents.length > 1 ? 's ne sont' : ' n\'est'} pas encore monté${absents.length > 1 ? 's' : ''}.',
          )
        else if (verifDemarree)
          const _Alerte(
            couleur: Color(0xFF16A34A),
            icone: Icons.check_circle_rounded,
            texte: 'Tous les passagers sont montés.',
          ),
        if (manquants.isNotEmpty)
          _Alerte(
            couleur: const Color(0xFFEA580C),
            icone: Icons.inventory_rounded,
            texte: '${manquants.length} colis pas encore chargé${manquants.length > 1 ? 's' : ''} (non scanné${manquants.length > 1 ? 's' : ''} à l\'embarquement).',
          ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (b['peut_delivrer'] != false)
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: Brand.orange),
                onPressed: () => _imprimerRapport(context, ref, b, onImprime),
                icon: const Icon(Icons.print_rounded),
                label: const Text('Délivrer le bordereau'),
              ),
            FilledButton.icon(
              onPressed: () => context.push('/billets/verifier'),
              icon: const Icon(Icons.qr_code_scanner_rounded),
              label: const Text('Vérifier les billets'),
            ),
            if (peutValiderTous)
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF16A34A)),
                onPressed: () => _validerTousMontes(context, ref, b, onImprime),
                icon: const Icon(Icons.how_to_reg_rounded),
                label: const Text('Tous les passagers sont montés'),
              ),
            OutlinedButton.icon(
              onPressed: () => context.push('/scanner?mode=embarquement&heure=${Uri.encodeQueryComponent('${b['heure']}')}'),
              icon: const Icon(Icons.inventory_2_rounded),
              label: const Text('Scanner les colis'),
            ),
            OutlinedButton.icon(
              onPressed: () => _partager(context, b),
              icon: const Icon(Icons.share_rounded),
              label: const Text('PDF / partager'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (verifDemarree && absents.isNotEmpty)
          _Section('Pas encore montés', Colors.red, [for (final p in absents) _ligneP(p)]),
        _Section(
          verifDemarree ? 'Montés' : 'Passagers',
          verifDemarree ? const Color(0xFF16A34A) : Brand.emerald,
          [for (final p in (verifDemarree ? montes : pass)) _ligneP(p)],
        ),
        if (manquants.isNotEmpty)
          _Section('Colis manquants (non chargés)', const Color(0xFFEA580C), [for (final c in manquants) _ligneC(c)]),
        _Section('Colis chargés', const Color(0xFF16A34A), [for (final c in charges) _ligneC(c)]),
      ],
    );
  }

  Widget _ligneP(Map<String, dynamic> p) => ListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    leading: CircleAvatar(
      radius: 18,
      backgroundColor: (p['embarque'] == true ? const Color(0xFF16A34A) : Colors.grey).withValues(alpha: .15),
      child: Text(
        (p['siege'] as String? ?? '').isEmpty ? '—' : p['siege'] as String,
        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
      ),
    ),
    title: Text(p['nom'] as String? ?? '', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
    subtitle: Text('${p['telephone'] ?? ''} · ${p['destination'] ?? ''} · ${p['numero']}'),
    trailing: Icon(
      p['embarque'] == true ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
      color: p['embarque'] == true ? const Color(0xFF16A34A) : Colors.grey,
    ),
  );

  Widget _ligneC(Map<String, dynamic> c) => ListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    leading: Icon(
      c['charge'] == true ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
      color: c['charge'] == true ? const Color(0xFF16A34A) : const Color(0xFFEA580C),
    ),
    title: Text('${c['numero']} · ${c['description'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
    subtitle: Text('→ ${c['destination'] ?? ''} · ${(c['nombre'] as num?)?.toInt() ?? 1} pièce(s) · ${c['destinataire'] ?? ''}'),
  );
}

class _Alerte extends StatelessWidget {
  const _Alerte({required this.couleur, required this.icone, required this.texte});
  final Color couleur;
  final IconData icone;
  final String texte;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: couleur.withValues(alpha: .1),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: couleur, width: 1.5),
    ),
    child: Row(
      children: [
        Icon(icone, color: couleur),
        const SizedBox(width: 10),
        Expanded(child: Text(texte, style: TextStyle(fontWeight: FontWeight.w700, color: couleur, fontSize: 14.5))),
      ],
    ),
  );
}

/// Récapitulatif du départ : passagers par destination (point 2) et sommes par mode de paiement (point 1).
class _Recap extends StatelessWidget {
  const _Recap(this.r);
  final ResumeDepart r;
  @override
  Widget build(BuildContext context) {
    Widget ligne(String a, String v, {bool fort = false, bool petit = false}) => Padding(
      padding: EdgeInsets.only(left: petit ? 14 : 0, top: 3, bottom: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(a, style: TextStyle(fontWeight: fort ? FontWeight.w800 : FontWeight.w600, fontSize: petit ? 13 : 14, color: petit ? Brand.muted : null))),
          Text(v, style: TextStyle(fontWeight: fort ? FontWeight.w900 : FontWeight.w700, fontSize: petit ? 13 : 14.5)),
        ],
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (r.parDestination.length > 1) ...[
              const Text('Passagers par destination', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Brand.muted)),
              const SizedBox(height: 2),
              for (final e in r.parDestination) ligne(e.key, '${e.value}', petit: true),
              const Divider(height: 18),
            ],
            ligne('Somme passagers', fcfa(r.sommePassagers), fort: true),
            ligne('dont Orange Money', fcfa(r.passOrangeMoney), petit: true),
            ligne('dont espèces', fcfa(r.passEspeces), petit: true),
            if (r.sommeColis > 0) ligne('Somme colis', fcfa(r.sommeColis)),
            if (r.sommeMonnaie > 0) ligne('Monnaie à rendre', fcfa(r.sommeMonnaie)),
          ],
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.titre, this.couleur, this.lignes);
  final String titre;
  final Color couleur;
  final List<Widget> lignes;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$titre (${lignes.length})', style: TextStyle(fontWeight: FontWeight.w800, color: couleur, fontSize: 15)),
            const SizedBox(height: 6),
            if (lignes.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Aucun.', style: TextStyle(color: Brand.muted))),
            ...lignes,
          ],
        ),
      ),
    ),
  );
}

/// Validation globale de l'embarquement, sans scan (administrateur) : quand la vérification par
/// scan n'a pas pu se faire, l'administrateur déclare que tous les passagers du départ sont montés.
Future<void> _validerTousMontes(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic> b,
  VoidCallback onImprime,
) async {
  final pass = _liste(b['passagers']);
  final restants = pass.where((p) => p['embarque'] != true).length;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Tous les passagers sont montés ?'),
      content: Text(
        '${b['gare']} · ${b['heure']}\n\n'
        'Sans scanner les billets, $restants passager${restants > 1 ? 's' : ''} '
        'encore non vérifié${restants > 1 ? 's' : ''} ${restants > 1 ? 'seront marqués' : 'sera marqué'} comme monté${restants > 1 ? 's' : ''}.\n'
        'À utiliser seulement si l\'embarquement est bien terminé.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annuler')),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFF16A34A)),
          onPressed: () => Navigator.pop(c, true),
          icon: const Icon(Icons.how_to_reg_rounded),
          label: const Text('Confirmer'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  try {
    final n = await Repo.validerEmbarquementDepart(
      (b['gare_id'] as num?)?.toInt(),
      DateTime.parse('${b['jour']}'),
      '${b['heure']}',
      terminus: (b['terminus_id'] as num?)?.toInt(),
    );
    if (context.mounted) {
      toast(context, n > 0 ? '$n passager${n > 1 ? 's' : ''} validé${n > 1 ? 's' : ''}.' : 'Tous étaient déjà montés.');
    }
    onImprime();
  } catch (e) {
    if (context.mounted) toast(context, errMsg(e), error: true);
  }
}

/// Bordereau du départ : le chef de gare choisit (ou écrit) le convoyeur et le chauffeur, valide, et imprime.
Future<void> _imprimerRapport(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic> b,
  VoidCallback onImprime,
) async {
  List<String> liste(String k) => [for (final x in (b[k] as List? ?? const [])) '$x'];
  final conv = TextEditingController(text: b['convoyeur'] as String? ?? '');
  final chauf = TextEditingController(text: b['chauffeur'] as String? ?? '');
  final ok0 = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setS) => AlertDialog(
        title: const Text('Délivrer le bordereau'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${b['gare']} · ${b['heure']}', style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 14),
              _ChoixPersonne(titre: 'Convoyeur', icone: Icons.badge_rounded, noms: liste('convoyeurs'), ctl: conv, setS: setS),
              const SizedBox(height: 16),
              _ChoixPersonne(titre: 'Chauffeur', icone: Icons.airline_seat_recline_normal_rounded, noms: liste('chauffeurs'), ctl: chauf, setS: setS),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annuler')),
          FilledButton.icon(
            onPressed: conv.text.trim().isEmpty || chauf.text.trim().isEmpty ? null : () => Navigator.pop(c, true),
            icon: const Icon(Icons.print_rounded),
            label: const Text('Valider et imprimer'),
          ),
        ],
      ),
    ),
  );
  final nom = ok0 == true ? conv.text.trim() : null;
  final chauffeur = chauf.text.trim();
  if (nom == null || !context.mounted) return;
  try {
    final me = ref.read(profilProvider).value;
    final b2 = await Repo.imprimerRapportDepart(
      (b['gare_id'] as num?)?.toInt(),
      DateTime.parse('${b['jour']}'),
      '${b['heure']}',
      nom,
      chauffeur,
      terminus: (b['terminus_id'] as num?)?.toInt(),
    );
    final co = await ref.read(settingsProvider.future);
    final le = DateTime.now();
    final ok = await Imprimante.imprimerDirect(
      RoleImprimante.client,
      'Rapport-depart-${b2['heure']}',
      (format) => rapportDepartPdf(b2, me?.nom ?? '', le, format),
      texte: (g, cols) => rapportDepartTexte(g, cols, co, b2, imprimePar: me?.nom ?? '', le: le),
      logo: co.logo,
    );
    if (!ok) {
      await Printing.layoutPdf(
        name: 'Rapport-depart-${b2['heure']}',
        format: PdfPageFormat.roll80,
        onLayout: (format) => rapportDepartPdf(b2, me?.nom ?? '', le, format),
      );
    }
    onImprime();
  } catch (e) {
    if (context.mounted) toast(context, errMsg(e), error: true);
  }
}

/// Rapport de départ en PDF (si pas d'imprimante thermique) : nombres et sommes seulement.
Future<Uint8List> rapportDepartPdf(Map<String, dynamic> b, String par, DateTime le, PdfPageFormat format) async {
  final r = ResumeDepart.de(b);
  final doc = pw.Document();
  pw.Widget l(String a, String v, {double t = 10}) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 3),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(pdfTexte(a), style: pw.TextStyle(fontSize: t)),
        pw.Text(pdfTexte(v), style: pw.TextStyle(fontSize: t, fontWeight: pw.FontWeight.bold)),
      ],
    ),
  );
  doc.addPage(
    pw.Page(
      pageFormat: format.copyWith(marginLeft: 8, marginRight: 8, marginTop: 10, marginBottom: 10),
      build: (c) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Center(child: pw.Text('RAPPORT DE DEPART', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold))),
          pw.SizedBox(height: 6),
          l('Gare', '${b['gare'] ?? ''}'),
          l('Date', dateFr(DateTime.parse('${b['jour']}'))),
          l('Départ', '${b['heure']}', t: 13),
          if ((b['terminus'] as String? ?? '').isNotEmpty) l('Destination', gareCourt('${b['terminus']}'), t: 13),
          l('Convoyeur', '${b['convoyeur'] ?? ''}'.isEmpty ? '-' : '${b['convoyeur']}'),
          l('Chauffeur', '${b['chauffeur'] ?? ''}'.isEmpty ? '-' : '${b['chauffeur']}'),
          pw.Divider(),
          l('Passagers enregistrés', '${r.passagers}', t: 12),
          if (r.parDestination.length > 1)
            for (final e in r.parDestination) l('   ${e.key}', '${e.value}'),
          l('Colis dans le car', '${r.colis}', t: 12),
          l('Monnaies à rendre', '${r.monnaies}', t: 12),
          pw.Divider(),
          l('Somme passagers', fcfa(r.sommePassagers), t: 12),
          l('   dont Orange Money', fcfa(r.passOrangeMoney)),
          l('   dont espèces', fcfa(r.passEspeces)),
          l('Somme colis', fcfa(r.sommeColis), t: 12),
          l('Monnaie à donner', fcfa(r.sommeMonnaie), t: 12),
          pw.Divider(),
          l('Imprimé par', par),
          l('Le', dateHeureFr(le)),
          pw.SizedBox(height: 14),
          pw.Text('Signature chef de gare :', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 22),
          pw.Text('Signature convoyeur :', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 22),
          pw.Text('Signature chauffeur :', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 22),
        ],
      ),
    ),
  );
  return doc.save();
}

/// PDF A4 du bordereau, à imprimer ou partager (WhatsApp, e-mail…).
Future<void> _partager(BuildContext context, Map<String, dynamic> b) async {
  try {
    final bytes = await bordereauPdf(b);
    await Printing.sharePdf(bytes: bytes, filename: 'bordereau-${b['jour']}-${(b['heure'] as String).replaceAll(':', 'h')}.pdf');
  } catch (e) {
    if (context.mounted) toast(context, errMsg(e), error: true);
  }
}

Future<Uint8List> bordereauPdf(Map<String, dynamic> b) async {
  final pass = _liste(b['passagers']);
  final colis = _liste(b['colis']);
  final verif = pass.any((p) => p['embarque'] == true);
  final doc = pw.Document();
  pw.Widget titre(String t) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
    child: pw.Text(pdfTexte(t), style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
  );
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(32),
      build: (c) => [
        pw.Text('BORDEREAU DE DEPART', style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Text(pdfTexte((b['terminus'] as String? ?? '').isNotEmpty
            ? '${b['gare']} - ${b['jour']} - ${b['heure']} - vers ${gareCourt(b['terminus'] as String)}'
            : '${b['gare']} - ${b['jour']} - ${b['heure']}${(b['destinations'] as String? ?? '').isEmpty ? '' : ' - vers ${b['destinations']}'}')),
        if ((b['convoyeur'] as String? ?? '').isNotEmpty)
          pw.Text(
            pdfTexte('Convoyeur : ${b['convoyeur']}${(b['chauffeur'] as String? ?? '').isEmpty ? '' : '   Chauffeur : ${b['chauffeur']}'}'),
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          ),
        pw.Text(pdfTexte(
          'Total billets : ${fcfa(pass.fold<double>(0, (s, p) => s + ((p['prix'] as num?)?.toDouble() ?? 0)))}'
          '   Orange Money : ${fcfa(pass.where((p) => p['mode_paiement'] == 'orange_money').fold<double>(0, (s, p) => s + ((p['prix'] as num?)?.toDouble() ?? 0)))}'
          '${pass.any((p) => ((p['monnaie_due'] as num?) ?? 0) > 0) ? '   Monnaie due : ${fcfa(pass.fold<double>(0, (s, p) => s + ((p['monnaie_due'] as num?)?.toDouble() ?? 0)))}' : ''}',
        )),
        pw.SizedBox(height: 8),
        pw.Text(pdfTexte(
          'Passagers : ${pass.length}${verif ? '   Montes : ${pass.where((p) => p['embarque'] == true).length}   Pas montes : ${pass.where((p) => p['embarque'] != true).length}' : ''}'
          '   Colis : ${colis.length}   Charges : ${colis.where((x) => x['charge'] == true).length}   Manquants : ${colis.where((x) => x['charge'] != true).length}',
        )),
        titre('Passagers'),
        pw.TableHelper.fromTextArray(
          headers: ['Place', 'Nom', 'Telephone', 'Destination', 'Billet', 'Prix', if (verif) 'Monte'],
          data: [
            for (final p in pass)
              [
                p['siege'] ?? '',
                pdfTexte(p['nom'] as String? ?? ''),
                p['telephone'] ?? '',
                pdfTexte(p['destination'] as String? ?? ''),
                p['numero'] ?? '',
                pdfTexte(fcfa((p['prix'] as num?)?.toDouble() ?? 0)),
                if (verif) p['embarque'] == true ? 'OUI' : 'NON',
              ],
          ],
          cellStyle: const pw.TextStyle(fontSize: 9),
          headerStyle: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
        ),
        titre('Colis'),
        pw.TableHelper.fromTextArray(
          headers: ['Numero', 'Description', 'Pieces', 'Destination', 'Destinataire', 'Charge'],
          data: [
            for (final x in colis)
              [
                x['numero'] ?? '',
                pdfTexte(x['description'] as String? ?? ''),
                '${(x['nombre'] as num?)?.toInt() ?? 1}',
                pdfTexte(x['destination'] as String? ?? ''),
                pdfTexte(x['destinataire'] as String? ?? ''),
                x['charge'] == true ? 'OUI' : 'MANQUANT',
              ],
          ],
          cellStyle: const pw.TextStyle(fontSize: 9),
          headerStyle: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 30),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('Le chef de gare'),
            pw.Text('Le chauffeur / convoyeur'),
          ],
        ),
      ],
    ),
  );
  return doc.save();
}

/// Choix d'une personne : noms connus à toucher, ou nom écrit à la main.
class _ChoixPersonne extends StatelessWidget {
  const _ChoixPersonne({required this.titre, required this.icone, required this.noms, required this.ctl, required this.setS});
  final String titre;
  final IconData icone;
  final List<String> noms;
  final TextEditingController ctl;
  final StateSetter setS;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(titre, style: const TextStyle(fontWeight: FontWeight.w800)),
      if (noms.isNotEmpty) ...[
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final n in noms)
              ChoiceChip(
                label: Text(n),
                selected: ctl.text.trim() == n,
                onSelected: (_) => setS(() => ctl.text = n),
              ),
          ],
        ),
      ],
      const SizedBox(height: 8),
      TextField(
        controller: ctl,
        textCapitalization: TextCapitalization.words,
        onChanged: (_) => setS(() {}),
        decoration: InputDecoration(
          labelText: noms.isEmpty ? 'Nom du ${titre.toLowerCase()} *' : 'Ou écrire le nom',
          prefixIcon: Icon(icone),
        ),
      ),
    ],
  );
}
