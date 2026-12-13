#!/usr/bin/env bash
# Mini App panel setup - VPS only, no domain, no DuckDNS, no account.
#
# Cloudflare Tunnel diye VPS thekei free HTTPS link banay, .env e
# WEBAPP_URL bosiye bot restart kore dey. VPS reboot hole tunnel notun
# link banabe ar nijei .env update kore bot restart kore dibe.
#
#   chmod +x miniapp-setup.sh
#   ./miniapp-setup.sh

set -euo pipefail
cd "$(dirname "$0")"
APP_DIR="$(pwd)"
SERVICE_NAME="shourov-dadu-vc-bot"
TUNNEL_SERVICE="vc-panel-tunnel"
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
echo "  MINI APP PANEL SETUP (VPS only, no domain)"
echo "=================================================="

# ------------------------------------------------------- cloudflared install
if ! command -v cloudflared >/dev/null 2>&1; then
    log "Cloudflared install korchi..."
    case "$(uname -m)" in
        x86_64|amd64)  ARCH="amd64" ;;
        aarch64|arm64) ARCH="arm64" ;;
        armv7l|armhf)  ARCH="arm" ;;
        *) die "Ei CPU architecture support kore na: $(uname -m)" ;;
    esac
    TMP_BIN="$(mktemp)"
    curl -fsSL -o "$TMP_BIN" \
        "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH" \
        || die "Cloudflared download fail. Internet check koro."
    chmod +x "$TMP_BIN"
    $SUDO mv "$TMP_BIN" /usr/local/bin/cloudflared
    log "Cloudflared ready: $(cloudflared --version 2>/dev/null | head -n 1)"
else
    log "Cloudflared already installed"
fi

# ------------------------------------------------------------- runner script
# Tunnel chalabe, https link pele .env e WEBAPP_URL bosiye bot restart korbe.
log "Tunnel runner banacchi..."
RUNNER="$(mktemp)"
cat > "$RUNNER" <<EOF
#!/usr/bin/env bash
set -uo pipefail
cd "$APP_DIR"
LOG_FILE="\$(mktemp)"
cloudflared tunnel --no-autoupdate --url "http://127.0.0.1:$BOT_PORT" >"\$LOG_FILE" 2>&1 &
CF_PID=\$!
trap 'kill \$CF_PID 2>/dev/null || true' EXIT INT TERM

URL=""
for i in \$(seq 1 60); do
    URL="\$(grep -oE 'https://[a-z0-9-]+\\.trycloudflare\\.com' "\$LOG_FILE" | head -n 1 || true)"
    [ -n "\$URL" ] && break
    kill -0 \$CF_PID 2>/dev/null || break
    sleep 2
done

if [ -n "\$URL" ]; then
    echo "Panel URL: \$URL"
    if [ -f .env ]; then
        TMP_ENV="\$(mktemp)"
        grep -v '^WEBAPP_URL=' .env > "\$TMP_ENV" || true
        printf "WEBAPP_URL='%s'\n" "\$URL" >> "\$TMP_ENV"
        cat "\$TMP_ENV" > .env
        rm -f "\$TMP_ENV"
        chmod 600 .env
    fi
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        systemctl restart "$SERVICE_NAME" || true
    fi
else
    echo "Tunnel URL pawa gelo na. Log:"
    cat "\$LOG_FILE"
fi

wait \$CF_PID
EOF
chmod +x "$RUNNER"
$SUDO mv "$RUNNER" /usr/local/bin/vc-panel-tunnel.sh

# ------------------------------------------------------------------- service
if command -v systemctl >/dev/null 2>&1; then
    log "Tunnel service banacchi ($TUNNEL_SERVICE)..."
    UNIT="$(mktemp)"
    cat > "$UNIT" <<EOF
[Unit]
Description=VC Bot Mini App panel tunnel (Cloudflare)
After=network-online.target $SERVICE_NAME.service
Wants=network-online.target

[Service]
Type=simple
User=$(id -un)
WorkingDirectory=$APP_DIR
ExecStart=/usr/local/bin/vc-panel-tunnel.sh
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
    $SUDO cp "$UNIT" "/etc/systemd/system/$TUNNEL_SERVICE.service"
    rm -f "$UNIT"
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable "$TUNNEL_SERVICE" >/dev/null 2>&1 || true
    $SUDO systemctl restart "$TUNNEL_SERVICE"
else
    warn "systemd nai, tunnel background e chalacchi (reboot hole abar ./miniapp-setup.sh run korte hobe)."
    nohup /usr/local/bin/vc-panel-tunnel.sh >>tunnel.log 2>&1 &
    echo $! >tunnel.pid
fi

# --------------------------------------------------------------------- wait
log "HTTPS link ashar opekkha..."
PANEL_URL=""
for i in $(seq 1 30); do
    if [ -f .env ]; then
        PANEL_URL="$(grep -E '^WEBAPP_URL=' .env | tail -n 1 | cut -d= -f2- | tr -d "'\"" || true)"
        case "$PANEL_URL" in
            https://*.trycloudflare.com) break ;;
            *) PANEL_URL="" ;;
        esac
    fi
    sleep 3
done

if [ -n "$PANEL_URL" ]; then
    log "Panel link test korchi: $PANEL_URL/health"
    for i in $(seq 1 6); do
        curl -fsS "$PANEL_URL/health" >/dev/null 2>&1 && break
        sleep 5
    done
    echo
    echo "=================================================="
    echo "  Mini App panel ready: $PANEL_URL"
    echo "  Telegram e bot e /start diye ALL ACCOUNT"
    echo "  button e chap dilei panel khulbe."
    echo "  VPS reboot hole link bodlabe, kintu script"
    echo "  nijei notun link bot e bosiye dibe."
    echo "=================================================="
else
    warn "Link ekhono ashe nai. Log dekho:"
    echo "    journalctl -u $TUNNEL_SERVICE -n 30"
    die "Ektu pore abar ./miniapp-setup.sh run koro."
fi
