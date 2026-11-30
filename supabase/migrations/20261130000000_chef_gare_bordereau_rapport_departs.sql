-- 1) Le chef de gare vend des billets (départ de SA gare uniquement), comme le guichet.
-- 2) Bordereau d'un départ : passagers (montés / pas encore montés) et colis (chargés / manquants).
-- 3) Rapport du soir présenté par gare et par heure de départ, avec un lien vers le rapport PDF ;
--    file d'envoi pour le serveur de rapports (PDF par e-mail / WhatsApp).

-- ── 1. Chef de gare : billets ─────────────────────────────────────────────
drop policy if exists tickets_insert on public.tickets;
create policy tickets_insert on public.tickets for insert to authenticated with check (
  public.app_role() in ('admin', 'guichet', 'convoyeur', 'chef_gare')
  and (public.app_role() in ('admin', 'convoyeur') or public.app_gare_id() = gare_depart_id));

create or replace function public.annuler_ticket(p_id bigint)
returns void
language plpgsql security definer set search_path = public as $$
declare t public.tickets;
begin
  select * into t from public.tickets where id = p_id and company_id = public.app_company_id();
  if not found then raise exception 'Billet introuvable'; end if;
  if public.app_role() is distinct from 'admin'
     and not (public.app_role() in ('guichet', 'chef_gare') and public.app_gare_id() = t.gare_depart_id) then
    raise exception 'Non autorisé';
  end if;
  update public.tickets set statut = 'annule' where id = p_id;
end $$;

create or replace function public.fidelite_statut(p_telephone text) returns json
language plpgsql stable security definer set search_path = public as $$
declare
  cid bigint := app_company_id();
  actif boolean; seuil integer; n integer;
begin
  if app_role() is null or app_role() not in ('admin', 'guichet', 'convoyeur', 'chef_gare') then raise exception 'Non autorisé'; end if;
  select s.fidelite_actif, s.fidelite_seuil into actif, seuil from public.company_settings s where s.company_id = cid limit 1;
  actif := coalesce(actif, true); seuil := coalesce(seuil, 10);
  if length(public._tel_cle(p_telephone)) < 8 then
    return json_build_object('actif', actif, 'seuil', seuil, 'voyages', 0, 'restant', seuil, 'gratuit', false);
  end if;
  n := public._fidelite_compte(cid, p_telephone);
  return json_build_object('actif', actif, 'seuil', seuil, 'voyages', n,
                           'restant', greatest(seuil - n, 0), 'gratuit', actif and n >= seuil);
end $$;
revoke all on function public.fidelite_statut(text) from public, anon;
grant execute on function public.fidelite_statut(text) to authenticated;

-- ── 2. Bordereau ─────────────────────────────────────────────────────────
-- Gare consultable : administrateur / comptable toutes, les autres seulement la leur.
create or replace function public._gare_autorisee(p_gare bigint) returns bigint
language plpgsql stable security definer set search_path = public as $$
begin
  if app_role() is null or app_role() in ('superadmin') then raise exception 'Non autorisé'; end if;
  if app_role() in ('admin', 'comptable') then
    if p_gare is null or not exists (select 1 from gares where id = p_gare and company_id = app_company_id()) then
      raise exception 'Gare introuvable';
    end if;
    return p_gare;
  end if;
  if app_gare_id() is null then raise exception 'Aucune gare associée à votre compte'; end if;
  return app_gare_id();
end $$;
revoke all on function public._gare_autorisee(bigint) from public, anon, authenticated;

-- Départs d'une gare pour un jour : heures des billets vendus + horaires des trajets.
create or replace function public.departs_jour(p_gare bigint, p_jour date)
returns table (heure text, destinations text, passagers integer, embarques integer)
language plpgsql stable security definer set search_path = public as $$
declare g bigint := public._gare_autorisee(p_gare); cid bigint := app_company_id();
begin
  return query
  with b as (
    select coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') h, t.gare_arrivee_id a, t.nb_verifications v
      from tickets t
     where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour and t.statut <> 'annule'),
  hor as (
    select trim(x) h, tr.gare_arrivee_id a
      from trajets tr, unnest(coalesce(tr.horaires, '{}')) x
     where tr.company_id = cid and tr.gare_depart_id = g and trim(x) <> ''),
  hs as (select h, a from b union select h, a from hor)
  select hs.h,
         string_agg(distinct ga.nom, ', '),
         (select count(*)::int from b where b.h = hs.h),
         (select count(*)::int from b where b.h = hs.h and b.v > 0)
    from hs left join gares ga on ga.id = hs.a
   group by hs.h
   order by (hs.h = 'Sans heure'), hs.h;
