import 'dart:convert';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imprimante_ble.dart';

/// Les deux imprimantes de l'appareil : « client » (papier simple : tickets de voyage et tickets remis au client)
/// et « colis » (papier autocollant : étiquettes à coller sur les colis).
enum RoleImprimante {
  client('client', 'Tickets clients', 'papier simple'),
  colis('colis', 'Étiquettes colis', 'papier autocollant');

  const RoleImprimante(this.code, this.libelle, this.papier);
  final String code, libelle, papier;
}

/// Comment l'appareil imprime pour un rôle : 'aucune' (fenêtre d'impression), 'bluetooth' (imprimante à tickets
/// appairée, Android), 'ble' (Bluetooth basse consommation, connexion directe depuis l'application) ou 'systeme' (imprimante installée sur l'ordinateur).
class ImprimanteConfig {
  const ImprimanteConfig({
    this.type = 'aucune',
    this.nom = '',
    this.adresse = '',
    this.largeurMm = 58,
    this.auto = true,
    this.vitesse = 1,
    this.mode = 2,
    this.protocole = '',
    this.intensite = 80,
    this.noirceur = 2,
  });

  final String type, nom, adresse;

  /// Imprimante Bluetooth basse consommation (BLE) : « chat » (mini-imprimante MXW01…) ou « escpos ».
  final String protocole;

  /// Noirceur de l'impression (0 à 100) pour les imprimantes « chat ».
  final int intensite;

  /// Qualité d'impression : 0 légère, 1 normale, 2 très noire (écritures bien noires).
  final int noirceur;

  /// Seuil de noir des images : plus il est haut, plus les écritures sont épaisses et noires.
  int get seuil => const [140, 168, 205][noirceur.clamp(0, 2)];

  /// Noirceur envoyée aux mini-imprimantes « chat » (MXW01…), selon la qualité choisie.
  int get intensiteChat => const [55, 80, 95][noirceur.clamp(0, 2)];

  /// Réglage de chauffe ESC/POS (ESC 7) et double frappe (ESC G) selon la qualité : plus noir = chauffe plus longue.
  List<int> get commandesNoirceur => switch (noirceur.clamp(0, 2)) {
    0 => [0x1B, 0x37, 7, 60, 2, 0x1B, 0x47, 0],
    1 => [0x1B, 0x47, 0],
    _ => [0x1B, 0x37, 9, 160, 2, 0x1B, 0x47, 1],
  };

  /// Largeur du papier : 58 ou 80 mm.
  final int largeurMm;

  /// Imprime tout seul dès l'enregistrement d'un colis ou d'un billet.
  final bool auto;

  /// Cadence d'envoi Bluetooth : 0 rapide, 1 normale, 2 lente. Chaque bloc d'image est envoyé d'un seul coup
  /// (les petites imprimantes abandonnent un bloc s'il arrive au compte-gouttes), puis on attend le temps
  /// qu'elle l'imprime avant d'envoyer le suivant (sinon sa mémoire déborde et les lignes se décalent).
  final int vitesse;

  /// Façon d'imprimer en Bluetooth : 2 « texte » (polices et QR code de l'imprimante : quelques centaines d'octets,
  /// le plus fiable), 0 « colonnes » (image en lignes de 24 points ESC *), 1 « raster » (image en blocs GS v 0).
  /// Les modes image envoient ~50 Ko : les petites imprimantes n'arrivent pas à suivre (bandes blanches).
  final int mode;

  /// Attente (en ms) par ligne d'image imprimée entre deux blocs.
  double get msParLigne => const [0.8, 1.3, 1.8][vitesse.clamp(0, 2)];

  bool get configuree => type != 'aucune' && adresse.isNotEmpty;

  ImprimanteConfig avec({
    int? largeurMm,
    bool? auto,
    int? vitesse,
    int? mode,
    int? intensite,
    int? noirceur,
  }) => ImprimanteConfig(
    type: type,
    nom: nom,
    adresse: adresse,
    largeurMm: largeurMm ?? this.largeurMm,
    auto: auto ?? this.auto,
    vitesse: vitesse ?? this.vitesse,
    mode: mode ?? this.mode,
    protocole: protocole,
    intensite: intensite ?? this.intensite,
    noirceur: noirceur ?? this.noirceur,
  );

