-- Places partagées sur tout le bus (et non par destination).
-- Un même départ (compagnie + gare de départ + date + heure) est UN seul bus : les places 1..N
-- sont partagées par toutes les destinations desservies (Bobo, Banfora, Sindou… sont sur la même route).
-- Avant, la clé des places incluait la gare d'arrivée : chaque destination renumérotait à partir de 1,
-- si bien qu'un passager pour Banfora et un passager pour Bobo pouvaient recevoir « siège 1 » sur le
-- même car, et l'attribution automatique proposait des places déjà occupées par une autre destination.
-- Correctif : le verrou, la liste des places prises et la capacité portent désormais sur le départ
-- entier, sans la gare d'arrivée. (Capacité inchangée : c'est la taille du car, identique quelle que
-- soit la destination.) Comportement place demandée / sans place inchangé par ailleurs.

create or replace function public.tickets_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  cap integer; prises integer[]; n integer;
  s text := nullif(trim(coalesce(new.siege, '')), '');
  h text := coalesce(nullif(trim(coalesce(new.heure_depart, '')), ''), '');
begin
  new.numero := 'BIL-' || extract(year from now())::int || '-' || nextval('public.ticket_numero_seq');
  new.statut := 'emis';
  new.vendeur_id := coalesce(auth.uid(), new.vendeur_id);
  if public.app_company_id() is not null then new.company_id := public.app_company_id(); end if;

  -- Nouvel envoi d'un billet déjà créé (réponse perdue) : on laisse la contrainte d'unicité le reconnaître.
  if new.client_ref is not null and exists (select 1 from public.tickets x where x.client_ref = new.client_ref) then
    return new;
  end if;

  if new.gratuit then
    perform pg_advisory_xact_lock(hashtextextended('fidelite|' || new.company_id || '|' || public._tel_cle(new.client_telephone), 0));
    if not public._fidelite_ok(new.company_id, new.client_telephone) then
      raise exception 'Voyage gratuit non disponible pour ce client';
    end if;
    new.prix := 0;
  end if;

  -- Un seul bus par départ : le verrou et les places prises portent sur le départ entier
  -- (compagnie + gare de départ + date + heure), toutes destinations confondues.
  perform pg_advisory_xact_lock(hashtextextended(
    new.company_id || '|' || new.gare_depart_id || '|' || new.date_voyage || '|' || h, 0));
  cap := public._places_capacite(new.company_id, new.gare_depart_id, new.gare_arrivee_id);
  select coalesce(array_agg(t.siege::integer), '{}'::integer[]) into prises
    from public.tickets t
   where t.company_id = new.company_id and t.gare_depart_id = new.gare_depart_id
     and t.date_voyage = new.date_voyage and coalesce(t.heure_depart, '') = h
     and t.statut <> 'annule' and t.siege ~ '^[0-9]{1,3}$';

  if s is not null then
    if s !~ '^[0-9]{1,3}$' then raise exception 'Numéro de place invalide'; end if;
    n := s::integer;
    -- Place demandée indisponible (déjà prise ou hors capacité) : on ne refuse pas la vente,
    -- on attribue la prochaine place libre. Si le car est complet, on attribue au-delà de la capacité.
    if n < 1 or n > cap or n = any (prises) then
      select min(g) into n from generate_series(1, cap) g where g <> all (prises);
      if n is null then
        n := greatest(cap, coalesce((select max(x) from unnest(prises) x), 0)) + 1;
      end if;
    end if;
  else
    select min(g) into n from generate_series(1, cap) g where g <> all (prises);
    if n is null then raise exception 'Trajet plein : les % places sont attribuées', cap; end if;
  end if;
  new.siege := n::text;
  return new;
end $$;

revoke execute on function public.tickets_before_insert() from public, anon, authenticated;

notify pgrst, 'reload schema';
