-- Tableau de bord « en direct » de l'administrateur : chaque départ (gare, heure) avec son état
-- (à venir, embarquement, parti, arrivé), les totaux du jour et les recettes par trajet.
-- Rapport du soir : ajoute le détail par trajet et les totaux ; lien PDF ouvrable depuis l'application.

create or replace function public.tableau_direct(p_jour date default null)
returns json
language plpgsql stable security definer set search_path = public as $$
declare
  tz constant text := 'Africa/Ouagadougou';
  cid bigint := app_company_id();
  auj date := (now() at time zone tz)::date;
  j date := coalesce(p_jour, (now() at time zone tz)::date);
  maintenant text := to_char(now() at time zone tz, 'HH24:MI');
begin
  if app_role() is null or app_role() not in ('admin', 'comptable') then raise exception 'Non autorisé'; end if;
  return (
  with b as (
    select t.*, coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') h
      from tickets t where t.company_id = cid and t.statut <> 'annule' and t.date_voyage = j),
  cc as (  -- colis chargés dans un car ce jour
    select c.* from colis c where c.company_id = cid and c.statut <> 'annule' and c.car_jour = j and c.car_gare_id is not null),
  hor as (
    select tr.gare_depart_id g, trim(x) h, tr.gare_arrivee_id a
      from trajets tr, unnest(coalesce(tr.horaires, '{}')) x
     where tr.company_id = cid and trim(x) <> ''),
  dep as (
    select b.gare_depart_id g, b.h from b
    union select cc.car_gare_id, cc.car_heure from cc
    union select r.gare_id, r.heure from depart_rapports r where r.company_id = cid and r.jour = j
    union select hor.g, hor.h from hor),
  d as (
    select dep.g, dep.h, gd.nom gare,
           (select string_agg(distinct ga.nom, ', ') from gares ga where ga.id in (
               select b.gare_arrivee_id from b where b.gare_depart_id = dep.g and b.h = dep.h
               union select hor.a from hor where hor.g = dep.g and hor.h = dep.h)) destinations,
           (select count(*) from b where b.gare_depart_id = dep.g and b.h = dep.h)::int billets,
           (select count(*) from b where b.gare_depart_id = dep.g and b.h = dep.h and b.nb_verifications > 0)::int embarques,
           coalesce((select sum(b.prix) from b where b.gare_depart_id = dep.g and b.h = dep.h), 0) montant,
           (select count(*) from cc where cc.car_gare_id = dep.g and cc.car_heure = dep.h)::int colis,
           (select count(*) from cc where cc.car_gare_id = dep.g and cc.car_heure = dep.h and cc.statut in ('arrive', 'retire'))::int colis_dech,
           (select max(r.imprime_le) from depart_rapports r where r.company_id = cid and r.gare_id = dep.g and r.jour = j and r.heure = dep.h) bordereau_le,
           (select r.chauffeur from depart_rapports r where r.company_id = cid and r.gare_id = dep.g and r.jour = j and r.heure = dep.h order by r.id desc limit 1) chauffeur,
           (select r.convoyeur from depart_rapports r where r.company_id = cid and r.gare_id = dep.g and r.jour = j and r.heure = dep.h order by r.id desc limit 1) convoyeur
      from dep join gares gd on gd.id = dep.g),
  de as (
    select d.*,
           case
             when d.colis > 0 and d.colis_dech = d.colis then 'arrive'
             when d.bordereau_le is not null or (d.colis > 0 and exists (
                    select 1 from cc where cc.car_gare_id = d.g and cc.car_heure = d.h and cc.statut <> 'charge')) then 'parti'
             when d.embarques > 0 or d.colis > 0 then 'embarquement'
             when j < auj or (j = auj and d.h <> 'Sans heure' and left(d.h, 5) < maintenant) then 'heure_passee'
             else 'a_venir'
           end etat
      from d),
  v as (  -- argent encaissé ce jour (ventes du jour, quel que soit le jour du voyage)
    select gare_depart_id gid, gare_arrivee_id aid, prix, mode_paiement, 'billet' k from tickets
     where company_id = cid and statut <> 'annule' and (created_at at time zone tz)::date = j
    union all
    select gare_depart_id, gare_arrivee_id, prix, mode_paiement, 'colis' from colis
     where company_id = cid and statut <> 'annule' and date_envoi = j)
  select json_build_object(
    'jour', j,
    'heure', maintenant,
    'totaux', json_build_object(
      'encaisse', coalesce((select sum(prix) from v), 0),
      'especes', coalesce((select sum(prix) from v where coalesce(mode_paiement, 'especes') = 'especes'), 0),
      'orange_money', coalesce((select sum(prix) from v where mode_paiement = 'orange_money'), 0),
      'billets_vendus', (select count(*) from v where k = 'billet')::int,
      'billets_montant', coalesce((select sum(prix) from v where k = 'billet'), 0),
      'colis_envoyes', (select count(*) from v where k = 'colis')::int,
      'colis_montant', coalesce((select sum(prix) from v where k = 'colis'), 0),
      'passagers', (select count(*) from b)::int,
      'embarques', (select count(*) from b where nb_verifications > 0)::int,
      'cars_partis', (select count(*) from de where etat in ('parti', 'arrive'))::int,
      'cars_arrives', (select count(*) from de where etat = 'arrive')::int,
      'cars_actifs', (select count(*) from de where billets > 0 or colis > 0 or bordereau_le is not null)::int,
      'hier', coalesce((select sum(prix) from tickets where company_id = cid and statut <> 'annule'
                          and (created_at at time zone tz)::date = j - 1), 0)
            + coalesce((select sum(prix) from colis where company_id = cid and statut <> 'annule' and date_envoi = j - 1), 0)),
    'departs', coalesce((select json_agg(json_build_object(
        'gare_id', de.g, 'gare', de.gare, 'heure', de.h, 'destinations', coalesce(de.destinations, ''),
        'billets', de.billets, 'embarques', de.embarques, 'montant', de.montant,
        'colis', de.colis, 'colis_decharges', de.colis_dech, 'etat', de.etat,
        'bordereau_le', de.bordereau_le, 'chauffeur', coalesce(de.chauffeur, ''), 'convoyeur', coalesce(de.convoyeur, ''))
        order by de.gare, (de.h = 'Sans heure'), de.h) from de), '[]'::json),
    'trajets', coalesce((select json_agg(json_build_object(
        'depart', gd.nom, 'arrivee', ga.nom, 'billets', x.nb, 'billets_montant', x.bm, 'colis', x.nc, 'colis_montant', x.cm,
        'total', x.bm + x.cm) order by x.bm + x.cm desc, gd.nom, ga.nom)
      from (select gid, aid, count(*) filter (where k = 'billet')::int nb, coalesce(sum(prix) filter (where k = 'billet'), 0) bm,
                   count(*) filter (where k = 'colis')::int nc, coalesce(sum(prix) filter (where k = 'colis'), 0) cm
              from v group by gid, aid) x
      join gares gd on gd.id = x.gid join gares ga on ga.id = x.aid), '[]'::json)));
