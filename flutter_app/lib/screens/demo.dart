import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/config.dart';
import '../core/theme.dart';
import '../data/providers.dart';
import '../widgets/app_shell.dart';

/// Connexion de démonstration en un clic (web). Ouvre l'application déjà
/// connectée au compte fictif « VIP Colis — FORMATION » pour la faire essayer.
/// Sur mobile, la route renvoie simplement vers l'écran de connexion normal.
class DemoScreen extends ConsumerStatefulWidget {
  const DemoScreen({super.key});

  @override
  ConsumerState<DemoScreen> createState() => _DemoScreenState();
}

class _DemoScreenState extends ConsumerState<DemoScreen> {
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _demarrer());
  }

  Future<void> _demarrer() async {
    // Déjà connecté (ex. retour sur /demo) : on va directement à l'accueil.
    if (ref.read(authProvider).value?.profil != null) {
      if (mounted) context.go('/');
      return;
    }
    if (!kIsWeb) {
      if (mounted) context.go('/login');
      return;
    }
    setState(() => _error = null);
    try {
      await ref
          .read(authProvider.notifier)
          .login(AppConfig.demoIdentifiant, AppConfig.demoMotDePasse);
      if (mounted) context.go('/');
    } catch (e) {
      if (mounted) setState(() => _error = errMsg(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Brand.emerald, Color(0xFF123A32)],
          ),
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Logo(size: 64),
                  const SizedBox(height: 28),
                  if (_error == null) ...[
                    const CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2.6,
                    ),
                    const SizedBox(height: 22),
                    const Text(
                      'Préparation de la démonstration…',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontSize: 16),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Vous entrez dans une compagnie fictive, avec des données d\'exemple.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: .7),
                        fontSize: 13.5,
                        height: 1.4,
                      ),
                    ),
                  ] else ...[
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                    ),
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _demarrer,
                      style: FilledButton.styleFrom(
                        backgroundColor: Brand.orange,
                      ),
                      child: const Text('Réessayer'),
                    ),
                    TextButton(
                      onPressed: () => context.go('/login'),
                      child: const Text(
                        'Se connecter normalement',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
