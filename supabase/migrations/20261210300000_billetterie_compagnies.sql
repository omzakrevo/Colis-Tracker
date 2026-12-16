-- Billetterie en ligne : liste publique des compagnies qui vendent en ligne,
-- pour la page d'accueil billet.omzakrevo.tech (choix de la compagnie).
set role postgres;

create or replace function public.billet_compagnies() returns jsonb
language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(c order by c->>'nom'), '[]'::jsonb) from (
    select jsonb_build_object(
      'nom', nom,
      'ville', ville,
      'sous_domaine', sous_domaine,
      'lien', lien_public
    ) as c
    from public.companies
    where statut = 'actif' and vente_en_ligne is true and sous_domaine is not null
  ) s;
$$;

revoke all on function public.billet_compagnies() from public, anon, authenticated;
grant execute on function public.billet_compagnies() to tchi_billet;