end $$;
revoke all on function public.tableau_direct(date) from public, anon;
grant execute on function public.tableau_direct(date) to authenticated;

-- Lien du rapport PDF d'un jour, à ouvrir depuis l'application (sans envoi SMS / e-mail).
create or replace function public.rapport_lien(p_jour date) returns text
language plpgsql security definer set search_path = public as $$
declare cid bigint := app_company_id(); e public.rapport_envois; base text;
begin
  if app_role() is null or app_role() not in ('admin', 'comptable', 'chef_gare') then raise exception 'Non autorisé'; end if;
  select * into e from public.rapport_envois where company_id = cid and jour = p_jour and cree_le > now() - interval '30 days'
   order by id desc limit 1;
  if not found then
    insert into public.rapport_envois (company_id, jour, email_statut, whatsapp_statut)
    values (cid, p_jour, 'sans', 'sans') returning * into e;
  end if;
  select nullif(trim(rapport_url), '') into base from public.sms_global where id = 1;
  return rtrim(coalesce(base, 'https://rapports.omzakrevo.tech'), '/') || '/r/' || left(e.jeton, 16);
end $$;
revoke all on function public.rapport_lien(date) from public, anon;
grant execute on function public.rapport_lien(date) to authenticated;

-- Rapport du soir : le contenu existant + détail par trajet + totaux simples de la journée.
do $$ begin
  if not exists (select 1 from pg_proc where proname = '_rapport_jour_json_base' and pronamespace = 'public'::regnamespace) then
    alter function public._rapport_jour_json(bigint, date) rename to _rapport_jour_json_base;
  end if;
end $$;
revoke all on function public._rapport_jour_json_base(bigint, date) from public, anon, authenticated;