  /// Même réglages (papier, cadence, mode…) pour une autre imprimante.
  ImprimanteConfig pour({
    required String type,
    required String nom,
    required String adresse,
    String protocole = '',
  }) => ImprimanteConfig(
    type: type,
    nom: nom,
    adresse: adresse,
    largeurMm: largeurMm,
    auto: auto,
    vitesse: vitesse,
    mode: mode,
    protocole: protocole,
    intensite: intensite,
    noirceur: noirceur,
  );

  Map<String, dynamic> toJson() => {
    'type': type,
    'nom': nom,
    'adresse': adresse,
    'largeur': largeurMm,
    'auto': auto,
    'debit': vitesse,
    'format': mode,
    'protocole': protocole,
    'intensite': intensite,
    'noirceur': noirceur,
  };

  factory ImprimanteConfig.fromJson(Map<String, dynamic> j) => ImprimanteConfig(
    type: j['type'] as String? ?? 'aucune',
    nom: j['nom'] as String? ?? '',
    adresse: j['adresse'] as String? ?? '',
    largeurMm: (j['largeur'] as num?)?.toInt() ?? 58,
    auto: j['auto'] as bool? ?? true,
    vitesse: (j['debit'] as num?)?.toInt() ?? 1,
    mode: (j['format'] as num?)?.toInt() ?? 2,
    protocole: j['protocole'] as String? ?? '',
    intensite: (j['intensite'] as num?)?.toInt() ?? 80,
    noirceur: ((j['noirceur'] as num?)?.toInt() ?? 2).clamp(0, 2),
  );
}

/// Convertit une page rendue (RGBA, souvent à fond TRANSPARENT) en image noir et blanc pure pour l'imprimante.
/// Les pixels transparents sont posés sur du blanc : sans cela, ils étaient lus comme du noir et toute la
/// feuille sortait noire.
img.Image versNoirEtBlanc(img.Image source, {int seuil = 165}) {
  final sortie = img.Image(
    width: source.width,
    height: source.height,
    numChannels: 3,
  );
  img.fill(sortie, color: img.ColorRgb8(255, 255, 255));
  final noir = img.ColorRgb8(0, 0, 0);
  for (final p in source) {
    final max = p.maxChannelValue;
    final a = source.hasAlpha ? p.a / max : 1.0;
    final lum =
        (0.299 * p.r + 0.587 * p.g + 0.114 * p.b) / max; // 0 noir … 1 blanc
    final v = lum * a + (1 - a); // pose sur fond blanc
    if (v * 255 < seuil) sortie.setPixel(p.x, p.y, noir);
  }
  return sortie;
}

/// Logo en noir et blanc « tramé » (Floyd–Steinberg) : les couleurs et les gris deviennent des points plus ou
/// moins serrés au lieu de grandes taches noires.
img.Image logoTrame(img.Image source) {
  final w = source.width, h = source.height;
  final gris = List<double>.filled(w * h, 255);
  for (final p in source) {
    final max = p.maxChannelValue;
    final a = source.hasAlpha ? p.a / max : 1.0;
    final lum = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b) / max;
    final v = (lum * a + (1 - a)) * 255; // pose sur fond blanc
    // Le presque blanc devient blanc (pas de points parasites sur le fond).
    gris[p.y * w + p.x] = v > 232 ? 255 : v;
  }
  final sortie = img.Image(width: w, height: h, numChannels: 3);
  img.fill(sortie, color: img.ColorRgb8(255, 255, 255));
  final noir = img.ColorRgb8(0, 0, 0);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      final ancien = gris[i];
      final nouveau = ancien < 128 ? 0.0 : 255.0;
      if (nouveau == 0) sortie.setPixel(x, y, noir);
      final e = ancien - nouveau;
      if (x + 1 < w) gris[i + 1] += e * 7 / 16;
      if (y + 1 < h) {
        if (x > 0) gris[i + w - 1] += e * 3 / 16;
        gris[i + w] += e * 5 / 16;
        if (x + 1 < w) gris[i + w + 1] += e * 1 / 16;
      }
    }
  }
  return sortie;
}

