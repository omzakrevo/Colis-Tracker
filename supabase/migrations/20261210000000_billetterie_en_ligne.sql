-- Billetterie en ligne : chaque compagnie a un lien public où le client choisit
-- gare départ → arrivée → départ, paie par SAS Pay, et reçoit son billet (QR) sur
-- son téléphone. Le billet acheté en ligne est un ticket normal, scannable à la gare.
-- Place attribuée APRÈS paiement (le trigger existant choisit la place libre).
-- Argent : un compte SAS Pay unique (plateforme) ; chaque vente reste rattachée à sa compagnie.
set role postgres;

-- ───────────────────────── 1. Lien public par compagnie ─────────────────────────
alter table public.companies add column if not exists lien_public   text unique;
alter table public.companies add column if not exists vente_en_ligne boolean not null default true;

create or replace function public._slug_compagnie(p_nom text) returns text
language plpgsql set search_path = public as $$
declare base text; s text; n int := 0;
begin
  base := lower(regexp_replace(coalesce(p_nom, 'compagnie'), '[^a-zA-Z0-9]+', '-', 'g'));
  base := nullif(trim(both '-' from base), '');
  if base is null then base := 'compagnie'; end if;
  base := left(base, 40);
  loop
    s := base || '-' || substr(md5(random()::text || clock_timestamp()::text), 1, 4);
    exit when not exists (select 1 from public.companies where lien_public = s);
    n := n + 1; exit when n > 25;
  end loop;
  return s;
end $$;

update public.companies set lien_public = public._slug_compagnie(nom) where lien_public is null;

create or replace function public.companies_lien_public() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.lien_public is null then new.lien_public := public._slug_compagnie(new.nom); end if;
  return new;
end $$;
drop trigger if exists companies_lien_public on public.companies;
create trigger companies_lien_public before insert on public.companies
  for each row execute function public.companies_lien_public();

-- ───────────────────────── 2. Paiements en ligne ─────────────────────────
create table if not exists public.paiements_en_ligne (
  id               bigint generated always as identity primary key,
  ref              uuid not null default gen_random_uuid() unique,
  company_id       bigint not null references public.companies(id) on delete cascade,
  gare_depart_id   bigint not null references public.gares(id),
  gare_arrivee_id  bigint not null references public.gares(id),
  date_voyage      date   not null,
  heure_depart     text,
  client_nom       text   not null,
  client_telephone text   not null,
  montant          numeric(12, 2) not null check (montant >= 0),
  statut           text   not null default 'en_attente'
                     check (statut in ('en_attente', 'paye', 'echec', 'complet', 'rembourse')),
  session_id       text,
  detail           text,
  ticket_id        bigint references public.tickets(id),
  ticket_numero    text,
  created_at       timestamptz not null default now(),
  paye_at          timestamptz
);
create index if not exists paiements_en_ligne_company_idx on public.paiements_en_ligne(company_id, created_at desc);
create index if not exists paiements_en_ligne_attente_idx on public.paiements_en_ligne(statut) where statut = 'en_attente';
alter table public.paiements_en_ligne enable row level security;  -- aucune policy : accès seulement via fonctions SECURITY DEFINER

-- ───────────────────────── 3. Rôle de service (API billetterie) ─────────────────────────
-- Mot de passe défini à part sur le serveur (jamais dans le dépôt).
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'tchi_billet') then
    create role tchi_billet login;
  end if;
end $$;
grant usage on schema public to tchi_billet;

-- ───────────────────────── 4. Fonctions publiques (appelées par le service) ─────────────────────────
-- Toutes en SECURITY DEFINER : le rôle tchi_billet n'a AUCUN accès direct aux tables.

