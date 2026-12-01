import 'package:flutter/material.dart';

import 'etapes.dart';

/// Choix du mode de paiement avant de valider (espèces ou Orange Money), avec les mêmes cases que la saisie.
class ModePaiementChoix extends StatelessWidget {
  const ModePaiementChoix({
    super.key,
    required this.valeur,
    required this.onChanged,
  });
  final String valeur;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => RangeeChoix(
    children: [
      CaseChoix(
        titre: 'Espèces',
        icone: Icons.payments_rounded,
        choisi: valeur == 'especes',
        onTap: () => onChanged('especes'),
      ),
      CaseChoix(
        titre: 'Orange Money',
        icone: Icons.phone_android_rounded,
        choisi: valeur == 'orange_money',
        onTap: () => onChanged('orange_money'),
      ),
    ],
  );
}
