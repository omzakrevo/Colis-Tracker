import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/bagage.dart';
import '../core/format.dart';
import '../core/horloge.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/common.dart';
import '../widgets/etapes.dart';
import '../widgets/paiement.dart';
import '../widgets/scan_numero.dart';
import 'receipt.dart';

double? _montant(String s) =>
    double.tryParse(s.replaceAll(RegExp(r'[\s,]'), '').replaceAll('F', ''));

/// Carte « passager » : nom, téléphone, trajet et date du billet scanné.
class _CartePassager extends StatelessWidget {
  const _CartePassager(this.t, {this.onChanger});
  final Ticket t;
  final VoidCallback? onChanger;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Brand.emerald,
      borderRadius: BorderRadius.circular(18),
    ),
    child: Row(
      children: [
        const CircleAvatar(
          radius: 24,
          backgroundColor: Brand.orange,
          child: Icon(Icons.person_rounded, color: Colors.white),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t.clientNom,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 18,
                ),
              ),
              Text(
                t.clientTelephone,
                style: const TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 4),
              Text(
                '${t.gareDepartNom ?? '—'} → ${t.gareArriveeNom ?? '—'}',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                '${t.numero} · ${dateFr(t.dateVoyage)}'
                '${t.siege == null || t.siege!.isEmpty ? '' : ' · siège ${t.siege}'}',
                style: const TextStyle(color: Colors.white70, fontSize: 12.5),
              ),
            ],
          ),
        ),
        if (onChanger != null)
          IconButton(
            tooltip: 'Changer de billet',
            onPressed: onChanger,
            icon: const Icon(Icons.swap_horiz_rounded, color: Colors.white),
          ),
      ],
    ),
  );
}

/// Saisie : scanner du QR ou numéro tapé.
class _ScanOuSaisie extends StatefulWidget {
  const _ScanOuSaisie({
    required this.titre,
    required this.aide,
    required this.indice,
    required this.onNumero,
    this.enCours = false,
  });
  final String titre, aide, indice;
  final ValueChanged<String> onNumero;
  final bool enCours;

  @override
  State<_ScanOuSaisie> createState() => _ScanOuSaisieState();
}

class _ScanOuSaisieState extends State<_ScanOuSaisie> {
  final _num = TextEditingController();

  @override
  void dispose() {
    _num.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: 120,
        child: FilledButton(
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
            ),
          ),
          onPressed: widget.enCours
              ? null
              : () async {
                  final v = await scannerNumero(context, titre: widget.titre);
                  if (v != null) widget.onNumero(v);
                },
          child: widget.enCours
              ? const CircularProgressIndicator(color: Colors.white)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.qr_code_scanner_rounded, size: 44),
                    const SizedBox(height: 6),
                    Text(
                      widget.titre,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
        ),
      ),
      const SizedBox(height: 8),
      Text(
        widget.aide,
        textAlign: TextAlign.center,
        style: const TextStyle(color: Brand.muted),
      ),
      const SizedBox(height: 14),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _num,
              textCapitalization: TextCapitalization.characters,
              textInputAction: TextInputAction.search,
              onSubmitted: (v) => widget.onNumero(v),
              decoration: InputDecoration(
                hintText: widget.indice,
                prefixIcon: const Icon(Icons.keyboard_rounded),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filledTonal(
            onPressed: widget.enCours ? null : () => widget.onNumero(_num.text),
            icon: const Icon(Icons.arrow_forward_rounded),
          ),
        ],
      ),
    ],
  );
}

// ═══════════════════════════════════════════════════════════════
// Enregistrement des bagages d'un passager
// ═══════════════════════════════════════════════════════════════

class _Ligne {
  String? type;
  bool fragile = false;
  final valeur = TextEditingController();
  final frais = TextEditingController();
  final detail = TextEditingController();
  void dispose() {
    valeur.dispose();
    frais.dispose();
    detail.dispose();
  }
}

class BagageFormScreen extends ConsumerStatefulWidget {
  const BagageFormScreen({super.key, this.billet, this.ticketInitial});

