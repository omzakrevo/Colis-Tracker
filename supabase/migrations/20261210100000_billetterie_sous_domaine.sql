-- Billetterie : un sous-domaine propre par compagnie (ex. majestic.omzakrevo.tech)
-- en plus du lien par chemin. Généré automatiquement, court et sans collision.
set role postgres;

alter table public.companies add column if not exists sous_domaine text unique;

-- Génère un sous-domaine court, propre et unique à partir du nom de la compagnie.
create or replace function public._sous_domaine_compagnie(p_nom text) returns text
language plpgsql set search_path = public as $$
declare
  reserves text[] := array[
    'api-juru','api-tchi','apps','atelier','billet','boutik','cabine','carnet','cartescolaire',
    'codes','controle','djina','dtf','ecolelien','etikpro','gaz','gazflow','iba','juru','kalan',
    'kalingwende','macabine','maillots','maison','maisonbf','mobiloc','moncommerce','msh','oddscope',
    'parkfaso','pressing','rapports','rencontre','sacoche','sillage','sira','statut','tchi','tchipro',
    'telima','telimatchi','vps','whatsapp','wifi','www','informatique','omzakrevo','mail','ftp','ns','admin'];
  mots text[]; base text := ''; m text; s text; n int := 1;
begin
  mots := regexp_split_to_array(lower(coalesce(p_nom, '')), '[^a-z0-9]+');
  foreach m in array mots loop
    if m is null or m = '' then continue; end if;
    base := base || m;
    exit when length(base) >= 4;   -- assez long pour être lisible
  end loop;
  base := left(nullif(base, ''), 20);
  if base is null or length(base) < 3 then base := 'cie' || left(md5(coalesce(p_nom, 'x')), 4); end if;
  s := base;
  loop
    if not (s = any (reserves)) and not exists (select 1 from public.companies where sous_domaine = s) then
      return s;
    end if;
    n := n + 1; s := base || n::text;
    exit when n > 50;
  end loop;
  return base || substr(md5(random()::text), 1, 3);
end $$;

update public.companies set sous_domaine = public._sous_domaine_compagnie(nom)
  where sous_domaine is null and statut = 'actif';

create or replace function public.companies_sous_domaine() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.sous_domaine is null then new.sous_domaine := public._sous_domaine_compagnie(new.nom); end if;
  return new;
end $$;
drop trigger if exists companies_sous_domaine on public.companies;
create trigger companies_sous_domaine before insert on public.companies
  for each row execute function public.companies_sous_domaine();

-- Résout un sous-domaine → jeton (lien_public) d'une compagnie active en vente en ligne.
create or replace function public.billet_token_sous_domaine(p_sub text) returns text
language sql security definer set search_path = public as $$
  select lien_public from public.companies
   where sous_domaine = p_sub and statut = 'actif' and vente_en_ligne limit 1;
$$;
revoke all on function public.billet_token_sous_domaine(text) from public, anon, authenticated;
grant execute on function public.billet_token_sous_domaine(text) to tchi_billet;

-- Liste des sous-domaines actifs à publier côté proxy (pour le cron sync-domaines).
create or replace function public.billet_sous_domaines() returns setof text
language sql security definer set search_path = public as $$
  select sous_domaine from public.companies
   where sous_domaine is not null and statut = 'actif' and vente_en_ligne order by sous_domaine;
$$;
revoke all on function public.billet_sous_domaines() from public, anon, authenticated;
grant execute on function public.billet_sous_domaines() to tchi_billet;

reset role;
