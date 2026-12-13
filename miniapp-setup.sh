#!/usr/bin/env bash
# Mini App panel setup for VPS (no domain needed - free DuckDNS subdomain).
#
# Age duckdns.org e login kore ekta subdomain banao ar token ta copy rakho.
# Tarpor bot folder theke:
#   chmod +x miniapp-setup.sh
#   ./miniapp-setup.sh
#
# Script ja kore: DuckDNS point kore, Nginx + free SSL (Certbot) bosay,
# .env e WEBAPP_URL bosiye bot restart kore dey.

set -euo pipefail
cd "$(dirname "$0")"
APP_DIR="$(pwd)"
SERVICE_NAME="shourov-dadu-vc-bot"
BOT_PORT="${PORT:-10000}"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf '!!  %s\n' "$*" >&2; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

SUDO=""
if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
fi
if [ "$(id -u)" -ne 0 ] && [ -z "$SUDO" ]; then
    die "Root login ba sudo lagbe. Root diye login kore abar run koro."
fi

echo "=================================================="
echo "  MINI APP PANEL SETUP (DuckDNS + HTTPS)"
echo "=================================================="
echo "Age duckdns.org e login kore subdomain baniye token ta ready rakho."
echo

read -rp "DuckDNS subdomain dao [Enter = shourov-dadu-vc]: " SUBDOMAIN || SUBDOMAIN=""
SUBDOMAIN="${SUBDOMAIN:-shourov-dadu-vc}"
SUBDOMAIN="$(printf '%s' "$SUBDOMAIN" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
SUBDOMAIN="${SUBDOMAIN%.duckdns.org}"
[[ "$SUBDOMAIN" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "Subdomain thik na: $SUBDOMAIN"
DOMAIN="$SUBDOMAIN.duckdns.org"

read -rsp "DuckDNS token dao: " DUCK_TOKEN || die "No input received."
echo
DUCK_TOKEN="$(printf '%s' "$DUCK_TOKEN" | tr -d '[:space:]')"
[ -n "$DUCK_TOKEN" ] || die "Token dao ni."

# ---------------------------------------------------------- DuckDNS point
log "DuckDNS point korchi: $DOMAIN -> ei VPS"
RESP="$(curl -fsS "https://www.duckdns.org/update?domains=$SUBDOMAIN&token=$DUCK_TOKEN&ip=" || true)"
case "$RESP" in
    OK*) log "DuckDNS OK" ;;
    *)   die "DuckDNS update fail (response: ${RESP:-none}). Subdomain/token check koro." ;;
esac

log "DNS ready howar opekkha..."
for i in $(seq 1 18); do
    if getent hosts "$DOMAIN" >/dev/null 2>&1; then
        log "DNS ready: $DOMAIN"
        break
    fi
    [ "$i" = "18" ] && warn "DNS ekhono resolve hocche na, tao try korchi (certbot fail hole 5 min pore abar run koro)."
    sleep 10
done

# ------------------------------------------------------------- packages
if ! command -v nginx >/dev/null 2>&1 || ! command -v certbot >/dev/null 2>&1; then
    log "Nginx + Certbot install korchi..."
    if command -v apt-get >/dev/null 2>&1; then
        $SUDO apt-get update
        $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y \
            nginx certbot python3-certbot-nginx
    elif command -v dnf >/dev/null 2>&1; then
        $SUDO dnf install -y nginx certbot python3-certbot-nginx
    elif command -v yum >/dev/null 2>&1; then
        $SUDO yum install -y nginx certbot python3-certbot-nginx
    else
        die "apt/dnf/yum pawa gelo na. Nginx + certbot manually install koro."
    fi
fi

# ---------------------------------------------------------------- nginx
log "Nginx config bosacchi (https://$DOMAIN -> 127.0.0.1:$BOT_PORT)"
NGINX_CONF="$(mktemp)"
cat > "$NGINX_CONF" <<EOF
server {
    listen 80;
    server_name $DOMAIN;
    location / {
        proxy_pass http://127.0.0.1:$BOT_PORT;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF
if [ -d /etc/nginx/sites-available ]; then
    $SUDO cp "$NGINX_CONF" "/etc/nginx/sites-available/$SERVICE_NAME"
    $SUDO ln -sf "/etc/nginx/sites-available/$SERVICE_NAME" "/etc/nginx/sites-enabled/$SERVICE_NAME"
    $SUDO rm -f /etc/nginx/sites-enabled/default
else
    $SUDO cp "$NGINX_CONF" "/etc/nginx/conf.d/$SERVICE_NAME.conf"
fi
rm -f "$NGINX_CONF"
$SUDO nginx -t || die "Nginx config e problem. Uporer error dekho."
if command -v systemctl >/dev/null 2>&1; then
    $SUDO systemctl enable nginx >/dev/null 2>&1 || true
    $SUDO systemctl restart nginx || $SUDO nginx -s reload || true
else
    $SUDO nginx -s reload 2>/dev/null || $SUDO nginx || true
fi

# ------------------------------------------------------------------ SSL
log "Free SSL certificate nicchi (Certbot)..."
$SUDO certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos \
    --register-unsafely-without-email --redirect \
    || die "Certbot fail. Port 80/443 khola ache kina ar DNS point hoyeche kina check kore abar run koro."

# --------------------------------------------------------------- health
log "Panel link test korchi: https://$DOMAIN/health"
HEALTH_OK=0
for i in $(seq 1 6); do
    if curl -fsS "https://$DOMAIN/health" >/dev/null 2>&1; then
        HEALTH_OK=1
        break
    fi
    sleep 5
done
if [ "$HEALTH_OK" = "1" ]; then
    log "HTTPS link kaj korche ✅"
else
    warn "https://$DOMAIN/health ekhono response dicche na. Bot cholche kina check koro (systemctl status $SERVICE_NAME)."
fi

# ------------------------------------------------------------ .env update
if [ -f .env ]; then
    log ".env e WEBAPP_URL bosacchi"
    TMP_ENV="$(mktemp)"
    grep -v '^WEBAPP_URL=' .env > "$TMP_ENV" || true
    printf "WEBAPP_URL='https://%s'\n" "$DOMAIN" >> "$TMP_ENV"
    cat "$TMP_ENV" > .env
    rm -f "$TMP_ENV"
    chmod 600 .env
else
    warn ".env pawa gelo na ($APP_DIR). Age ./install.sh run kore bot setup koro, WEBAPP_URL chaile https://$DOMAIN dio."
fi

# ------------------------------------------------------------- restart bot
if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
    log "Bot restart korchi..."
    $SUDO systemctl restart "$SERVICE_NAME"
    sleep 3
    systemctl is-active --quiet "$SERVICE_NAME" \
        && log "Bot cholche ✅" \
        || warn "Bot restart er por cholche na. Log dekho: journalctl -u $SERVICE_NAME -n 30"
else
    warn "Bot service cholche na. Bot start koro: ./install.sh (mode 2) ba ./start.sh"
fi

echo
echo "=================================================="
echo "  Mini App panel ready: https://$DOMAIN"
echo "  Telegram e bot e /start diye ALL ACCOUNT"
echo "  button e chap dilei panel khulbe."
echo "=================================================="