end $$;
revoke all on function public.departs_jour(bigint, date) from public, anon;
grant execute on function public.departs_jour(bigint, date) to authenticated;

-- Bordereau d'un départ (gare, jour, heure) : passagers et colis.
-- Colis du car : ceux de la gare vers les destinations de ce départ (ou liés à un billet de ce départ),
-- envoyés ce jour-là ou encore en attente de chargement.
create or replace function public.bordereau(p_gare bigint, p_jour date, p_heure text)
returns json
language plpgsql stable security definer set search_path = public as $$
declare
  g bigint := public._gare_autorisee(p_gare); cid bigint := app_company_id();
  h text := coalesce(nullif(trim(p_heure), ''), 'Sans heure');
  dest bigint[]; nums text[];
begin
  select coalesce(array_agg(distinct a), '{}') into dest from (
    select t.gare_arrivee_id a from tickets t
     where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour and t.statut <> 'annule'
       and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h
    union
    select tr.gare_arrivee_id from trajets tr
     where tr.company_id = cid and tr.gare_depart_id = g and h = any (select trim(x) from unnest(coalesce(tr.horaires, '{}')) x)) s;
  select coalesce(array_agg(t.numero), '{}') into nums from tickets t
   where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour and t.statut <> 'annule'
     and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h;

  return json_build_object(
    'gare', (select nom from gares where id = g),
    'jour', p_jour,
    'heure', h,
    'destinations', (select coalesce(string_agg(nom, ', ' order by nom), '') from gares where id = any (dest)),
    'passagers', coalesce((
      select json_agg(json_build_object(
               'numero', t.numero, 'nom', t.client_nom, 'telephone', t.client_telephone, 'siege', t.siege,
               'destination', ga.nom, 'prix', t.prix, 'embarque', t.nb_verifications > 0,
               'verifie_le', t.derniere_verification)
             order by (t.nb_verifications > 0), nullif(regexp_replace(coalesce(t.siege, ''), '\D', '', 'g'), '')::int nulls last, t.client_nom)
        from tickets t left join gares ga on ga.id = t.gare_arrivee_id
       where t.numero = any (nums) and t.company_id = cid), '[]'::json),
    'colis', coalesce((
      select json_agg(json_build_object(
               'numero', c.numero, 'description', c.description, 'nombre', c.nombre, 'destination', ga.nom,
               'expediteur', c.expediteur_nom, 'destinataire', c.destinataire_nom, 'statut', c.statut,
               'charge', c.statut <> 'enregistre', 'date_envoi', c.date_envoi)
             order by (c.statut <> 'enregistre'), ga.nom, c.numero)
        from colis c left join gares ga on ga.id = c.gare_arrivee_id
       where c.company_id = cid and c.gare_depart_id = g and c.statut <> 'annule'
         and (c.billet_numero = any (nums)
              or ((cardinality(dest) = 0 or c.gare_arrivee_id = any (dest))
                  and (c.date_envoi = p_jour or (c.statut = 'enregistre' and c.date_envoi between p_jour - 7 and p_jour))))),
      '[]'::json));
end $$;
revoke all on function public.bordereau(bigint, date, text) from public, anon;
grant execute on function public.bordereau(bigint, date, text) to authenticated;

-- ── 3. Rapport du soir par départ ────────────────────────────────────────
alter table public.sms_settings add column if not exists rapport_emails text not null default '';
alter table public.sms_settings add column if not exists rapport_whatsapp text not null default '';
alter table public.sms_global add column if not exists rapport_url text not null default 'https://rapports.omzakrevo.tech';

create table if not exists public.rapport_envois (
  id bigint generated always as identity primary key,
  company_id bigint not null references public.companies (id) on delete cascade,
  jour date not null,
  jeton text not null unique default replace(gen_random_uuid()::text, '-', ''),
  emails text not null default '',
  whatsapp text not null default '',
  email_statut text not null default 'attente',
  whatsapp_statut text not null default 'attente',
  info text,
  cree_le timestamptz not null default now(),
  traite_le timestamptz
);
alter table public.rapport_envois enable row level security;
revoke all on public.rapport_envois from anon, authenticated;

