import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/format.dart';
import '../data/models.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/common.dart';
import 'billet_pdf.dart';

class BilletDetailScreen extends ConsumerWidget {
  const BilletDetailScreen({super.key, required this.id});
  final int id;

  Future<void> _annuler(BuildContext context, WidgetRef ref, Ticket t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Annuler ce billet ?'),
        content: Text('Le billet ${t.numero} sera marqué comme annulé.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Non'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Annuler le billet'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Repo.annulerTicket(t.id);
      ref.read(tickProvider.notifier).bump();
    } catch (e) {
      if (context.mounted) toast(context, errMsg(e), error: true);
    }
  }

  /// Suppression définitive (administrateur) : le billet quitte vraiment le système (doublon…),
  /// seule une trace reste dans le journal. Demande une confirmation et un motif.
  Future<void> _supprimer(BuildContext context, WidgetRef ref, Ticket t) async {
    final motif = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Supprimer définitivement ?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Le billet ${t.numero} sera retiré du système. '
              'Une copie reste dans le journal des suppressions. Action irréversible.',
            ),
            const SizedBox(height: 14),
            TextField(
              controller: motif,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Motif (ex. doublon)',
                prefixIcon: Icon(Icons.edit_note_rounded),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Non'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Repo.supprimerTicket(t.id, motif.text.trim());
      ref.read(tickProvider.notifier).bump();
      if (context.mounted) {
        toast(context, 'Billet supprimé.');
        context.go('/billets');
      }
    } catch (e) {
      if (context.mounted) toast(context, errMsg(e), error: true);
    }
  }

  /// Modifier la date de voyage et/ou l'heure de départ (administrateur ou chef de gare).
  Future<void> _modifierHoraire(
    BuildContext context,
    WidgetRef ref,
    Ticket t,
  ) async {
    var date = t.dateVoyage;
    final heure = TextEditingController(text: t.heureDepart ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Modifier date / heure'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Billet ${t.numero}'),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(
                    context: ctx,
                    initialDate: date,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) setLocal(() => date = d);
                },
                icon: const Icon(Icons.event_rounded),
                label: Text('Date : ${dateFr(date)}'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: heure,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Heure de départ',
                  hintText: 'ex. 07H00',
                  prefixIcon: Icon(Icons.schedule_rounded),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Enregistrer'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await Repo.modifierTicketHoraire(
        t.id,
        date: date,
        heure: heure.text.trim(),
      );
      ref.read(tickProvider.notifier).bump();
      ref.invalidate(ticketProvider(id));
      if (context.mounted) toast(context, 'Date / heure mises à jour.');
    } catch (e) {
      if (context.mounted) toast(context, errMsg(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(ticketProvider(id));
    final me = ref.watch(profilProvider).value;
    final company =
        ref.watch(settingsProvider).value ?? CompanySettings.defaults;

    return AsyncView<Ticket>(
      value: value,
      onRetry: () => ref.invalidate(ticketProvider(id)),
      builder: (t) {
        final peutAnnuler =
            !t.annule &&
            !t.enAttente &&
            me != null &&
            (me.isAdmin || (me.vendDepuisSaGare && me.gareId == t.gareDepartId));
        final peutModifier =
            !t.annule &&
            me != null &&
            (me.isAdmin || (me.isChefGare && me.gareId == t.gareDepartId));
        return SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 40),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PageHeader(
                t.numero,
                subtitle: t.annule ? 'Billet annulé' : 'Billet de transport',
                actions: [
                  IconButton(
                    onPressed: () => context.go('/billets'),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              if (t.enAttente) ...[
                const EnAttenteChip(),
                const SizedBox(height: 12),
              ],
              SectionCard(
                title: 'Passager',
                icon: Icons.person_rounded,
                child: Column(
                  children: [
                    InfoRow('Nom', t.clientNom, bold: true),
                    InfoRow('Téléphone', t.clientTelephone),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SectionCard(
                title: 'Voyage',
                icon: Icons.directions_bus_rounded,
                child: Column(
                  children: [
                    InfoRow('Départ', t.gareDepartNom ?? '—', bold: true),
                    InfoRow('Arrivée', t.gareArriveeNom ?? '—', bold: true),
                    InfoRow('Date', dateFr(t.dateVoyage)),
                    if ((t.heureDepart ?? '').isNotEmpty)
                      InfoRow('Heure', t.heureDepart!),
                    if ((t.siege ?? '').isNotEmpty) InfoRow('Place', t.siege!),
                    InfoRow('Prix', fcfa(t.prix), bold: true),
                    if (t.vendeurNom != null)
                      InfoRow('Vendu par', t.vendeurNom!),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => avecMessage(
                      context,
                      () => imprimerBillet(t, company, ticket: true),
                    ),
                    icon: const Icon(Icons.receipt_long_rounded),
                    label: const Text('Ticket'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () =>
                        avecMessage(context, () => imprimerBillet(t, company)),
                    icon: const Icon(Icons.print_rounded),
                    label: const Text('Billet A4'),
                  ),
                  if (!t.annule &&
                      me != null &&
                      !me.isConvoyeur &&
                      !me.isComptable)
                    FilledButton.tonalIcon(
                      onPressed: () => context.push(
                        '/bagages?billet=${Uri.encodeComponent(t.numero)}',
                      ),
                      icon: const Icon(Icons.luggage_rounded),
                      label: const Text('Bagages'),
                    ),
                  if (peutModifier)
                    OutlinedButton.icon(
                      onPressed: () => _modifierHoraire(context, ref, t),
                      icon: const Icon(Icons.edit_calendar_rounded),
                      label: const Text('Date / heure'),
                    ),
                  if (peutAnnuler)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                      ),
                      onPressed: () => _annuler(context, ref, t),
                      icon: const Icon(Icons.cancel_outlined),
                      label: const Text('Annuler'),
                    ),
                  if (me != null && (me.isAdmin || me.isSuper))
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        side: const BorderSide(color: Colors.red),
                      ),
                      onPressed: () => _supprimer(context, ref, t),
                      icon: const Icon(Icons.delete_forever_rounded),
                      label: const Text('Supprimer'),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
