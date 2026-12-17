-- Bordereau par destination finale.
-- Problème : à une même gare et une même heure, deux cars de SENS OPPOSÉS (ex. Banfora 10:00 :
-- un car vers Niankorodougou, un car vers Bobo) portaient la même heure « 10:00 » et se
-- retrouvaient mélangés sur un seul bordereau. On sépare désormais chaque départ par la
-- DESTINATION FINALE (terminus) du car, en regroupant les arrêts intermédiaires sous ce terminus.
--
-- Terminus d'un billet (gare g, heure h, arrivée X) :
--   1. correction explicite : trajets.terminus_id du trajet g->X s'il est renseigné ;
--   2. sinon calcul automatique : la gare principale P (escale = false) qui roule à l'heure h
--      depuis g et dont les horaires (depuis g) sont INCLUS dans ceux de g->X, en prenant le
--      plus petit jeu d'horaires (= le bout de ligne). L'heure fixe la ligne, l'inclusion fixe le sens.
--   3. à défaut : l'arrivée elle-même.
-- La correction (1) permet d'ajuster les rares cas que le calcul range mal (départs depuis un
-- bout de ligne), sans rien changer à la saisie des billets.

alter table public.trajets        add column if not exists terminus_id bigint references public.gares(id);
alter table public.depart_rapports add column if not exists terminus_id bigint references public.gares(id);

-- Terminus (id de gare) d'un billet d'un départ donné.
create or replace function public._terminus_depart(p_gare bigint, p_heure text, p_arrivee bigint)
returns bigint language sql stable security definer set search_path = public as $$
  select coalesce(
    (select tr.terminus_id from public.trajets tr
      where tr.company_id = public.app_company_id() and tr.gare_depart_id = p_gare
        and tr.gare_arrivee_id = p_arrivee and tr.terminus_id is not null limit 1),
    (select tp.gare_arrivee_id
       from public.trajets tp join public.gares gp on gp.id = tp.gare_arrivee_id
      where tp.company_id = public.app_company_id() and tp.gare_depart_id = p_gare and gp.escale = false
        and p_heure = any (select trim(z) from unnest(coalesce(tp.horaires, '{}')) z)
        and (select array_agg(trim(z)) from unnest(coalesce(tp.horaires, '{}')) z)
            <@ coalesce((select array_agg(trim(z))
                           from public.trajets tx, unnest(coalesce(tx.horaires, '{}')) z
                          where tx.company_id = public.app_company_id()
                            and tx.gare_depart_id = p_gare and tx.gare_arrivee_id = p_arrivee), array['__none__']::text[])
      order by cardinality(tp.horaires), gp.nom limit 1),
    p_arrivee);
$$;
revoke all on function public._terminus_depart(bigint, text, bigint) from public, anon;
grant execute on function public._terminus_depart(bigint, text, bigint) to authenticated;

-- Départs du jour : une ligne par heure (inchangé pour les anciennes apps) + une colonne
-- « termini » = liste des destinations finales de cette heure, avec le nombre de passagers.
drop function if exists public.departs_jour(bigint, date);
create or replace function public.departs_jour(p_gare bigint, p_jour date)
returns table (heure text, destinations text, passagers integer, embarques integer, termini json)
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
  hs as (select h, a from b union select h, a from hor),
  bt as (select h, a, v, public._terminus_depart(g, h, a) term from b)
  select hs.h,
         string_agg(distinct ga.nom, ', '),
         (select count(*)::int from b where b.h = hs.h),
         (select count(*)::int from b where b.h = hs.h and b.v > 0),
         (select coalesce(json_agg(json_build_object(
                    'terminus_id', x.term, 'terminus', gt.nom, 'passagers', x.n) order by gt.nom), '[]'::json)
            from (select term, count(*)::int n from bt where bt.h = hs.h group by term) x
            left join gares gt on gt.id = x.term)
    from hs left join gares ga on ga.id = hs.a
   group by hs.h
   order by (hs.h = 'Sans heure'), hs.h;
end $$;
revoke all on function public.departs_jour(bigint, date) from public, anon;
grant execute on function public.departs_jour(bigint, date) to authenticated;

-- Bordereau d'un départ, éventuellement limité à une destination finale (p_terminus).
create or replace function public.bordereau(p_gare bigint, p_jour date, p_heure text, p_terminus bigint)
 returns json language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  g bigint := public._gare_autorisee(p_gare); cid bigint := app_company_id();
  h text := coalesce(nullif(trim(p_heure), ''), 'Sans heure');
  dest bigint[]; nums text[];
  v_tout boolean := app_role() in ('admin', 'superadmin', 'chef_gare', 'comptable');
  uid uuid := auth.uid();