create or replace function public._sans_accents(t text) returns text
language sql immutable as $$
  select translate(coalesce(t, ''), 'àâäéèêëîïôöùûüçÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ', 'aaaeeeeiioouuucAAAEEEEIIOOUUUC')
$$;

create or replace function public._montant(n numeric) returns text
language sql immutable as $$ select replace(to_char(coalesce(n, 0), 'FM999,999,999,999'), ',', ' ') $$;

-- Données complètes du rapport d'une journée (aussi utilisées pour le PDF).
create or replace function public._rapport_jour_json(p_company bigint, p_jour date)
returns json
language plpgsql stable security definer set search_path = public as $$
declare tz constant text := 'Africa/Ouagadougou';
begin
  return (
  with b as (
    select t.*, coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') h
      from tickets t
     where t.company_id = p_company and t.statut <> 'annule' and t.date_voyage = p_jour),
  c as (
    select * from colis where company_id = p_company and statut <> 'annule' and date_envoi = p_jour),
  v as (  -- argent encaissé ce jour (ventes du jour, quel que soit le jour du voyage)
    select gare_depart_id gid, prix, mode_paiement from tickets
     where company_id = p_company and statut <> 'annule' and (created_at at time zone tz)::date = p_jour
    union all
    select gare_depart_id, prix, mode_paiement from colis
     where company_id = p_company and statut <> 'annule' and date_envoi = p_jour),
  gs as (
    select g.* from gares g where g.company_id = p_company
       and (exists (select 1 from b where b.gare_depart_id = g.id) or exists (select 1 from c where c.gare_depart_id = g.id)
            or exists (select 1 from v where v.gid = g.id)))
  select json_build_object(
    'entreprise', (select nom from companies where id = p_company),
    'jour', p_jour,
    'genere_le', now(),
    'gares', coalesce((select json_agg(json_build_object(
        'nom', gs.nom,
        'departs', coalesce((select json_agg(json_build_object(
            'heure', d.h, 'destinations', d.dest, 'billets', d.n, 'embarques', d.e, 'montant', d.m,
            'absents', d.absents) order by (d.h = 'Sans heure'), d.h)
          from (select b.h, string_agg(distinct ga.nom, ', ') dest, count(*)::int n,
                       count(*) filter (where b.nb_verifications > 0)::int e, sum(b.prix) m,
                       case when count(*) filter (where b.nb_verifications > 0) > 0 then
                         coalesce(json_agg(json_build_object('nom', b.client_nom, 'telephone', b.client_telephone,
                                                             'siege', b.siege, 'numero', b.numero))
                                  filter (where b.nb_verifications = 0), '[]'::json)
                       else '[]'::json end absents
                  from b left join gares ga on ga.id = b.gare_arrivee_id
                 where b.gare_depart_id = gs.id group by b.h) d), '[]'::json),
        'billets_montant', coalesce((select sum(prix) from b where b.gare_depart_id = gs.id), 0),
        'colis_nombre', (select count(*) from c where c.gare_depart_id = gs.id),
        'colis_montant', coalesce((select sum(prix) from c where c.gare_depart_id = gs.id), 0),
        'colis_charges', (select count(*) from c where c.gare_depart_id = gs.id and c.statut <> 'enregistre'),
        'colis_attente', (select count(*) from c where c.gare_depart_id = gs.id and c.statut = 'enregistre'),
        'colis_recus', (select count(*) from colis x where x.company_id = p_company and x.gare_arrivee_id = gs.id
                          and x.statut in ('arrive', 'retire') and exists (
                            select 1 from historique_colis hc where hc.colis_id = x.id and hc.statut = 'arrive'
                               and (hc.date_changement at time zone tz)::date = p_jour)),
        'encaisse', coalesce((select sum(prix) from v where v.gid = gs.id), 0),
        'especes', coalesce((select sum(prix) from v where v.gid = gs.id and coalesce(mode_paiement, 'especes') = 'especes'), 0),
        'orange_money', coalesce((select sum(prix) from v where v.gid = gs.id and mode_paiement = 'orange_money'), 0))
      order by gs.nom) from gs), '[]'::json),
    'total_billets', coalesce((select sum(prix) from b), 0),
    'total_colis', coalesce((select sum(prix) from c), 0),
    'total_encaisse', coalesce((select sum(prix) from v), 0),
    'hier_encaisse', coalesce((select sum(prix) from tickets where company_id = p_company and statut <> 'annule'
                                 and (created_at at time zone tz)::date = p_jour - 1), 0)
                   + coalesce((select sum(prix) from colis where company_id = p_company and statut <> 'annule'
                                 and date_envoi = p_jour - 1), 0)));
