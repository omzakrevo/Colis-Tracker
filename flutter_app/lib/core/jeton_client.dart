import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Client HTTP de Supabase qui renouvelle la session AVANT d'envoyer une requête si le jeton expire
/// (ou a expiré) : sur certains téléphones le renouvellement automatique s'arrête (appli en arrière-plan,
/// mise en veille…) et toutes les requêtes échouaient avec « JWT expired », y compris la recherche de mise à jour.
class ClientJeton extends http.BaseClient {
  ClientJeton([http.Client? inner]) : _inner = inner ?? http.Client();
  final http.Client _inner;
  static Future<AuthResponse>? _enCours;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    if (!r.url.path.contains('/auth/v1/')) {
      try {
        final auth = Supabase.instance.client.auth;
        final s = auth.currentSession;
        final exp = s?.expiresAt;
        final maintenant = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final entete = r.headers['Authorization'] ?? r.headers['authorization'];
        if (s != null && exp != null && maintenant > exp - 60 && entete == 'Bearer ${s.accessToken}') {
          // Un seul renouvellement à la fois, partagé par toutes les requêtes en attente.
          await (_enCours ??= auth.refreshSession().whenComplete(() => _enCours = null));
          final t = auth.currentSession?.accessToken;
          if (t != null) {
            r.headers.remove('authorization');
            r.headers['Authorization'] = 'Bearer $t';
          }
        }
      } catch (_) {
        // Pas de réseau ou session refusée : la requête part telle quelle et l'appli gère l'erreur.
      }
    }
    return _inner.send(r);
  }

  @override
  void close() => _inner.close();
}
