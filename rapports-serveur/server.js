// Serveur de rapports Tchi : rapport de fin de journée en PDF (par gare et par heure de départ).
//  - GET /r/<jeton>  : le PDF (lien envoyé dans le SMS du soir) ;
//  - toutes les minutes : envoi des rapports en attente par e-mail (si SMTP configuré) et WhatsApp (si configuré).
import http from 'node:http';
import pg from 'pg';
import PDFDocument from 'pdfkit';
import nodemailer from 'nodemailer';

const PORT = Number(process.env.PORT || 3000);
const db = new pg.Pool({ connectionString: process.env.DATABASE_URL, max: 3 });
const smtp = process.env.SMTP_HOST && process.env.SMTP_USER && process.env.SMTP_PASS
  ? nodemailer.createTransport({
    host: process.env.SMTP_HOST,
    port: Number(process.env.SMTP_PORT || 465),
    secure: Number(process.env.SMTP_PORT || 465) === 465,
    auth: { user: process.env.SMTP_USER, pass: process.env.SMTP_PASS },
  })
  : null;
const URL_BASE = (process.env.RAPPORT_URL || 'https://rapports.omzakrevo.tech').replace(/\/+$/, '');

const ORANGE = '#F26522', VERT = '#0F3D3E', GRIS = '#6B7280', CLAIR = '#F3F4F6', ROUGE = '#DC2626';
const f = (n) => Math.round(Number(n) || 0).toLocaleString('fr-FR').replace(/ | /g, ' ');
const jourFr = (d) => new Date(`${String(d).slice(0, 10)}T12:00:00Z`).toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' });

/** Fabrique le PDF du rapport (Buffer). */
export function pdfRapport(r) {
  return new Promise((ok, ko) => {
    const doc = new PDFDocument({ size: 'A4', margin: 40, font: new URL('./fonts/Poppins-Regular.ttf', import.meta.url).pathname, bufferPages: true, info: { Title: `Rapport ${r.jour}` } });
    doc.registerFont('R', new URL('./fonts/Poppins-Regular.ttf', import.meta.url).pathname);
    doc.registerFont('B', new URL('./fonts/Poppins-SemiBold.ttf', import.meta.url).pathname);
    doc.registerFont('I', new URL('./fonts/Poppins-Italic.ttf', import.meta.url).pathname);
    const morceaux = [];
    doc.on('data', (c) => morceaux.push(c)); doc.on('end', () => ok(Buffer.concat(morceaux))); doc.on('error', ko);
    const L = doc.page.width - 80;
    const basDePage = (h) => { if (doc.y + h > doc.page.height - 60) doc.addPage(); };

    // En-tête
    doc.rect(0, 0, doc.page.width, 92).fill(VERT);
    doc.fillColor('#fff').font('B').fontSize(20).text(r.entreprise || 'Rapport', 40, 26, { width: L });
    doc.font('R').fontSize(11).fillColor('#FFD9C2').text(`Rapport de fin de journée — ${jourFr(r.jour)}`, 40, 54);
    doc.y = 112;

    // Chiffres clés
    const cles = [
      ['Encaissé ce jour', `${f(r.total_encaisse)} F`],
      ['Billets (départs du jour)', `${f(r.total_billets)} F`],
      ['Colis envoyés', `${f(r.total_colis)} F`],
      ['Encaissé hier', `${f(r.hier_encaisse)} F`],
    ];
    const w = (L - 30) / 4;
    cles.forEach(([t, v], i) => {
      const x = 40 + i * (w + 10);
      doc.roundedRect(x, 112, w, 56, 8).fill(i === 0 ? ORANGE : CLAIR);
      doc.fillColor(i === 0 ? '#fff' : GRIS).font('R').fontSize(8).text(t, x + 10, 122, { width: w - 20 });
      doc.fillColor(i === 0 ? '#fff' : VERT).font('B').fontSize(13).text(v, x + 10, 140, { width: w - 20 });
    });
    doc.y = 190;

    if (!r.gares?.length) doc.fillColor(GRIS).font('R').fontSize(12).text('Aucune activité ce jour.', 40);

    const cols = [{ t: 'Départ', w: 80 }, { t: 'Destinations', w: L - 80 - 70 - 70 - 90 }, { t: 'Passagers', w: 70, d: 1 }, { t: 'Montés', w: 70, d: 1 }, { t: 'Montant', w: 90, d: 1 }];
    const ligne = (vals, opts = {}) => {
      basDePage(22);
      const y = doc.y;
      if (opts.fond) doc.rect(40, y - 3, L, 20).fill(opts.fond);
      let x = 40;
      cols.forEach((c, i) => {
        doc.fillColor(opts.couleur || '#111').font(opts.gras ? 'B' : 'R').fontSize(9.5)
          .text(String(vals[i] ?? ''), x + 6, y, { width: c.w - 12, align: c.d ? 'right' : 'left', lineBreak: false, ellipsis: true });
        x += c.w;
      });
      doc.y = y + 20;
    };

    for (const g of r.gares || []) {
      basDePage(90);
      doc.moveDown(0.4);
      doc.fillColor(VERT).font('B').fontSize(14).text(g.nom, 40);
      doc.moveTo(40, doc.y + 2).lineTo(40 + L, doc.y + 2).strokeColor(ORANGE).lineWidth(1.5).stroke();
      doc.moveDown(0.6);

      if (g.departs?.length) {
        ligne(cols.map((c) => c.t), { gras: true, fond: CLAIR, couleur: GRIS });
        let tp = 0, tm = 0, tmont = 0;
        for (const d of g.departs) {
          const verif = d.embarques > 0;
          ligne([d.heure, d.destinations || '—', d.billets, verif ? `${d.embarques}` : '—', `${f(d.montant)} F`]);
          tp += d.billets; tm += d.embarques; tmont += Number(d.montant) || 0;
          if (verif && d.absents?.length) {
            basDePage(16);
            doc.fillColor(ROUGE).font('I').fontSize(8.5)
              .text(`Pas montés (${d.absents.length}) : ${d.absents.map((a) => `${a.nom}${a.siege ? ` (pl. ${a.siege})` : ''}${a.telephone ? ` ${a.telephone}` : ''}`).join(' · ')}`, 52, doc.y - 2, { width: L - 24 });
            doc.moveDown(0.5);
          }
        }
        ligne(['Total', '', tp, tm || '—', `${f(tmont)} F`], { gras: true });
      } else {
        doc.fillColor(GRIS).font('R').fontSize(10).text('Aucun billet pour un départ ce jour.', 40);
      }

      basDePage(70);
      doc.moveDown(0.3);
      const y = doc.y;
      const bloc = (x, titre, lignes) => {
        doc.roundedRect(x, y, L / 2 - 6, 66, 6).fill(CLAIR);
        doc.fillColor(VERT).font('B').fontSize(9.5).text(titre, x + 10, y + 8);
        doc.fillColor('#111').font('R').fontSize(9);
        lignes.forEach((t, i) => doc.text(t, x + 10, y + 24 + i * 12.5, { width: L / 2 - 26 }));
      };
      bloc(40, 'Colis', [
        `Envoyés : ${g.colis_nombre} — ${f(g.colis_montant)} F`,
        `Chargés : ${g.colis_charges}   ·   Non chargés : ${g.colis_attente}`,
        `Reçus dans cette gare : ${g.colis_recus}`,
      ]);
      bloc(40 + L / 2 + 6, 'Caisse du jour', [
        `Encaissé : ${f(g.encaisse)} F`,
        `Espèces : ${f(g.especes)} F`,
        `Orange Money : ${f(g.orange_money)} F`,
      ]);
      doc.y = y + 78;
    }

    const pages = doc.bufferedPageRange();
    for (let i = 0; i < pages.count; i++) {
      doc.switchToPage(i);
      const m = doc.page.margins.bottom; doc.page.margins.bottom = 0;
      doc.fillColor(GRIS).font('R').fontSize(8)
        .text(`Généré le ${new Date(r.genere_le).toLocaleString('fr-FR', { timeZone: 'Africa/Ouagadougou' })} — page ${i + 1}/${pages.count}`, 40, doc.page.height - 30, { width: L, align: 'center' });
      doc.page.margins.bottom = m;
    }
    doc.end();
  });
}

