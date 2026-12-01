import 'dart:io' show HttpDate;

import 'package:flutter/foundation.dart';

/// Heure du serveur : certains terminaux (POS) ont une date ou une heure fausse. On mesure l'écart
/// avec l'en-tête « Date » des réponses du serveur, et on s'en sert pour « aujourd'hui » et pour la session.
class Horloge {
  static Duration _decalage = Duration.zero;

  /// Écart (serveur - téléphone). Positif : le téléphone retarde.
  static final ValueNotifier<Duration> decalage = ValueNotifier(Duration.zero);

  static DateTime maintenant() => DateTime.now().add(_decalage);

  /// L'heure du téléphone est fausse de plus de 5 minutes.
  static bool get fausse => _decalage.inMinutes.abs() >= 5;

  static void depuisEntete(String? date) {
    if (date == null || date.isEmpty) return;
    try {
      final serveur = HttpDate.parse(date);
      final d = serveur.difference(DateTime.now());
      // On ignore les petites variations (temps de trajet de la requête).
      if ((d - _decalage).inSeconds.abs() < 30) return;
      _decalage = d;
      decalage.value = d;
    } catch (_) {}
  }
}
