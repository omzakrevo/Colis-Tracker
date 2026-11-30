-- APK légers par type de processeur : 32 bits (anciens téléphones) et 64 bits.
-- L'application choisit celui qui correspond au téléphone ; apk_url reste l'APK universel.
alter table public.app_versions add column if not exists apk_url_arm text;
alter table public.app_versions add column if not exists apk_url_arm64 text;
notify pgrst, 'reload schema';
