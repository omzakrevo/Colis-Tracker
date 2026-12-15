import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:vip_colis/core/theme.dart';
import 'package:vip_colis/data/models.dart';
import 'package:vip_colis/data/providers.dart';
import 'package:vip_colis/screens/bagages.dart';

Future<void> _polices() async {
  final base = '${Platform.environment['HOME_FLUTTER'] ?? '/home/claude/flutter'}/bin/cache/artifacts/material_fonts';
  for (final (fam, fichiers) in [
    ('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf', 'Roboto-Black.ttf']),
    ('MaterialIcons', ['MaterialIcons-Regular.otf']),
  ]) {
    final l = FontLoader(fam);
    for (final f in fichiers) {
      final file = File('$base/$f');
      if (file.existsSync()) l.addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
    }
    await l.load();
  }
}

final _t = Ticket(
  id: 42,
  numero: 'BIL-2026-1042',
  clientNom: 'Awa Traoré',
  clientTelephone: '70 11 22 33',
  gareDepartId: 1,
  gareArriveeId: 2,
  gareDepartNom: 'Ouagadougou',
  gareArriveeNom: 'Bobo-Dioulasso',
  dateVoyage: DateTime(2026, 12, 15),
  siege: '14',
  prix: 7500,
  statut: 'emis',
  createdAt: DateTime(2026, 12, 15),
);

Colis _b() => Colis(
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
  billetNumero: 'BIL-2026-1042',
  statut: 'arrive',
  dateEnvoi: DateTime(2026, 12, 15),
  createdAt: DateTime(2026, 12, 15),
  notes: 'BAGAGE 1/2',
);

Future<void> _shot(WidgetTester t, Widget ecran, String nom, {double h = 1400}) async {
  t.view.devicePixelRatio = 2;
  t.view.physicalSize = Size(400 * 2, h * 2);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: Brand.theme().copyWith(textTheme: Brand.theme().textTheme.apply(fontFamily: 'Roboto')),
        home: Scaffold(
          backgroundColor: Brand.bg,
          body: SafeArea(child: Padding(padding: const EdgeInsets.all(16), child: RepaintBoundary(child: ecran))),
        ),
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 600));
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/$nom.png'));
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('fr_FR');
    await _polices();
  });
  testWidgets('scan billet', (t) => _shot(t, const BagageFormScreen(), '1_scan_billet', h: 820));
  testWidgets('saisie bagages', (t) => _shot(t, BagageFormScreen(ticketInitial: _t), '2_saisie', h: 1500));
  testWidgets('verif bagage', (t) => _shot(t, const BagageVerifScreen(), '3_verif_scan', h: 820));
  testWidgets('verif billet', (t) => _shot(t, BagageVerifScreen(bagageInitial: _b()), '4_verif_billet', h: 1000));
  testWidgets('verif ok', (t) => _shot(t, BagageVerifScreen(bagageInitial: _b(), billetInitial: 'BIL-2026-1042'), '5_ok', h: 1000));
  testWidgets('verif ko', (t) => _shot(t, BagageVerifScreen(bagageInitial: _b(), billetInitial: 'BIL-2026-0999'), '6_ko', h: 1000));
}