end $$;
revoke all on function public._rapport_jour_json(bigint, date) from public, anon, authenticated;

-- Texte du SMS : par gare, puis une ligne par départ (heure, passagers, non montés, montant), colis, lien PDF.
create or replace function public._sms_rapport_texte_lien(p_company bigint, p_jour date, p_lien text)
returns text
language plpgsql stable security definer set search_path = public as $$
declare r json := public._rapport_jour_json(p_company, p_jour); g json; d json; txt text; total numeric; hier numeric; ev text;
begin
  txt := 'Rapport du ' || to_char(p_jour, 'DD/MM') || ' - ' || _sans_accents(r ->> 'entreprise');
  for g in select * from json_array_elements(r -> 'gares') loop
    txt := txt || E'\n' || upper(_sans_accents(g ->> 'nom'));
    for d in select * from json_array_elements(g -> 'departs') loop
      txt := txt || E'\n ' || replace(d ->> 'heure', 'Sans heure', 'S/heure') || ': ' || (d ->> 'billets') || ' pass.'
             || case when (d ->> 'embarques')::int > 0 and (d ->> 'embarques')::int < (d ->> 'billets')::int
                     then ' (' || ((d ->> 'billets')::int - (d ->> 'embarques')::int) || ' absents)' else '' end
             || ' ' || _montant((d ->> 'montant')::numeric);
    end loop;
    if (g ->> 'colis_nombre')::int > 0 then
      txt := txt || E'\n Colis: ' || (g ->> 'colis_nombre') || ' ' || _montant((g ->> 'colis_montant')::numeric)
             || case when (g ->> 'colis_attente')::int > 0 then ' (' || (g ->> 'colis_attente') || ' non charges)' else '' end;
    end if;
    txt := txt || E'\n Encaisse: ' || _montant((g ->> 'encaisse')::numeric);
  end loop;
  if json_array_length(r -> 'gares') = 0 then txt := txt || E'\nAucune activite.'; end if;
  total := (r ->> 'total_encaisse')::numeric; hier := (r ->> 'hier_encaisse')::numeric;
  ev := case when hier = 0 then 'n/a'
             else (case when total >= hier then '+' else '' end) || round((total - hier) * 100 / hier)::text || '%' end;
  txt := txt || E'\nTOTAL: ' || _montant(total) || ' F' || E'\nHier: ' || _montant(hier) || ' F (' || ev || ')';
  if coalesce(p_lien, '') <> '' then txt := txt || E'\nPDF: ' || p_lien; end if;
  return txt;
end $$;
revoke all on function public._sms_rapport_texte_lien(bigint, date, text) from public, anon, authenticated;

