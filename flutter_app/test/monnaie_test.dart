import 'package:flutter_test/flutter_test.dart';
import 'package:vip_colis/data/models.dart';

void main() {
  test('billet : monnaie reçue et monnaie due conservées', () {
    final t = Ticket.fromJson({
      'id': 1,
      'numero': 'BIL-2026-1',
      'client_nom': 'Awa',
      'client_telephone': '70000000',
      'gare_depart_id': 1,
      'gare_arrivee_id': 2,
      'date_voyage': '2026-11-30',
      'prix': 4500,
      'created_at': '2026-11-30T08:00:00Z',
      'montant_recu': 5000,
      'monnaie_due': 500,
    });
    expect(t.montantRecu, 5000);
    expect(t.monnaieDue, 500);
    expect(t.monnaieARendre, isTrue);
    final t2 = Ticket.fromJson(t.toJson());
    expect(t2.monnaieDue, 500);
    expect(t2.copyWith(statut: 'emis').montantRecu, 5000);
    final sans = Ticket.fromJson({...t.toJson(), 'montant_recu': null, 'monnaie_due': null});
    expect(sans.monnaieDue, 0);
    expect(sans.monnaieARendre, isFalse);
  });
}
