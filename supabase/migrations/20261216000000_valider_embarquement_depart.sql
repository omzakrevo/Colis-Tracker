-- Point 4 : validation globale de l'embarquement d'un départ, sans scan des billets.
-- Quand la vérification par scan échoue (QR illisible, pas de réseau, affluence),
-- l'administrateur peut déclarer « tous les passagers sont montés » pour un départ.
-- On marque alors comme vérifiés tous les billets non encore vérifiés de ce départ,
-- exactement comme le ferait un scan (nb_verifications, derniere_verification, trace).

create or replace function public.valider_embarquement_depart(p_gare bigint, p_jour date, p_heure text)
returns integer
language plpgsql security definer set search_path = public as $$
declare
  cid bigint := public.app_company_id();
  g bigint;
  h text := coalesce(nullif(trim(p_heure), ''), 'Sans heure');
  n integer := 0;
begin
  -- Réservé à l'administrateur de la compagnie.
  if public.app_role() is distinct from 'admin' or cid is null then
    raise exception 'Non autorisé';
  end if;
  if p_gare is null or not exists (select 1 from public.gares where id = p_gare and company_id = cid) then
    raise exception 'Gare introuvable';
  end if;
  g := p_gare;

  -- Trace de la validation (une par billet non encore vérifié), comme un scan.
  insert into public.ticket_verifications (ticket_id, company_id, user_id, verifie_le, ref)
  select t.id, t.company_id, auth.uid(), now(), null
    from public.tickets t
   where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour
     and t.statut <> 'annule'
     and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h
     and t.nb_verifications = 0;
  get diagnostics n = row_count;

  update public.tickets t set nb_verifications = 1, derniere_verification = now()
   where t.company_id = cid and t.gare_depart_id = g and t.date_voyage = p_jour
     and t.statut <> 'annule'
     and coalesce(nullif(trim(t.heure_depart), ''), 'Sans heure') = h
     and t.nb_verifications = 0;

  return n;
end $$;

revoke all on function public.valider_embarquement_depart(bigint, date, text) from public, anon;
grant execute on function public.valider_embarquement_depart(bigint, date, text) to authenticated;

notify pgrst, 'reload schema';
