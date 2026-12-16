import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../core/format.dart';
import '../core/imprimante.dart';
import '../core/theme.dart';
import '../core/ticket_texte.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/common.dart';
import 'receipt.dart' show pdfTexte;

/// Monnaies dues aux clients : quand le guichet n'avait pas la monnaie, la somme est notée sur le billet.
/// Ici on la rembourse (numéro du billet saisi ou choisi dans la liste) et on imprime un reçu.
class MonnaiesScreen extends ConsumerStatefulWidget {
  const MonnaiesScreen({super.key});

  @override
  ConsumerState<MonnaiesScreen> createState() => _MonnaiesState();
}

class _MonnaiesState extends ConsumerState<MonnaiesScreen> {
  final _num = TextEditingController();
  Future<List<Map<String, dynamic>>>? _liste;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _charger();
  }

  @override
  void dispose() {
    _num.dispose();
    super.dispose();
  }

  void _charger() => setState(() => _liste = Repo.monnaiesDues());

  double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  Future<void> _rembourser(String numero, {double? montant, String? nom}) async {
    if (numero.trim().isEmpty || _busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Rembourser la monnaie ?'),
        content: Text(
          montant == null
              ? 'Billet ${numero.toUpperCase()} : la monnaie due sera notée comme rendue et un reçu sera imprimé.'
              : 'Remettre ${fcfa(montant)} à ${nom ?? 'ce client'} (billet $numero) ? Un reçu sera imprimé.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Rembourser')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    Map<String, dynamic>? aImprimer;
    try {
      final t = await Repo.rembourserMonnaie(numero);
      if (!mounted) return;
      if (t['deja_rendue'] == true) {
        toast(
          context,
          'Déjà remboursée le ${dateHeureFr(DateTime.parse('${t['monnaie_rendue_le']}'))} : ne pas payer une deuxième fois.',
          error: true,
        );
      } else {
        toast(context, 'Monnaie de ${fcfa(_n(t['monnaie_due']))} remboursée.');
        aImprimer = t; // on imprime après avoir rafraîchi la liste (l'impression ne doit pas bloquer).
      }
      _num.clear();
      ref.read(tickProvider.notifier).bump();
      _charger();
    } catch (e) {
      if (mounted) toast(context, errMsg(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    // Le remboursement est déjà enregistré et la liste à jour : le reçu s'imprime ensuite,
    // sans geler l'écran (si pas d'imprimante, la boîte d'impression s'ouvre sans retarder le reste).
    if (aImprimer != null && mounted) await _imprimer(aImprimer);
  }

  Future<void> _imprimer(Map<String, dynamic> t) async {
    final me = ref.read(profilProvider).value;
    try {
      final co = await ref.read(settingsProvider.future);
      final ok = await Imprimante.imprimerDirect(
        RoleImprimante.client,
        'Remboursement-${t['numero']}',
        (format) => _pdf(t, me?.nom ?? '', format),
        texte: (g, cols) => remboursementMonnaieTexte(g, cols, co, t, agent: me?.nom ?? ''),
        logo: co.logo,
      );
      if (!ok) {
        await Printing.layoutPdf(
          name: 'Remboursement-${t['numero']}',
          format: PdfPageFormat.roll80,
          onLayout: (format) => _pdf(t, me?.nom ?? '', format),
        );
      }
    } catch (e) {
      if (mounted) toast(context, 'Impression : ${errMsg(e)}', error: true);
    }
  }

  Future<Uint8List> _pdf(Map<String, dynamic> t, String agent, PdfPageFormat format) async {
    final doc = pw.Document();
    pw.Widget l(String a, String b) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [pw.Text(pdfTexte(a), style: const pw.TextStyle(fontSize: 9)), pw.Text(pdfTexte(b), style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold))],
      ),
    );
    doc.addPage(
      pw.Page(
        pageFormat: format.copyWith(marginLeft: 8, marginRight: 8, marginTop: 10, marginBottom: 10),
        build: (c) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Center(child: pw.Text('REMBOURSEMENT DE MONNAIE', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold))),
            pw.SizedBox(height: 6),
            l('Billet', '${t['numero']}'),
            l('Passager', '${t['client_nom'] ?? ''}'),
            l('Trajet', '${t['gare_depart_nom'] ?? ''} - ${t['gare_arrivee_nom'] ?? ''}'),
            pw.Divider(),
            pw.Center(child: pw.Text(pdfTexte(fcfa(_n(t['monnaie_due']))), style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold))),
            pw.Divider(),
            l('Par', agent),
            l('Le', dateHeureFr(DateTime.tryParse('${t['monnaie_rendue_le']}') ?? DateTime.now())),
            pw.SizedBox(height: 16),
            pw.Text('Signature du client :', style: const pw.TextStyle(fontSize: 9)),
            pw.SizedBox(height: 24),
          ],
        ),
      ),
    );
    return doc.save();
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        _charger();
        await _liste;
      },
      child: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          const PageHeader('Monnaies à rembourser', subtitle: 'Monnaie non rendue au moment de la vente du billet.'),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _num,
                  textCapitalization: TextCapitalization.characters,
                  onSubmitted: (v) => _rembourser(v),
                  decoration: const InputDecoration(
                    hintText: 'Numéro du billet : BIL-2026-1000',
                    prefixIcon: Icon(Icons.confirmation_number_rounded),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(52, 52)),
                onPressed: _busy ? null : () => _rembourser(_num.text),
                child: const Icon(Icons.payments_rounded),
              ),
            ],
          ),
          const SizedBox(height: 16),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _liste,
            builder: (c, s) {
              if (s.hasError) return Text(errMsg(s.error!), style: const TextStyle(color: Colors.red));
              if (!s.hasData) return const SkeletonList();
              final l = s.data!;
              if (l.isEmpty) {
                return const EmptyState(icon: Icons.savings_rounded, text: 'Aucune monnaie à rembourser.');
              }
              final total = l.fold<double>(0, (a, x) => a + _n(x['monnaie_due']));
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${l.length} billet${l.length > 1 ? 's' : ''} · ${fcfa(total)} à rembourser',
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: Color(0xFFC2410C)),
                  ),
                  const SizedBox(height: 8),
                  for (final x in l)
                    Card(
                      child: ListTile(
                        title: Text('${x['client_nom']} · ${fcfa(_n(x['monnaie_due']))}', style: const TextStyle(fontWeight: FontWeight.w800)),
                        subtitle: Text(
                          '${x['numero']} · ${x['gare_depart_nom'] ?? ''} → ${x['gare_arrivee_nom'] ?? ''}\n'
                          '${dateFr(DateTime.parse('${x['date_voyage']}'))}${(x['heure_depart'] ?? '') == '' ? '' : ' · ${x['heure_depart']}'} · ${x['client_telephone'] ?? ''}',
                        ),
                        isThreeLine: true,
                        trailing: FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: Brand.orange),
                          onPressed: _busy
                              ? null
                              : () => _rembourser('${x['numero']}', montant: _n(x['monnaie_due']), nom: '${x['client_nom']}'),
                          child: const Text('Rendre'),
                        ),
                      ),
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
