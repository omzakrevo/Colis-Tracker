import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/config.dart';
import '../core/format.dart';
import '../core/horloge.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/providers.dart';
import '../data/reseau.dart';
import 'common.dart';
import 'etapes.dart';
import 'mot_de_passe.dart';
import 'update_dialog.dart';
import 'sync_banner.dart';

class _Item {
  const _Item(this.path, this.label, this.icon);
  final String path, label;
  final IconData icon;
}

const _principaux = [
  _Item('/', 'Accueil', Icons.space_dashboard_rounded),
  _Item('/colis', 'Colis', Icons.inventory_2_rounded),
  _Item('/scanner', 'Scanner', Icons.qr_code_scanner_rounded),
  _Item('/recherche', 'Recherche', Icons.search_rounded),
];

const _billets = _Item(
  '/billets',
  'Billets',
  Icons.confirmation_number_rounded,
);
const _verifier = _Item(
  '/billets/verifier',
  'Vérifier',
  Icons.fact_check_rounded,
);
const _compta = _Item(
  '/finance',
  'Comptabilité',
  Icons.account_balance_rounded,
);
const _cloture = _Item(
  '/cloture',
  'Fin de journée',
  Icons.receipt_long_rounded,
);
const _bagages = _Item('/bagages', 'Bagages passagers', Icons.luggage_rounded);
const _verifBagage = _Item(
  '/bagages/verifier',
  'Vérifier un bagage',
  Icons.verified_user_rounded,
);
const _imprimante = _Item('/imprimante', 'Imprimante', Icons.print_rounded);
const _bordereau = _Item('/bordereau', 'Bordereau', Icons.assignment_rounded);
const _cars = _Item('/cars', 'Cars en route', Icons.directions_bus_rounded);
const _monnaies = _Item('/monnaies', 'Monnaies à rendre', Icons.savings_rounded);
const _scanner = _Item('/scanner', 'Scanner', Icons.qr_code_scanner_rounded);

/// Onglets du bas (téléphone) selon le rôle.
List<_Item> _onglets(Profil me, [bool finance = false]) => me.isConvoyeur
    ? const [_billets, _verifier, _scanner]
    : me.isComptable
    ? [
        if (finance) _compta,
        const _Item('/rapports', 'Rapports', Icons.insights_rounded),
        const _Item('/rapports/detail', 'Détaillés', Icons.table_chart_rounded),
      ]
    : me.vendDepuisSaGare
    ? [..._principaux.take(2), _billets, ..._principaux.skip(2)]
    : _principaux;

List<_Item> _menu(Profil me, [bool finance = false]) => me.isBarragiste
    ? const [_scanner]
    : me.isComptable
    ? [
        if (finance) _compta,
        const _Item('/rapports', 'Rapports', Icons.insights_rounded),
        const _Item(
          '/rapports/detail',
          'Rapports détaillés',
          Icons.table_chart_rounded,
        ),
      ]
    : me.isConvoyeur
    ? const [_billets, _verifier, _scanner, _monnaies, _cloture, _imprimante]
    : me.isSuper
    ? const [
        _Item('/entreprises', 'Entreprises', Icons.business_rounded),
        _Item('/sms-plateforme', 'SMS', Icons.sms_rounded),
        _Item('/mises-a-jour', 'Mises à jour', Icons.system_update_rounded),
      ]
    : [
        ..._onglets(me, finance),
        if (me.voitBillets && !me.vendDepuisSaGare) _billets,
        if (me.peutVerifierBillets) _verifier,
        _bagages,
        _verifBagage,
        _bordereau,
        _cars,
        if (me.peutVendreBillets || me.peutVerifierBillets) _monnaies,
        _cloture,
        _imprimante,
        if (me.voitRapportsGlobaux)
          const _Item('/rapports', 'Rapports', Icons.insights_rounded),
        if (!me.voitRapportsGlobaux)
          const _Item(
            '/rapports/detail',
            'Mes rapports',
            Icons.table_chart_rounded,
          ),
        if (me.isAdmin && finance) _compta,
        if (me.isAdmin) ...const [
          _Item('/gares', 'Gares', Icons.location_city_rounded),
          _Item('/trajets', 'Trajets et prix', Icons.route_rounded),
          _Item('/utilisateurs', 'Utilisateurs', Icons.groups_rounded),
          _Item('/sms', 'SMS', Icons.sms_rounded),
          _Item('/parametres', 'Paramètres', Icons.tune_rounded),
        ],
      ];

