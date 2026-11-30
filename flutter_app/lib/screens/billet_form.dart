import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/format.dart';
import '../core/theme.dart';
import '../core/imprimante.dart';
import '../data/models.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/client_fields.dart';
import '../widgets/common.dart';
import '../widgets/paiement.dart';
import 'billet_pdf.dart';

/// Vente d'un billet de transport (guichet, administrateur, convoyeur).
class BilletFormScreen extends ConsumerStatefulWidget {
  const BilletFormScreen({super.key});

  @override
  ConsumerState<BilletFormScreen> createState() => _BilletFormScreenState();
}

class _BilletFormScreenState extends ConsumerState<BilletFormScreen> {
  final _form = GlobalKey<FormState>();
  final nom = TextEditingController();
  final tel = TextEditingController();
  final prix = TextEditingController();
  String _modePaiement = 'especes';
  // Monnaie : somme donnée par le client ; si le guichet n'a pas la monnaie, elle est due (remboursée plus tard).
  final recu = TextEditingController();
  bool _monnaieDue = false;

  double? get _prixSaisi => double.tryParse(prix.text.replaceAll(',', '.'));
  double? get _recuSaisi => double.tryParse(recu.text.replaceAll(',', '.'));

  /// Monnaie à rendre au client (0 si rien n'est noté ou si le reçu ne dépasse pas le prix).
  double get _aRendre {
    final r = _recuSaisi, p = _prixSaisi;
    if (r == null || p == null || r <= p) return 0;
    return r - p;
  }
  final heure = TextEditingController();
  final siege = TextEditingController();
  int? depart, arrivee;
  DateTime date = DateTime.now();
  bool _init = false, _saving = false;
  bool _prixManuel = false;
  PlacesVoyage? _places;
  int _jetonPlaces = 0;
  // Fidélité : situation du client (numéro tapé) et choix d'offrir le voyage gratuit.
  FideliteStatut? _fid;
  bool _gratuit = false;
  Timer? _attenteFid;
  String _telFid = '';

  /// Trajet fixé par l'administrateur pour le départ/arrivée choisis (prix et heures proposés).
  Trajet? get _trajet {
    final l = ref.read(trajetsProvider).value ?? const <Trajet>[];
    return l
        .where((t) => t.gareDepartId == depart && t.gareArriveeId == arrivee)
        .firstOrNull;
  }

  /// Applique le prix du trajet (sauf si l'agent l'a modifié à la main) et l'heure s'il n'y en a qu'une.
  void _appliquerTrajet() {
    final t = _trajet;
    if (t == null) return;
    if (_gratuit) {
      prix.text = '0';
    } else if (!_prixManuel) {
      prix.text = '${t.prix.round()}';
    }
    if (t.horaires.length == 1 && heure.text.isEmpty)
      heure.text = t.horaires.first;
  }

  @override
  void initState() {
    super.initState();
    heure.addListener(_actualiserPlaces);
    tel.addListener(_telChange);
  }

  /// Dès que le numéro est complet, on regarde si le client a droit à un voyage gratuit.
  void _telChange() {
    final chiffres = tel.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (chiffres == _telFid) return;
    _telFid = chiffres;
    _attenteFid?.cancel();
    if (chiffres.length < 8) {
      if (_fid != null || _gratuit)
        setState(() {
          _fid = null;
          _gratuit = false;
          _appliquerTrajet();
        });
      return;
    }
    _attenteFid = Timer(const Duration(milliseconds: 500), () async {
      final f = await Repo.fideliteStatut(tel.text.trim());
      if (!mounted || _telFid != chiffres) return;
      setState(() {
        _fid = f;
        // Voyage gratuit proposé d'office : le guichet peut le décocher.
        _gratuit = f != null && f.actif && f.gratuit;
        if (_gratuit) {
          prix.text = '0';
        } else {
          _prixManuel = false;
          _appliquerTrajet();
        }
      });
    });
  }

  /// Recharge les places libres du voyage (trajet, date et heure choisis).
  Future<void> _actualiserPlaces() async {
    final d = depart, a = arrivee;
    if (d == null || a == null || d == a) {
      if (_places != null && mounted) setState(() => _places = null);
      return;
    }
    final jeton = ++_jetonPlaces;
    final p = await Repo.placesVoyage(
      depart: d,
      arrivee: a,
      date: date,
      heure: heure.text,
    );
    if (!mounted || jeton != _jetonPlaces) return;
    setState(() {
      _places = p;
      // La place choisie à la main a pu être prise entre-temps.
      final n = int.tryParse(siege.text.trim());
      if (n != null && p.prises.contains(n)) siege.clear();
    });
  }

