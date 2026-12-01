-- Gares principales et escales (arrêts en route) : à la saisie, seules les gares principales sont affichées
-- en grand ; les escales sont dans « Autres arrêts ».
alter table public.gares add column if not exists escale boolean not null default false;
-- VIP Colis : les gares principales portent le nom « Gare … » (Ouagadougou, Bobo-Dioulasso, Banfora,
-- Baguera, Niankorodougou) ; les autres sont des escales.
update public.gares set escale = true where company_id = 1 and nom !~* '^\s*gare\s';
notify pgrst, 'reload schema';
