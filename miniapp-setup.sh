#!/usr/bin/env bash
# Mini App panel setup - VPS only, no domain, no DuckDNS, no account.
#
# Cloudflare Tunnel diye VPS thekei free HTTPS link banay, .env e
# WEBAPP_URL bosiye bot restart kore dey.
# systemd thakle service hishebe cholbe (reboot hole auto notun link),
# systemd na thakle (container VPS) background e cholbe - reboot er
# por abar ./miniapp-setup.sh run korte hobe.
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

# systemd sotti cholche kina - systemctl command thaklei hobe na,
# container VPS e command thake kintu systemd PID 1 na.
HAS_SYSTEMD=0
if [ "${FORCE_NO_SYSTEMD:-0}" != "1" ] && [ -d /run/systemd/system ] \
    && command -v systemctl >/dev/null 2>&1; then
    HAS_SYSTEMD=1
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
    log "Cloudflared already installed: $(cloudflared --version 2>/dev/null | head -n 1)"
fi

# ------------------------------------------------------------- runner script
# Tunnel chalabe, https link pele .env e WEBAPP_URL bosiye bot restart
# korbe. Tunnel bondho hole nijei abar chalu kore notun link bosabe.
log "Tunnel runner banacchi..."
RUNNER="$(mktemp)"
{
    printf '#!/usr/bin/env bash\n'
    printf 'APP_DIR=%q\n' "$APP_DIR"
    printf 'BOT_PORT=%q\n' "$BOT_PORT"
    printf 'SERVICE_NAME=%q\n' "$SERVICE_NAME"
    cat <<'RUNNER_EOF'
set -uo pipefail
cd "$APP_DIR" || exit 1

restart_bot() {
    # systemd service thakle seta restart
    if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1 \
        && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        systemctl restart "$SERVICE_NAME" && return 0
    fi
    # background mode: bot.pid dhore restart
    if [ -f bot.pid ] && kill -0 "$(cat bot.pid)" 2>/dev/null; then
        kill "$(cat bot.pid)" 2>/dev/null || true
        sleep 2
        nohup ./start.sh >>bot.log 2>&1 &
        echo $! >bot.pid
        return 0
    fi
    # foreground mode: ei folder theke chola bot.py khuje restart
    local pid cwd
    for pid in $(pgrep -f 'bot\.py' 2>/dev/null || true); do
        cwd="$(readlink "/proc/$pid/cwd" 2>/dev/null || true)"
        if [ "$cwd" = "$APP_DIR" ]; then
            kill "$pid" 2>/dev/null || true
            sleep 2
            nohup ./start.sh >>bot.log 2>&1 &
            echo $! >bot.pid
            return 0
        fi
    done
    echo "Bot process pawa gelo na - bot manually restart koro: ./start.sh"
    return 0
}

update_env_url() {
    local url="$1"
    [ -f .env ] || return 0
    local tmp
    tmp="$(mktemp)"
    grep -v '^WEBAPP_URL=' .env > "$tmp" || true
    printf "WEBAPP_URL='%s'\n" "$url" >> "$tmp"
    cat "$tmp" > .env
    rm -f "$tmp"
    chmod 600 .env
}

CF_PID=""
cleanup() { [ -n "$CF_PID" ] && kill "$CF_PID" 2>/dev/null || true; }
trap cleanup EXIT INT TERM

while true; do
    LOG_FILE="$(mktemp)"
    cloudflared tunnel --no-autoupdate --url "http://127.0.0.1:$BOT_PORT" >"$LOG_FILE" 2>&1 &
    CF_PID=$!

    URL=""
    for i in $(seq 1 60); do
        URL="$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$LOG_FILE" | head -n 1 || true)"
        [ -n "$URL" ] && break
        kill -0 "$CF_PID" 2>/dev/null || break
        sleep 2
    done

    if [ -n "$URL" ]; then
        echo "Panel URL: $URL"
        update_env_url "$URL"
        restart_bot
    else
        echo "Tunnel URL pawa gelo na. Log:"
        cat "$LOG_FILE"
    fi
    rm -f "$LOG_FILE"

    wait "$CF_PID" 2>/dev/null || true
    CF_PID=""
    echo "Tunnel bondho hoyeche, 5 second por abar chalu korchi..."
    sleep 5
done
RUNNER_EOF
} > "$RUNNER"
chmod +x "$RUNNER"
$SUDO mv "$RUNNER" /usr/local/bin/vc-panel-tunnel.sh

# ---------------------------------------------- purono link / tunnel porishkar
# Ager WEBAPP_URL muche dao, na hole wait loop purono link kei notun
# mone kore success dekhabe.
if [ -f .env ]; then
    TMP_ENV="$(mktemp)"
    grep -v '^WEBAPP_URL=' .env > "$TMP_ENV" || true
    cat "$TMP_ENV" > .env
    rm -f "$TMP_ENV"
    chmod 600 .env
fi
if [ -f tunnel.pid ] && kill -0 "$(cat tunnel.pid)" 2>/dev/null; then
    log "Ager tunnel bondho korchi (PID $(cat tunnel.pid))..."
    kill "$(cat tunnel.pid)" 2>/dev/null || true
    sleep 2
    rm -f tunnel.pid
fi

start_background() {
    warn "systemd nai (container VPS), tunnel background e chalacchi."
    warn "VPS reboot hole abar ./miniapp-setup.sh run korte hobe."
    nohup /usr/local/bin/vc-panel-tunnel.sh >>tunnel.log 2>&1 &
    echo $! >tunnel.pid
    log "Tunnel background e cholche (PID $(cat tunnel.pid))"
}

# ------------------------------------------------------------------- service
if [ "$HAS_SYSTEMD" = "1" ]; then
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
    if $SUDO systemctl daemon-reload \
        && $SUDO systemctl enable "$TUNNEL_SERVICE" >/dev/null 2>&1 \
        && $SUDO systemctl restart "$TUNNEL_SERVICE"; then
        log "Tunnel service chalu hoyeche."
    else
        warn "systemd service chalu holo na, background mode e jacche..."
        start_background
    fi
else
    start_background
fi

# --------------------------------------------------------------------- wait
log "HTTPS link ashar opekkha..."
PANEL_URL=""
for i in $(seq 1 45); do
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
    HEALTH_OK=0
    for i in $(seq 1 8); do
        if curl -fsS "$PANEL_URL/health" >/dev/null 2>&1; then
            HEALTH_OK=1
            break
        fi
        sleep 5
    done
    [ "$HEALTH_OK" = "1" ] || warn "Link esheche kintu health test ekhono pass kore nai - bot restart hote ektu somoy lagte pare."
    echo
    echo "=================================================="
    echo "  Mini App panel ready: $PANEL_URL"
    echo "  Telegram e bot e /start diye ALL ACCOUNT"
    echo "  button e chap dilei panel khulbe."
    if [ "$HAS_SYSTEMD" = "1" ]; then
        echo "  VPS reboot hole link bodlabe, kintu script"
        echo "  nijei notun link bot e bosiye dibe."
    else
        echo "  VPS reboot hole abar ./miniapp-setup.sh"
        echo "  run korlei notun link boshe jabe."
    fi
    echo "=================================================="
else
    warn "Link ekhono ashe nai. Log dekho:"
    if [ "$HAS_SYSTEMD" = "1" ]; then
        echo "    journalctl -u $TUNNEL_SERVICE -n 30"
    else
        echo "    tail -n 30 tunnel.log"
    fi
    die "Ektu pore abar ./miniapp-setup.sh run koro."
fi
