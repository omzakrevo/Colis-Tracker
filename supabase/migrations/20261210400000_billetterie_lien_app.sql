-- Lien de billetterie en ligne exposé à l'appli Tchi (écran Accueil + Paramètres).
-- Le sous-domaine est une donnée publique (c'est le lien de réservation des clients),
-- donc pas de secret ici : la fonction renvoie le lien public d'une compagnie.
set role postgres;

create or replace function public.billetterie_lien(p_company bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nom', c.nom,
    'sous_domaine', c.sous_domaine,
    'lien', c.lien_public,
    'vente_en_ligne', coalesce(c.vente_en_ligne, false),
    'url', case
      when c.sous_domaine is not null then 'https://' || c.sous_domaine || '.omzakrevo.tech'
      when c.lien_public is not null then 'https://billet.omzakrevo.tech/' || c.lien_public
      else null end
  )
  from public.companies c
  where c.id = p_company;
$$;

revoke all on function public.billetterie_lien(bigint) from public, anon, authenticated;
grant execute on function public.billetterie_lien(bigint) to authenticated;
