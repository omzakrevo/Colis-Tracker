'use strict';
// Tchi — billetterie en ligne. Chaque compagnie a un lien public ; le client choisit
// gare départ → arrivée → départ, paie par SAS Pay, et reçoit son billet (QR) à télécharger.
// Aucune donnée directe en base : tout passe par des fonctions SQL (SECURITY DEFINER).
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { Pool } = require('pg');
const QRCode = require('qrcode');

const PORT = Number(process.env.PORT || 8091);
const SITE = (process.env.SITE || 'billet.omzakrevo.tech').replace(/^https?:\/\//, '').replace(/\/+$/, '');
const db = new Pool({ connectionString: process.env.DATABASE_URL, max: 4, options: '-c timezone=Africa/Ouagadougou' });

class Err extends Error { constructor(status, message) { super(message); this.status = status; } }

// ---------- utilitaires ----------
const compteurs = new Map();
function limiter(cle, max, fenetreMs) {
  const t = Date.now(); const e = compteurs.get(cle);
  if (!e || t - e.t > fenetreMs) { compteurs.set(cle, { t, n: 1 }); return; }
  if (++e.n > max) throw new Err(429, 'Trop de demandes. Réessayez dans un instant.');
}
setInterval(() => { const t = Date.now(); for (const [k, v] of compteurs) if (t - v.t > 3600e3) compteurs.delete(k); }, 600e3).unref();

async function corps(req, max = 16 * 1024) {
  const m = []; let n = 0;
  for await (const c of req) { n += c.length; if (n > max) throw new Err(413, 'Requête trop volumineuse.'); m.push(c); }
  if (!n) return {};
  try { return JSON.parse(Buffer.concat(m).toString('utf8')); } catch { throw new Err(400, 'Requête invalide.'); }
}
function json(res, status, data) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
  res.end(JSON.stringify(data));
}
function html(res, status, s) {
  res.writeHead(status, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
  res.end(s);
}
const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const fcfa = (n) => new Intl.NumberFormat('fr-FR').format(Math.round(Number(n) || 0)) + ' F';

async function rpc(fn, args) {
  const ph = args.map((_, i) => `$${i + 1}`).join(', ');
  const { rows: [r] } = await db.query(`select public.${fn}(${ph}) as v`, args);
  return r ? r.v : null;
}

// ---------- SAS Pay ----------
const SASPAY = { cle: process.env.SASPAY_API_KEY || '', webhook: process.env.WEBHOOK_SECRET_SAS_PAY || '' };
SASPAY.base = SASPAY.cle.startsWith('sk_live_') ? 'https://api.saspay.me/api/v1' : 'https://sandbox-api.saspay.me/api/v1';
async function sasPay(methode, chemin, corpsJson) {
  if (!SASPAY.cle) throw new Err(503, 'Le paiement en ligne n\'est pas encore configuré.');
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), 20000);
  try {
    const r = await fetch(SASPAY.base + chemin, {
      method: methode, signal: ctl.signal,
      headers: { authorization: `Bearer ${SASPAY.cle}`, 'content-type': 'application/json', accept: 'application/json' },
      body: corpsJson ? JSON.stringify(corpsJson) : undefined,
    });
    const d = await r.json().catch(() => ({}));
    if (!r.ok || d.success === false) {
      console.error('SAS Pay', r.status, JSON.stringify(d.error || d).slice(0, 300));
      throw new Err(502, 'Le service de paiement ne répond pas. Réessayez dans un instant.');
    }
    return d.data ?? d;
  } catch (e) {
    if (e instanceof Err) throw e;
    throw new Err(502, 'Le service de paiement est injoignable. Réessayez dans un instant.');
  } finally { clearTimeout(t); }
}

