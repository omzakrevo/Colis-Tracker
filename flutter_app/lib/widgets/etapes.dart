import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../data/models.dart';

/// Formulaire en étapes que l'on fait glisser (gauche / droite) : une étape = un écran court,
/// sans avoir à descendre. Le bouton « Suivant » (puis « Enregistrer ») reste toujours visible en bas.
/// Le parent garde l'état via une [GlobalKey<FormEtapesState>] pour avancer tout seul
/// (ex. dès qu'une destination est touchée) ou revenir au début après l'enregistrement.
class FormEtapes extends StatefulWidget {
  const FormEtapes({
    super.key,
    required this.titre,
    required this.etapes,
    required this.questions,
    required this.pages,
    required this.verifier,
    required this.onTerminer,
    required this.libelleFin,
    this.libelleSuivant = 'Suivant',
    this.enCours = false,
    this.finBloque = false,
    this.onRetour,
  });

  final String titre;

  /// Nom court de chaque étape (affiché en haut, touchable).
  final List<String> etapes;

  /// Grande question en haut de chaque étape (« Qui voyage ? »…).
  final List<String> questions;
  final List<Widget> pages;

  /// Vérifie l'étape [i] (affiche ses erreurs) ; false = on reste dessus.
  final bool Function(int i) verifier;
  final VoidCallback onTerminer;
  final String libelleFin, libelleSuivant;
  final bool enCours, finBloque;
  final VoidCallback? onRetour;

  /// Nombre de formulaires ouverts : l'écran principal cache alors « Nouveau » et la barre du bas.
  static final ouverts = ValueNotifier<int>(0);

  @override
  State<FormEtapes> createState() => FormEtapesState();
}

class FormEtapesState extends State<FormEtapes> {
  final _pc = PageController();
  int _page = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => FormEtapes.ouverts.value++);
  }

  int get page => _page;
  bool get _derniere => _page == widget.pages.length - 1;

  @override
  void dispose() {
    _pc.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) => FormEtapes.ouverts.value--);
    super.dispose();
  }

  void allerA(int i) {
    if (!_pc.hasClients) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _pc.animateToPage(
      i.clamp(0, widget.pages.length - 1),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  /// Étape suivante (après vérification) ; sur la dernière : enregistre.
  void suivant() {
    if (!widget.verifier(_page)) return;
    if (_derniere) {
      FocusManager.instance.primaryFocus?.unfocus();
      widget.onTerminer();
    } else {
      allerA(_page + 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        // Clavier ouvert (peu de hauteur) : en-tête réduit pour laisser voir les champs.
        final compact = box.maxHeight < 460;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact && widget.onRetour != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(onPressed: widget.onRetour, icon: const Icon(Icons.arrow_back_rounded)),
                  ),
                _Bandeau(etapes: widget.etapes, page: _page, onTap: allerA),
                const SizedBox(height: 6),
                Expanded(
                  child: PageView(
                    controller: _pc,
                    physics: const NeverScrollableScrollPhysics(),
                    onPageChanged: (i) => setState(() => _page = i),
                    children: [
                      for (var i = 0; i < widget.pages.length; i++)
                        _Page(question: widget.questions[i], child: widget.pages[i]),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 8),
                  child: Row(
                    children: [
                      if (_page > 0) ...[
                        SizedBox(
                          height: 50,
                          child: OutlinedButton(
                            onPressed: () => allerA(_page - 1),
                            child: const Icon(Icons.arrow_back_rounded),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: SizedBox(
                          height: 50,
                          child: FilledButton.icon(
                            style: _derniere
                                ? FilledButton.styleFrom(backgroundColor: const Color(0xFF16A34A))
                                : null,
                            onPressed: widget.enCours || (_derniere && widget.finBloque) ? null : suivant,
                            icon: widget.enCours
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                                  )
                                : Icon(_derniere ? Icons.check_rounded : Icons.arrow_forward_rounded),
                            // Réduit le texte au lieu de déborder sur les petits écrans (POS 320 px).
                            label: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                _derniere ? widget.libelleFin : widget.libelleSuivant,
                                maxLines: 1,
                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                              ),
                            ),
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
      },
    );
  }
}

/// Une page : défile seulement si elle est trop haute, et garde ses champs quand on glisse ailleurs.
class _Page extends StatefulWidget {
  const _Page({required this.question, required this.child});
  final String question;
  final Widget child;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.question, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: Brand.ink)),
          const SizedBox(height: 12),
          widget.child,
        ],
      ),
    );
  }
}

