-- Suivi des cars : chaque colis chargé est rattaché à SON car (gare, jour, heure du départ).
-- Les gares sur la route voient les cars qui arrivent : colis à descendre chez elles, passagers qui descendent.
alter table public.colis add column if not exists car_gare_id bigint references public.gares (id) on delete set null;
alter table public.colis add column if not exists car_jour date;
alter table public.colis add column if not exists car_heure text;
create index if not exists colis_car on public.colis (company_id, car_gare_id, car_jour, car_heure);

-- Scan rapide : à l'embarquement, on note le car (heure choisie ; sinon celle du billet lié au colis).
drop function if exists public.scan_lot(text, text[], text);
create or replace function public.scan_lot(p_mode text, p_numeros text[], p_notes text default null,
                                           p_heure text default null, p_jour date default null)
returns table (r_numero text, r_ok boolean, r_message text, r_statut text)
language plpgsql security definer set search_path = public as $$
declare
  nums text[];
  n text;
  c public.colis;
  h text;
begin
  if app_role() is null or app_role() = 'superadmin' then raise exception 'Non autorisé'; end if;
  if p_mode not in ('embarquement', 'dechargement') then raise exception 'Mode inconnu : %', p_mode; end if;

  select coalesce(array_agg(distinct upper(trim(x))), '{}') into nums
  from unnest(coalesce(p_numeros, '{}')) as x where trim(x) <> '';

  foreach n in array nums loop
    select * into c from public.colis
    where (colis.numero = n or colis.numero_provisoire = n) and colis.company_id = app_company_id()
    limit 1;
    if not found then
      return query select n, false, 'Colis introuvable'::text, null::text;
      continue;
    end if;
    if app_role() not in ('admin', 'barragiste', 'convoyeur') and app_gare_id() not in (c.gare_depart_id, c.gare_arrivee_id) then
      return query select n, false, 'Colis d''une autre gare'::text, c.statut;
      continue;
    end if;

    if p_mode = 'embarquement' then
      if c.statut <> 'enregistre' then
        return query select n, false, ('Statut actuel : ' || c.statut)::text, c.statut;
        continue;
      end if;
      h := nullif(trim(coalesce(p_heure, '')), '');
      if h is null and c.billet_numero is not null then
        select nullif(trim(t.heure_depart), '') into h from tickets t
         where t.numero = c.billet_numero and t.company_id = c.company_id limit 1;
      end if;
      perform set_config('vipcolis.bypass', 'on', true);
      update public.colis set statut = 'charge',
             car_gare_id = coalesce(app_gare_id(), c.gare_depart_id),
             car_jour = coalesce(p_jour, (now() at time zone 'Africa/Ouagadougou')::date),
             car_heure = coalesce(h, 'Sans heure')
       where id = c.id;
      perform set_config('vipcolis.bypass', 'off', true);
      insert into public.historique_colis (colis_id, statut, notes, agent_id)
      values (c.id, 'charge', coalesce(p_notes, 'Embarquement' || coalesce(' car de ' || h, '') || ' (scan rapide)'), auth.uid());
      return query select n, true, ('Embarqué' || coalesce(' · car de ' || h, ''))::text, 'charge'::text;
    else
      if c.statut not in ('charge', 'en_route') then
        return query select n, false, ('Statut actuel : ' || c.statut)::text, c.statut;
        continue;
      end if;
      if c.statut = 'charge' then
        insert into public.historique_colis (colis_id, statut, notes, agent_id)
        values (c.id, 'en_route', 'Départ (ajouté automatiquement au déchargement)', auth.uid());
      end if;
      perform set_config('vipcolis.bypass', 'on', true);
      update public.colis set statut = 'arrive' where id = c.id;
      perform set_config('vipcolis.bypass', 'off', true);
      insert into public.historique_colis (colis_id, statut, notes, agent_id)
      values (c.id, 'arrive', coalesce(p_notes, 'Déchargement (scan rapide)'), auth.uid());
      return query select n, true, 'Déchargé'::text, 'arrive'::text;
    end if;
  end loop;
end $$;
revoke all on function public.scan_lot(text, text[], text, text, date) from public, anon;
grant execute on function public.scan_lot(text, text[], text, text, date) to authenticated;