  /// Numéro de billet déjà connu (ouvert depuis la fiche du billet).
  final String? billet;

  /// Billet déjà chargé (aperçus et tests).
  @visibleForTesting
  final Ticket? ticketInitial;

  @override
  ConsumerState<BagageFormScreen> createState() => _BagageFormScreenState();
}

class _BagageFormScreenState extends ConsumerState<BagageFormScreen> {
  Ticket? _ticket;
  List<Colis> _deja = const [];
  final _lignes = [_Ligne()];
  String _mode = 'especes';
  bool _cherche = false, _saving = false;
  List<Colis>? _crees;

  @override
  void initState() {
    super.initState();
    _ticket = widget.ticketInitial;
    if (widget.billet != null && _ticket == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _chercher(widget.billet!),
      );
    }
  }

  @override
  void dispose() {
    for (final l in _lignes) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _chercher(String numero) async {
    final n = numero.trim().toUpperCase();
    if (n.isEmpty) return;
    setState(() => _cherche = true);
    try {
      final t = await Repo.ticketParNumero(n);
      if (!mounted) return;
      if (t == null) {
        toast(context, 'Billet $n introuvable', error: true);
        return;
      }
      if (t.statut == 'annule') {
        toast(context, 'Ce billet est annulé', error: true);
        return;
      }
      List<Colis> deja = const [];
      try {
        deja = await Repo.bagagesDuBillet(t.numero);
      } catch (_) {}
      HapticFeedback.mediumImpact();
      setState(() {
        _ticket = t;
        _deja = deja;
      });
    } catch (e) {
      if (mounted) toast(context, errMsg(e), error: true);
    } finally {
      if (mounted) setState(() => _cherche = false);
    }
  }

  double get _total =>
      _lignes.fold(0, (s, l) => s + (_montant(l.frais.text) ?? 0));

  String? _verifier() {
    for (var i = 0; i < _lignes.length; i++) {
      final l = _lignes[i];
      if (l.type == null && l.detail.text.trim().isEmpty) {
        return 'Bagage ${i + 1} : choisissez le type';
      }
      if (_montant(l.frais.text) == null) {
        return 'Bagage ${i + 1} : indiquez la somme payée (0 si gratuit)';
      }
    }
    return null;
  }

  Future<void> _enregistrer() async {
    final t = _ticket!;
    final err = _verifier();
    if (err != null) {
      toast(context, err, error: true);
      return;
    }
    setState(() => _saving = true);
    final agent = ref.read(profilProvider).value?.nom;
    final n = _deja.length + _lignes.length;
    final crees = <Colis>[];
    try {
      for (var i = 0; i < _lignes.length; i++) {
        final l = _lignes[i];
        final detail = l.detail.text.trim();
        final c = await Repo.creerColis({
          // Le passager est à la fois l'expéditeur et le destinataire de son bagage.
          'expediteur_nom': t.clientNom,
          'expediteur_telephone': t.clientTelephone,
          'destinataire_nom': t.clientNom,
          'destinataire_telephone': t.clientTelephone,
          'gare_depart_id': t.gareDepartId,
          'gare_arrivee_id': t.gareArriveeId,
          'description': [
            if (l.type != null) l.type!,
            if (detail.isNotEmpty) detail,
          ].join(' — '),
          'nombre': 1,
          'valeur': _montant(l.valeur.text),
          'billet_numero': t.numero,
          'prix': _montant(l.frais.text) ?? 0,
          if (_mode != 'especes') 'mode_paiement': _mode,
          'date_envoi': dateIso(Horloge.maintenant()),
          'notes': notesBagage(_deja.length + i + 1, n, fragile: l.fragile),
        }, agentNom: agent);
        crees.add(c);
      }
      ref.read(tickProvider.notifier).bump();
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      setState(() => _crees = crees);
      await _imprimerTout(crees);
    } catch (e) {
      if (mounted) {
        toast(
          context,
          crees.isEmpty
              ? errMsg(e)
              : '${crees.length} bagage(s) enregistré(s), puis erreur : ${errMsg(e)}',
          error: true,
        );
        if (crees.isNotEmpty) setState(() => _crees = crees);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _imprimerTout(List<Colis> l) async {
    final co = await ref.read(settingsProvider.future);
    for (final c in l) {
      try {
        await imprimerEtiquetteBagage(c, co);
      } catch (e) {
        if (mounted) {
          toast(context, 'Étiquette ${c.numero} : ${errMsg(e)}', error: true);
        }
        return;
      }
    }
  }

  void _recommencer() {
    for (final l in _lignes) {
      l.dispose();
    }
    setState(() {
      _ticket = null;
      _deja = const [];
      _crees = null;
      _lignes
        ..clear()
        ..add(_Ligne());
      _mode = 'especes';
    });
  }

  Widget _carteLigne(int i) {
    final l = _lignes[i];
    Widget typeCase(String t) => CaseChoix(
      titre: t,
      choisi: l.type == t,
      onTap: () => setState(() => l.type = l.type == t ? null : t),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.luggage_rounded, color: Brand.orange),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Bagage ${_deja.length + i + 1}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 16,
                    ),
                  ),
                ),
                if (_lignes.length > 1)
                  IconButton(
                    tooltip: 'Retirer',
                    onPressed: () => setState(() => _lignes.removeAt(i).dispose()),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Etiquette('Type'),
                  for (var r = 0; r < typesBagage.length; r += 2) ...[
                    RangeeChoix(
                      children: [
                        for (final t in typesBagage.skip(r).take(2))
                          typeCase(t),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                  TextField(
                    controller: l.detail,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Précision (couleur, marque…) — facultatif',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: l.valeur,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Valeur déclarée',
                            suffixText: 'F',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: l.frais,
                          keyboardType: TextInputType.number,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            labelText: 'Somme payée *',
                            suffixText: 'F',
                          ),
                        ),
                      ),
                    ],
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: l.fragile,
                    onChanged: (v) => setState(() => l.fragile = v ?? false),
                    title: const Text('Fragile'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = _ticket;
    final crees = _crees;
    return ListView(
      padding: const EdgeInsets.only(bottom: 100),
      children: [
        const PageHeader(
          'Bagages passager',
          subtitle: 'Scannez le billet, notez chaque bagage, collez l\'étiquette.',
        ),
        if (t == null)
          _ScanOuSaisie(
            titre: 'Scanner le billet',
            aide: 'Le QR code du ticket de voyage du passager.',
            indice: 'Ou tapez le numéro : BIL-2026-1000',
            enCours: _cherche,
            onNumero: _chercher,
          )
        else if (crees != null) ...[
          _CartePassager(t),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFDCFCE7),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  color: Color(0xFF16A34A),
                  size: 32,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '${crees.length} bagage(s) enregistré(s). Collez chaque étiquette sur le bon bagage.',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          for (final c in crees)
            Card(
              child: ListTile(
                leading: const Icon(Icons.luggage_rounded, color: Brand.orange),
                title: Text(
                  'Bagage ${rangBagage(c)} — ${c.description}',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                subtitle: Text(
                  '${c.numero}${c.enAttente ? ' · hors ligne' : ''} · ${fcfa(c.prix)}',
                ),
                trailing: IconButton(
                  tooltip: 'Réimprimer l\'étiquette',
                  icon: const Icon(Icons.print_rounded),
                  onPressed: () async {
                    final co = await ref.read(settingsProvider.future);
                    if (context.mounted) {
                      await avecMessage(
                        context,
                        () => imprimerEtiquetteBagage(c, co),
                      );
                    }
                  },
                ),
              ),
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: _recommencer,
            icon: const Icon(Icons.qr_code_scanner_rounded),
            label: const Text('Passager suivant'),
          ),
        ] else ...[
          _CartePassager(t, onChanger: _recommencer),
          if (_deja.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Brand.orangeSoft,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                'Déjà ${_deja.length} bagage(s) pour ce billet : '
                '${_deja.map((c) => c.description).join(', ')}.',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
          const SizedBox(height: 14),
          for (var i = 0; i < _lignes.length; i++) _carteLigne(i),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            onPressed: () => setState(() => _lignes.add(_Ligne())),
            icon: const Icon(Icons.add_rounded),
            label: const Text('Ajouter un autre bagage'),
          ),
          const Etiquette('Paiement'),
          ModePaiementChoix(
            valeur: _mode,
            onChanged: (v) => setState(() => _mode = v),
          ),
          TotalBox(
            libelle: 'Total à payer',
            montant: fcfa(_total),
            detail: '${_lignes.length} bagage(s)',
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(54),
              backgroundColor: const Color(0xFF16A34A),
            ),
            onPressed: _saving ? null : _enregistrer,
            icon: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.print_rounded),
            label: Text(
              _lignes.length > 1
                  ? 'Enregistrer et imprimer les ${_lignes.length} étiquettes'
                  : 'Enregistrer et imprimer l\'étiquette',
            ),
          ),
        ],
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// Vérification à l'arrivée : bagage + billet du passager
// ═══════════════════════════════════════════════════════════════

class BagageVerifScreen extends ConsumerStatefulWidget {
  const BagageVerifScreen({super.key, this.bagageInitial, this.billetInitial});

  /// Bagage et billet déjà scannés (aperçus et tests).
  @visibleForTesting
  final Colis? bagageInitial;
  @visibleForTesting
  final String? billetInitial;

  @override
  ConsumerState<BagageVerifScreen> createState() => _BagageVerifScreenState();
}

class _BagageVerifScreenState extends ConsumerState<BagageVerifScreen> {
  Colis? _bagage;
  String? _billetScanne;
  bool _cherche = false, _remise = false, _remis = false;

  @override
  void initState() {
    super.initState();
    _bagage = widget.bagageInitial;
    _billetScanne = widget.billetInitial;
  }

  Future<void> _scanBagage(String numero) async {
    final n = numero.trim().toUpperCase();
    if (n.isEmpty) return;
    setState(() => _cherche = true);
    try {
      final c = await Repo.getColisByNumero(n);
      if (!mounted) return;
      if (c == null) {
        toast(context, 'Étiquette $n introuvable', error: true);
      } else if (!estBagage(c)) {
        toast(
          context,
          '${c.numero} est un colis, pas un bagage de passager.',
          error: true,
        );
      } else {
        HapticFeedback.selectionClick();
        setState(() => _bagage = c);
      }
    } catch (e) {
      if (mounted) toast(context, errMsg(e), error: true);
    } finally {
      if (mounted) setState(() => _cherche = false);
    }
  }

  void _scanBillet(String numero) {
    final n = numero.trim().toUpperCase();
    if (n.isEmpty) return;
    final ok = n == (_bagage!.billetNumero ?? '').toUpperCase();
    ok ? HapticFeedback.mediumImpact() : HapticFeedback.heavyImpact();
    setState(() => _billetScanne = n);
  }

  Future<void> _remettre() async {
    setState(() => _remise = true);
    try {
      final enLigne = await Repo.remettreBagage(_bagage!);
      ref.read(tickProvider.notifier).bump();
      if (!mounted) return;
      toast(
        context,
        enLigne
            ? 'Bagage remis au passager'
            : 'Bagage remis — enregistré hors ligne, envoyé au retour d\'internet',
      );
      setState(() => _remis = true);
    } catch (e) {
      if (mounted) toast(context, errMsg(e), error: true);
    } finally {
      if (mounted) setState(() => _remise = false);
    }
  }

  void _suivant() => setState(() {
    _bagage = null;
    _billetScanne = null;
    _remis = false;
  });

  Widget _carteBagage(Colis c) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.luggage_rounded, color: Brand.orange, size: 30),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Bagage ${rangBagage(c)} — ${c.description}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
              ),
              StatutBadge(c.statut),
            ],
          ),
          const SizedBox(height: 8),
          InfoRow('Étiquette', c.numero),
          InfoRow('Trajet', '${c.gareDepartNom ?? '—'} → ${c.gareArriveeNom ?? '—'}'),
          if ((c.valeur ?? 0) > 0) InfoRow('Valeur', fcfa(c.valeur!)),
          if (bagageFragile(c)) const InfoRow('Attention', 'FRAGILE', bold: true),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final b = _bagage;
    final billet = _billetScanne;
    final ok = b != null &&
        billet != null &&
        billet == (b.billetNumero ?? '').toUpperCase();
    return ListView(
      padding: const EdgeInsets.only(bottom: 100),
      children: [
        const PageHeader(
          'Vérifier un bagage',
          subtitle: 'Scannez l\'étiquette du bagage, puis le billet du passager.',
        ),
        _Etapes(etape: b == null ? 0 : (billet == null ? 1 : 2)),
        const SizedBox(height: 16),
        if (b == null)
          _ScanOuSaisie(
            titre: 'Scanner l\'étiquette du bagage',
            aide: 'Le QR code collé sur le bagage.',
            indice: 'Ou tapez le numéro de l\'étiquette',
            enCours: _cherche,
            onNumero: _scanBagage,
          )
        else ...[
          _carteBagage(b),
          const SizedBox(height: 14),
          if (billet == null)
            _ScanOuSaisie(
              titre: 'Scanner le billet du passager',
              aide: 'Le ticket de voyage présenté par la personne qui récupère le bagage.',
              indice: 'Ou tapez le numéro du billet',
              onNumero: _scanBillet,
            )
          else ...[
            _Verdict(ok: ok, bagage: b, billet: billet),
            const SizedBox(height: 16),
            if (ok && !_remis && b.statut != 'retire' && b.statut != 'annule')
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(54),
                  backgroundColor: const Color(0xFF16A34A),
                ),
                onPressed: _remise ? null : _remettre,
                icon: const Icon(Icons.how_to_reg_rounded),
                label: const Text('Remettre le bagage au passager'),
              ),
            if (_remis || b.statut == 'retire')
              const Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: Text(
                  'Bagage remis.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            if (!ok)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: () => setState(() => _billetScanne = null),
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: const Text('Scanner un autre billet'),
              ),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: _suivant,
              icon: const Icon(Icons.luggage_rounded),
              label: const Text('Bagage suivant'),
            ),
          ],
          if (billet == null)
            TextButton(onPressed: _suivant, child: const Text('Annuler')),
        ],
      ],
    );
  }
}

