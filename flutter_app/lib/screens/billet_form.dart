import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/format.dart';
import '../core/horloge.dart';
import '../core/theme.dart';
import '../core/imprimante.dart';
import '../data/models.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/client_fields.dart';
import '../widgets/common.dart';
import '../widgets/etapes.dart';
import '../widgets/paiement.dart';
import 'billet_pdf.dart';

/// Vente d'un billet de transport (guichet, administrateur, convoyeur).
class BilletFormScreen extends ConsumerStatefulWidget {
  const BilletFormScreen({super.key});

  @override
  ConsumerState<BilletFormScreen> createState() => _BilletFormScreenState();
}

class _BilletFormScreenState extends ConsumerState<BilletFormScreen> {
  final _forms = List.generate(4, (_) => GlobalKey<FormState>());
  final _etapes = GlobalKey<FormEtapesState>();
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
  DateTime date = Horloge.maintenant();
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
    if (!_toutVerifier()) return;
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
        _forms[0].currentState?.reset(); // efface aussi les messages d'erreur
        _forms[3].currentState?.reset();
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
        // Retour à l'étape « Passager » : destination, heure et prix restent prêts pour le suivant.
        _etapes.currentState?.allerA(0);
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

  /// Vérifie une étape ; affiche ce qui manque.
  bool _verifier(int i) {
    switch (i) {
      case 0:
        return (_forms[0].currentState?.validate() ?? true) &&
            nom.text.trim().isNotEmpty &&
            tel.text.trim().isNotEmpty;
      case 1:
        String? err;
        if (depart == null) {
          err = 'Choisissez la gare de départ';
        } else if (arrivee == null) {
          err = 'Touchez la destination du passager';
        } else if (arrivee == depart) {
          err = 'La destination doit différer du départ';
        }
        if (err != null) toast(context, err, error: true);
        return err == null;
      case 2:
        if (_places?.plein ?? false) {
          toast(context, 'Trajet plein : choisissez une autre heure ou une autre date.', error: true);
          return false;
        }
        return true;
      default:
        return (_forms[3].currentState?.validate() ?? true) && _prixSaisi != null;
    }
  }

  /// Avant d'enregistrer : la première étape incomplète est rouverte.
  bool _toutVerifier() {
    for (var i = 0; i < 4; i++) {
      if (!_verifier(i)) {
        _etapes.currentState?.allerA(i);
        return false;
      }
    }
    return true;
  }

  void _choisirDate(DateTime d) {
    setState(() => date = d);
    _actualiserPlaces();
  }

  @override
  Widget build(BuildContext context) {
    final trajets = ref.watch(trajetsProvider).value ?? const <Trajet>[];
    final gares = ref.watch(garesProvider).value ?? const <Gare>[];
    final me = ref.watch(profilProvider).value;
    if (!_init && me != null) {
      depart = me.vendDepuisSaGare ? me.gareId : null;
      _init = true;
    }
    final lockDepart = me != null && me.vendDepuisSaGare && me.gareId != null;
    String nomGare(int? id) => gares.where((g) => g.id == id).firstOrNull?.nom ?? '';
    final auj = Horloge.maintenant();
    final demain = auj.add(const Duration(days: 1));
    bool memeJour(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
    const titre = TextStyle(fontWeight: FontWeight.w800, fontSize: 16);

    final passager = Form(
      key: _forms[0],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 4),
          ClientFields(
            nom: nom,
            telephone: tel,
            validator: _req,
            onTermine: () => _etapes.currentState?.suivant(),
            onPick: (c) => setState(() {
              if (!lockDepart && depart == null) depart = c.dernierDepartId;
              arrivee ??= c.dernierArriveeId;
              _appliquerTrajet();
              _actualiserPlaces();
            }),
          ),
          if (_fid != null && _fid!.actif) ...[
            const SizedBox(height: 8),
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
        ],
      ),
    );