create or replace function public._rapport_jour_json(p_company bigint, p_jour date)
returns json
language plpgsql stable security definer set search_path = public as $$
declare tz constant text := 'Africa/Ouagadougou';
begin
  return (public._rapport_jour_json_base(p_company, p_jour)::jsonb || (
  with b as (
    select * from tickets where company_id = p_company and statut <> 'annule' and date_voyage = p_jour),
  v as (
    select gare_depart_id gid, gare_arrivee_id aid, prix, mode_paiement, 'billet' k from tickets
     where company_id = p_company and statut <> 'annule' and (created_at at time zone tz)::date = p_jour
    union all
    select gare_depart_id, gare_arrivee_id, prix, mode_paiement, 'colis' from colis
     where company_id = p_company and statut <> 'annule' and date_envoi = p_jour)
  select jsonb_build_object(
    'totaux', jsonb_build_object(
      'passagers', (select count(*) from b),
      'embarques', (select count(*) from b where nb_verifications > 0),
      'billets_vendus', (select count(*) from v where k = 'billet'),
      'billets_montant', coalesce((select sum(prix) from v where k = 'billet'), 0),
      'colis_envoyes', (select count(*) from v where k = 'colis'),
      'colis_montant', coalesce((select sum(prix) from v where k = 'colis'), 0),
      'especes', coalesce((select sum(prix) from v where coalesce(mode_paiement, 'especes') = 'especes'), 0),
      'orange_money', coalesce((select sum(prix) from v where mode_paiement = 'orange_money'), 0),
      'departs', (select count(distinct (gare_depart_id, coalesce(nullif(trim(heure_depart), ''), 'Sans heure'))) from b),
      'bordereaux', (select count(distinct (gare_id, heure)) from depart_rapports where company_id = p_company and jour = p_jour)),
    'trajets', coalesce((select jsonb_agg(jsonb_build_object(
        'depart', gd.nom, 'arrivee', ga.nom, 'billets', x.nb, 'billets_montant', x.bm, 'colis', x.nc, 'colis_montant', x.cm,
        'total', x.bm + x.cm) order by gd.nom, x.bm + x.cm desc, ga.nom)
      from (select gid, aid, count(*) filter (where k = 'billet') nb, coalesce(sum(prix) filter (where k = 'billet'), 0) bm,
                   count(*) filter (where k = 'colis') nc, coalesce(sum(prix) filter (where k = 'colis'), 0) cm
              from v group by gid, aid) x
      join gares gd on gd.id = x.gid join gares ga on ga.id = x.aid), '[]'::jsonb))))::json;
end $$;
revoke all on function public._rapport_jour_json(bigint, date) from public, anon, authenticated;

notify pgrst, 'reload schema';

-- Rapport du soir : le contenu existant + détail par trajet + totaux simples de la journée.
do $$ begin
  if not exists (select 1 from pg_proc where proname = '_rapport_jour_json_base' and pronamespace = 'public'::regnamespace) then
    alter function public._rapport_jour_json(bigint, date) rename to _rapport_jour_json_base;
  end if;
end $$;
revoke all on function public._rapport_jour_json_base(bigint, date) from public, anon, authenticated;

create or replace function public._rapport_jour_json(p_company bigint, p_jour date)
returns json
language plpgsql stable security definer set search_path = public as $$
declare tz constant text := 'Africa/Ouagadougou';
begin
  return (public._rapport_jour_json_base(p_company, p_jour)::jsonb || (
  with b as (
    select * from tickets where company_id = p_company and statut <> 'annule' and date_voyage = p_jour),
  v as (
    select gare_depart_id gid, gare_arrivee_id aid, prix, mode_paiement, 'billet' k from tickets
     where company_id = p_company and statut <> 'annule' and (created_at at time zone tz)::date = p_jour
    union all
    select gare_depart_id, gare_arrivee_id, prix, mode_paiement, 'colis' from colis
     where company_id = p_company and statut <> 'annule' and date_envoi = p_jour)
  select jsonb_build_object(
    'totaux', jsonb_build_object(
      'passagers', (select count(*) from b),
      'embarques', (select count(*) from b where nb_verifications > 0),
      'billets_vendus', (select count(*) from v where k = 'billet'),
      'billets_montant', coalesce((select sum(prix) from v where k = 'billet'), 0),
      'colis_envoyes', (select count(*) from v where k = 'colis'),
      'colis_montant', coalesce((select sum(prix) from v where k = 'colis'), 0),
      'especes', coalesce((select sum(prix) from v where coalesce(mode_paiement, 'especes') = 'especes'), 0),
      'orange_money', coalesce((select sum(prix) from v where mode_paiement = 'orange_money'), 0),
      'departs', (select count(distinct (gare_depart_id, coalesce(nullif(trim(heure_depart), ''), 'Sans heure'))) from b),
      'bordereaux', (select count(distinct (gare_id, heure)) from depart_rapports where company_id = p_company and jour = p_jour)),
    'trajets', coalesce((select jsonb_agg(jsonb_build_object(
        'depart', gd.nom, 'arrivee', ga.nom, 'billets', x.nb, 'billets_montant', x.bm, 'colis', x.nc, 'colis_montant', x.cm,
        'total', x.bm + x.cm) order by gd.nom, x.bm + x.cm desc, ga.nom)
      from (select gid, aid, count(*) filter (where k = 'billet') nb, coalesce(sum(prix) filter (where k = 'billet'), 0) bm,
                   count(*) filter (where k = 'colis') nc, coalesce(sum(prix) filter (where k = 'colis'), 0) cm
              from v group by gid, aid) x
      join gares gd on gd.id = x.gid join gares ga on ga.id = x.aid), '[]'::jsonb))))::json;
end $$;
revoke all on function public._rapport_jour_json(bigint, date) from public, anon, authenticated;

notify pgrst, 'reload schema';