begin
  select coalesce(array_agg(distinct a), '{}') into dest from (
    select t.gare_arrivee_id a from tickets t
     where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour and t.statut <> 'annule'
       and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h
       and (p_terminus is null or public._terminus_depart(g, h, t.gare_arrivee_id) = p_terminus)
    union
    select tr.gare_arrivee_id from trajets tr
     where tr.company_id = cid and tr.gare_depart_id = g and h = any (select trim(x) from unnest(coalesce(tr.horaires, '{}')) x)
       and (p_terminus is null or public._terminus_depart(g, h, tr.gare_arrivee_id) = p_terminus)) s;
  select coalesce(array_agg(t.numero), '{}') into nums from tickets t
   where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour and t.statut <> 'annule'
     and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h
     and (p_terminus is null or public._terminus_depart(g, h, t.gare_arrivee_id) = p_terminus)
     and (v_tout or t.vendeur_id = uid);

  return json_build_object(
    'gare_id', g,
    'gare', (select nom from gares where id = g),
    'jour', p_jour,
    'heure', h,
    'terminus_id', p_terminus,
    'terminus', (select nom from gares where id = p_terminus),
    'voit_tout', v_tout,
    'moi_id', uid,
    'destinations', (select coalesce(string_agg(nom, ', ' order by nom), '') from gares where id = any (dest)),
    'convoyeur', (select r.convoyeur from depart_rapports r where r.company_id = cid and r.gare_id = g
                    and r.jour = p_jour and r.heure = h and r.terminus_id is not distinct from p_terminus order by r.id desc limit 1),
    'chauffeur', (select r.chauffeur from depart_rapports r where r.company_id = cid and r.gare_id = g
                    and r.jour = p_jour and r.heure = h and r.terminus_id is not distinct from p_terminus order by r.id desc limit 1),
    'chauffeurs', (select coalesce(json_agg(distinct x.nom), '[]'::json) from (
                     select p.nom from vip_profiles p where p.company_id = cid and p.role = 'chauffeur' and p.actif
                     union
                     select r.chauffeur from depart_rapports r where r.company_id = cid and r.chauffeur <> ''
                       and r.imprime_le > now() - interval '60 days') x),
    'peut_delivrer', public._peut_delivrer_bordereau(g),
    'convoyeurs', (select coalesce(json_agg(distinct x.nom), '[]'::json) from (
                     select p.nom from vip_profiles p where p.company_id = cid and p.role = 'convoyeur' and p.actif
                     union
                     select r.convoyeur from depart_rapports r where r.company_id = cid and r.convoyeur <> ''
                       and r.imprime_le > now() - interval '60 days') x),
    'agents', coalesce((
      select json_agg(json_build_object('id', x.vid, 'nom', x.nom, 'nb', x.nb, 'somme', x.somme) order by x.nom)
        from (select t.vendeur_id vid, max(vp.nom) nom, count(*) nb, sum(t.prix) somme
                from tickets t left join vip_profiles vp on vp.id = t.vendeur_id
               where t.numero = any (nums) and t.company_id = cid
               group by t.vendeur_id) x), '[]'::json),
    'passagers', coalesce((
      select json_agg(json_build_object(
               'numero', t.numero, 'nom', t.client_nom, 'telephone', t.client_telephone, 'siege', t.siege,
               'destination', ga.nom, 'prix', t.prix, 'mode_paiement', t.mode_paiement, 'gratuit', t.gratuit,
               'vendeur_id', t.vendeur_id, 'vendeur', vp.nom,
               'monnaie_due', case when t.monnaie_rendue_le is null then t.monnaie_due else 0 end,
               'embarque', t.nb_verifications > 0, 'verifie_le', t.derniere_verification)
             order by (t.nb_verifications > 0), nullif(regexp_replace(coalesce(t.siege, ''), '\D', '', 'g'), '')::int nulls last, t.client_nom)
        from tickets t left join gares ga on ga.id = t.gare_arrivee_id
                       left join vip_profiles vp on vp.id = t.vendeur_id
       where t.numero = any (nums) and t.company_id = cid), '[]'::json),
    'colis', coalesce((
      select json_agg(json_build_object(
               'numero', c.numero, 'description', c.description, 'nombre', c.nombre, 'destination', ga.nom,
               'expediteur', c.expediteur_nom, 'destinataire', c.destinataire_nom, 'statut', c.statut,
               'prix', c.prix, 'mode_paiement', c.mode_paiement, 'agent_id', c.agent_id,
               'charge', c.statut <> 'enregistre', 'date_envoi', c.date_envoi)
             order by (c.statut <> 'enregistre'), ga.nom, c.numero)
        from colis c left join gares ga on ga.id = c.gare_arrivee_id
       where c.company_id = cid and c.statut <> 'annule'
         and (v_tout or c.agent_id = uid)
         and (p_terminus is null or public._terminus_depart(g, h, c.gare_arrivee_id) = p_terminus)
         and ((c.car_gare_id = g and c.car_jour = p_jour and c.car_heure = h)
          or (c.gare_depart_id = g and c.car_heure is null and (c.billet_numero = any (nums)
              or ((cardinality(dest) = 0 or c.gare_arrivee_id = any (dest))
                  and (c.date_envoi = p_jour or (c.statut = 'enregistre' and c.date_envoi between p_jour - 7 and p_jour))))))),
      '[]'::json));