-- Compagnie + trajets proposés (pour construire le formulaire).
create or replace function public.billet_offre(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_co public.companies; v jsonb;
begin
  select * into v_co from public.companies
    where lien_public = p_token and statut = 'actif' and vente_en_ligne;
  if not found then return null; end if;
  select jsonb_build_object(
    'compagnie', jsonb_build_object('nom', v_co.nom, 'ville', v_co.ville, 'telephone', v_co.telephone),
    'trajets', coalesce((
      select jsonb_agg(jsonb_build_object(
               'depart_id',   t.gare_depart_id,
               'depart',      gd.nom, 'depart_ville', gd.ville,
               'arrivee_id',  t.gare_arrivee_id,
               'arrivee',     ga.nom, 'arrivee_ville', ga.ville,
               'prix',        t.prix,
               'horaires',    t.horaires)
             order by gd.nom, ga.nom)
      from public.trajets t
      join public.gares gd on gd.id = t.gare_depart_id
      join public.gares ga on ga.id = t.gare_arrivee_id
      where t.company_id = v_co.id), '[]'::jsonb)
  ) into v;
  return v;
end $$;

-- Places restantes pour un départ précis (place attribuée après paiement → on compte les tickets).
create or replace function public.billet_dispo(
  p_token text, p_depart bigint, p_arrivee bigint, p_date date, p_heure text) returns integer
language plpgsql security definer set search_path = public as $$
declare v_co bigint; v_cap integer; v_pris integer; h text := coalesce(nullif(trim(coalesce(p_heure, '')), ''), '');
begin
  select id into v_co from public.companies where lien_public = p_token and statut = 'actif' and vente_en_ligne;
  if v_co is null then return 0; end if;
  select coalesce(capacite, 50) into v_cap from public.trajets
    where company_id = v_co and gare_depart_id = p_depart and gare_arrivee_id = p_arrivee;
  if v_cap is null then return 0; end if;
  select count(*) into v_pris from public.tickets
    where company_id = v_co and gare_depart_id = p_depart and gare_arrivee_id = p_arrivee
      and date_voyage = p_date and coalesce(heure_depart, '') = h and statut <> 'annule';
  return greatest(v_cap - v_pris, 0);
end $$;

-- Crée un paiement en attente. Renvoie la référence + le montant.
create or replace function public.billet_payer(
  p_token text, p_depart bigint, p_arrivee bigint, p_date date, p_heure text,
  p_nom text, p_tel text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_co public.companies; v_prix numeric(12,2); v_hor text[];
        v_nom text := nullif(trim(coalesce(p_nom, '')), ''); v_tel text := regexp_replace(coalesce(p_tel, ''), '[^0-9]', '', 'g');
        h text := coalesce(nullif(trim(coalesce(p_heure, '')), ''), ''); v_ref uuid;
begin
  select * into v_co from public.companies where lien_public = p_token and statut = 'actif' and vente_en_ligne;
  if not found then raise exception 'Compagnie introuvable ou vente en ligne désactivée.'; end if;
  if v_nom is null or length(v_nom) < 2 then raise exception 'Nom du client requis.'; end if;
  if length(v_tel) < 8 then raise exception 'Numéro de téléphone invalide.'; end if;
  if p_date < current_date then raise exception 'La date de voyage est déjà passée.'; end if;
  if p_date > current_date + 90 then raise exception 'Date trop lointaine.'; end if;
  select prix, horaires into v_prix, v_hor from public.trajets
    where company_id = v_co.id and gare_depart_id = p_depart and gare_arrivee_id = p_arrivee;
  if v_prix is null then raise exception 'Trajet indisponible.'; end if;
  if coalesce(array_length(v_hor, 1), 0) > 0 and (h = '' or not (h = any (v_hor))) then
    raise exception 'Heure de départ invalide.';
  end if;
  insert into public.paiements_en_ligne
    (company_id, gare_depart_id, gare_arrivee_id, date_voyage, heure_depart, client_nom, client_telephone, montant)
    values (v_co.id, p_depart, p_arrivee, p_date, nullif(h, ''), v_nom, v_tel, v_prix)
    returning ref into v_ref;
  return jsonb_build_object('ref', v_ref, 'montant', v_prix, 'compagnie', v_co.nom);
end $$;

-- Enregistre l'identifiant de session SAS Pay.
create or replace function public.billet_session(p_ref uuid, p_session text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.paiements_en_ligne set session_id = p_session where ref = p_ref and statut = 'en_attente';
end $$;

-- Marque un paiement échoué.
create or replace function public.billet_echec(p_ref uuid, p_detail text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.paiements_en_ligne set statut = 'echec', detail = p_detail where ref = p_ref and statut = 'en_attente';
end $$;

-- Confirme un paiement : crée le ticket (place attribuée par le trigger). Idempotent.
create or replace function public.billet_confirmer(p_ref uuid, p_detail text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.paiements_en_ligne; v_id bigint; v_num text;
begin
  select * into p from public.paiements_en_ligne where ref = p_ref for update;
  if not found then return jsonb_build_object('ok', false, 'message', 'Paiement introuvable.'); end if;
  if p.statut = 'paye' then
    return jsonb_build_object('ok', true, 'numero', p.ticket_numero, 'statut', 'paye');
  end if;
  if p.statut not in ('en_attente') then
    return jsonb_build_object('ok', false, 'statut', p.statut, 'message', 'Paiement non payable.');
  end if;
  begin
    insert into public.tickets
      (company_id, client_nom, client_telephone, gare_depart_id, gare_arrivee_id, date_voyage, heure_depart, prix)
      values (p.company_id, p.client_nom, p.client_telephone, p.gare_depart_id, p.gare_arrivee_id,
              p.date_voyage, p.heure_depart, p.montant)
      returning id, numero into v_id, v_num;
  exception when others then
    update public.paiements_en_ligne
      set statut = 'complet', detail = coalesce(p_detail, '') || ' / ' || SQLERRM where ref = p_ref;
    return jsonb_build_object('ok', false, 'statut', 'complet', 'message', SQLERRM);
  end;
  update public.paiements_en_ligne
    set statut = 'paye', ticket_id = v_id, ticket_numero = v_num, paye_at = now(), detail = p_detail
    where ref = p_ref;
  return jsonb_build_object('ok', true, 'numero', v_num, 'statut', 'paye');
end $$;

-- Paiements en attente récents à revérifier (pour le webhook / le filet de sécurité).
create or replace function public.billet_en_attente() returns table (ref uuid, session_id text)
language sql security definer set search_path = public as $$
  select ref, session_id from public.paiements_en_ligne
   where statut = 'en_attente' and session_id is not null and created_at > now() - interval '2 hours'
   order by id desc limit 50;
$$;

-- État d'un paiement / billet (pour la page de billet et le retour de paiement).
create or replace function public.billet_etat(p_ref uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.paiements_en_ligne; v jsonb;
begin
  select * into p from public.paiements_en_ligne where ref = p_ref;
  if not found then return null; end if;
  select jsonb_build_object(
    'statut',   p.statut,
    'numero',   p.ticket_numero,
    'nom',      p.client_nom,
    'telephone',p.client_telephone,
    'compagnie',(select nom from public.companies where id = p.company_id),
    'depart',   (select nom from public.gares where id = p.gare_depart_id),
    'depart_ville', (select ville from public.gares where id = p.gare_depart_id),
    'arrivee',  (select nom from public.gares where id = p.gare_arrivee_id),
    'arrivee_ville',(select ville from public.gares where id = p.gare_arrivee_id),
    'date',     to_char(p.date_voyage, 'DD/MM/YYYY'),
    'heure',    coalesce(p.heure_depart, ''),
    'siege',    coalesce((select siege from public.tickets where id = p.ticket_id), ''),
    'prix',     p.montant
  ) into v;
  return v;
end $$;

revoke all on function public.billet_offre(text)                                   from public, anon, authenticated;
revoke all on function public.billet_dispo(text, bigint, bigint, date, text)        from public, anon, authenticated;
revoke all on function public.billet_payer(text, bigint, bigint, date, text, text, text) from public, anon, authenticated;
revoke all on function public.billet_session(uuid, text)                            from public, anon, authenticated;
revoke all on function public.billet_echec(uuid, text)                              from public, anon, authenticated;
revoke all on function public.billet_confirmer(uuid, text)                          from public, anon, authenticated;
revoke all on function public.billet_en_attente()                                   from public, anon, authenticated;
revoke all on function public.billet_etat(uuid)                                     from public, anon, authenticated;

grant execute on function public.billet_offre(text)                                 to tchi_billet;
grant execute on function public.billet_dispo(text, bigint, bigint, date, text)      to tchi_billet;
grant execute on function public.billet_payer(text, bigint, bigint, date, text, text, text) to tchi_billet;
grant execute on function public.billet_session(uuid, text)                          to tchi_billet;
grant execute on function public.billet_echec(uuid, text)                            to tchi_billet;
grant execute on function public.billet_confirmer(uuid, text)                        to tchi_billet;
grant execute on function public.billet_en_attente()                                 to tchi_billet;
grant execute on function public.billet_etat(uuid)                                   to tchi_billet;

reset role;