class Logo extends StatelessWidget {
  const Logo({super.key, this.size = 36, this.data});
  final double size;
  final String? data;

  @override
  Widget build(BuildContext context) {
    if (data != null && data!.contains(',')) {
      try {
        return ClipRRect(
          borderRadius: BorderRadius.circular(size * .28),
          child: Container(
            color: Colors.white,
            width: size,
            height: size,
            child: Image.memory(
              base64Decode(data!.split(',').last),
              fit: BoxFit.contain,
            ),
          ),
        );
      } catch (_) {}
    }
    // Logo de la plateforme (Tchi) quand l'entreprise n'a pas fourni le sien.
    return Image.asset(
      'assets/branding/tchi_logo_512.png',
      width: size,
      height: size,
      fit: BoxFit.cover,
    );
  }
}

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.child, required this.location});
  final Widget child;
  final String location;

  bool _active(String path) => path == '/'
      ? location == '/'
      : path == '/billets'
      ? location.startsWith('/billets') &&
            !location.startsWith('/billets/verifier')
      : path == '/bagages'
      ? location == '/bagages' || location.startsWith('/bagages?')
      : path == '/rapports'
      ? location == '/rapports' ||
            (location.startsWith('/rapports/') &&
                !location.startsWith('/rapports/detail'))
      : location.startsWith(path);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(realtimeProvider);
    ref.watch(verifMiseAJourProvider);
    final me = ref.watch(profilProvider).value;
    if (me == null) return const SizedBox.shrink();
    final settings = me.isSuper ? null : ref.watch(settingsProvider).value;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final finance =
        ref.watch(authProvider).value?.company?.moduleFinance ?? false;
    final menu = _menu(me, finance);
    final offline = ref.watch(sessionProvider).offline;
    ref.listen(miseAJourProvider, (_, next) {
      final v = next.value;
      if (v != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) proposerMiseAJour(context, v);
        });
      }
    });
    final body = Column(
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: Reseau.enLigne,
          builder: (_, enLigne, _) => SyncBanner(offline: offline || !enLigne),
        ),
        ValueListenableBuilder<Duration>(
          valueListenable: Horloge.decalage,
          builder: (_, d, _) => !Horloge.fausse
              ? const SizedBox.shrink()
              : Container(
                  width: double.infinity,
                  color: const Color(0xFFDC2626),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Text(
                    'Date/heure de l\'appareil fausse : il est ${dateHeureFr(Horloge.maintenant())}. '
                    'Corrigez-la dans les Réglages (les billets utilisent l\'heure du serveur).',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12.5),
                  ),
                ),
        ),
        Expanded(child: child),
      ],
    );

    Future<void> logout() async {
      await ref.read(authProvider.notifier).logout();
    }

    if (wide) {
      return Scaffold(
        body: Row(
          children: [
            _Sidebar(
              me: me,
              menu: menu,
              active: _active,
              settings: settings,
              onLogout: logout,
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(32, 28, 32, 0),
                    child: body,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final onglets = _onglets(me, finance);
    // Clavier ouvert : barre du bas et bouton flottant masqués, sinon l'écran des petits téléphones est mangé.
    final clavier = MediaQuery.viewInsetsOf(context).bottom > 0;
    final bottomIdx = onglets.indexWhere((i) => _active(i.path));
    return ValueListenableBuilder<int>(
      // Formulaire de saisie ouvert : ni « Nouveau » ni barre du bas (ils cachaient « Enregistrer »).
      valueListenable: FormEtapes.ouverts,
      builder: (context, nbFormulaires, _) {
    final formulaire = nbFormulaires > 0;
    return Scaffold(
      appBar: clavier
          // Clavier ouvert : toute la hauteur sert à la saisie.
          ? const PreferredSize(
              preferredSize: Size.zero,
              child: SizedBox.shrink(),
            )
          : AppBar(
              titleSpacing: 0,
              actions: [
                if (ref.watch(miseAJourProvider).value case final v?)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Brand.orange,
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () =>
                          proposerMiseAJour(context, v, force: true),
                      icon: const Icon(Icons.system_update_rounded, size: 18),
                      label: const Text('Mettre à jour'),
                    ),
                  ),
              ],
              title: Row(
                children: [
                  Logo(size: 30, data: settings?.logo),
                  const SizedBox(width: 10),
                  Text(
                    settings?.nom.toUpperCase() ??
                        AppConfig.appName.toUpperCase(),
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      letterSpacing: .5,
                      fontSize: 17,
                    ),
                  ),
                ],
              ),
            ),
      drawer: Drawer(
        backgroundColor: Brand.emerald,
        child: _Sidebar(
          me: me,
          menu: menu,
          active: _active,
          settings: settings,
          onLogout: logout,
          onNavigate: () => Navigator.of(context).pop(),
          embedded: true,
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: body,
      ),
      floatingActionButton:
          (formulaire ||
              clavier ||
              location.startsWith('/scanner') ||
              location.endsWith('/nouveau') ||
              location.startsWith('/billets/verifier') ||
              location.startsWith('/bagages') ||
              me.isSuper ||
              me.isComptable ||
              me.isBarragiste ||
              (location.startsWith('/billets') && !me.peutVendreBillets))
          ? null
          : FloatingActionButton.extended(
              onPressed: () => context.push(
                (me.isConvoyeur || location.startsWith('/billets'))
                    ? '/billets/nouveau'
                    : '/colis/nouveau',
              ),
              backgroundColor: Brand.orange,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add_rounded),
              label: const Text(
                'Nouveau',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ).animate().scale(
              delay: 400.ms,
              duration: 500.ms,
              curve: Curves.easeOutBack,
            ),
      bottomNavigationBar: (formulaire || me.isSuper || me.isBarragiste || clavier)
          ? null
          : NavigationBar(
              selectedIndex: bottomIdx < 0 ? 0 : bottomIdx,
              backgroundColor: Colors.white,
              indicatorColor: Brand.orangeSoft,
              onDestinationSelected: (i) => context.go(onglets[i].path),
              destinations: [
                for (final i in onglets)
                  NavigationDestination(icon: Icon(i.icon), label: i.label),
              ],
            ),
    );
      },
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.me,
    required this.menu,
    required this.active,
    required this.settings,
    required this.onLogout,
    this.onNavigate,
    this.embedded = false,
  });

  final Profil me;
  final List<_Item> menu;
  final bool Function(String) active;
  final CompanySettings? settings;
  final VoidCallback onLogout;
  final VoidCallback? onNavigate;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: embedded ? null : 252,
      color: Brand.emerald,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
              child: Row(
                children: [
                  Logo(size: 38, data: settings?.logo),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      (settings?.nom ?? AppConfig.appName).toUpperCase(),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                        letterSpacing: .6,
                      ),
                    ),
                  ),
                ],
              ),
            ).animate().fadeIn().slideX(begin: -.1, end: 0),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (var n = 0; n < menu.length; n++)
                    _SideTile(
                          item: menu[n],
                          selected: active(menu[n].path),
                          onTap: () {
                            onNavigate?.call();
                            context.go(menu[n].path);
                          },
                        )
                        .animate()
                        .fadeIn(delay: (50 * n).ms)
                        .slideX(
                          begin: -.15,
                          end: 0,
                          delay: (50 * n).ms,
                          curve: Curves.easeOutCubic,
                        ),
                ],
              ),
            ),
            Container(
              margin: const EdgeInsets.all(12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Brand.emeraldLight,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    me.nom,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    roleLabel(me.role),
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .6),
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 10),
                  InkWell(
                    onTap: () async {
                      if (await changerMotDePasseDialog(context)) {
                        if (context.mounted)
                          toast(
                            context,
                            'Mot de passe changé : reconnectez-vous avec le nouveau.',
                          );
                        onLogout();
                      }
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            Icons.lock_reset_rounded,
                            size: 16,
                            color: Colors.white.withValues(alpha: .85),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Changer mon mot de passe',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: .85),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  InkWell(
                    onTap: onLogout,
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            Icons.logout_rounded,
                            size: 16,
                            color: Colors.white.withValues(alpha: .85),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Déconnexion',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: .85),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SideTile extends StatelessWidget {
  const _SideTile({
    required this.item,
    required this.selected,
    required this.onTap,
  });
  final _Item item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: AnimatedContainer(
          duration: 260.ms,
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected ? Brand.orange : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              Icon(
                item.icon,
                size: 19,
                color: selected ? Colors.white : Colors.white70,
              ),
              const SizedBox(width: 12),
              Text(
                item.label,
                style: TextStyle(
                  color: selected ? Colors.white : Colors.white70,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
