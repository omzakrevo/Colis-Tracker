import 'dart:convert';

import 'package:flutter/material.dart';

import '../widgets/scan_numero.dart';

import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../core/format.dart';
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
  final _keys = List.generate(4, (_) => GlobalKey<FormState>());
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
  DateTime date = DateTime.now();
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
        'description': description.text.trim(),
        'nombre': int.parse(nb.text),
        'poids': poids.text.trim().isEmpty
            ? null
            : double.parse(poids.text.replaceAll(',', '.')),
        'valeur': valeur.text.trim().isEmpty
            ? null
            : double.parse(valeur.text.replaceAll(',', '.')),
        // N'est envoyé que s'il est renseigné : le serveur sans la migration 24 ne connaît pas cette colonne.
        if (billet.text.trim().isNotEmpty)
          'billet_numero': billet.text.trim().toUpperCase(),
        'prix': double.parse(prix.text.replaceAll(',', '.')),
        // Envoyé seulement s'il n'est pas « espèces » (valeur par défaut du serveur).
        if (modePaiement != 'especes') 'mode_paiement': modePaiement,
        'date_envoi': dateIso(date),
        'photo': photo,
        'notes': notes.text.trim().isEmpty ? null : notes.text.trim(),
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

  @override
  Widget build(BuildContext context) {
    final gares = ref.watch(garesProvider).value ?? const <Gare>[];
    final me = ref.watch(profilProvider).value;
    if (!_init && me != null) {
      depart = me.gareId;
      _init = true;
    }
    final lockDepart = me != null && !me.isAdmin && me.gareId != null;
    String nomGare(int? id) => gares.where((g) => g.id == id).firstOrNull?.nom ?? '';
    final auj = DateTime.now();
    bool memeJour(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
    void suivant() => _etapes.currentState?.suivant();

    final expediteur = Form(
      key: _keys[0],
      child: SectionCard(
        title: 'Expéditeur',
        icon: Icons.upload_rounded,
        child: ClientFields(
          nom: expNom,
          telephone: expTel,
          validator: _req,
          onTermine: suivant,
          onPick: (c) {
            if (arrivee == null && c.dernierArriveeId != null) {
              setState(() => arrivee = c.dernierArriveeId);
            }
          },
        ),
      ),
    );
    final destinataire = Form(
      key: _keys[1],
      child: SectionCard(
        title: 'Destinataire',
        icon: Icons.download_rounded,
        accent: const Color(0xFF16A34A),
        child: ClientFields(nom: destNom, telephone: destTel, validator: _req, onTermine: suivant),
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
            onChanged: (v) => setState(() => depart = v),
          ),
        const SizedBox(height: 14),
        const Text('Où va le colis ?', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        const SizedBox(height: 10),
        ChoixGare(
          gares: gares,
          selection: arrivee,
          exclure: depart,
          onChoix: (id) {
            setState(() => arrivee = id);
            suivant();
          },
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            CaseChoix(
              titre: 'Envoi aujourd\'hui',
              sous: dateFr(auj),
              choisi: memeJour(date, auj),
              onTap: () => setState(() => date = auj),
            ),
            CaseChoix(
              titre: 'Autre date',
              sous: memeJour(date, auj) ? null : dateFr(date),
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
      ],
    );
    final contenu = Form(
      key: _keys[2],
      child: Column(
        children: [
              SectionCard(
                title: 'Contenu',
                icon: Icons.inventory_2_rounded,
                child: Column(
                  children: [
                    TextFormField(
                      textInputAction: TextInputAction.next,
                      controller: description,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(
                        labelText: 'Description *',
                        hintText: 'Carton de vêtements…',
                      ),
                      validator: _req,
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            textInputAction: TextInputAction.next,
                            controller: nb,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            decoration: const InputDecoration(
                              labelText: 'Nombre *',
                            ),
                            validator: (v) =>
                                (int.tryParse(v ?? '') ?? 0) < 1 ? '≥ 1' : null,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            textInputAction: TextInputAction.next,
                            controller: poids,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Poids (kg)',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          const SizedBox(height: 14),
              SectionCard(
                title: 'Photo du colis',
                icon: Icons.photo_camera_rounded,
                child: Column(
                  children: [
                    if (photo != null)
                      Stack(
                        alignment: Alignment.topRight,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: Image.memory(
                              base64Decode(photo!.split(',').last),
                              height: 190,
                              width: double.infinity,
                              fit: BoxFit.cover,
                            ),
                          ).animate().fadeIn().scale(
                            begin: const Offset(.95, .95),
                          ),
                          IconButton.filled(
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.black54,
                            ),
                            onPressed: () => setState(() => photo = null),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _photo(ImageSource.camera),
                              icon: const Icon(Icons.photo_camera_rounded),
                              label: const Text('Prendre'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _photo(ImageSource.gallery),
                              icon: const Icon(Icons.image_rounded),
                              label: const Text('Galerie'),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
        ],
      ),
    );
    final tarif = Form(
      key: _keys[3],
      child: Column(
        children: [
          Card(
            color: Brand.orangeSoft,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${expNom.text.trim()} → ${destNom.text.trim()}\n'
                      '${nomGare(depart)} → ${nomGare(arrivee)} · ${nb.text} colis',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
              SectionCard(
                title: 'Tarif',
                icon: Icons.payments_rounded,
                accent: const Color(0xFF16A34A),
                child: Column(
                  children: [
                    TextFormField(
                      textInputAction: TextInputAction.next,
                      controller: prix,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Prix (FCFA) *',
                        suffixText: 'FCFA',
                      ),
                      validator: (v) =>
                          (double.tryParse((v ?? '').replaceAll(',', '.')) ??
                                  0) <=
                              0
                          ? 'Le prix doit être supérieur à 0'
                          : null,
                    ),
                    const SizedBox(height: 14),
                    ModePaiementChoix(
                      valeur: modePaiement,
                      onChanged: (v) => setState(() => modePaiement = v),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SectionCard(
                title: 'Valeur du colis',
                icon: Icons.diamond_rounded,
                accent: const Color(0xFF7C3AED),
                child: TextFormField(
                  textInputAction: TextInputAction.next,
                  controller: valeur,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Valeur déclarée (FCFA)',
                    helperText:
                        'Facultatif — valeur des marchandises transportées',
                    suffixText: 'FCFA',
                  ),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    final n = double.tryParse(v.replaceAll(',', '.'));
                    return n == null || n < 0 ? 'Valeur invalide' : null;
                  },
                ),
              ),
              const SizedBox(height: 14),
              SectionCard(
                title: 'Billet de voyage (facultatif)',
                icon: Icons.confirmation_number_rounded,
                accent: const Color(0xFF0EA5E9),
                child: TextFormField(
                  textInputAction: TextInputAction.next,
                  controller: billet,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(
                    labelText: 'Numéro du billet lié au colis',
                    helperText: 'Scannez le QR code du billet du voyageur, ou saisissez son numéro',
                    suffixIcon: IconButton(
                      tooltip: 'Scanner le billet',
                      icon: const Icon(Icons.qr_code_scanner_rounded),
                      onPressed: () async {
                        final n = await scannerNumero(
                          context,
                          titre: 'Scanner le billet',
                        );
                        if (n != null && mounted)
                          setState(() => billet.text = n);
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              SectionCard(
                title: 'Notes',
                icon: Icons.sticky_note_2_rounded,
                accent: Brand.muted,
                child: TextFormField(
                  controller: notes,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    hintText: 'Informations complémentaires (optionnel)',
                  ),
                ),
              ),
        ],
      ),
    );

    return FormEtapes(
      key: _etapes,
      titre: 'Nouveau colis',
      etapes: const ['Expéditeur', 'Destinataire', 'Destination', 'Contenu', 'Prix'],
      pages: [expediteur, destinataire, destination, contenu, tarif],
      verifier: _verifier,
      onTerminer: _toutEnregistrer,
      libelleFin: 'Enregistrer le colis',
      enCours: _saving,
      onRetour: () => context.pop(),
    );
  }

  /// Étapes : 0 expéditeur, 1 destinataire, 2 destination, 3 contenu, 4 prix.
  bool _verifier(int i) {
    if (i == 2) {
      String? err;
      if (depart == null) {
        err = 'Choisissez la gare de départ';
      } else if (arrivee == null) {
        err = 'Touchez la destination du colis';
      } else if (arrivee == depart) {
        err = 'La destination doit différer du départ';
      }
      if (err != null) toast(context, err, error: true);
      return err == null;
    }
    final k = _keys[i < 2 ? i : i - 1];
    return k.currentState?.validate() ?? true;
  }

  void _toutEnregistrer() {
    final manquant = expNom.text.trim().isEmpty || expTel.text.trim().isEmpty
        ? 0
        : destNom.text.trim().isEmpty || destTel.text.trim().isEmpty
        ? 1
        : description.text.trim().isEmpty || (int.tryParse(nb.text) ?? 0) < 1
        ? 3
        : null;
    if (manquant != null) {
      toast(context, 'Il manque des informations à cette étape.', error: true);
      _etapes.currentState?.allerA(manquant);
      return;
    }
    for (var i = 0; i < 5; i++) {
      if (!_verifier(i)) {
        _etapes.currentState?.allerA(i);
        return;
      }
    }
    _submit();
  }

  String? _req(String? v) => (v ?? '').trim().isEmpty ? 'Champ requis' : null;
}