  Future<void> _choisirPlace() async {
    final p = _places;
    if (p == null) return;
    final n = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Choisir la place (${p.libres} libres sur ${p.capacite})',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        content: SizedBox(
          width: 340,
          child: SingleChildScrollView(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 1; i <= p.capacite; i++)
                  SizedBox(
                    width: 52,
                    height: 44,
                    child: p.prises.contains(i)
                        ? Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: Colors.grey.shade300,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$i',
                              style: TextStyle(
                                color: Colors.grey.shade600,
                                decoration: TextDecoration.lineThrough,
                              ),
                            ),
                          )
                        : OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: EdgeInsets.zero,
                              backgroundColor: siege.text.trim() == '$i'
                                  ? Brand.orangeSoft
                                  : null,
                            ),
                            onPressed: () => Navigator.pop(ctx, i),
                            child: Text(
                              '$i',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, -1),
            child: const Text('Automatique'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
    if (n == null || !mounted) return;
    setState(() => siege.text = n < 0 ? '' : '$n');
  }

  @override
  void dispose() {
    heure.removeListener(_actualiserPlaces);
    tel.removeListener(_telChange);
    _attenteFid?.cancel();
    for (final c in [nom, tel, prix, heure, siege, recu]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _req(String? v) =>
      (v == null || v.trim().isEmpty) ? 'Champ obligatoire' : null;

  Future<void> _enregistrer() async {
    if (!_form.currentState!.validate()) return;
    final me = ref.read(profilProvider).value;
    setState(() => _saving = true);
    try {
      final t = await Repo.creerTicket(
        {
          'client_nom': nom.text.trim(),
          'client_telephone': tel.text.trim(),
          'gare_depart_id': depart,
          'gare_arrivee_id': arrivee,
          'date_voyage':
              '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
          'heure_depart': heure.text.trim().isEmpty ? null : heure.text.trim(),
          'siege': siege.text.trim().isEmpty ? null : siege.text.trim(),
          'prix': _gratuit ? 0 : double.parse(prix.text.replaceAll(',', '.')),
          if (_gratuit) 'gratuit': true,
          if (!_gratuit && _modePaiement != 'especes')
            'mode_paiement': _modePaiement,
          if (!_gratuit && _modePaiement == 'especes' && _recuSaisi != null)
            'montant_recu': _recuSaisi,
          if (!_gratuit &&
              _modePaiement == 'especes' &&
              _monnaieDue &&
              _aRendre > 0)
            'monnaie_due': _aRendre,
        },
        vendeurNom: me?.nom,
        siegeSecours: _places?.suivante,
      );
      ref.read(tickProvider.notifier).bump();
      if (!mounted) return;
      toast(
        context,
        t.enAttente
            ? 'Billet ${t.numero} enregistré hors ligne — il sera envoyé dès le retour d\'internet'
            : 'Billet ${t.numero} enregistré !',
      );
      await _imprimerApresCreation(t);
      // On reste sur la vente : même trajet, nouveau client, pour enchaîner les billets.
      if (mounted) {
        nom.clear();
        tel.clear();
        siege.clear();
        recu.clear();
        _monnaieDue = false;
        final p = prix.text, h = heure.text, etaitGratuit = _gratuit;
        _form.currentState?.reset(); // efface aussi les messages d'erreur
        prix.text = p;
        heure.text = h;
        _prixManuel = false;
        _gratuit = false;
        _fid = null;
        _telFid = '';
        _appliquerTrajet();
        if (etaitGratuit && _trajet == null) prix.clear();
        setState(() {});
        _actualiserPlaces();
      }
    } catch (e) {
      if (mounted) toast(context, errMsg(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Le ticket sort tout de suite sur l'imprimante « clients » si elle est réglée ; sinon on propose la fenêtre.
  Future<void> _imprimerApresCreation(Ticket t) async {
    final client = await Imprimante.lire(RoleImprimante.client);
    if (!client.configuree) {
      await _proposerImpression(t);
      return;
    }
    if (!client.auto) return;
    try {
      final co = await ref.read(settingsProvider.future);
      await imprimerBillet(t, co, ticket: true);
    } catch (e) {
      if (mounted) {
        toast(
          context,
          'Impression : ${errMsg(e)}\nVous pourrez réimprimer depuis la fiche du billet.',
          error: true,
        );
      }
    }
  }

  Future<void> _proposerImpression(Ticket t) async {
    final choix = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Imprimer le billet ?',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        content: Text(
          'Billet ${t.numero} enregistré. Imprimez-le maintenant pour le client.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'non'),
            child: const Text('Plus tard'),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx, 'config'),
            icon: const Icon(Icons.settings_bluetooth_rounded),
            label: const Text('Imprimante'),
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.pop(ctx, 'a4'),
            icon: const Icon(Icons.print_rounded),
            label: const Text('Billet A4'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, 'ticket'),
            icon: const Icon(Icons.receipt_long_rounded),
            label: const Text('Ticket'),
          ),
        ],
      ),
    );
    if (choix == 'config') {
      // Réglage de l'imprimante (Bluetooth…), puis on repropose l'impression.
      if (!mounted) return;
      await context.push('/imprimante');
      if (mounted) await _proposerImpression(t);
      return;
    }
    if (choix == null || choix == 'non') return;
    try {
      final co = await ref.read(settingsProvider.future);
      await imprimerBillet(t, co, ticket: choix == 'ticket');
    } catch (e) {
      if (mounted) toast(context, errMsg(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(trajetsProvider);
    final gares = ref.watch(garesProvider).value ?? const <Gare>[];
    final me = ref.watch(profilProvider).value;
    if (!_init && me != null) {
      depart = me.vendDepuisSaGare ? me.gareId : null;
      _init = true;
    }
    final lockDepart = me != null && me.vendDepuisSaGare && me.gareId != null;

    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.only(bottom: 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const PageHeader('Vendre un billet'),
                SectionCard(
                  title: 'Passager',
                  icon: Icons.person_rounded,
                  child: ClientFields(
                    nom: nom,
                    telephone: tel,
                    validator: _req,
                    onPick: (c) => setState(() {
                      if (!lockDepart && depart == null)
                        depart = c.dernierDepartId;
                      arrivee ??= c.dernierArriveeId;
                      _appliquerTrajet();
                      _actualiserPlaces();
                    }),
                  ),
                ),
                if (_fid != null && _fid!.actif) ...[
                  const SizedBox(height: 14),
                  _CarteFidelite(
                    statut: _fid!,
                    gratuit: _gratuit,
                    onChanged: (v) => setState(() {
                      _gratuit = v;
                      if (v) {
                        prix.text = '0';
                      } else {
                        _prixManuel = false;
                        _appliquerTrajet();
                      }
                    }),
                  ),
                ],
                const SizedBox(height: 14),
                SectionCard(
                  title: 'Voyage',
                  icon: Icons.directions_bus_rounded,
                  child: Column(
                    children: [
                      DropdownButtonFormField<int>(
                        key: ValueKey('d$depart'),
                        initialValue: depart,
                        decoration: const InputDecoration(
                          labelText: 'Gare de départ *',
                        ),
                        items: [
                          for (final g in gares)
                            if (!lockDepart || g.id == me.gareId)
                              DropdownMenuItem(value: g.id, child: Text(g.nom)),
                        ],
                        onChanged: lockDepart
                            ? null
                            : (v) => setState(() {
                                depart = v;
                                _appliquerTrajet();
                                _actualiserPlaces();
                              }),
                        validator: (v) =>
                            v == null ? 'Choisissez une gare' : null,
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        key: ValueKey('a$arrivee'),
                        initialValue: arrivee,
                        decoration: const InputDecoration(
                          labelText: 'Gare d\'arrivée *',
                        ),
                        items: [
                          for (final g in gares)
                            DropdownMenuItem(value: g.id, child: Text(g.nom)),
                        ],
                        onChanged: (v) => setState(() {
                          arrivee = v;
                          _appliquerTrajet();
                          _actualiserPlaces();
                        }),
                        validator: (v) => v == null
                            ? 'Choisissez une gare'
                            : (v == depart ? 'Doit différer du départ' : null),
                      ),
                      const SizedBox(height: 12),
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () async {
                          final d = await showDatePicker(
                            context: context,
                            initialDate: date,
                            firstDate: DateTime.now().subtract(
                              const Duration(days: 1),
                            ),
                            lastDate: DateTime.now().add(
                              const Duration(days: 365),
                            ),
                          );
                          if (d != null) {
                            setState(() => date = d);
                            _actualiserPlaces();
                          }
                        },
                        child: InputDecorator(
                          decoration: const InputDecoration(
                            labelText: 'Date du voyage',
                            suffixIcon: Icon(Icons.event_rounded),
                          ),
                          child: Text(dateFr(date)),
                        ),
                      ),
                      if ((_trajet?.horaires ?? const <String>[])
                          .isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final h in _trajet!.horaires)
                                ChoiceChip(
                                  label: Text(h),
                                  selected: heure.text == h,
                                  onSelected: (_) =>
                                      setState(() => heure.text = h),
                                ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              textInputAction: TextInputAction.next,
                              controller: heure,
                              decoration: const InputDecoration(
                                labelText: 'Heure',
                                hintText: '08:00',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: _places == null ? null : _choisirPlace,
                              child: InputDecorator(
                                decoration: InputDecoration(
                                  labelText: 'Place',
                                  suffixIcon: siege.text.isEmpty
                                      ? const Icon(Icons.event_seat_rounded)
                                      : IconButton(
                                          tooltip: 'Place automatique',
                                          icon: const Icon(Icons.close_rounded),
                                          onPressed: () =>
                                              setState(() => siege.clear()),
                                        ),
                                ),
                                child: Text(
                                  siege.text.isNotEmpty
                                      ? 'N° ${siege.text}'
                                      : (_places?.suivante != null
                                            ? 'Auto : n° ${_places!.suivante}'
                                            : 'Automatique'),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_places != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color:
                                (_places!.plein
                                        ? const Color(0xFFDC2626)
                                        : const Color(0xFF16A34A))
                                    .withValues(alpha: .1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _places!.plein
                                    ? Icons.block_rounded
                                    : Icons.event_seat_rounded,
                                color: _places!.plein
                                    ? const Color(0xFFDC2626)
                                    : const Color(0xFF16A34A),
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _places!.plein
                                      ? 'TRAJET PLEIN : les ${_places!.capacite} places sont attribuées. Plus de billet possible pour ce voyage.'
                                      : '${_places!.libres} place${_places!.libres > 1 ? 's' : ''} libre${_places!.libres > 1 ? 's' : ''} sur ${_places!.capacite}',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                    color: _places!.plein
                                        ? const Color(0xFFDC2626)
                                        : const Color(0xFF15803D),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      TextFormField(
                        textInputAction: TextInputAction.next,
                        controller: prix,
                        readOnly: _gratuit,
                        onChanged: (_) => setState(() => _prixManuel = true),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                        ],
                        decoration: InputDecoration(
                          labelText: 'Prix (FCFA) *',
                          helperText: _trajet == null
                              ? null
                              : 'Prix du trajet : ${fcfa(_trajet!.prix)}',
                        ),
                        validator: (v) {
                          final n = double.tryParse(
                            (v ?? '').replaceAll(',', '.'),
                          );
                          return n == null || n < 0 ? 'Prix invalide' : null;
                        },
                      ),
                      const SizedBox(height: 12),
                      if (!_gratuit)
                        ModePaiementChoix(
                          valeur: _modePaiement,
                          onChanged: (v) => setState(() => _modePaiement = v),
                        ),
                      if (!_gratuit && _modePaiement == 'especes') ...[
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: recu,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'[0-9.,]'),
                            ),
                          ],
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            labelText: 'Montant reçu du client (facultatif)',
                            prefixIcon: Icon(Icons.payments_rounded),
                          ),
                          validator: (v) {
                            if ((v ?? '').trim().isEmpty) return null;
                            final r = _recuSaisi, p = _prixSaisi;
                            if (r == null) return 'Montant invalide';
                            if (p != null && r < p)
                              return 'Inférieur au prix du billet';
                            return null;
                          },
                        ),
                        if (_aRendre > 0) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFF7ED),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: const Color(0xFFEA580C),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Monnaie à rendre : ${fcfa(_aRendre)}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 17,
                                    color: Color(0xFFC2410C),
                                  ),
                                ),
                                CheckboxListTile(
                                  contentPadding: EdgeInsets.zero,
                                  dense: true,
                                  value: _monnaieDue,
                                  onChanged: (v) =>
                                      setState(() => _monnaieDue = v ?? false),
                                  title: const Text(
                                    'Pas de monnaie maintenant : à rembourser plus tard',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  subtitle: const Text(
                                    'La somme est imprimée sur le ticket ; le client est remboursé sur présentation (menu « Monnaies »).',
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: (_saving || (_places?.plein ?? false))
                      ? null
                      : _enregistrer,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.check_rounded),
                  label: Text(
                    (_places?.plein ?? false)
                        ? 'Trajet plein'
                        : 'Enregistrer le billet',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Récompense de fidélité : progression du client et, si le seuil est atteint, voyage gratuit à offrir.
class _CarteFidelite extends StatelessWidget {
  const _CarteFidelite({
    required this.statut,
    required this.gratuit,
    required this.onChanged,
  });
  final FideliteStatut statut;
  final bool gratuit;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final s = statut;
    if (s.gratuit) {
      return Card(
        color: const Color(0xFFDCFCE7),
        child: SwitchListTile(
          value: gratuit,
          onChanged: onChanged,
          secondary: const Icon(
            Icons.card_giftcard_rounded,
            color: Color(0xFF16A34A),
          ),
          title: const Text(
            'Voyage gratuit offert !',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          subtitle: Text(
            'Ce client a déjà payé ${s.voyages} voyages (récompense à partir de ${s.seuil}).',
          ),
        ),
      );
    }
    return Card(
      child: ListTile(
        leading: const Icon(
          Icons.card_giftcard_rounded,
          color: Color(0xFFEE801E),
        ),
        title: Text(
          'Fidélité : ${s.voyages} / ${s.seuil} voyages',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          s.restant == 1
              ? 'Encore 1 voyage payé et le suivant sera gratuit.'
              : 'Encore ${s.restant} voyages payés avant un voyage gratuit.',
        ),
      ),
    );
  }
}
