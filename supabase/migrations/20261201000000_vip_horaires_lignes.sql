-- VIP Colis (company 1) : heures de départ des deux lignes.
-- Ligne Sobara : Bobo → Toussiana → Banfora → Sindou → Douna → Timba → … → Sobara (et Niankorodougou).
--   Départs de Bobo : 08:00, 10:00, 15:00, 16:30 · départs vers Bobo : 07:00, 10:00, 15:00, 18:00.
-- Ligne Baguera : mêmes arrêts jusqu'à Timba, puis Lera → N'Para → Loumana → Baguera.
--   Départs de Bobo : 08:00, 14:00 · départs vers Bobo : 08:00, 14:30 (libellés « … Baguera »
--   pour ne pas confondre avec le car de 08:00 de la ligne Sobara).
-- L'heure d'un billet est celle du car (heure de départ de sa gare d'origine), même pour un arrêt en route.
-- Crée aussi les trajets retour vers Bobo qui manquaient (même prix que l'aller).
-- Heures de trajet : « HH:MM » ou « HH:MM Ligne » (deux cars à la même heure depuis Bobo).
create or replace function public.trajets_before_write() returns trigger
language plpgsql as $f$
declare h text; m text[]; ok text[] := '{}';
begin
  if public.app_company_id() is not null then new.company_id := public.app_company_id(); end if;
  -- heures valides (HH:MM, suivi éventuellement d'un nom de ligne), triées, sans doublon
  foreach h in array coalesce(new.horaires, '{}') loop
    m := regexp_match(trim(h), '^([01]?[0-9]|2[0-3])[:hH]([0-5][0-9])(?:\s+(\S.{0,19}))?$');
    if m is not null then
      ok := ok || (lpad(m[1], 2, '0') || ':' || m[2] || coalesce(' ' || trim(m[3]), ''));
    end if;
  end loop;
  new.horaires := coalesce((select array_agg(distinct x order by x) from unnest(ok) x), '{}');
  return new;
end $f$;

do $$
declare
  co constant bigint := 1;
  bobo constant bigint := 14;
  commun constant bigint[] := '{19,21,22,15,20,24,23,26}';      -- Toussiana, La Ferme, Wolokonto, Banfora, Sindou, Douna, Timba
  sobara constant bigint[] := '{18,25,27,28,29,30,31}';         -- Niankorodougou, Kawara, Kinkinkan, Bledougou, Kangoura, Tabassoni, Sobara
  baguera constant bigint[] := '{32,33,34,35,16}';              -- N'Para, Lera, Loumana, Baguera
  aller_s constant text[] := '{08:00,10:00,15:00,16:30}';
  retour_s constant text[] := '{07:00,10:00,15:00,18:00}';
  aller_b constant text[] := '{"08:00 Baguera","14:00 Baguera"}';
  retour_b constant text[] := '{"08:00 Baguera","14:30 Baguera"}';
begin
  if not exists (select 1 from companies where id = co and nom = 'VIP Colis') then return; end if;

  -- trajets retour manquants (même prix que l'aller)
  insert into trajets (company_id, gare_depart_id, gare_arrivee_id, prix, capacite)
  select co, t.gare_arrivee_id, bobo, t.prix, t.capacite from trajets t
   where t.company_id = co and t.gare_depart_id = bobo and t.gare_arrivee_id = any (commun || sobara || baguera)
  on conflict (company_id, gare_depart_id, gare_arrivee_id) do nothing;

  update trajets t set horaires = case
      -- au départ de Bobo (ou d'un arrêt commun vers une ligne)
      when (t.gare_depart_id = bobo or t.gare_depart_id = any (commun)) and t.gare_arrivee_id = any (sobara) then aller_s
      when (t.gare_depart_id = bobo or t.gare_depart_id = any (commun)) and t.gare_arrivee_id = any (baguera) then aller_b
      when t.gare_depart_id = bobo and t.gare_arrivee_id = any (commun) then aller_s || aller_b
      -- vers Bobo (ou vers un arrêt commun)
      when t.gare_depart_id = any (sobara) and (t.gare_arrivee_id = bobo or t.gare_arrivee_id = any (commun)) then retour_s
      when t.gare_depart_id = any (baguera) and (t.gare_arrivee_id = bobo or t.gare_arrivee_id = any (commun)) then retour_b
      when t.gare_depart_id = any (commun) and t.gare_arrivee_id = bobo then retour_s || retour_b
      else t.horaires end
   where t.company_id = co;

  update trajets t set horaires = (select array_agg(h order by h) from unnest(t.horaires) h)
   where t.company_id = co and cardinality(t.horaires) > 1;
end $$;