end $function$;
revoke all on function public.bordereau(bigint, date, text, bigint) from public, anon;
grant execute on function public.bordereau(bigint, date, text, bigint) to authenticated;

-- Ancienne signature (sans terminus) : tout le départ, comme avant.
create or replace function public.bordereau(p_gare bigint, p_jour date, p_heure text)
returns json language sql stable security definer set search_path = public as $$
  select public.bordereau(p_gare, p_jour, p_heure, null::bigint);
$$;
revoke all on function public.bordereau(bigint, date, text) from public, anon;
grant execute on function public.bordereau(bigint, date, text) to authenticated;

-- Délivrance du bordereau, limitée à une destination finale.
create or replace function public.imprimer_rapport_depart(p_gare bigint, p_jour date, p_heure text, p_convoyeur text,
                                                          p_chauffeur text, p_terminus bigint)
returns json language plpgsql security definer set search_path = public as $$
declare b json; g bigint := public._gare_autorisee(p_gare); h text := coalesce(nullif(trim(p_heure), ''), 'Sans heure');
begin
  if not public._peut_delivrer_bordereau(g) then
    raise exception 'Seul le chef de gare délivre le bordereau';
  end if;
  b := public.bordereau(g, p_jour, h, p_terminus);
  insert into depart_rapports (company_id, gare_id, jour, heure, terminus_id, convoyeur, chauffeur, passagers, montant, imprime_par)
  values (app_company_id(), g, p_jour, h, p_terminus, left(trim(coalesce(p_convoyeur, '')), 80), left(trim(coalesce(p_chauffeur, '')), 80),
          json_array_length(b -> 'passagers'),
          coalesce((select sum((x ->> 'prix')::numeric) from json_array_elements(b -> 'passagers') x), 0),
          auth.uid());
  return public.bordereau(g, p_jour, h, p_terminus);
end $$;
revoke all on function public.imprimer_rapport_depart(bigint, date, text, text, text, bigint) from public, anon;
grant execute on function public.imprimer_rapport_depart(bigint, date, text, text, text, bigint) to authenticated;

-- Anciennes signatures (sans terminus).
create or replace function public.imprimer_rapport_depart(p_gare bigint, p_jour date, p_heure text, p_convoyeur text,
                                                          p_chauffeur text)
returns json language sql security definer set search_path = public as $$
  select public.imprimer_rapport_depart(p_gare, p_jour, p_heure, p_convoyeur, p_chauffeur, null::bigint);
$$;

-- Validation « tous montés » d'un départ, limitée à une destination finale.
create or replace function public.valider_embarquement_depart(p_gare bigint, p_jour date, p_heure text, p_terminus bigint)
returns integer language plpgsql security definer set search_path = public as $$
declare
  cid bigint := public.app_company_id();
  g bigint;
  h text := coalesce(nullif(trim(p_heure), ''), 'Sans heure');
  n integer := 0;
begin
  if public.app_role() is distinct from 'admin' or cid is null then
    raise exception 'Non autorisé';
  end if;
  if p_gare is null or not exists (select 1 from public.gares where id = p_gare and company_id = cid) then
    raise exception 'Gare introuvable';
  end if;
  g := p_gare;

  insert into public.ticket_verifications (ticket_id, company_id, user_id, verifie_le, ref)
  select t.id, t.company_id, auth.uid(), now(), null
    from public.tickets t
   where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour
     and t.statut <> 'annule'
     and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h
     and (p_terminus is null or public._terminus_depart(g, h, t.gare_arrivee_id) = p_terminus)
     and t.nb_verifications = 0;
  get diagnostics n = row_count;

  update public.tickets t set nb_verifications = 1, derniere_verification = now()
   where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour
     and t.statut <> 'annule'
     and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h
     and (p_terminus is null or public._terminus_depart(g, h, t.gare_arrivee_id) = p_terminus)
     and t.nb_verifications = 0;

  return n;
end $$;
revoke all on function public.valider_embarquement_depart(bigint, date, text, bigint) from public, anon;
grant execute on function public.valider_embarquement_depart(bigint, date, text, bigint) to authenticated;

-- Correction des bouts de ligne pour VIP Colis (company 1) : depuis Niankorodougou, Baguéra et
-- Ouagadougou, tous les cars repartent vers Bobo -> terminus = Bobo (sinon le calcul auto les
-- rangerait sous une gare intermédiaire). Ajustable ensuite au cas par cas.
do $$
declare bobo bigint;
begin
  select id into bobo from public.gares where company_id = 1 and nom ilike 'gare bobo%' limit 1;
  if bobo is not null then
    update public.trajets t set terminus_id = bobo
      from public.gares gd
     where t.company_id = 1 and gd.id = t.gare_depart_id and gd.escale = false
       and gd.nom ~* 'niankorodougou|baguera|baguéra|ouagadougou'
       and t.terminus_id is null;
  end if;
end $$;

notify pgrst, 'reload schema';