// Revérifie un paiement en attente auprès de SAS Pay et confirme le billet si payé.
async function verifier(ref, sessionId) {
  if (!sessionId) return 'en_attente';
  const s = await sasPay('GET', `/checkout-sessions/${encodeURIComponent(sessionId)}/status/`);
  const st = String(s.status || '').toUpperCase();
  const tx = String(s.transaction_status || '').toUpperCase();
  if (st === 'PAID' || tx === 'SUCCESS') {
    const r = await rpc('billet_confirmer', [ref, `session ${st}, transaction ${tx}`]);
    return r && r.ok ? 'paye' : (r && r.statut) || 'en_attente';
  }
  if (['EXPIRED', 'CANCELLED', 'FAILED'].includes(st) || ['FAILED', 'CANCELLED'].includes(tx)) {
    await rpc('billet_echec', [ref, `session ${st}, transaction ${tx}`]);
    return 'echec';
  }
  return 'en_attente';
}
async function relancer() {
  const { rows } = await db.query('select * from public.billet_en_attente()');
  for (const p of rows) { try { await verifier(p.ref, p.session_id); } catch (_) { /* on réessaiera */ } }
}

// ---------- pages ----------
const BILLET_HTML = fs.readFileSync(path.join(__dirname, 'public', 'billet.html'), 'utf8');
function servirPage(res, token) {
  html(res, 200, BILLET_HTML.replace('%%TOKEN%%', String(token || '').replace(/[^a-z0-9-]/g, '')));
}

function pageTicket(ref, etat, qrSvg) {
  const paye = etat && etat.statut === 'paye' && etat.numero;
  const corps = paye ? `
      <div class="badge ok">✓ Billet payé</div>
      <div class="qr">${qrSvg}</div>
      <div class="num">${esc(etat.numero)}</div>
      <div class="lignes">
        <div><span>Compagnie</span><b>${esc(etat.compagnie)}</b></div>
        <div><span>Passager</span><b>${esc(etat.nom)}</b></div>
        <div><span>Trajet</span><b>${esc(etat.depart)} → ${esc(etat.arrivee)}</b></div>
        <div><span>Date</span><b>${esc(etat.date)}${etat.heure ? ' · ' + esc(etat.heure) : ''}</b></div>
        ${etat.siege ? `<div><span>Place</span><b>N° ${esc(etat.siege)}</b></div>` : ''}
        <div><span>Prix</span><b>${esc(fcfa(etat.prix))}</b></div>
      </div>
      <button class="btn" onclick="window.print()">Télécharger / Imprimer</button>
      <p class="aide">Présentez ce QR code à la gare — il sera scanné à l'embarquement.</p>`
    : etat && etat.statut === 'complet' ? `
      <div class="badge warn">Départ complet</div>
      <p class="aide">Toutes les places de ce départ sont parties. Vous allez être remboursé(e). Contactez la compagnie si besoin.</p>`
    : etat && etat.statut === 'echec' ? `
      <div class="badge warn">Paiement non abouti</div>
      <p class="aide">Le paiement n'a pas été confirmé. Aucun montant n'a été débité, ou il vous sera remboursé.</p>`
    : `
      <div class="badge" id="attente">⏳ Confirmation du paiement…</div>
      <p class="aide">Patientez quelques secondes. La page se met à jour automatiquement.</p>
      <script>setTimeout(function(){ location.reload(); }, 4000);</script>`;
  return `<!doctype html><html lang="fr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="theme-color" content="#1e3a8a">
<title>Mon billet — ${esc((etat && etat.compagnie) || 'Billet')}</title>
<style>
  :root{--c1:#1e3a8a;--c2:#facc15;--ok:#15803d;--warn:#b91c1c;--att:#b45309;--bg:#f4f6fb;--card:#fff;--tx:#0f172a;--gris:#64748b;--bord:#e2e8f0}
  *{box-sizing:border-box}body{margin:0;font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:var(--bg);color:var(--tx);padding:16px}
  .carte{max-width:420px;margin:22px auto;background:var(--card);border-radius:20px;box-shadow:0 1px 2px rgba(15,23,42,.06),0 10px 30px rgba(15,23,42,.08);padding:0 24px 24px;text-align:center;overflow:hidden;position:relative}
  .carte::before{content:"";position:absolute;left:0;right:0;top:0;height:5px;background:linear-gradient(90deg,#14b53a 0 33.3%,#fcd116 33.3% 66.6%,#ce1126 66.6%)}
  .carte>*{padding-top:0}.carte .badge{margin-top:24px}
  .badge{display:inline-block;padding:8px 16px;border-radius:999px;font-weight:700;margin-bottom:16px;background:#eef2ff;color:var(--c1)}
  .badge.ok{background:#dcfce7;color:var(--ok)}
  .badge.warn{background:#fef3c7;color:var(--att)}
  .qr{margin:8px auto 4px;width:220px;height:220px;padding:10px;border:1.5px solid var(--bord);border-radius:16px}.qr svg{width:100%;height:100%}
  .num{font-weight:800;letter-spacing:1px;font-size:18px;margin:4px 0 16px;color:var(--c1)}
  .lignes{text-align:left;border-top:1px dashed #d9e1ec;padding-top:14px}
  .lignes>div{display:flex;justify-content:space-between;padding:7px 0;border-bottom:1px solid #f1f4f9}
  .lignes span{color:var(--gris)}.lignes b{text-align:right}
  .btn{margin-top:20px;width:100%;padding:14px;border:0;border-radius:14px;background:var(--c2);color:#111;font-size:16px;font-weight:800}
  .aide{color:var(--gris);font-size:13px;margin-top:14px}
  @media print{body{background:#fff}.carte{box-shadow:none}.btn{display:none}}
</style></head><body><div class="carte">${corps}</div></body></html>`;
}