    final destination = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (lockDepart)
          Text('Départ : ${nomGare(depart)}', style: const TextStyle(color: Brand.muted, fontWeight: FontWeight.w700))
        else
          DropdownButtonFormField<int>(
            key: ValueKey('d$depart'),
            initialValue: depart,
            decoration: const InputDecoration(labelText: 'Gare de départ *'),
            items: [for (final g in gares) DropdownMenuItem(value: g.id, child: Text(g.nom))],
            onChanged: (v) => setState(() {
              depart = v;
              _appliquerTrajet();
              _actualiserPlaces();
            }),
          ),
        const SizedBox(height: 14),
        const Text('Où va le passager ?', style: titre),
        const SizedBox(height: 10),
        ChoixGare(
          gares: gares,
          selection: arrivee,
          exclure: depart,
          prixDe: (id) {
            final t = trajets.where((t) => t.gareDepartId == depart && t.gareArriveeId == id).firstOrNull;
            return t == null ? null : fcfa(t.prix);
          },
          onChoix: (id) {
            setState(() {
              if (arrivee != id) {
                arrivee = id;
                _prixManuel = false;
                // L'heure de l'ancien trajet ne vaut peut-être plus pour celui-ci.
                final h = _trajet?.horaires ?? const <String>[];
                if (h.isNotEmpty && !h.contains(heure.text)) heure.clear();
              }
              _appliquerTrajet();
            });
            _actualiserPlaces();
            _etapes.currentState?.suivant();
          },
        ),
      ],
    );

    final horaires = _trajet?.horaires ?? const <String>[];
    Widget puce(String t, bool choisi, VoidCallback onTap) => Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(t, style: const TextStyle(fontWeight: FontWeight.w700)),
        selected: choisi,
        showCheckmark: false,
        selectedColor: Brand.orange,
        labelStyle: TextStyle(color: choisi ? Colors.white : Brand.ink),
        onSelected: (_) => onTap(),
      ),
    );
    final autreDate = !memeJour(date, auj) && !memeJour(date, demain);
    final voyage = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('→ ${nomCourt(nomGare(arrivee))}', style: titre, maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              puce('Aujourd\'hui', memeJour(date, auj), () => _choisirDate(auj)),
              puce('Demain', memeJour(date, demain), () => _choisirDate(demain)),
              puce(autreDate ? dateFr(date) : 'Autre date…', autreDate, () async {
                final d = await showDatePicker(
                  context: context,
                  initialDate: date,
                  firstDate: auj.subtract(const Duration(days: 1)),
                  lastDate: auj.add(const Duration(days: 365)),
                );
                if (d != null) _choisirDate(d);
              }),
            ],
          ),
        ),
        const SizedBox(height: 10),
        const Text('Heure du départ', style: titre),
        const SizedBox(height: 6),
        if (horaires.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final h in horaires)
                CaseChoix(
                  titre: h,
                  choisi: heure.text == h,
                  onTap: () {
                    setState(() => heure.text = h);
                    _etapes.currentState?.suivant();
                  },
                ),
            ],
          ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextFormField(
                controller: heure,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _etapes.currentState?.suivant(),
                decoration: InputDecoration(
                  labelText: horaires.isEmpty ? 'Heure' : 'Autre heure',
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
                            onPressed: () => setState(() => siege.clear()),
                          ),
                  ),
                  child: Text(
                    siege.text.isNotEmpty
                        ? 'N° ${siege.text}'
                        : (_places?.suivante != null ? 'Auto : n° ${_places!.suivante}' : 'Automatique'),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (_places != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: (_places!.plein ? const Color(0xFFDC2626) : const Color(0xFF16A34A)).withValues(alpha: .1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _places!.plein
                  ? 'TRAJET PLEIN : les ${_places!.capacite} places sont attribuées.'
                  : '${_places!.libres} place${_places!.libres > 1 ? 's' : ''} libre${_places!.libres > 1 ? 's' : ''} sur ${_places!.capacite}',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                color: _places!.plein ? const Color(0xFFDC2626) : const Color(0xFF15803D),
              ),
            ),
          ),
        ],
      ],
    );

    final p = _prixSaisi ?? 0;
    final billets = [1000, 2000, 5000, 10000].where((b) => b > p && p > 0).take(3).toList();
    final paiement = Form(
      key: _forms[3],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(color: Brand.orangeSoft, borderRadius: BorderRadius.circular(12)),
            child: Text(
              '${nom.text.trim().isEmpty ? 'Passager ?' : nom.text.trim()} → ${nomCourt(nomGare(arrivee))}\n'
              '${dateFr(date)}${heure.text.trim().isEmpty ? '' : ' · ${heure.text.trim()}'}'
              ' · place ${siege.text.isNotEmpty ? siege.text : (_places?.suivante?.toString() ?? 'auto')}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: prix,
            readOnly: _gratuit,
            onChanged: (_) => setState(() => _prixManuel = true),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
            decoration: InputDecoration(
              labelText: 'Prix (FCFA) *',
              helperText: _trajet == null || _trajet!.prix == _prixSaisi ? null : 'Prix du trajet : ${fcfa(_trajet!.prix)}',
            ),
            validator: (v) {
              final n = double.tryParse((v ?? '').replaceAll(',', '.'));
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
            if (billets.isNotEmpty) ...[
              const Text('Le client donne :', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  CaseChoix(titre: 'Compte juste', choisi: recu.text.isEmpty, onTap: () => setState(() => recu.clear())),
                  for (final b in billets)
                    CaseChoix(
                      titre: fcfa(b.toDouble()),
                      choisi: _recuSaisi == b,
                      onTap: () => setState(() => recu.text = '$b'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            TextFormField(
              controller: recu,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Autre montant reçu (facultatif)',
                prefixIcon: Icon(Icons.payments_rounded),
              ),
              validator: (v) {
                if ((v ?? '').trim().isEmpty) return null;
                final r = _recuSaisi, pr = _prixSaisi;
                if (r == null) return 'Montant invalide';
                if (pr != null && r < pr) return 'Inférieur au prix du billet';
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
                  border: Border.all(color: const Color(0xFFEA580C)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Monnaie à rendre : ${fcfa(_aRendre)}',
                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17, color: Color(0xFFC2410C)),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _monnaieDue,
                      onChanged: (v) => setState(() => _monnaieDue = v ?? false),
                      title: const Text(
                        'Pas de monnaie maintenant : à rembourser plus tard',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: const Text('La somme est imprimée sur le ticket (menu « Monnaies »).'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );

    return FormEtapes(
      key: _etapes,
      titre: 'Vendre un billet',
      etapes: const ['Client', 'Trajet', 'Heure', 'Payer'],
      pages: [passager, destination, voyage, paiement],
      verifier: _verifier,
      onTerminer: _enregistrer,
      libelleFin: (_places?.plein ?? false) ? 'Trajet plein' : 'Enregistrer le billet',
      enCours: _saving,
      finBloque: _places?.plein ?? false,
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
    // Simple rappel sur une ligne (la récompense, elle, reste bien visible quand elle est atteinte).
    return Row(
      children: [
        const Icon(Icons.card_giftcard_rounded, color: Color(0xFFEE801E), size: 18),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Fidélité ${s.voyages}/${s.seuil} · encore ${s.restant} avant un voyage gratuit',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
        ),
      ],
    );
  }
}
