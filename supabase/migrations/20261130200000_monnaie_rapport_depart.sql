-- 1) Monnaie : montant reçu du client, monnaie due quand le guichet n'a pas la monnaie, remboursement plus tard
--    (imprimé sur le ticket, puis reçu de remboursement).
-- 2) Rapport de départ imprimé (pour faire le compte) avec le nom du convoyeur.

-- ── 1. Monnaie sur les billets ───────────────────────────────────────────
alter table public.tickets add column if not exists montant_recu numeric(12,2);
alter table public.tickets add column if not exists monnaie_due numeric(12,2) not null default 0;
alter table public.tickets add column if not exists monnaie_rendue_le timestamptz;
alter table public.tickets add column if not exists monnaie_rendue_par uuid;
do $$ begin
  alter table public.tickets add constraint tickets_monnaie_ok
    check (monnaie_due >= 0 and (montant_recu is null or montant_recu >= 0));
exception when duplicate_object then null; end $$;

create or replace view public.tickets_detail with (security_invoker = true) as
select t.id, t.company_id, t.numero, t.client_nom, t.client_telephone, t.gare_depart_id, t.gare_arrivee_id,
       t.date_voyage, t.heure_depart, t.siege, t.prix, t.statut, t.vendeur_id, t.notes, t.client_ref,
       t.numero_provisoire, t.created_at, t.nb_verifications, t.derniere_verification, t.mode_paiement, t.gratuit,
       gd.nom as gare_depart_nom, ga.nom as gare_arrivee_nom, p.nom as vendeur_nom,
       t.montant_recu, t.monnaie_due, t.monnaie_rendue_le, pr.nom as monnaie_rendue_par_nom
  from public.tickets t
  left join public.gares gd on gd.id = t.gare_depart_id
  left join public.gares ga on ga.id = t.gare_arrivee_id
  left join public.vip_profiles p on p.id = t.vendeur_id
  left join public.vip_profiles pr on pr.id = t.monnaie_rendue_par;
grant select on public.tickets_detail to authenticated;

-- Monnaie due : jamais plus que (reçu - prix) ; incohérent → ramenée à ce maximum.
create or replace function public.tickets_monnaie_coherente() returns trigger
language plpgsql as $$
begin
  if new.montant_recu is null then
    new.monnaie_due := 0;
  else
    new.monnaie_due := least(greatest(coalesce(new.monnaie_due, 0), 0), greatest(new.montant_recu - new.prix, 0));
  end if;
  if tg_op = 'INSERT' then new.monnaie_rendue_le := null; new.monnaie_rendue_par := null; end if;
  return new;
end $$;
drop trigger if exists tickets_monnaie on public.tickets;
create trigger tickets_monnaie before insert on public.tickets
  for each row execute function public.tickets_monnaie_coherente();