class _Etapes extends StatelessWidget {
  const _Etapes({required this.etape});
  final int etape;

  @override
  Widget build(BuildContext context) {
    const noms = ['Bagage', 'Billet', 'Résultat'];
    return Row(
      children: [
        for (var i = 0; i < noms.length; i++) ...[
          if (i > 0)
            Expanded(
              child: Container(
                height: 3,
                color: i <= etape ? Brand.orange : Brand.line,
              ),
            ),
          Column(
            children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: i <= etape ? Brand.orange : Brand.line,
                child: Text(
                  '${i + 1}',
                  style: TextStyle(
                    color: i <= etape ? Colors.white : Brand.muted,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                noms[i],
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: i == etape ? FontWeight.w800 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Verdict extends StatelessWidget {
  const _Verdict({required this.ok, required this.bagage, required this.billet});
  final bool ok;
  final Colis bagage;
  final String billet;

  @override
  Widget build(BuildContext context) {
    final couleur = ok ? const Color(0xFF16A34A) : const Color(0xFFDC2626);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: couleur,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        children: [
          Icon(
            ok ? Icons.verified_rounded : Icons.gpp_bad_rounded,
            color: Colors.white,
            size: 64,
          ),
          const SizedBox(height: 8),
          Text(
            ok ? 'BON PASSAGER' : 'MAUVAIS BILLET',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 26,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            ok
                ? 'Ce bagage appartient à ${bagage.destinataireNom} (${bagage.destinataireTelephone}).'
                : 'Ce bagage n\'appartient pas au billet $billet. '
                      'Il est enregistré sur le billet ${bagage.billetNumero} '
                      '(${bagage.destinataireNom}). Ne le remettez pas.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 15.5),
          ),
        ],
      ),
    );
  }
}