async function rapport(jeton) {
  const { rows } = await db.query('select public.rapport_par_jeton($1) r', [jeton]);
  return rows[0]?.r || null;
}

const serveur = http.createServer(async (req, res) => {
  try {
    const u = new URL(req.url, 'http://x');
    if (u.pathname === '/sante') { res.writeHead(200).end('ok'); return; }
    const m = u.pathname.match(/^\/r\/([0-9a-f]{16})(?:\.pdf)?$/);
    if (!m) { res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' }).end('Introuvable'); return; }
    const r = await rapport(m[1]);
    if (!r) { res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' }).end('Rapport introuvable ou expiré'); return; }
    const pdf = await pdfRapport(r.rapport);
    res.writeHead(200, {
      'content-type': 'application/pdf',
      'content-disposition': `inline; filename="rapport-${r.rapport.jour}.pdf"`,
      'cache-control': 'private, max-age=300',
      'x-robots-tag': 'noindex',
    }).end(pdf);
  } catch (e) {
    console.error(e);
    res.writeHead(500, { 'content-type': 'text/plain; charset=utf-8' }).end('Erreur');
  }
});

// Envoi des rapports en attente (e-mail ; WhatsApp quand un fournisseur sera configuré).
async function tour() {
  const { rows } = await db.query('select * from public.rapports_en_attente()');
  for (const e of rows) {
    const marquer = (canal, statut, info) => db.query('select public.rapport_marquer($1, $2, $3, $4)', [e.id, canal, statut, info ?? null]);
    if (e.email_statut === 'attente') {
      if (!smtp) { await marquer('email', 'non_configure', 'SMTP non configuré'); }
      else {
        try {
          const r = await rapport(e.jeton);
          const pdf = await pdfRapport(r.rapport);
          const dest = e.emails.split(/[\s,;]+/).filter((x) => /.+@.+\..+/.test(x));
          await smtp.sendMail({
            from: `"${e.entreprise} (Tchi)" <${process.env.SMTP_FROM || process.env.SMTP_USER}>`,
            to: dest.join(', '),
            subject: `Rapport du ${jourFr(e.jour)} — ${e.entreprise}`,
            text: `Bonjour,\n\nVoici le rapport de fin de journée du ${jourFr(e.jour)} (par gare et par départ), en pièce jointe.\nLien : ${URL_BASE}/r/${e.jeton}\n\nTchi`,
            attachments: [{ filename: `rapport-${String(e.jour).slice(0, 10)}.pdf`, content: pdf }],
          });
          await marquer('email', 'envoye', `${dest.length} destinataire(s)`);
        } catch (err) { console.error('email', err.message); await marquer('email', 'echec', err.message.slice(0, 300)); }
      }
    }
    if (e.whatsapp_statut === 'attente') await marquer('whatsapp', 'non_configure', 'WhatsApp non configuré');
  }
}
setInterval(() => tour().catch((e) => console.error('tour', e.message)), 60_000);
setTimeout(() => tour().catch((e) => console.error('tour', e.message)), 5_000);

serveur.listen(PORT, () => console.log(`Rapports Tchi sur le port ${PORT} (e-mail ${smtp ? 'actif' : 'non configuré'})`));