-- Remboursement de la monnaie due sur un billet (gare de départ ou d'arrivée ; convoyeur et admin partout).
create or replace function public.rembourser_monnaie(p_numero text)
returns table (numero text, client_nom text, client_telephone text, gare_depart_nom text, gare_arrivee_nom text,
               date_voyage date, heure_depart text, prix numeric, montant_recu numeric, monnaie_due numeric,
               monnaie_rendue_le timestamptz, deja_rendue boolean)
language plpgsql security definer set search_path = public as $$
declare t public.tickets; deja boolean;
begin
  if app_role() is null or app_role() not in ('admin', 'chef_gare', 'guichet', 'convoyeur', 'agent') then
    raise exception 'Non autorisé';
  end if;
  select * into t from tickets x
   where (x.numero = upper(trim(p_numero)) or x.numero_provisoire = upper(trim(p_numero)))
     and x.company_id = app_company_id()
   for update;
  if not found then raise exception 'Billet introuvable'; end if;
  if app_role() in ('chef_gare', 'guichet', 'agent') and app_gare_id() not in (t.gare_depart_id, t.gare_arrivee_id) then
    raise exception 'Billet d''une autre gare';
  end if;
  if t.monnaie_due <= 0 then raise exception 'Aucune monnaie due sur ce billet'; end if;
  deja := t.monnaie_rendue_le is not null;
  if not deja then
    update tickets set monnaie_rendue_le = now(), monnaie_rendue_par = auth.uid() where id = t.id;
  end if;
  return query
    select x.numero, x.client_nom, x.client_telephone, gd.nom, ga.nom, x.date_voyage, x.heure_depart, x.prix,
           x.montant_recu, x.monnaie_due, x.monnaie_rendue_le, deja
      from tickets x left join gares gd on gd.id = x.gare_depart_id left join gares ga on ga.id = x.gare_arrivee_id
     where x.id = t.id;
end $$;
revoke all on function public.rembourser_monnaie(text) from public, anon;
grant execute on function public.rembourser_monnaie(text) to authenticated;

-- Monnaies encore dues (gare de l'utilisateur ; toutes pour l'administrateur et le convoyeur).
create or replace function public.monnaies_dues()
returns table (numero text, client_nom text, client_telephone text, gare_depart_nom text, gare_arrivee_nom text,
               date_voyage date, heure_depart text, monnaie_due numeric, vendeur_nom text)
language sql stable security definer set search_path = public as $$
  select t.numero, t.client_nom, t.client_telephone, gd.nom, ga.nom, t.date_voyage, t.heure_depart, t.monnaie_due, p.nom
    from tickets t
    left join gares gd on gd.id = t.gare_depart_id
    left join gares ga on ga.id = t.gare_arrivee_id
    left join vip_profiles p on p.id = t.vendeur_id
   where t.company_id = app_company_id() and t.monnaie_due > 0 and t.monnaie_rendue_le is null and t.statut <> 'annule'
     and app_role() in ('admin', 'chef_gare', 'guichet', 'convoyeur', 'agent', 'comptable')
     and (app_role() in ('admin', 'convoyeur', 'comptable') or app_gare_id() in (t.gare_depart_id, t.gare_arrivee_id))
   order by t.date_voyage desc, t.created_at desc
   limit 300
$$;
revoke all on function public.monnaies_dues() from public, anon;
grant execute on function public.monnaies_dues() to authenticated;

-- ── 2. Rapport de départ imprimé ─────────────────────────────────────────
create table if not exists public.depart_rapports (
  id bigint generated always as identity primary key,
  company_id bigint not null references public.companies (id) on delete cascade,
  gare_id bigint not null references public.gares (id) on delete cascade,
  jour date not null,
  heure text not null,
  convoyeur text not null default '',
  passagers integer not null default 0,
  montant numeric(12,2) not null default 0,
  imprime_par uuid,
  imprime_le timestamptz not null default now()
);
create index if not exists depart_rapports_cle on public.depart_rapports (company_id, gare_id, jour, heure);
alter table public.depart_rapports enable row level security;
drop policy if exists depart_rapports_select on public.depart_rapports;
create policy depart_rapports_select on public.depart_rapports for select to authenticated using (
  company_id = app_company_id()
  and (app_role() in ('admin', 'comptable') or gare_id = app_gare_id()));
grant select on public.depart_rapports to authenticated;

-- Bordereau enrichi : argent par passager (mode de paiement, monnaie due) et dernier convoyeur noté.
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

-- Note l'impression du rapport d'un départ (nom du convoyeur) et renvoie le bordereau à imprimer.
create or replace function public.imprimer_rapport_depart(p_gare bigint, p_jour date, p_heure text, p_convoyeur text)
returns json
language plpgsql security definer set search_path = public as $$
declare b json; g bigint := public._gare_autorisee(p_gare); h text := coalesce(nullif(trim(p_heure), ''), 'Sans heure');
begin
  if app_role() not in ('admin', 'chef_gare', 'guichet', 'agent') then raise exception 'Non autorisé'; end if;
  b := public.bordereau(g, p_jour, h);
  insert into depart_rapports (company_id, gare_id, jour, heure, convoyeur, passagers, montant, imprime_par)
  values (app_company_id(), g, p_jour, h, left(trim(coalesce(p_convoyeur, '')), 80),
          json_array_length(b -> 'passagers'),
          coalesce((select sum((x ->> 'prix')::numeric) from json_array_elements(b -> 'passagers') x), 0),
          auth.uid());
  return public.bordereau(g, p_jour, h);
end $$;
revoke all on function public.imprimer_rapport_depart(bigint, date, text, text) from public, anon;
grant execute on function public.imprimer_rapport_depart(bigint, date, text, text) to authenticated;

notify pgrst, 'reload schema';
