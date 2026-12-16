-- Billetterie : sélection du siège (plan du car façon Sira). La place choisie est
-- réservée le temps du paiement (20 min) pour éviter que deux clients prennent le même.
set role postgres;

alter table public.paiements_en_ligne add column if not exists siege    text;
alter table public.paiements_en_ligne add column if not exists expire_at timestamptz;

-- Sièges pris pour un départ : billets émis + réservations en ligne non expirées.
create or replace function public.billet_places(
  p_token text, p_depart bigint, p_arrivee bigint, p_date date, p_heure text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_co bigint; v_cap integer; h text := coalesce(nullif(trim(coalesce(p_heure, '')), ''), ''); pris int[];
begin
  select id into v_co from public.companies where lien_public = p_token and statut = 'actif' and vente_en_ligne;
  if v_co is null then return jsonb_build_object('capacite', 0, 'prises', '[]'::jsonb); end if;
  select coalesce(capacite, 50) into v_cap from public.trajets
    where company_id = v_co and gare_depart_id = p_depart and gare_arrivee_id = p_arrivee;
  if v_cap is null then return jsonb_build_object('capacite', 0, 'prises', '[]'::jsonb); end if;
  select coalesce(array_agg(distinct s), '{}') into pris from (
    select t.siege::int as s from public.tickets t
      where t.company_id = v_co and t.gare_depart_id = p_depart and t.gare_arrivee_id = p_arrivee
        and t.date_voyage = p_date and coalesce(t.heure_depart, '') = h
        and t.statut <> 'annule' and t.siege ~ '^[0-9]{1,3}$'
    union
    select p.siege::int from public.paiements_en_ligne p
      where p.company_id = v_co and p.gare_depart_id = p_depart and p.gare_arrivee_id = p_arrivee
        and p.date_voyage = p_date and coalesce(p.heure_depart, '') = h
        and p.statut = 'en_attente' and p.siege ~ '^[0-9]{1,3}$'
        and coalesce(p.expire_at, p.created_at + interval '20 minutes') > now()
  ) x;
  return jsonb_build_object('capacite', v_cap, 'prises', to_jsonb(pris));
end $$;
revoke all on function public.billet_places(text, bigint, bigint, date, text) from public, anon, authenticated;
grant execute on function public.billet_places(text, bigint, bigint, date, text) to tchi_billet;

-- Disponibilité = capacité − places prises (billets + réservations en cours).
create or replace function public.billet_dispo(
  p_token text, p_depart bigint, p_arrivee bigint, p_date date, p_heure text) returns integer
language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  v := public.billet_places(p_token, p_depart, p_arrivee, p_date, p_heure);
  return greatest((v->>'capacite')::int - coalesce(jsonb_array_length(v->'prises'), 0), 0);
end $$;
revoke all on function public.billet_dispo(text, bigint, bigint, date, text) from public, anon, authenticated;
grant execute on function public.billet_dispo(text, bigint, bigint, date, text) to tchi_billet;

-- Crée une réservation (en attente), avec la place choisie si fournie, réservée 20 min.
create or replace function public.billet_payer(
  p_token text, p_depart bigint, p_arrivee bigint, p_date date, p_heure text,
  p_nom text, p_tel text, p_siege text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_co public.companies; v_prix numeric(12,2); v_hor text[]; v_cap integer;
        v_nom text := nullif(trim(coalesce(p_nom, '')), ''); v_tel text := regexp_replace(coalesce(p_tel, ''), '[^0-9]', '', 'g');
        h text := coalesce(nullif(trim(coalesce(p_heure, '')), ''), ''); v_ref uuid; v_siege text; v_places jsonb; v_pris int[];
begin
  select * into v_co from public.companies where lien_public = p_token and statut = 'actif' and vente_en_ligne;
  if not found then raise exception 'Compagnie introuvable ou vente en ligne désactivée.'; end if;
  if v_nom is null or length(v_nom) < 2 then raise exception 'Nom du client requis.'; end if;
  if length(v_tel) < 8 then raise exception 'Numéro de téléphone invalide.'; end if;
  if p_date < current_date then raise exception 'La date de voyage est déjà passée.'; end if;
  if p_date > current_date + 90 then raise exception 'Date trop lointaine.'; end if;
  select prix, horaires, coalesce(capacite, 50) into v_prix, v_hor, v_cap from public.trajets
    where company_id = v_co.id and gare_depart_id = p_depart and gare_arrivee_id = p_arrivee;
  if v_prix is null then raise exception 'Trajet indisponible.'; end if;
  if coalesce(array_length(v_hor, 1), 0) > 0 and (h = '' or not (h = any (v_hor))) then
    raise exception 'Heure de départ invalide.';
  end if;
  v_places := public.billet_places(p_token, p_depart, p_arrivee, p_date, h);
  select coalesce(array_agg(value::int), '{}') into v_pris from jsonb_array_elements_text(v_places->'prises');
  v_siege := nullif(trim(coalesce(p_siege, '')), '');
  if v_siege is not null then
    if v_siege !~ '^[0-9]{1,3}$' or v_siege::int < 1 or v_siege::int > v_cap then raise exception 'Place invalide.'; end if;
    if v_siege::int = any (v_pris) then raise exception 'Cette place vient d''être prise. Choisissez-en une autre.'; end if;
  else
    if coalesce(array_length(v_pris, 1), 0) >= v_cap then raise exception 'Départ complet.'; end if;
  end if;
  insert into public.paiements_en_ligne
    (company_id, gare_depart_id, gare_arrivee_id, date_voyage, heure_depart, client_nom, client_telephone, montant, siege, expire_at)
    values (v_co.id, p_depart, p_arrivee, p_date, nullif(h, ''), v_nom, v_tel, v_prix, v_siege, now() + interval '20 minutes')
    returning ref into v_ref;
  return jsonb_build_object('ref', v_ref, 'montant', v_prix, 'compagnie', v_co.nom, 'siege', v_siege);
end $$;
revoke all on function public.billet_payer(text, bigint, bigint, date, text, text, text, text) from public, anon, authenticated;
grant execute on function public.billet_payer(text, bigint, bigint, date, text, text, text, text) to tchi_billet;

-- Confirme le paiement : crée le billet avec la place réservée (sinon place auto).
create or replace function public.billet_confirmer(p_ref uuid, p_detail text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.paiements_en_ligne; v_id bigint; v_num text;
begin
  select * into p from public.paiements_en_ligne where ref = p_ref for update;
  if not found then return jsonb_build_object('ok', false, 'message', 'Paiement introuvable.'); end if;
  if p.statut = 'paye' then return jsonb_build_object('ok', true, 'numero', p.ticket_numero, 'statut', 'paye'); end if;
  if p.statut <> 'en_attente' then return jsonb_build_object('ok', false, 'statut', p.statut, 'message', 'Paiement non payable.'); end if;
  begin
    insert into public.tickets
      (company_id, client_nom, client_telephone, gare_depart_id, gare_arrivee_id, date_voyage, heure_depart, prix, siege)
      values (p.company_id, p.client_nom, p.client_telephone, p.gare_depart_id, p.gare_arrivee_id,
              p.date_voyage, p.heure_depart, p.montant, nullif(p.siege, ''))
      returning id, numero into v_id, v_num;
  exception when others then
    update public.paiements_en_ligne set statut = 'complet', detail = coalesce(p_detail, '') || ' / ' || SQLERRM where ref = p_ref;
    return jsonb_build_object('ok', false, 'statut', 'complet', 'message', SQLERRM);
  end;
  update public.paiements_en_ligne
    set statut = 'paye', ticket_id = v_id, ticket_numero = v_num, paye_at = now(), detail = p_detail where ref = p_ref;
  return jsonb_build_object('ok', true, 'numero', v_num, 'statut', 'paye');
end $$;
revoke all on function public.billet_confirmer(uuid, text) from public, anon, authenticated;
grant execute on function public.billet_confirmer(uuid, text) to tchi_billet;

reset role;
