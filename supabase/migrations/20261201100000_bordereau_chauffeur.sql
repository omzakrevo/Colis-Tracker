-- Bordereau (feuille de route) : délivré par le chef de gare, avec le convoyeur ET le chauffeur
-- (choisis dans la liste ou écrits à la main).
alter table public.depart_rapports add column if not exists chauffeur text not null default '';

-- Qui délivre : administrateur, chef de gare ; un guichetier seulement si sa gare n'a pas de chef de gare actif.
create or replace function public._peut_delivrer_bordereau(p_gare bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select app_role() in ('admin', 'chef_gare')
      or (app_role() in ('guichet', 'agent') and not exists (
            select 1 from vip_profiles p where p.company_id = app_company_id() and p.gare_id = p_gare
               and p.role = 'chef_gare' and p.actif))
$$;
revoke all on function public._peut_delivrer_bordereau(bigint) from public, anon;
grant execute on function public._peut_delivrer_bordereau(bigint) to authenticated;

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
       where c.company_id = cid and c.gare_depart_id = g and c.statut <> 'annule'
         and (c.billet_numero = any (nums)
              or ((cardinality(dest) = 0 or c.gare_arrivee_id = any (dest))
                  and (c.date_envoi = p_jour or (c.statut = 'enregistre' and c.date_envoi between p_jour - 7 and p_jour))))),
      '[]'::json));
end $$;
revoke all on function public.bordereau(bigint, date, text) from public, anon;
grant execute on function public.bordereau(bigint, date, text) to authenticated;

create or replace function public.imprimer_rapport_depart(p_gare bigint, p_jour date, p_heure text, p_convoyeur text,
                                                          p_chauffeur text)
returns json
language plpgsql security definer set search_path = public as $$
declare b json; g bigint := public._gare_autorisee(p_gare); h text := coalesce(nullif(trim(p_heure), ''), 'Sans heure');
begin
  if not public._peut_delivrer_bordereau(g) then
    raise exception 'Seul le chef de gare délivre le bordereau';
  end if;
  b := public.bordereau(g, p_jour, h);
  insert into depart_rapports (company_id, gare_id, jour, heure, convoyeur, chauffeur, passagers, montant, imprime_par)
  values (app_company_id(), g, p_jour, h, left(trim(coalesce(p_convoyeur, '')), 80), left(trim(coalesce(p_chauffeur, '')), 80),
          json_array_length(b -> 'passagers'),
          coalesce((select sum((x ->> 'prix')::numeric) from json_array_elements(b -> 'passagers') x), 0),
          auth.uid());
  return public.bordereau(g, p_jour, h);
end $$;
revoke all on function public.imprimer_rapport_depart(bigint, date, text, text, text) from public, anon;
grant execute on function public.imprimer_rapport_depart(bigint, date, text, text, text) to authenticated;

-- Ancienne version de l'appli (sans chauffeur).
create or replace function public.imprimer_rapport_depart(p_gare bigint, p_jour date, p_heure text, p_convoyeur text)
returns json language sql security definer set search_path = public as $$
  select public.imprimer_rapport_depart(p_gare, p_jour, p_heure, p_convoyeur, '')
$$;

notify pgrst, 'reload schema';