// ---------- serveur ----------
const serveur = http.createServer(async (req, res) => {
  req.ip = String(req.headers['x-forwarded-for'] || req.socket.remoteAddress || '').split(',')[0].trim();
  const u = new URL(req.url, 'http://x');
  const chemin = decodeURIComponent(u.pathname);
  try {
    // Santé
    if (chemin === '/sante' || chemin === '/api/sante') { return json(res, 200, { ok: true, paiement: !!SASPAY.cle }); }

    // Webhook SAS Pay
    if (chemin === '/api/webhook' && req.method === 'POST') {
      const m = []; let n = 0;
      for await (const c of req) { n += c.length; if (n > 100000) throw new Err(413, 'Trop volumineux.'); m.push(c); }
      const brut = Buffer.concat(m).toString('utf8');
      const sig = String(req.headers['x-webhook-signature'] || '').toLowerCase();
      const ts = String(req.headers['x-webhook-timestamp'] || '');
      if (!SASPAY.webhook || !sig || !/^\d{9,12}$/.test(ts) || Math.abs(Date.now() / 1000 - Number(ts)) > 300) throw new Err(401, 'Signature absente.');
      const att = crypto.createHmac('sha256', SASPAY.webhook).update(`${ts}.${brut}`).digest('hex');
      if (att.length !== sig.length || !crypto.timingSafeEqual(Buffer.from(att), Buffer.from(sig))) throw new Err(401, 'Signature invalide.');
      relancer().catch(() => {});
      return json(res, 200, { recu: true });
    }

    // API : offre d'une compagnie
    let mm;
    if ((mm = chemin.match(/^\/api\/([a-z0-9-]{3,60})\/offre$/)) && req.method === 'GET') {
      limiter(`offre:${req.ip}`, 120, 600e3);
      const o = await rpc('billet_offre', [mm[1]]);
      if (!o) throw new Err(404, 'Compagnie introuvable ou vente en ligne indisponible.');
      return json(res, 200, o);
    }
    // API : disponibilité d'un départ
    if ((mm = chemin.match(/^\/api\/([a-z0-9-]{3,60})\/dispo$/)) && req.method === 'GET') {
      limiter(`dispo:${req.ip}`, 240, 600e3);
      const q = u.searchParams;
      const d = await rpc('billet_dispo', [mm[1], Number(q.get('depart')), Number(q.get('arrivee')), q.get('date'), q.get('heure') || '']);
      return json(res, 200, { restantes: Number(d) || 0 });
    }
    // API : lancer un paiement
    if ((mm = chemin.match(/^\/api\/([a-z0-9-]{3,60})\/payer$/)) && req.method === 'POST') {
      limiter(`payer:${req.ip}`, 20, 600e3);
      const b = await corps(req);
      const p = await rpc('billet_payer', [mm[1], Number(b.depart), Number(b.arrivee), b.date, b.heure || '', b.nom, b.tel]);
      const montant = Number(p.montant);
      const s = await sasPay('POST', '/checkout-sessions/', {
        amount: montant.toFixed(2), currency: 'XOF', country: 'BF',
        description: `${p.compagnie} — billet de car`,
        customer_name: String(b.nom).slice(0, 60),
        customer_email: `billet@${SITE}`,
        customer_phone: '+' + String(b.tel).replace(/[^0-9]/g, '').replace(/^0+/, '').replace(/^(\d{8})$/, '226$1'),
        return_url: `https://${SITE}/paye?ref=${p.ref}`,
        metadata: { ref: p.ref },
      });
      await rpc('billet_session', [p.ref, String(s.id)]);
      return json(res, 200, { url: s.checkout_url });
    }
    // API : état d'un billet (la page de billet interroge)
    if ((mm = chemin.match(/^\/api\/billet\/([0-9a-f-]{36})$/)) && req.method === 'GET') {
      limiter(`etat:${req.ip}`, 240, 600e3);
      const { rows } = await db.query('select * from public.billet_en_attente() where ref = $1', [mm[1]]);
      if (rows[0]) { try { await verifier(rows[0].ref, rows[0].session_id); } catch (_) {} }
      const e = await rpc('billet_etat', [mm[1]]);
      if (!e) throw new Err(404, 'Billet introuvable.');
      return json(res, 200, e);
    }

    // Retour de paiement : on confirme puis on redirige vers le billet
    if ((mm = chemin.match(/^\/paye$/)) && req.method === 'GET') {
      const ref = u.searchParams.get('ref') || '';
      if (/^[0-9a-f-]{36}$/.test(ref)) {
        const { rows } = await db.query('select * from public.billet_en_attente() where ref = $1', [ref]);
        if (rows[0]) { try { await verifier(rows[0].ref, rows[0].session_id); } catch (_) {} }
        res.writeHead(302, { location: `/t/${ref}` }); return res.end();
      }
      throw new Err(400, 'Référence manquante.');
    }
    // Page de billet
    if ((mm = chemin.match(/^\/t\/([0-9a-f-]{36})$/)) && req.method === 'GET') {
      const ref = mm[1];
      const e = await rpc('billet_etat', [ref]);
      if (!e) throw new Err(404, 'Billet introuvable.');
      let qr = '';
      if (e.statut === 'paye' && e.numero) qr = await QRCode.toString(e.numero, { type: 'svg', margin: 1, errorCorrectionLevel: 'M' });
      return html(res, 200, pageTicket(ref, e, qr));
    }

    // Page publique via le chemin : billet.omzakrevo.tech/<compagnie>
    if ((mm = chemin.match(/^\/([a-z0-9-]{3,60})$/)) && req.method === 'GET') {
      return servirPage(res, mm[1]);
    }
    // Page publique via le sous-domaine : <compagnie>.omzakrevo.tech
    if (chemin === '/' && req.method === 'GET') {
      const hote = String(req.headers.host || '').split(':')[0].toLowerCase();
      const sd = hote.match(/^([a-z0-9-]{3,30})\.omzakrevo\.tech$/);
      if (sd && sd[1] !== 'billet') {
        const token = await rpc('billet_token_sous_domaine', [sd[1]]);
        if (token) return servirPage(res, token);
      }
      return html(res, 200, '<!doctype html><meta charset=utf-8><body style="font-family:system-ui;padding:40px;text-align:center"><h2>Billetterie Tchi</h2><p>Accédez à la billetterie via le lien de votre compagnie.</p></body>');
    }
    throw new Err(404, 'Adresse inconnue.');
  } catch (e) {
    if (!(e instanceof Err)) console.error(e);
    if (res.headersSent) { res.end(); return; }
    json(res, e.status || 500, { erreur: e instanceof Err ? e.message : 'Erreur du serveur. Réessayez.' });
  }
});
serveur.requestTimeout = 60e3;

// Filet de sécurité : revérifie les paiements en attente toutes les 2 min.
setInterval(() => relancer().catch(() => {}), 120e3).unref();

serveur.listen(PORT, () => console.log(`Tchi billetterie sur le port ${PORT}`));
