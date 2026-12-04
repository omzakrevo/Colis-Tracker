import 'dart:convert';

import 'package:flutter/material.dart';

import '../widgets/scan_numero.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../core/format.dart';
import '../core/horloge.dart';
import '../core/imprimante.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/client_fields.dart';
import '../widgets/common.dart';
import '../widgets/etapes.dart';
import '../widgets/paiement.dart';
import 'receipt.dart';

class ColisFormScreen extends ConsumerStatefulWidget {
  const ColisFormScreen({super.key});

  @override
  ConsumerState<ColisFormScreen> createState() => _ColisFormScreenState();
}

class _ColisFormScreenState extends ConsumerState<ColisFormScreen> {
  final _keys = List.generate(2, (_) => GlobalKey<FormState>());
  // Type de colis (rempli comme description si rien n'est écrit), fragile, quantité.
  String? _type;
  bool _fragile = false;
  int _qte = 1;
  // Prix = 10 % de la valeur déclarée du colis, arrondi aux 50 F supérieurs, 1 000 F minimum.
  static const tauxValeur = 0.10, prixMinimum = 1000.0;
  double? get _valeur => double.tryParse(valeur.text.replaceAll(RegExp(r'[\s,]'), ''));
  double get _total {
    final v = _valeur;
    if (v == null || v <= 0) return 0;
    final p = ((v * tauxValeur) / 50).ceil() * 50.0;
    return p < prixMinimum ? prixMinimum : p;
  }
  final _etapes = GlobalKey<FormEtapesState>();
  bool _saving = false;

  final expNom = TextEditingController(), expTel = TextEditingController();
  final destNom = TextEditingController(), destTel = TextEditingController();
  final description = TextEditingController(),
      nb = TextEditingController(text: '1');
  final poids = TextEditingController(), prix = TextEditingController();
  String modePaiement = 'especes';
  final valeur = TextEditingController();
  final billet = TextEditingController();
  final notes = TextEditingController();
  int? depart, arrivee;
  DateTime date = Horloge.maintenant();
  String? photo;
  bool _init = false;