/// Prépare le logo de l'entreprise (image `data:`) pour l'imprimante : noir et blanc, centré, large mais pas trop haut.
img.Image? logoVersImage(String? dataUrl, int points, int seuil) {
  if (dataUrl == null || !dataUrl.contains(',')) return null;
  try {
    final source = img.decodeImage(base64Decode(dataUrl.split(',').last));
    if (source == null) return null;
    // Largeur : 90 % du papier ; hauteur : au plus 75 % de la largeur du papier (plus de détail pour un logo rond).
    var largeur = (points * .9).round();
    if (largeur / source.width * source.height > points * .75) {
      largeur = (points * .75 / source.height * source.width).round();
    }
    // La bibliothèque ESC/POS échoue (« Cannot add to a fixed-length list ») si la largeur n'est pas un multiple de 8.
    largeur = (largeur ~/ 8) * 8;
    if (largeur < 16) largeur = 16;
    final reduit = img.copyResize(
      source,
      width: largeur,
      interpolation: img.Interpolation.average,
    );
    return logoTrame(reduit);
  } catch (_) {
    return null;
  }
}

class Imprimante {
  static String _cle(RoleImprimante r) => 'tchi_imprimante_${r.code}';

  /// Réglage propre à l'appareil (pas à l'utilisateur) : les imprimantes restent branchées au même téléphone.
  static Future<ImprimanteConfig> lire(RoleImprimante role) async {
    try {
      final p = await SharedPreferences.getInstance();
      // Ancienne version : une seule imprimante, reprise comme imprimante « clients ».
      final raw =
          p.getString(_cle(role)) ??
          (role == RoleImprimante.client
              ? p.getString('tchi_imprimante')
              : null);
      if (raw == null) return const ImprimanteConfig();
      return ImprimanteConfig.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return const ImprimanteConfig();
    }
  }

