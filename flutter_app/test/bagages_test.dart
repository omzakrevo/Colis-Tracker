import 'dart:io';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pdf/pdf.dart';
import 'package:vip_colis/core/bagage.dart';
import 'package:vip_colis/core/ticket_texte.dart';
import 'package:vip_colis/data/models.dart';
import 'package:vip_colis/screens/receipt.dart';

Colis _bagage({String? notes = 'BAGAGE 2/3 · FRAGILE', String? billet = 'BIL-2026-1042'}) => Colis(
  id: 7,
  numero: 'COL-2026-000107',
  expediteurNom: 'Awa Traoré',
  expediteurTelephone: '70 11 22 33',
  destinataireNom: 'Awa Traoré',
  destinataireTelephone: '70 11 22 33',
  gareDepartId: 1,
  gareArriveeId: 2,
  gareDepartNom: 'Ouagadougou',
  gareArriveeNom: 'Bobo-Dioulasso',
  description: 'Valise — bleue',
  nombre: 1,
  prix: 1500,
  valeur: 75000,
  billetNumero: billet,
  statut: 'enregistre',
  dateEnvoi: DateTime(2026, 12, 15),
  createdAt: DateTime(2026, 12, 15),
  notes: notes,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting('fr_FR'));

  test('reconnaissance d\'un bagage', () {
    expect(estBagage(_bagage()), isTrue);
    expect(rangBagage(_bagage()), '2/3');
    expect(bagageFragile(_bagage()), isTrue);
    expect(estBagage(_bagage(notes: 'FRAGILE')), isFalse);
    expect(estBagage(_bagage(billet: null)), isFalse);
    expect(notesBagage(1, 2, fragile: true), 'BAGAGE 1/2 · FRAGILE');
    expect(notesBagage(1, 1), 'BAGAGE 1/1');
  });

  test('étiquette bagage : PDF 58/80 mm et texte ESC/POS', () async {
    final co = CompanySettings.defaults;
    for (final f in [PdfPageFormat.roll57, PdfPageFormat.roll80, PdfPageFormat.a4]) {
      final b = await etiquetteBagagePdf(_bagage(), co, f);
      expect(b.length, greaterThan(1000));
      if (f == PdfPageFormat.roll80) File('/tmp/etiquette_bagage.pdf').writeAsBytesSync(b);
    }
    final profile = await CapabilityProfile.load();
    final g = Generator(PaperSize.mm58, profile);
    final t = etiquetteBagageTexte(g, 32, _bagage(), co);
    expect(t.length, greaterThan(100));
  });
}