-- Ancienne signature conservée (aperçu dans l'application) : même texte, sans lien.
create or replace function public._sms_rapport_texte(p_company bigint, p_jour date)
returns text
language sql stable security definer set search_path = public as $$
  select public._sms_rapport_texte_lien(p_company, p_jour, null)
$$;

-- Envoi : crée la fiche du rapport (lien PDF + file e-mail / WhatsApp) puis envoie les SMS.
create or replace function public._sms_rapport_envoyer(p_company bigint, p_jour date)
returns integer
language plpgsql security definer set search_path = public as $$
declare s public.sms_settings; msg text; num text; n integer := 0; oid bigint; e public.rapport_envois; base text;
begin
  select * into s from public.sms_settings where company_id = p_company;
  if not found then return 0; end if;
  insert into public.rapport_envois (company_id, jour, emails, whatsapp, email_statut, whatsapp_statut)
  values (p_company, p_jour, coalesce(s.rapport_emails, ''), coalesce(s.rapport_whatsapp, ''),
          case when coalesce(trim(s.rapport_emails), '') = '' then 'sans' else 'attente' end,
          case when coalesce(trim(s.rapport_whatsapp), '') = '' then 'sans' else 'attente' end)
  returning * into e;
  select nullif(trim(rapport_url), '') into base from public.sms_global where id = 1;
  msg := public._sms_rapport_texte_lien(p_company, p_jour,
           case when base is null then null else rtrim(base, '/') || '/r/' || left(e.jeton, 16) end);
  for num in select trim(x) from unnest(regexp_split_to_array(coalesce(s.rapport_numeros, ''), '[,;\s]+')) x where trim(x) <> '' loop
    insert into public.sms_outbox (company_id, type, telephone, message) values (p_company, 'rapport', num, msg)
    returning sms_outbox.id into oid;
    perform public._sms_envoyer(oid);
    n := n + 1;
  end loop;
  return n + (case when e.email_statut = 'attente' then 1 else 0 end) + (case when e.whatsapp_statut = 'attente' then 1 else 0 end);
end $$;
revoke all on function public._sms_rapport_envoyer(bigint, date) from public, anon, authenticated;

create or replace function public.sms_rapport_tick()
returns integer
language plpgsql security definer set search_path = public as $$
declare
  tz constant text := 'Africa/Ouagadougou';
  s record; local_now timestamp := now() at time zone tz; auj date := (now() at time zone tz)::date; total integer := 0;
  jour date;
begin
  for s in select * from public.sms_settings where rapport_actif and not bloque
             and (coalesce(trim(rapport_numeros), '') <> '' or coalesce(trim(rapport_emails), '') <> ''
                  or coalesce(trim(rapport_whatsapp), '') <> '') loop
    if (s.rapport_dernier is null or s.rapport_dernier < auj) and local_now::time >= s.rapport_heure::time then
      jour := case when s.rapport_heure::time < time '12:00' then auj - 1 else auj end;
      update public.sms_settings set rapport_dernier = auj where company_id = s.company_id;
      total := total + public._sms_rapport_envoyer(s.company_id, jour);
    end if;
  end loop;
  return total;
end $$;

create or replace function public.sms_rapport_tester()
returns integer
language plpgsql security definer set search_path = public as $$
declare cid bigint := public.app_company_id(); n integer; s public.sms_settings;
begin
  if public.app_role() is distinct from 'admin' or cid is null then raise exception 'Non autorisé'; end if;
  perform public._sms_reglages(cid);
  select * into s from public.sms_settings where company_id = cid;
  if coalesce(trim(s.rapport_numeros), '') = '' and coalesce(trim(s.rapport_emails), '') = ''
     and coalesce(trim(s.rapport_whatsapp), '') = '' then
    raise exception 'Aucun numéro ni e-mail renseigné pour le rapport quotidien';
  end if;
  n := public._sms_rapport_envoyer(cid, (now() at time zone 'Africa/Ouagadougou')::date);
  return n;
end $$;

create or replace function public.sms_enregistrer(p jsonb)
returns void
language plpgsql security definer set search_path = public as $$
declare cid bigint := public.app_company_id();
begin
  if public.app_role() is distinct from 'admin' or cid is null then raise exception 'Non autorisé'; end if;
  if p ? 'rapport_heure' and (p ->> 'rapport_heure') !~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' then
    raise exception 'Heure invalide (format HH:MM)';
  end if;
  insert into public.sms_settings (company_id) values (cid) on conflict do nothing;
  update public.sms_settings set
    actif = coalesce((p ->> 'actif')::boolean, actif),
    source = case when p ->> 'source' in ('global', 'propre') then p ->> 'source' else source end,
    username = coalesce(p ->> 'username', username),
    password = coalesce(nullif(p ->> 'password', ''), password),
    terminal_id = coalesce(p ->> 'terminal_id', terminal_id),
    sender = coalesce(left(p ->> 'sender', 18), sender),
    port = coalesce((p ->> 'port')::integer, port),
    indicatif = coalesce(p ->> 'indicatif', indicatif),
    sms_colis_envoi = coalesce((p ->> 'sms_colis_envoi')::boolean, sms_colis_envoi),
    sms_colis_arrive = coalesce((p ->> 'sms_colis_arrive')::boolean, sms_colis_arrive),
    sms_colis_retire = coalesce((p ->> 'sms_colis_retire')::boolean, sms_colis_retire),
    sms_billet = coalesce((p ->> 'sms_billet')::boolean, sms_billet),
    tpl_envoi_exp = coalesce(nullif(p ->> 'tpl_envoi_exp', ''), tpl_envoi_exp),
    tpl_envoi_dest = coalesce(nullif(p ->> 'tpl_envoi_dest', ''), tpl_envoi_dest),
    tpl_arrive = coalesce(nullif(p ->> 'tpl_arrive', ''), tpl_arrive),
    tpl_retire = coalesce(nullif(p ->> 'tpl_retire', ''), tpl_retire),
    tpl_billet = coalesce(nullif(p ->> 'tpl_billet', ''), tpl_billet),
    rapport_actif = coalesce((p ->> 'rapport_actif')::boolean, rapport_actif),
    rapport_heure = coalesce(lpad(nullif(p ->> 'rapport_heure', ''), 5, '0'), rapport_heure),
    rapport_numeros = coalesce(p ->> 'rapport_numeros', rapport_numeros),
    rapport_emails = coalesce(p ->> 'rapport_emails', rapport_emails),
    rapport_whatsapp = coalesce(p ->> 'rapport_whatsapp', rapport_whatsapp),
    updated_at = now()
  where company_id = cid and not (bloque and (p ->> 'actif')::boolean is true);
end $$;

-- Rapport PDF à la demande dans l'application (administrateur, comptable, chef de gare : tout le rapport de l'entreprise).
create or replace function public.rapport_jour(p_jour date) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if app_role() is null or app_role() not in ('admin', 'comptable', 'chef_gare') then raise exception 'Non autorisé'; end if;
  return public._rapport_jour_json(app_company_id(), p_jour);