  static Future<void> enregistrer(
    RoleImprimante role,
    ImprimanteConfig c,
  ) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_cle(role), jsonEncode(c.toJson()));
  }

  static bool get bluetoothPossible =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool get systemePossible =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);

  /// Imprimantes Bluetooth déjà appairées dans les réglages du téléphone.
  static Future<List<BluetoothInfo>> appareilsBluetooth() async {
    if (!bluetoothPossible) return [];
    if (!await PrintBluetoothThermal.isPermissionBluetoothGranted) {
      // la demande d'autorisation s'affiche lors du premier accès
      await PrintBluetoothThermal.pairedBluetooths;
      if (!await PrintBluetoothThermal.isPermissionBluetoothGranted) {
        throw 'Autorisez l\'accès au Bluetooth pour Tchi dans les réglages du téléphone.';
      }
    }
    if (!await PrintBluetoothThermal.bluetoothEnabled) {
      throw 'Activez le Bluetooth du téléphone.';
    }
    return PrintBluetoothThermal.pairedBluetooths;
  }

  /// Vérifie que l'imprimante Bluetooth réglée pour ce rôle répond (allumée, à portée). Renvoie un message d'état.
  static Future<String> verifierConnexion(RoleImprimante role) async {
    final c = await lire(role);
    if (!c.configuree || (c.type != 'bluetooth' && c.type != 'ble')) {
      throw 'Aucune imprimante Bluetooth n\'est réglée.';
    }
    if (c.type == 'ble') {
      final p = await ImprimanteBle.connecter(c.adresse);
      if (p == 'chat')
        return 'Imprimante connectée · ${(await ImprimanteBle.statut()).resume}';
      return 'Imprimante connectée';
    }
    await _connecter(c);
    return 'Imprimante connectée';
  }

  /// Imprimantes installées sur l'ordinateur.
  static Future<List<Printer>> imprimantesSysteme() async =>
      systemePossible ? await Printing.listPrinters() : <Printer>[];

  static PdfPageFormat _format(ImprimanteConfig c) =>
      PdfPageFormat(c.largeurMm * PdfPageFormat.mm, double.infinity);

  /// Imprime directement sur l'imprimante réglée pour ce rôle, sans fenêtre d'impression.
  /// Renvoie `false` si aucune imprimante n'est réglée (l'appelant ouvre alors la fenêtre classique).
  static Future<bool> imprimerDirect(
    RoleImprimante role,
    String nom,
    Future<Uint8List> Function(PdfPageFormat format) pdf, {
    List<int> Function(Generator g, int colonnes)? texte,
    String? logo,
  }) async {
    final c = await lire(role);
    if (!c.configuree) return false;
    if (c.type == 'systeme' && systemePossible) {
      final ok = await Printing.directPrintPdf(
        printer: Printer(url: c.adresse, name: c.nom),
        name: nom,
        format: _format(c),
        onLayout: pdf,
      );
      if (!ok) throw 'L\'impression sur « ${c.nom} » a échoué.';
      return true;
    }
    if (c.type == 'ble' && bluetoothPossible) {
      await _imprimerBle(c, pdf, texte, logo);
      return true;
    }
    if (c.type == 'bluetooth' && bluetoothPossible) {
      if (c.mode == 2 && texte != null) {
        await _imprimerTexte(c, texte, logo: logo);
      } else {
        await _imprimerBluetooth(c, await pdf(_format(c)));
      }
      return true;
    }
    return false;
  }

  /// Adresse de l'imprimante Bluetooth actuellement connectée (le téléphone n'en tient qu'une à la fois).
  static String? _macConnectee;

  static Future<void> _connecter(ImprimanteConfig c) async {
    if (_macConnectee == c.adresse &&
        await PrintBluetoothThermal.connectionStatus)
      return;
    // Autre imprimante (ou liaison perdue) : on ferme la liaison actuelle avant d'ouvrir la bonne.
    try {
      await PrintBluetoothThermal.disconnect;
    } catch (_) {}
    _macConnectee = null;
    final ok = await PrintBluetoothThermal.connect(
      macPrinterAddress: c.adresse,
    );
    if (!ok) {
      throw 'Impossible de se connecter à « ${c.nom} ». Vérifiez qu\'elle est allumée, appairée et à portée.';
    }
    _macConnectee = c.adresse;
  }

  /// Mode texte : l'imprimante imprime elle-même texte et QR code (très peu de données à envoyer).
  static Future<void> _imprimerTexte(
    ImprimanteConfig c,
    List<int> Function(Generator g, int colonnes) texte, {
    Future<void> Function(List<int> octets)? ecrire,
    String? logo,
  }) async {
    final gen = Generator(
      c.largeurMm >= 80 ? PaperSize.mm80 : PaperSize.mm58,
      await CapabilityProfile.load(),
    );
    final points = c.largeurMm >= 80 ? 576 : 384;
    final image = logoVersImage(logo, points, c.seuil);
    final entete = <int>[...gen.reset(), ...c.commandesNoirceur];
    // Logo découpé en blocs de 96 lignes ; CHAQUE bloc est une commande raster envoyée d'un
    // seul tenant, PUIS on laisse à l'imprimante le temps de l'imprimer (comme pour un ticket
    // image complet). Sans cette pause proportionnelle, la tête saute des lignes : logo coupé
    // ou rempli de bandes blanches.
    final blocsLogo = <({List<int> octets, int lignes})>[];
    if (image != null) {
      for (var y = 0; y < image.height; y += 96) {
        final h = (y + 96 > image.height) ? image.height - y : 96;
        blocsLogo.add((
          octets: gen.imageRaster(
            img.copyCrop(image, x: 0, y: y, width: image.width, height: h),
            align: PosAlign.center,
          ),
          lignes: h,
        ));
      }
    }
    final corps = texte(gen, c.largeurMm >= 80 ? 48 : 32);
    // Temps pour imprimer n lignes d'image (au moins 60 ms par bloc).
    Duration pauseLignes(int n) =>
        Duration(milliseconds: (n * c.msParLigne).round().clamp(60, 4000));

    if (ecrire != null) {
      await ecrire(entete);
      for (final b in blocsLogo) {
        await ecrire(b.octets);
        await Future<void>.delayed(pauseLignes(b.lignes));
      }
      await ecrire(corps);
      return;
    }
    await _connecter(c);
    Future<void> envoyer(List<int> o) async {
      final ok = await PrintBluetoothThermal.writeBytes(o);
      if (!ok) {
        _macConnectee = null;
        throw 'L\'envoi à l\'imprimante a échoué. Réessayez.';
      }
    }
    // En-tête puis logo : chaque bloc d'un seul coup, suivi d'une pause le temps de l'impression.
    await envoyer(entete);
    for (final b in blocsLogo) {
      await envoyer(b.octets);
      await Future<void>.delayed(pauseLignes(b.lignes));
    }
    // Texte : petits envois de 512 octets (commandes texte, insensibles à la découpe).
    const bloc = 512;
    for (var i = 0; i < corps.length; i += bloc) {
      final fin = (i + bloc > corps.length) ? corps.length : i + bloc;
      await envoyer(corps.sublist(i, fin));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Rend la première page du PDF en image noir et blanc pure, redimensionnée à [points] de large.
  static Future<img.Image> pageVersImage(
    Uint8List pdf,
    int points, {
    int seuil = 165,
  }) async {
    img.Image? page;
    await for (final r in Printing.raster(pdf, pages: [0], dpi: 300)) {
      page = img.decodePng(await r.toPng());
      break;
    }
    if (page == null)
      throw 'Le document n\'a pas pu être préparé pour l\'impression.';
    return versNoirEtBlanc(
      img.copyResize(
        page,
        width: points,
        interpolation: img.Interpolation.average,
      ),
      seuil: seuil,
    );
  }

  /// Impression par Bluetooth basse consommation (connexion directe, sans passer par les réglages du téléphone).
  static Future<void> _imprimerBle(
    ImprimanteConfig c,
    Future<Uint8List> Function(PdfPageFormat format) pdf,
    List<int> Function(Generator g, int colonnes)? texte,
    String? logo,
  ) async {
    final protocole = await ImprimanteBle.connecter(c.adresse);
    // Pause entre deux envois selon la cadence choisie (rapide / normale / lente).
    final pause = const [0, 6, 14][c.vitesse.clamp(0, 2)];
    if (protocole == 'chat') {
      final image = await pageVersImage(
        await pdf(_format(c)),
        ImprimanteBle.pointsParLigne,
        seuil: c.seuil,
      );
      await ImprimanteBle.imprimerChat(
        image,
        intensite: c.intensiteChat,
        pauseMs: pause,
      );
      return;
    }
    Future<void> ecrire(List<int> o) =>
        ImprimanteBle.ecrire(o, pauseMs: pause * 2);
    if (c.mode == 2 && texte != null) {
      await _imprimerTexte(c, texte, ecrire: ecrire, logo: logo);
    } else {
      await _imprimerBluetooth(c, await pdf(_format(c)), ecrire: ecrire);
    }
  }

  /// Transforme la page PDF en image puis l'envoie en ESC/POS (le texte accentué s'imprime ainsi sans souci de police).
  static Future<void> _imprimerBluetooth(
    ImprimanteConfig c,
    Uint8List pdf, {
    Future<void> Function(List<int> octets)? ecrire,
  }) async {
    final points = c.largeurMm >= 80 ? 576 : 384;
    final image = await pageVersImage(pdf, points, seuil: c.seuil);

    final gen = Generator(
      c.largeurMm >= 80 ? PaperSize.mm80 : PaperSize.mm58,
      await CapabilityProfile.load(),
    );

    if (ecrire == null) await _connecter(c);
    Future<void> envoyer(List<int> octets) async {
      if (ecrire != null) return ecrire(octets);
      final ok = await PrintBluetoothThermal.writeBytes(octets);
      if (!ok) {
        _macConnectee = null;
        throw 'L\'envoi à l\'imprimante a échoué. Réessayez.';
      }
    }

    await envoyer([...gen.reset(), ...c.commandesNoirceur]);
    // Mode « colonnes » (ESC *) : lignes de 24 points ; mode « raster » (GS v 0) : blocs de 96 lignes.
    // Chaque commande part d'un seul coup (une commande coupée en morceaux espacés est abandonnée par ces
    // imprimantes), et on regroupe ~96 lignes par envoi puis on attend le temps de les imprimer.
    final colonnes = c.mode == 0;
    final tranche = colonnes ? 24 : 96;
    var groupe = <int>[];
    var lignesGroupe = 0;
    Future<void> vider() async {
      if (groupe.isEmpty) return;
      final debut = DateTime.now();
      await envoyer(groupe);
      final attente =
          (lignesGroupe * c.msParLigne).round() -
          DateTime.now().difference(debut).inMilliseconds;
      if (attente > 0)
        await Future<void>.delayed(Duration(milliseconds: attente));
      groupe = <int>[];
      lignesGroupe = 0;
    }

    for (var y = 0; y < image.height; y += tranche) {
      final h = (y + tranche > image.height) ? image.height - y : tranche;
      final part = img.copyCrop(
        image,
        x: 0,
        y: y,
        width: image.width,
        height: h,
      );
      groupe.addAll(
        colonnes
            ? gen.image(part, align: PosAlign.left)
            : gen.imageRaster(part, align: PosAlign.left),
      );
      lignesGroupe += h;
      if (lignesGroupe >= 96) await vider();
    }
    await vider();
    await envoyer(gen.feed(4));
  }
}