-- Cars en route vers une gare : pour chaque car (gare de départ, jour, heure) qui transporte au moins un
-- colis pour cette gare : colis à descendre ici, total des colis du car, passagers qui descendent ici.
create or replace function public.cars_en_route(p_gare bigint default null)
returns json
language plpgsql stable security definer set search_path = public as $$
declare g bigint := public._gare_autorisee(p_gare); cid bigint := app_company_id();
begin
  if app_role() is null or app_role() = 'superadmin' then raise exception 'Non autorisé'; end if;
  return coalesce((
    select json_agg(x order by x.jour desc, x.heure)
      from (
        select k.car_gare_id, gd.nom as gare_depart, k.car_jour as jour, k.car_heure as heure,
               (select count(*) from colis c2 where c2.company_id = cid and c2.car_gare_id = k.car_gare_id
                   and c2.car_jour = k.car_jour and c2.car_heure = k.car_heure
                   and c2.statut in ('charge', 'en_route'))::int as total_colis,
               (select count(*) from tickets t where t.company_id = cid and t.gare_depart_id = k.car_gare_id
                   and t.date_voyage = k.car_jour and t.statut <> 'annule' and t.gare_arrivee_id = g
                   and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = k.car_heure)::int as passagers_ici,
               (select json_agg(json_build_object(
                         'numero', c.numero, 'description', c.description, 'nombre', c.nombre,
                         'destinataire', c.destinataire_nom, 'telephone', c.destinataire_telephone,
                         'expediteur', c.expediteur_nom, 'prix', c.prix, 'statut', c.statut,
                         'fragile', coalesce(c.notes, '') ilike 'FRAGILE%') order by c.numero)
                  from colis c where c.company_id = cid and c.car_gare_id = k.car_gare_id
                   and c.car_jour = k.car_jour and c.car_heure = k.car_heure
                   and c.statut in ('charge', 'en_route') and c.gare_arrivee_id = g) as a_descendre
          from (select distinct c.car_gare_id, c.car_jour, c.car_heure from colis c
                 where c.company_id = cid and c.gare_arrivee_id = g and c.statut in ('charge', 'en_route')
                   and c.car_gare_id is not null and c.car_jour >= current_date - 3) k
          left join gares gd on gd.id = k.car_gare_id
      ) x), '[]'::json);
end $$;
revoke all on function public.cars_en_route(bigint) from public, anon;
grant execute on function public.cars_en_route(bigint) to authenticated;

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
    'gare_id', g,
    'gare', (select nom from gares where id = g),
    'jour', p_jour,
    'heure', h,
    'destinations', (select coalesce(string_agg(nom, ', ' order by nom), '') from gares where id = any (dest)),
    'convoyeur', (select r.convoyeur from depart_rapports r where r.company_id = cid and r.gare_id = g
                    and r.jour = p_jour and r.heure = h order by r.id desc limit 1),
    'chauffeur', (select r.chauffeur from depart_rapports r where r.company_id = cid and r.gare_id = g
                    and r.jour = p_jour and r.heure = h order by r.id desc limit 1),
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
    'passagers', coalesce((
      select json_agg(json_build_object(
               'numero', t.numero, 'nom', t.client_nom, 'telephone', t.client_telephone, 'siege', t.siege,
               'destination', ga.nom, 'prix', t.prix, 'mode_paiement', t.mode_paiement, 'gratuit', t.gratuit,
               'monnaie_due', case when t.monnaie_rendue_le is null then t.monnaie_due else 0 end,
               'embarque', t.nb_verifications > 0, 'verifie_le', t.derniere_verification)
             order by (t.nb_verifications > 0), nullif(regexp_replace(coalesce(t.siege, ''), '\D', '', 'g'), '')::int nulls last, t.client_nom)
        from tickets t left join gares ga on ga.id = t.gare_arrivee_id
       where t.numero = any (nums) and t.company_id = cid), '[]'::json),
    'colis', coalesce((
      select json_agg(json_build_object(
               'numero', c.numero, 'description', c.description, 'nombre', c.nombre, 'destination', ga.nom,
               'expediteur', c.expediteur_nom, 'destinataire', c.destinataire_nom, 'statut', c.statut,
               'prix', c.prix, 'mode_paiement', c.mode_paiement,
               'charge', c.statut <> 'enregistre', 'date_envoi', c.date_envoi)
             order by (c.statut <> 'enregistre'), ga.nom, c.numero)
        from colis c left join gares ga on ga.id = c.gare_arrivee_id
       where c.company_id = cid and c.statut <> 'annule'
         and ((c.car_gare_id = g and c.car_jour = p_jour and c.car_heure = h)
          or (c.gare_depart_id = g and c.car_heure is null and (c.billet_numero = any (nums)
              or ((cardinality(dest) = 0 or c.gare_arrivee_id = any (dest))
                  and (c.date_envoi = p_jour or (c.statut = 'enregistre' and c.date_envoi between p_jour - 7 and p_jour))))))),
      '[]'::json));
end $$;
revoke all on function public.bordereau(bigint, date, text) from public, anon;
grant execute on function public.bordereau(bigint, date, text) to authenticated;

notify pgrst, 'reload schema';
