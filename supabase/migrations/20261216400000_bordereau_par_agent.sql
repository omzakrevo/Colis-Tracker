-- Bordereau par agent : chaque agent/guichet ne voit que SES ventes (billets qu'il a vendus,
-- colis qu'il a enregistrés) ; le chef de gare, l'administrateur et le comptable voient toute la
-- gare et peuvent filtrer par agent. On ajoute à chaque passager son vendeur, et un récapitulatif
-- 'agents' (nb de billets et somme par agent) pour le filtre côté application.

create or replace function public.bordereau(p_gare bigint, p_jour date, p_heure text)
 returns json
 language plpgsql
 stable security definer
 set search_path to 'public'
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
    union
    select tr.gare_arrivee_id from trajets tr
     where tr.company_id = cid and tr.gare_depart_id = g and h = any (select trim(x) from unnest(coalesce(tr.horaires, '{}')) x)) s;
  select coalesce(array_agg(t.numero), '{}') into nums from tickets t
   where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour and t.statut <> 'annule'
     and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h
     and (v_tout or t.vendeur_id = uid);

  return json_build_object(
    'gare_id', g,
    'gare', (select nom from gares where id = g),
    'jour', p_jour,
    'heure', h,
    'voit_tout', v_tout,
    'moi_id', uid,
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
    'agents', coalesce((
      select json_agg(json_build_object('id', x.vid, 'nom', x.nom, 'nb', x.nb, 'somme', x.somme) order by x.nom)
        from (select t.vendeur_id vid, max(vp.nom) nom, count(*) nb, sum(t.prix) somme
                from tickets t left join vip_profiles vp on vp.id = t.vendeur_id
               where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour
                 and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h and t.statut <> 'annule'
                 and (v_tout or t.vendeur_id = uid)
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
         and ((c.car_gare_id = g and c.car_jour = p_jour and c.car_heure = h)
          or (c.gare_depart_id = g and c.car_heure is null and (c.billet_numero = any (nums)
              or ((cardinality(dest) = 0 or c.gare_arrivee_id = any (dest))
                  and (c.date_envoi = p_jour or (c.statut = 'enregistre' and c.date_envoi between p_jour - 7 and p_jour))))))),
      '[]'::json));
end $function$;

notify pgrst, 'reload schema';
