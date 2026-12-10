#!/bin/bash
# Publie le sous-domaine <compagnie>.omzakrevo.tech de chaque compagnie Tchi active
# qui vend en ligne (lancé chaque minute par cron). Bloc explicite = pas de wildcard (pas de piège Caddy).
set -euo pipefail
CADDY=/home/ubuntu/apps/wifimarket/volumes/proxy/caddy/Caddyfile
BASE=omzakrevo.tech
LOG=/home/ubuntu/apps/tchi-billet/data/domaines.log
mkdir -p "$(dirname "$LOG")"

slugs=$(docker exec supabase-db psql -At -U supabase_admin -d postgres \
  -c "select sous_domaine from companies where statut='actif' and vente_en_ligne and sous_domaine is not null" 2>/dev/null) || exit 0

nouveaux=()
for s in $slugs; do
  [[ "$s" =~ ^[a-z0-9]([a-z0-9-]{0,28}[a-z0-9])?$ ]] || continue
  grep -q "^$s\.$BASE {" "$CADDY" && continue
  grep -q "^$s\.$BASE," "$CADDY" && continue
  nouveaux+=("$s.$BASE=tchi-billet:8091")
done
[ ${#nouveaux[@]} -eq 0 ] && exit 0

cp "$CADDY" "$CADDY.bak-billet"
python3 /home/ubuntu/apps/ajout-caddy.py "${nouveaux[@]}"
if docker exec supabase-caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1; then
  docker exec supabase-caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1
  echo "$(date -Is) ajouté : ${nouveaux[*]}" >> "$LOG"
else
  cp "$CADDY.bak-billet" "$CADDY"
  echo "$(date -Is) configuration invalide, restaurée" >> "$LOG"
  exit 1
fi
