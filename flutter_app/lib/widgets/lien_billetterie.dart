import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/providers.dart';
import '../data/repo.dart';
import 'common.dart';

/// Carte « Réservation en ligne » : montre à la compagnie son lien public
/// (les clients réservent et paient leur billet en ligne, QR à l'appui),
/// avec Ouvrir / Copier / Partager. S'efface si aucun lien n'est disponible.
class LienBilletterieCard extends ConsumerStatefulWidget {
  const LienBilletterieCard({super.key});

  @override
  ConsumerState<LienBilletterieCard> createState() => _LienBilletterieCardState();
}

class _LienBilletterieCardState extends ConsumerState<LienBilletterieCard> {
  Map<String, dynamic>? _data;
  bool _charge = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cid = ref.read(profilProvider).value?.companyId;
    if (cid == null) {
      if (mounted) setState(() => _charge = false);
      return;
    }
    try {
      final d = await Repo.lienBilletterie(cid);
      if (mounted) setState(() {
        _data = d;
        _charge = false;
      });
    } catch (_) {
      if (mounted) setState(() => _charge = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_charge || _data == null) return const SizedBox.shrink();
    final url = _data!['url'] as String?;
    if (url == null) return const SizedBox.shrink();
    final actif = _data!['vente_en_ligne'] == true;
    final cs = Theme.of(context).colorScheme;

    return SectionCard(
      title: 'Réservation en ligne',
      icon: Icons.qr_code_2_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Partagez ce lien avec vos clients : ils choisissent leur trajet et leur place, '
            'paient par Orange Money ou Moov Money, et reçoivent leur billet avec QR code. '
            'À la gare, vous le scannez comme d\'habitude.',
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.04),
              borderRadius: BorderRadius.circular(12),
            ),
            child: SelectableText(
              url,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (!actif) ...[
            const SizedBox(height: 10),
            Text(
              'La vente en ligne est désactivée pour votre compagnie.',
              style: TextStyle(color: cs.error, fontSize: 13),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: () => _ouvrir(url),
                icon: const Icon(Icons.open_in_new_rounded),
                label: const Text('Ouvrir'),
              ),
              OutlinedButton.icon(
                onPressed: () => _copier(url),
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Copier'),
              ),
              OutlinedButton.icon(
                onPressed: () => _partager(url),
                icon: const Icon(Icons.share_rounded),
                label: const Text('Partager'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _ouvrir(String url) async {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  void _copier(String url) {
    Clipboard.setData(ClipboardData(text: url));
    toast(context, 'Lien copié');
  }

  Future<void> _partager(String url) async {
    final texte = Uri.encodeComponent('Réservez votre billet de car en ligne : $url');
    final wa = Uri.parse('https://wa.me/?text=$texte');
    final ok = await launchUrl(wa, mode: LaunchMode.externalApplication);
    if (!ok) _copier(url);
  }
}