  @override
  void dispose() {
    for (final c in [
      expNom,
      expTel,
      destNom,
      destTel,
      description,
      nb,
      poids,
      prix,
      valeur,
      billet,
      notes,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _photo(ImageSource src) async {
    try {
      final f = await ImagePicker().pickImage(
        source: src,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 70,
      );
      if (f == null) return;
      final bytes = await f.readAsBytes();
      setState(() => photo = 'data:image/jpeg;base64,${base64Encode(bytes)}');
    } catch (e) {
      if (mounted)
        toast(context, 'Impossible d\'accéder à la photo', error: true);
    }
  }

  Future<void> _submit() async {
    setState(() => _saving = true);
    try {
      final c = await Repo.creerColis({
        'expediteur_nom': expNom.text.trim(),
        'expediteur_telephone': expTel.text.trim(),
        'destinataire_nom': destNom.text.trim(),
        'destinataire_telephone': destTel.text.trim(),
        'gare_depart_id': depart,
        'gare_arrivee_id': arrivee,
        'description': description.text.trim().isNotEmpty ? description.text.trim() : (_type ?? 'Colis'),
        'nombre': _qte,
        'poids': poids.text.trim().isEmpty
            ? null
            : double.parse(poids.text.replaceAll(',', '.')),
        'valeur': _valeur,
        // N'est envoyé que s'il est renseigné : le serveur sans la migration 24 ne connaît pas cette colonne.
        if (billet.text.trim().isNotEmpty)
          'billet_numero': billet.text.trim().toUpperCase(),
        'prix': _total,
        // Envoyé seulement s'il n'est pas « espèces » (valeur par défaut du serveur).
        if (modePaiement != 'especes') 'mode_paiement': modePaiement,
        'date_envoi': dateIso(date),
        'photo': photo,
        'notes': _fragile
            ? 'FRAGILE${notes.text.trim().isEmpty ? '' : ' · ${notes.text.trim()}'}'
            : (notes.text.trim().isEmpty ? null : notes.text.trim()),
      }, agentNom: ref.read(profilProvider).value?.nom);
      ref.read(tickProvider.notifier).bump();
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      toast(
        context,
        c.enAttente
            ? 'Colis ${c.numero} enregistré hors ligne — il sera envoyé dès le retour d\'internet'
            : 'Colis ${c.numero} enregistré !',
      );
      await _imprimerApresCreation(c);
      if (mounted) context.go('/colis/${c.id}');
    } catch (e) {
      if (mounted) toast(context, errMsg(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Juste après l'enregistrement : le ticket client sort tout de suite sur l'imprimante « clients » et l'étiquette
  /// sur l'imprimante « colis » (chacune selon son réglage). Une imprimante absente n'empêche pas l'autre : on
  /// pourra la relancer depuis la fiche du colis. Sans aucune imprimante réglée, on propose la fenêtre d'impression.
  Future<void> _imprimerApresCreation(Colis c) async {
    final client = await Imprimante.lire(RoleImprimante.client);
    final etiquette = await Imprimante.lire(RoleImprimante.colis);
    if (!client.configuree && !etiquette.configuree) {
      await _proposerImpression(c);
      return;
    }
    final co = await ref.read(settingsProvider.future);
    final erreurs = <String>[];
    if (client.configuree && client.auto) {
      try {
        await imprimerRecu(c, co, ticket: true);
      } catch (e) {
        erreurs.add('Ticket client : ${errMsg(e)}');
      }
    }
    if (etiquette.configuree && etiquette.auto) {
      try {
        await imprimerEtiquette(c, co);
      } catch (e) {
        erreurs.add('Étiquette colis : ${errMsg(e)}');
      }
    }
    if (erreurs.isNotEmpty && mounted) {
      toast(
        context,
        '${erreurs.join('\n')}\nVous pourrez réimprimer depuis la fiche du colis.',
        error: true,
      );
    }
  }

  /// Fenêtre « Imprimer ? » (aucune imprimante réglée).
  Future<void> _proposerImpression(Colis c) async {
    final choix = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Imprimer le ticket ?',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        content: Text(
          'Colis ${c.numero} enregistré. Imprimez maintenant le reçu à remettre au client.',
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
            label: const Text('Reçu A4'),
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
      if (mounted) await _proposerImpression(c);
      return;
    }
    if (choix == null || choix == 'non') return;
    try {
      final co = await ref.read(settingsProvider.future);
      await imprimerRecu(c, co, ticket: choix == 'ticket');
    } catch (e) {
      if (mounted) toast(context, errMsg(e), error: true);
    }
  }

  static const _types = [
    ('Carton', Icons.inventory_2_rounded),
    ('Sac', Icons.shopping_bag_rounded),
    ('Enveloppe', Icons.mail_rounded),
    ('Valise', Icons.luggage_rounded),
    ('Moto', Icons.two_wheeler_rounded),
    ('Autre', Icons.category_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final gares = ref.watch(garesProvider).value ?? const <Gare>[];
    final trajets = ref.watch(trajetsProvider).value ?? const <Trajet>[];
    // Destinations possibles : seulement les gares reliées par un trajet depuis le départ
    // (toutes les gares si aucun trajet n'est encore défini depuis ce départ).
    final versTrajets = {for (final t in trajets) if (t.gareDepartId == depart) t.gareArriveeId};
    final destinations = versTrajets.isEmpty ? gares : gares.where((g) => versTrajets.contains(g.id)).toList();
    final me = ref.watch(profilProvider).value;
    if (!_init && me != null) {
      depart = me.gareId;
      _init = true;
    }
    final lockDepart = me != null && !me.isAdmin && me.gareId != null;
    String nomGare(int? id) => gares.where((g) => g.id == id).firstOrNull?.nom ?? '';
    final auj = Horloge.maintenant();
    bool memeJour(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

    Widget typeCase((String, IconData) t) => CaseChoix(
      titre: t.$1,
      icone: t.$2,
      choisi: _type == t.$1,
      onTap: () => setState(() => _type = _type == t.$1 ? null : t.$1),
    );

    // ── Étape 1 : l'expédition, sur un seul écran ──
    final expedition = Form(
      key: _keys[0],
      child: Column(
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
                if (!trajets.any((t) => t.gareDepartId == v && t.gareArriveeId == arrivee) &&
                    trajets.any((t) => t.gareDepartId == v)) {
                  arrivee = null;
                }
              }),
            ),
          const Etiquette('Destination du colis'),
          ChoixGare(
            gares: destinations,
            selection: arrivee,
            exclure: depart,
            onChoix: (id) => setState(() => arrivee = id),
          ),
          const Etiquette('Expéditeur'),
          ClientFields(
            nom: expNom,
            telephone: expTel,
            validator: _req,
            telLabel: 'Téléphone expéditeur *',
            nomLabel: 'Nom de l\'expéditeur *',
            onPick: (c) {
              if (arrivee == null && c.dernierArriveeId != null) {
                setState(() => arrivee = c.dernierArriveeId);
              }
            },
          ),
          const Etiquette('Destinataire'),
          ClientFields(
            nom: destNom,
            telephone: destTel,
            validator: _req,
            telLabel: 'Téléphone destinataire *',
            nomLabel: 'Nom du destinataire *',
          ),
          const Etiquette('Type de colis'),
          RangeeChoix(children: [for (final t in _types.take(3)) typeCase(t)]),
          const SizedBox(height: 8),
          RangeeChoix(children: [for (final t in _types.skip(3)) typeCase(t)]),
          const SizedBox(height: 10),
          TextFormField(
            controller: description,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Description du colis (facultatif)'),
            validator: (v) => (v ?? '').trim().isEmpty && _type == null ? 'Choisissez un type ou décrivez le colis' : null,
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _fragile,
            onChanged: (v) => setState(() => _fragile = v ?? false),
            title: const Text('Colis fragile', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          Compteur(libelle: 'Nombre de pièces', valeur: _qte, onChanged: (v) => setState(() => _qte = v)),
          const Etiquette('Valeur du colis'),
          TextFormField(
            controller: valeur,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => setState(() {}),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
            decoration: const InputDecoration(labelText: 'Valeur déclarée (FCFA) *', suffixText: 'FCFA'),
            validator: (v) => (_valeur ?? 0) <= 0 ? 'Indiquez la valeur du colis' : null,
          ),
          TotalBox(
            libelle: 'Prix à payer',
            montant: fcfa(_total),
            detail: '10 % de la valeur · minimum ${fcfa(prixMinimum)}',
          ),
        ],
      ),
    );

    // ── Étape 2 : paiement et options ──
    final paiement = Form(
      key: _keys[1],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(color: Brand.orangeSoft, borderRadius: BorderRadius.circular(12)),
            child: Text(
              '${expNom.text.trim()} → ${destNom.text.trim()}\n'
              '${nomCourt(nomGare(arrivee))} · $_qte ${(_type ?? 'colis').toLowerCase()}${_fragile ? ' · FRAGILE' : ''}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          const Etiquette('Mode de paiement'),
          ModePaiementChoix(valeur: modePaiement, onChanged: (v) => setState(() => modePaiement = v)),
          const Etiquette('Date d\'envoi'),
          RangeeChoix(
            children: [
              CaseChoix(titre: 'Aujourd\'hui', choisi: memeJour(date, auj), onTap: () => setState(() => date = auj)),
              CaseChoix(
                titre: memeJour(date, auj) ? 'Autre…' : dateFr(date),
                choisi: !memeJour(date, auj),
                onTap: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: date,
                    firstDate: DateTime(2020),
                    lastDate: auj.add(const Duration(days: 365)),
                  );
                  if (d != null) setState(() => date = d);
                },
              ),
            ],
          ),
          const Etiquette('Options (facultatif)'),
          TextFormField(
            controller: poids,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Poids (kg)'),
          ),

          const SizedBox(height: 10),
          TextFormField(
            controller: billet,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(
              labelText: 'Billet du voyageur lié au colis',
              suffixIcon: IconButton(
                tooltip: 'Scanner le billet',
                icon: const Icon(Icons.qr_code_scanner_rounded),
                onPressed: () async {
                  final n = await scannerNumero(context, titre: 'Scanner le billet');
                  if (n != null && mounted) setState(() => billet.text = n);
                },
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: notes,
            maxLines: 2,
            decoration: const InputDecoration(labelText: 'Notes'),
          ),
          const SizedBox(height: 10),
          if (photo != null)
            Stack(
              alignment: Alignment.topRight,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.memory(
                    base64Decode(photo!.split(',').last),
                    height: 160,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  ),
                ),
                IconButton.filled(
                  style: IconButton.styleFrom(backgroundColor: Colors.black54),
                  onPressed: () => setState(() => photo = null),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            )
          else
            RangeeChoix(
              children: [
                CaseChoix(titre: 'Photo', icone: Icons.photo_camera_rounded, choisi: false, onTap: () => _photo(ImageSource.camera)),
                CaseChoix(titre: 'Galerie', icone: Icons.image_rounded, choisi: false, onTap: () => _photo(ImageSource.gallery)),
              ],
            ),
          TotalBox(libelle: 'Total à payer', montant: fcfa(_total)),
        ],
      ),
    );

    return FormEtapes(
      key: _etapes,
      titre: 'Nouveau colis',
      etapes: const ['Expédition', 'Paiement'],
      questions: const ['Nouveau colis', 'Paiement'],
      pages: [expedition, paiement],
      verifier: _verifier,
      onTerminer: _toutEnregistrer,
      libelleSuivant: 'Continuer vers le paiement',
      libelleFin: 'Enregistrer le colis',
      enCours: _saving,
      onRetour: () => context.pop(),
    );
  }

  bool _verifier(int i) {
    if (i == 0) {
      String? err;
      if (depart == null) {
        err = 'Choisissez la gare de départ';
      } else if (arrivee == null) {
        err = 'Touchez la destination du colis';
      } else if (arrivee == depart) {
        err = 'La destination doit différer du départ';
      }
      if (err != null) {
        toast(context, err, error: true);
        return false;
      }
    }
    return _keys[i].currentState?.validate() ?? true;
  }

  void _toutEnregistrer() {
    for (var i = 0; i < 2; i++) {
      if (!_verifier(i)) {
        _etapes.currentState?.allerA(i);
        return;
      }
    }
    _submit();
  }

  String? _req(String? v) => (v ?? '').trim().isEmpty ? 'Champ requis' : null;
}