class _Bandeau extends StatelessWidget {
  const _Bandeau({required this.etapes, required this.page, required this.onTap});
  final List<String> etapes;
  final int page;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (var i = 0; i < etapes.length; i++) ...[
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => onTap(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    height: 4,
                    decoration: BoxDecoration(
                      color: i <= page ? Brand.orange : Brand.line,
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    etapes[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: i == page ? FontWeight.w800 : FontWeight.w500,
                      color: i <= page ? Brand.ink : Brand.muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (i < etapes.length - 1) const SizedBox(width: 6),
      ],
    ],
  );
}

/// Choix d'une gare : les gares principales en grandes cases (2 par ligne, avec le prix du trajet),
/// les escales (arrêts en route) dans une liste à part, ouverte par « Autres arrêts ».
class ChoixGare extends StatelessWidget {
  const ChoixGare({
    super.key,
    required this.gares,
    required this.selection,
    required this.onChoix,
    this.exclure,
    this.prixDe,
  });

  final List<Gare> gares;
  final int? selection, exclure;
  final ValueChanged<int> onChoix;

  /// Prix affiché sous la gare (trajet connu), sinon null.
  final String? Function(int id)? prixDe;

  @override
  Widget build(BuildContext context) {
    final l = gares.where((g) => g.id != exclure).toList();
    final principales = l.where((g) => !g.escale).toList();
    final escales = l.where((g) => g.escale).toList()..sort((a, b) => a.nom.compareTo(b.nom));
    final escaleChoisie = escales.where((g) => g.id == selection).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < principales.length; i += 2) ...[
          if (i > 0) const SizedBox(height: 8),
          RangeeChoix(
            children: [
              for (final g in principales.skip(i).take(2))
                _Case(
                  titre: nomCourt(g.nom),
                  sous: prixDe?.call(g.id),
                  choisi: g.id == selection,
                  onTap: () => onChoix(g.id),
                ),
              if (principales.length - i == 1) const SizedBox.shrink(),
            ],
          ),
        ],
        if (escales.isNotEmpty) ...[
          const SizedBox(height: 8),
          _Case(
            titre: escaleChoisie == null ? 'Autres arrêts (escales)' : 'Escale : ${escaleChoisie.nom}',
            sous: escaleChoisie == null ? '${escales.length} arrêts en route' : prixDe?.call(escaleChoisie.id),
            icone: Icons.alt_route_rounded,
            choisi: escaleChoisie != null,
            onTap: () async {
              final id = await showModalBottomSheet<int>(
                context: context,
                isScrollControlled: true,
                showDragHandle: true,
                builder: (c) => _ListeEscales(escales: escales, prixDe: prixDe, selection: selection),
              );
              if (id != null) onChoix(id);
            },
          ),
        ],
      ],
    );
  }
}

class _ListeEscales extends StatefulWidget {
  const _ListeEscales({required this.escales, required this.prixDe, required this.selection});
  final List<Gare> escales;
  final String? Function(int id)? prixDe;
  final int? selection;

  @override
  State<_ListeEscales> createState() => _ListeEscalesState();
}

