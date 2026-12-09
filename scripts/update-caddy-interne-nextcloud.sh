# /usr/local/bin/update-caddy-interne.sh

#!/bin/bash
set -e
cd /opt/caddy-interne
docker compose pull -q
docker compose up -d
docker image prune -f

# /etc/systemd/system/update-caddy-interne.service
# [Unit]
# Description=Mise à jour de caddy-interne
# After=docker.service

# [Service]
# Type=oneshot
# ExecStart=/usr/local/bin/update-caddy-interne.sh
# EOF

# cat > /etc/systemd/system/update-caddy-interne.timer <<'EOF'
# [Unit]
# Description=Mise à jour hebdomadaire de caddy-interne

# [Timer]
# OnCalendar=Mon 06:00
# Persistent=true

# [Install]
# WantedBy=timers.target

# /usr/local/bin/update-caddy-interne.sh

#!/bin/bash
# Mise à jour de caddy-interne + notification Discord
WEBHOOK="https://discord.com/api/webhooks/XXXX/YYYY"
NAME="Rufus - Caddy"
cd /opt/caddy-interne || exit 1

notify() {  # $1 = couleur, $2 = titre, $3 = texte
    curl -fsS -H "Content-Type: application/json" -X POST "$WEBHOOK" \
    -d "{\"username\":\"$NAME\",\"embeds\":[{\"title\":\"$2\",\"description\":\"$3\",\"color\":$1}]}" >/dev/null
}

fail() {
    notify 15548997 "❌ Mise à jour de caddy-interne en échec" "Étape : $1\nCT 108 : \`journalctl -u update-caddy-interne.service -n 50\`"
    exit 1
}

before=$(docker image inspect -f '{{.Id}}' caddy:2 2>/dev/null)
docker compose pull -q || fail "téléchargement de l'image"
after=$(docker image inspect -f '{{.Id}}' caddy:2)
docker compose up -d || fail "redémarrage du conteneur"

sleep 15
code=$(docker exec nextcloud-aio-nextcloud curl -s -o /dev/null -w '%{http_code}' \
https://<nextcloud>.<tailnet>.ts.net/eurooffice/healthcheck)
[ "$code" = "200" ] || fail "healthcheck Euro-Office (HTTP $code)"

docker image prune -f >/dev/null
if [ "$before" != "$after" ]; then
    version=$(docker exec caddy-interne caddy version | cut -d' ' -f1)
    notify 5763719 "✅ caddy-interne mis à jour" "Nouvelle version : $version\nEuro-Office : OK"
fi

