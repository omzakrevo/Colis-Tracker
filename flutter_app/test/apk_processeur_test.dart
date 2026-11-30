import 'package:flutter_test/flutter_test.dart';
import 'package:vip_colis/data/models.dart';

void main() {
  test('mise à jour : APK léger selon le processeur du téléphone', () {
    final v = AppVersion.fromJson({
      'id': 1,
      'version_name': '0.1.0',
      'build_number': 53,
      'apk_url': 'https://x/tchi-53.apk',
      'apk_url_arm': 'https://x/tchi-53-arm.apk',
      'apk_url_arm64': 'https://x/tchi-53-arm64.apk',
      'created_at': '2026-11-30T15:00:00Z',
    });
    expect(v.lienPour('arm'), 'https://x/tchi-53-arm.apk');
    expect(v.lienPour('arm64'), 'https://x/tchi-53-arm64.apk');
    expect(v.lienPour(null), 'https://x/tchi-53.apk');
    final ancienne = AppVersion.fromJson({
      'id': 2,
      'version_name': '0.1.0',
      'build_number': 52,
      'apk_url': 'https://x/tchi-52.apk',
      'created_at': '2026-11-30T15:00:00Z',
    });
    expect(ancienne.lienPour('arm'), 'https://x/tchi-52.apk');
  });
}
