import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'horloge.dart';

/// Client HTTP de Supabase :
/// - renouvelle la session AVANT d'envoyer une requête si le jeton expire (heure du SERVEUR, car certains
///   terminaux ont une heure fausse et croyaient leur jeton encore valide) ;
/// - si le serveur répond quand même « jeton expiré » (401), renouvelle et renvoie la requête une fois.
/// Sans cela, toutes les requêtes échouaient avec « JWT expired », y compris la recherche de mise à jour.
class ClientJeton extends http.BaseClient {
  ClientJeton([http.Client? inner]) : _inner = inner ?? http.Client();
  final http.Client _inner;
  static Future<AuthResponse>? _enCours;

  static GoTrueClient? get _auth {
    try {
      return Supabase.instance.client.auth;
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _renouveler() async {
    final auth = _auth;
    if (auth == null) return null;
    try {
      await (_enCours ??= auth.refreshSession().whenComplete(() => _enCours = null));
      return auth.currentSession?.accessToken;
    } catch (_) {
      return null;
    }
  }

  static String? _entete(http.BaseRequest r) => r.headers['Authorization'] ?? r.headers['authorization'];

  static void _poser(http.BaseRequest r, String jeton) {
    r.headers.remove('authorization');
    r.headers['Authorization'] = 'Bearer $jeton';
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    if (r.url.path.contains('/auth/v1/')) {
      final rep = await _inner.send(r);
      Horloge.depuisEntete(rep.headers['date']);
      return rep;
    }
    final s = _auth?.currentSession;
    final avecSession = s != null && _entete(r) == 'Bearer ${s.accessToken}';
    if (avecSession) {
      final exp = s.expiresAt;
      final maintenant = Horloge.maintenant().millisecondsSinceEpoch ~/ 1000;
      if (exp != null && maintenant > exp - 60) {
        final t = await _renouveler();
        if (t != null) _poser(r, t);
      }
    }
    // Corps gardé pour pouvoir renvoyer la requête après un renouvellement.
    final copie = avecSession && r is http.Request ? r : null;
    final corps = copie?.bodyBytes;
    final rep = await _inner.send(r);
    Horloge.depuisEntete(rep.headers['date']);
    if (rep.statusCode == 401 && copie != null) {
      final t = await _renouveler();
      if (t != null) {
        await rep.stream.drain<void>();
        final r2 = http.Request(copie.method, copie.url)
          ..headers.addAll(copie.headers)
          ..followRedirects = copie.followRedirects
          ..persistentConnection = copie.persistentConnection;
        if (corps != null && corps.isNotEmpty) r2.bodyBytes = corps;
        _poser(r2, t);
        final rep2 = await _inner.send(r2);
        Horloge.depuisEntete(rep2.headers['date']);
        return rep2;
      }
    }
    return rep;
  }

  @override
  void close() => _inner.close();
}
