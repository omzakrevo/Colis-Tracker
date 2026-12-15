import '../data/models.dart';

/// Types de bagages proposés à l'enregistrement.
const typesBagage = [
  'Valise',
  'Sac',
  'Carton',
  'Sac de céréales',
  'Bidon',
  'Moto / vélo',
  'Électroménager',
  'Autre',
];

/// Un bagage est un colis lié à un billet dont les notes commencent par « BAGAGE ».
bool estBagage(Colis c) =>
    (c.billetNumero ?? '').isNotEmpty &&
    (c.notes ?? '').toUpperCase().startsWith('BAGAGE');

/// « 1/2 » pour le premier de deux bagages (lu dans les notes « BAGAGE 1/2 »).
String rangBagage(Colis c) {
  final m = RegExp(r'BAGAGE\s+(\d+/\d+)').firstMatch((c.notes ?? '').toUpperCase());
  return m?.group(1) ?? '1/1';
}

/// Notes d'un bagage : « BAGAGE i/n » suivi d'une remarque éventuelle.
String notesBagage(int i, int n, {bool fragile = false, String? remarque}) {
  final r = remarque?.trim() ?? '';
  return [
    'BAGAGE $i/$n',
    if (fragile) 'FRAGILE',
    if (r.isNotEmpty) r,
  ].join(' · ');
}

/// Le bagage est-il marqué fragile ?
bool bagageFragile(Colis c) => (c.notes ?? '').toUpperCase().contains('FRAGILE');
