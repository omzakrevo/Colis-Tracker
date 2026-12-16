-- Suppression définitive d'un billet (doublon) par l'administrateur, avec journal.
-- « Annuler » garde le billet (statut = annulé) ; ici l'administrateur retire vraiment le billet
-- du système. On en conserve une copie complète dans un journal (tickets_supprimes) : qui, quand,
-- pourquoi, et toutes les données du billet, au cas où il faudrait retrouver l'information.

create table if not exists public.tickets_supprimes (
  id            bigserial primary key,
  ticket_id     bigint not null,
  company_id    bigint not null,
  numero        text,
  client_nom    text,
  client_telephone text,
  gare_depart_id   bigint,
  gare_arrivee_id  bigint,
  date_voyage   date,
  heure_depart  text,
  siege         text,
  prix          numeric,
  mode_paiement text,
  vendeur_id    uuid,
  cree_le       timestamptz,   -- created_at du billet d'origine
  donnees       jsonb not null, -- copie complète de la ligne supprimée
  supprime_par  uuid,
  supprime_le   timestamptz not null default now(),
  motif         text
);

alter table public.tickets_supprimes enable row level security;

drop policy if exists tickets_supprimes_lecture on public.tickets_supprimes;
create policy tickets_supprimes_lecture on public.tickets_supprimes for select
  using (company_id = public.app_company_id() and public.app_role() in ('admin', 'superadmin'));

create or replace function public.supprimer_ticket(p_id bigint, p_motif text default null)
returns void language plpgsql security definer set search_path = public as $$
declare t public.tickets; cid bigint := public.app_company_id();
begin
  if public.app_role() not in ('admin', 'superadmin') then
    raise exception 'Seul un administrateur peut supprimer un billet';
  end if;
  select * into t from public.tickets where id = p_id and company_id = cid;
  if not found then raise exception 'Billet introuvable'; end if;
  -- Un billet rattaché à un colis ne peut pas être supprimé (le colis deviendrait orphelin).
  if exists (select 1 from public.colis c
               where c.company_id = cid and c.billet_numero = t.numero and c.statut <> 'annule') then
    raise exception 'Des colis sont liés à ce billet : traitez-les d''abord.';
  end if;

  insert into public.tickets_supprimes (
    ticket_id, company_id, numero, client_nom, client_telephone,
    gare_depart_id, gare_arrivee_id, date_voyage, heure_depart, siege,
    prix, mode_paiement, vendeur_id, cree_le, donnees, supprime_par, motif)
  values (
    t.id, t.company_id, t.numero, t.client_nom, t.client_telephone,
    t.gare_depart_id, t.gare_arrivee_id, t.date_voyage, t.heure_depart, t.siege,
    t.prix, t.mode_paiement, t.vendeur_id, t.created_at, to_jsonb(t), auth.uid(),
    nullif(trim(coalesce(p_motif, '')), ''));

  delete from public.paiements_en_ligne where ticket_id = p_id;
  -- ticket_verifications et sms_outbox partent en cascade.
  delete from public.tickets where id = p_id;
end $$;

notify pgrst, 'reload schema';