end $$;
revoke all on function public.rapport_jour(date) from public, anon;
grant execute on function public.rapport_jour(date) to authenticated;

-- ── Accès du serveur de rapports (rôle de base dédié, créé hors migration) ──
create or replace function public.rapport_par_jeton(p_jeton text) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.rapport_envois;
begin
  if length(coalesce(p_jeton, '')) < 16 then return null; end if;
  select * into e from public.rapport_envois where jeton like p_jeton || '%' and cree_le > now() - interval '120 days'
   order by id desc limit 1;
  if not found then return null; end if;
  return json_build_object('id', e.id, 'jeton', left(e.jeton, 16), 'rapport', public._rapport_jour_json(e.company_id, e.jour));
end $$;

create or replace function public.rapports_en_attente() returns table (id bigint, jeton text, emails text, whatsapp text,
  email_statut text, whatsapp_statut text, entreprise text, jour date)
language sql stable security definer set search_path = public as $$
  select e.id, left(e.jeton, 16), e.emails, e.whatsapp, e.email_statut, e.whatsapp_statut, c.nom, e.jour
    from public.rapport_envois e join public.companies c on c.id = e.company_id
   where (e.email_statut = 'attente' or e.whatsapp_statut = 'attente') and e.cree_le > now() - interval '2 days'
   order by e.id
$$;

create or replace function public.rapport_marquer(p_id bigint, p_canal text, p_statut text, p_info text default null)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_canal = 'email' then
    update public.rapport_envois set email_statut = p_statut, info = coalesce(p_info, info), traite_le = now() where id = p_id;
  elsif p_canal = 'whatsapp' then
    update public.rapport_envois set whatsapp_statut = p_statut, info = coalesce(p_info, info), traite_le = now() where id = p_id;
  end if;
end $$;

revoke all on function public.rapport_par_jeton(text) from public, anon, authenticated;
revoke all on function public.rapports_en_attente() from public, anon, authenticated;
revoke all on function public.rapport_marquer(bigint, text, text, text) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'tchi_rapports') then
    grant usage on schema public to tchi_rapports;
    grant execute on function public.rapport_par_jeton(text) to tchi_rapports;
    grant execute on function public.rapports_en_attente() to tchi_rapports;
    grant execute on function public.rapport_marquer(bigint, text, text, text) to tchi_rapports;
  end if;
end $$;

notify pgrst, 'reload schema';