class _ListeEscalesState extends State<_ListeEscales> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final l = widget.escales.where((g) => g.nom.toLowerCase().contains(_q.toLowerCase())).toList();
    return SizedBox(
      height: MediaQuery.of(context).size.height * .7,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Autres arrêts (escales)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
            const SizedBox(height: 10),
            TextField(
              onChanged: (v) => setState(() => _q = v),
              decoration: const InputDecoration(hintText: 'Rechercher un arrêt', prefixIcon: Icon(Icons.search_rounded)),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: ListView.separated(
                itemCount: l.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (c, i) {
                  final g = l[i];
                  final prix = widget.prixDe?.call(g.id);
                  return ListTile(
                    title: Text(g.nom, style: const TextStyle(fontWeight: FontWeight.w700)),
                    trailing: prix == null ? null : Text(prix, style: const TextStyle(color: Brand.muted)),
                    selected: g.id == widget.selection,
                    selectedColor: Brand.orange,
                    onTap: () => Navigator.pop(context, g.id),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Grosse case à toucher (gare, heure…).
class CaseChoix extends StatelessWidget {
  const CaseChoix({super.key, required this.titre, this.sous, this.icone, required this.choisi, required this.onTap, this.actif = true});
  final String titre;
  final String? sous;
  final IconData? icone;
  final bool choisi;
  final VoidCallback onTap;

  /// `false` grise la case et empêche le clic (ex. heure de départ déjà passée).
  final bool actif;

  @override
  Widget build(BuildContext context) => _Case(titre: titre, sous: sous, icone: icone, choisi: choisi, onTap: onTap, actif: actif);
}

/// Cases de même largeur sur une ligne (dates, mode de paiement…).
class RangeeChoix extends StatelessWidget {
  const RangeeChoix({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0) const SizedBox(width: 8),
        Expanded(child: children[i]),
      ],
    ],
  );
}

/// Petit titre de partie dans une étape.
class Etiquette extends StatelessWidget {
  const Etiquette(this.texte, {super.key});
  final String texte;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 8),
    child: Text(
      texte.toUpperCase(),
      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: .6, color: Brand.muted),
    ),
  );
}

/// Partie d'une étape sans cadre (même signature que SectionCard) : titre discret puis contenu.
class Bloc extends StatelessWidget {
  const Bloc({super.key, required this.title, this.icon, this.accent, required this.child});
  final String title;
  final IconData? icon;
  final Color? accent;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [Etiquette(title), child],
  );
}

class _Case extends StatelessWidget {
  const _Case({required this.titre, this.sous, this.icone, required this.choisi, required this.onTap, this.actif = true});
  final String titre;
  final String? sous;
  final IconData? icone;
  final bool choisi;
  final VoidCallback onTap;
  final bool actif;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: actif ? 1 : .45,
    child: Material(
    color: choisi ? Brand.orange : Colors.white,
    elevation: choisi ? 2 : 0,
    shadowColor: Brand.orange.withValues(alpha: .4),
    borderRadius: BorderRadius.circular(14),
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: actif ? onTap : null,
      child: Container(
        constraints: const BoxConstraints(minWidth: 84, minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: choisi ? Brand.orange : Brand.line, width: 1.5),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (icone != null) ...[
              Icon(icone, size: 20, color: choisi ? Colors.white : Brand.orange),
              const SizedBox(height: 4),
            ],
            Text(
              titre,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 15,
                color: choisi ? Colors.white : Brand.ink,
              ),
            ),
            if (sous != null)
              Text(
                sous!,
                style: TextStyle(fontSize: 12.5, color: choisi ? Colors.white70 : Brand.muted),
              ),
          ],
        ),
      ),
    ),
  ),
  );
}

/// « Gare Bobo-Dioulasso » → « Bobo-Dioulasso » (cases plus courtes, plus lisibles).
String nomCourt(String nom) => nom.replaceFirst(RegExp(r'^\s*gare\s+(de\s+|d\x27)?', caseSensitive: false), '');

/// Compteur « −  1  + » (nombre de places, quantité de colis).
class Compteur extends StatelessWidget {
  const Compteur({super.key, required this.libelle, required this.valeur, required this.onChanged, this.min = 1, this.max = 50});
  final String libelle;
  final int valeur, min, max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget bouton(IconData i, int? v) => SizedBox(
      width: 44,
      height: 44,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(padding: EdgeInsets.zero, shape: const CircleBorder()),
        onPressed: v == null ? null : () => onChanged(v),
        child: Icon(i, size: 20),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        children: [
          Expanded(child: Text(libelle, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          bouton(Icons.remove_rounded, valeur > min ? valeur - 1 : null),
          SizedBox(
            width: 40,
            child: Text('$valeur', textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          ),
          bouton(Icons.add_rounded, valeur < max ? valeur + 1 : null),
        ],
      ),
    );
  }
}

/// Encadré du total à payer.
class TotalBox extends StatelessWidget {
  const TotalBox({super.key, required this.libelle, required this.montant, this.detail});
  final String libelle, montant;
  final String? detail;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 14),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: Brand.line),
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(libelle, style: const TextStyle(fontWeight: FontWeight.w700, color: Brand.muted)),
              if (detail != null) Text(detail!, style: const TextStyle(fontSize: 12, color: Brand.muted)),
            ],
          ),
        ),
        Text(montant, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: Brand.ink)),
      ],
    ),
  );
}
