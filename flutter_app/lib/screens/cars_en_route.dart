import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/format.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/providers.dart';
import '../data/repo.dart';
import '../widgets/common.dart';
import '../widgets/etapes.dart';

/// Cars en route vers ma gare : pour chaque car (gare de départ + heure), les colis à descendre ici,
/// le total des colis à bord et les passagers qui descendent ici. On décharge ensuite au scanner.
class CarsEnRouteScreen extends ConsumerStatefulWidget {
  const CarsEnRouteScreen({super.key});

  @override
  ConsumerState<CarsEnRouteScreen> createState() => _CarsEnRouteState();
}

class _CarsEnRouteState extends ConsumerState<CarsEnRouteScreen> {
  int? _gare; // administrateur : gare choisie
  Future<List<Map<String, dynamic>>>? _cars;

  @override
  void initState() {
    super.initState();
    _charger();
  }

  void _charger() => setState(() => _cars = Repo.carsEnRoute(_gare));

  @override
  Widget build(BuildContext context) {
    ref.listen(tickProvider, (_, _) => _charger());
    final me = ref.watch(profilProvider).value;
    final gares = ref.watch(garesProvider).value ?? const <Gare>[];
    final choixGare = me != null && (me.isAdmin || me.gareId == null);
    return RefreshIndicator(
      onRefresh: () async {
        _charger();
        await _cars;
      },
      child: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          const PageHeader('Cars en route', subtitle: 'Colis à descendre dans votre gare, car par car.'),
          if (choixGare) ...[
            DropdownButtonFormField<int>(
              initialValue: _gare,
              decoration: const InputDecoration(labelText: 'Gare d\'arrivée'),
              items: [
                for (final g in gares.where((g) => !g.escale)) DropdownMenuItem(value: g.id, child: Text(g.nom)),
                for (final g in gares.where((g) => g.escale)) DropdownMenuItem(value: g.id, child: Text('${g.nom} (escale)')),
              ],
              onChanged: (v) {
                _gare = v;
                _charger();
              },
            ),
            const SizedBox(height: 12),
          ],
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _cars,
            builder: (c, s) {
              if (s.hasError) return Text(errMsg(s.error!), style: const TextStyle(color: Colors.red));
              if (!s.hasData) return const SkeletonList(count: 3, height: 110);
              final l = s.data!;
              if (choixGare && _gare == null) {
                return const EmptyState(icon: Icons.location_city_rounded, text: 'Choisissez une gare.');
              }
              if (l.isEmpty) {
                return const EmptyState(icon: Icons.directions_bus_rounded, text: 'Aucun car n\'apporte de colis pour cette gare.');
              }
              return Column(children: [for (final car in l) _CarteCar(car: car)]);
            },
          ),
        ],
      ),
    );
  }
}

class _CarteCar extends StatelessWidget {
  const _CarteCar({required this.car});
  final Map<String, dynamic> car;

  @override
  Widget build(BuildContext context) {
    final colis = [for (final x in (car['a_descendre'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
    final total = (car['total_colis'] as num?)?.toInt() ?? colis.length;
    final passagers = (car['passagers_ici'] as num?)?.toInt() ?? 0;
    final jour = DateTime.tryParse('${car['jour']}');
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.directions_bus_rounded, color: Brand.orange),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Car de ${nomCourt('${car['gare_depart'] ?? ''}')} · ${car['heure']}',
                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
                  ),
                ),
                if (jour != null) Text(dateFr(jour), style: const TextStyle(color: Brand.muted, fontSize: 12)),
              ],
            ),
            const SizedBox(height: 10),
            RangeeChoix(
              children: [
                _Chiffre(valeur: colis.length, libelle: 'à descendre ici', couleur: Brand.orange),
                _Chiffre(valeur: total - colis.length, libelle: 'continuent', couleur: Brand.muted),
                _Chiffre(valeur: passagers, libelle: 'passager${passagers > 1 ? 's' : ''} ici', couleur: const Color(0xFF2563EB)),
              ],
            ),
            const SizedBox(height: 6),
            for (final c in colis)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  c['fragile'] == true ? Icons.warning_amber_rounded : Icons.inventory_2_rounded,
                  color: c['fragile'] == true ? const Color(0xFFDC2626) : Brand.muted,
                ),
                title: Text('${c['numero']} · ${c['description'] ?? ''}${(c['nombre'] ?? 1) > 1 ? ' ×${c['nombre']}' : ''}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text('Pour ${c['destinataire'] ?? ''} · ${c['telephone'] ?? ''}'),
              ),
            const SizedBox(height: 6),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF16A34A)),
              onPressed: () => context.push('/scanner?mode=dechargement'),
              icon: const Icon(Icons.qr_code_scanner_rounded),
              label: Text('Décharger les ${colis.length} colis'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Chiffre extends StatelessWidget {
  const _Chiffre({required this.valeur, required this.libelle, required this.couleur});
  final int valeur;
  final String libelle;
  final Color couleur;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
    decoration: BoxDecoration(color: couleur.withValues(alpha: .08), borderRadius: BorderRadius.circular(12)),
    child: Column(
      children: [
        Text('$valeur', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: couleur)),
        Text(libelle, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
      ],
    ),
  );
}
