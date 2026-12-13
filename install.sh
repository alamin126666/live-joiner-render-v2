#!/usr/bin/env bash
# Shourov Dadu VC Bot (live joiner) - one-command VPS setup.
#
#   chmod +x install.sh
#   ./install.sh
#
# It installs Python + ffmpeg + all requirements, asks for BOT_TOKEN,
# API_ID, API_HASH and OWNER_ID (MongoDB optional), saves them to .env
# (chmod 600), then starts the bot with:  python bot.py
#
# Optional environment variables (advanced / automation):
#   BOT_TOKEN=... API_ID=... API_HASH=... OWNER_ID=...  skip the questions
#   RUN_MODE=foreground|service|background|none
#   SKIP_SYSTEM_INSTALL=1   do not touch system packages
#   SKIP_VERIFY=1           do not verify the bot token with Telegram

set -euo pipefail

cd "$(dirname "$0")"
APP_DIR="$(pwd)"
SERVICE_NAME="shourov-dadu-vc-bot"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf '!!  %s\n' "$*" >&2; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- sudo
SUDO=""
if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
fi
# prefix for printed systemctl commands (empty when root)
SUDO_TXT=""
[ -n "$SUDO" ] && SUDO_TXT="sudo "

# ------------------------------------------------------- system packages
python_ok() {
    command -v python3 >/dev/null 2>&1 \
        && python3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null \
        && python3 -c 'import ensurepip' 2>/dev/null
}

install_system_packages() {
    if [ "${SKIP_SYSTEM_INSTALL:-0}" = "1" ]; then
        log "System package install skipped (SKIP_SYSTEM_INSTALL=1)"
        return
    fi
    if python_ok && command -v ffmpeg >/dev/null 2>&1; then
        log "Python + ffmpeg already installed: $(python3 --version 2>&1)"
        return
    fi

    log "Installing Python, ffmpeg and system requirements..."
    if [ "$(id -u)" -ne 0 ] && [ -z "$SUDO" ]; then
        die "Python/ffmpeg missing and sudo is not available. Install python3, python3-venv and ffmpeg as root, then run ./install.sh again."
    fi

    if command -v apt-get >/dev/null 2>&1; then
        $SUDO apt-get update
        $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y \
            python3 python3-venv python3-pip ca-certificates ffmpeg
    elif command -v dnf >/dev/null 2>&1; then
        $SUDO dnf install -y python3 python3-pip ca-certificates || true
        $SUDO dnf install -y ffmpeg || warn "ffmpeg install failed (VC audio may not work). Install ffmpeg manually."
    elif command -v yum >/dev/null 2>&1; then
        $SUDO yum install -y python3 python3-pip ca-certificates || true
        $SUDO yum install -y ffmpeg || warn "ffmpeg install failed (VC audio may not work). Install ffmpeg manually."
    elif command -v apk >/dev/null 2>&1; then
        $SUDO apk add --no-cache python3 py3-pip ca-certificates ffmpeg
    elif command -v pacman >/dev/null 2>&1; then
        $SUDO pacman -Sy --noconfirm python python-pip ca-certificates ffmpeg
    else
        die "No supported package manager found (apt/dnf/yum/apk/pacman). Install Python 3.10+ and ffmpeg manually, then run ./install.sh again."
    fi

    python_ok || die "Python installation finished but python3/venv is still not usable. Check the output above."
    command -v ffmpeg >/dev/null 2>&1 || warn "ffmpeg not found - VC join may fail. Install ffmpeg manually."
    log "Python ready: $(python3 --version 2>&1)"
}

# ------------------------------------------------------------ venv + pip
setup_venv() {
    if [ ! -x ".venv/bin/python" ]; then
        log "Creating virtual environment (.venv)..."
        python3 -m venv .venv || die "Could not create .venv. On Debian/Ubuntu run: apt install python3-venv"
    fi
    if [ "${SKIP_REQUIREMENTS:-0}" = "1" ]; then
        log "Requirements install skipped (SKIP_REQUIREMENTS=1)"
        return
    fi
    log "Installing requirements (ektu somoy lagte pare)..."
    .venv/bin/python -m pip install --upgrade pip >/dev/null 2>&1 \
        || warn "pip upgrade failed (continuing with the bundled pip)."
    .venv/bin/python -m pip install -r requirements.txt \
        || die "pip install -r requirements.txt failed. Python 3.11/3.12 hole best kaj kore. Check the output above."
    log "Requirements installed."
}

# ------------------------------------------------------------- .env io
existing_value() {
    # $1 = key; prints value from .env or nothing. Plain text read only.
    [ -f .env ] || return 0
    local line value
    line="$(grep -E "^$1=" .env | tail -n 1 || true)"
    value="${line#*=}"
    value="${value#\'}"
    value="${value%\'}"
    printf '%s' "$value"
}

env_line() {
    # KEY='value' - quoted so &, ? etc. in MongoDB URI stay safe when
    # start.sh sources .env; systemd EnvironmentFile reads quotes too.
    local v="${2//\'/\'\\\'\'}"
    printf "%s='%s'\n" "$1" "$v"
}

write_env() {
    {
        env_line BOT_TOKEN "$BOT_TOKEN_V"
        env_line API_ID "$API_ID_V"
        env_line API_HASH "$API_HASH_V"
        env_line OWNER_ID "$OWNER_ID_V"
        env_line KEEPALIVE_INTERVAL "4"
        env_line PORT "${PORT:-10000}"
        [ -n "$MONGODB_URI_V" ] && env_line MONGODB_URI "$MONGODB_URI_V"
        [ -n "$DATA_KEY_V" ] && env_line DATA_KEY "$DATA_KEY_V"
        [ -n "$WEBAPP_URL_V" ] && env_line WEBAPP_URL "$WEBAPP_URL_V"
        true
    } > .env
    chmod 600 .env
    log "Saved .env (token/hash hidden, permissions 600)."
}

# ---------------------------------------------------------- token check
verify_token() {
    [ "${SKIP_VERIFY:-0}" = "1" ] && return 0
    BOT_TOKEN="$BOT_TOKEN_V" python3 - <<'PY'
import json, os, sys, urllib.error, urllib.request

token = os.environ["BOT_TOKEN"]
req = urllib.request.Request(f"https://api.telegram.org/bot{token}/getMe")
try:
    with urllib.request.urlopen(req, timeout=15) as resp:
        data = json.load(resp)
except urllib.error.HTTPError as exc:
    sys.exit(2 if exc.code in (401, 403, 404) else 3)
except Exception:
    sys.exit(3)

if data.get("ok"):
    print("@" + str(data["result"].get("username", "bot")))
    sys.exit(0)
sys.exit(2)
PY
}

# ---------------------------------------------------------------- prompts
# ask_value VARNAME "prompt" existing secret(0/1) validator_regex "error text"
ask_value() {
    local varname="$1" prompt="$2" existing="$3" secret="$4" regex="$5" errmsg="$6"
    local value=""
    while true; do
        if [ -n "${!varname:-}" ]; then
            value="${!varname}"
        else
            if [ -n "$existing" ]; then
                if [ "$secret" = "1" ]; then
                    read -rsp "$prompt (Enter dile ager saved tai thakbe): " value || die "No input received."
                    echo
                else
                    read -rp "$prompt (Enter dile ager $existing tai thakbe): " value || die "No input received."
                fi
            else
                if [ "$secret" = "1" ]; then
                    read -rsp "$prompt: " value || die "No input received."
                    echo
                else
                    read -rp "$prompt: " value || die "No input received."
                fi
            fi
            [ -z "$value" ] && value="$existing"
        fi
        value="$(printf '%s' "$value" | tr -d '[:space:]')"
        if [[ "$value" =~ $regex ]]; then
            printf -v "${varname}_V" '%s' "$value"
            return
        fi
        warn "$errmsg"
        [ -n "${!varname:-}" ] && die "$varname environment variable is not valid."
        existing=""
    done
}

ask_optional() {
    # ask_optional VARNAME "prompt" existing secret(0/1)
    local varname="$1" prompt="$2" existing="$3" secret="$4"
    local value=""
    if [ -n "${!varname:-}" ]; then
        value="${!varname}"
    else
        if [ -n "$existing" ]; then
            if [ "$secret" = "1" ]; then
                read -rsp "$prompt (Enter dile ager saved tai thakbe, 'skip' likhle bad): " value || value=""
                echo
            else
                read -rp "$prompt (Enter dile ager tai thakbe, 'skip' likhle bad): " value || value=""
            fi
            [ -z "$value" ] && value="$existing"
            [ "$value" = "skip" ] && value=""
        else
            if [ "$secret" = "1" ]; then
                read -rsp "$prompt (na thakle Enter dao): " value || value=""
                echo
            else
                read -rp "$prompt (na thakle Enter dao): " value || value=""
            fi
        fi
    fi
    value="$(printf '%s' "$value" | tr -d '[:space:]')"
    printf -v "${varname}_V" '%s' "$value"
}

configure() {
    local ex_token ex_api_id ex_api_hash ex_owner ex_mongo ex_key ex_webapp
    ex_token="$(existing_value BOT_TOKEN)"
    ex_api_id="$(existing_value API_ID)"
    ex_api_hash="$(existing_value API_HASH)"
    ex_owner="$(existing_value OWNER_ID)"
    ex_mongo="$(existing_value MONGODB_URI)"
    ex_key="$(existing_value DATA_KEY)"
    ex_webapp="$(existing_value WEBAPP_URL)"

    while true; do
        log "Bot setup"
        ask_value BOT_TOKEN "Bot token dao (@BotFather theke)" "$ex_token" 1 \
            '^[0-9]+:[A-Za-z0-9_-]+$' \
            "Eta bot token mone hocche na (123456789:AAE... emon hobe). Abar dao."
        ask_value API_ID "API ID dao (my.telegram.org theke, sudhu number)" "$ex_api_id" 0 \
            '^[0-9]+$' "API ID sudhu number hobe. Abar dao."
        ask_value API_HASH "API Hash dao (my.telegram.org theke)" "$ex_api_hash" 1 \
            '^[A-Za-z0-9]+$' "API Hash thik mone hocche na. Abar dao."
        ask_value OWNER_ID "Owner ID dao (tomar Telegram numeric id, @userinfobot theke)" "$ex_owner" 0 \
            '^[0-9]+$' "Owner ID sudhu number hobe. Abar dao."

        local username rc
        set +e
        username="$(verify_token)"
        rc=$?
        set -e
        case "$rc" in
            0) [ -n "$username" ] && log "Token verified: $username"; break ;;
            2)
                warn "Telegram ei token ta reject koreche. @BotFather e check kore abar dao."
                [ -n "${BOT_TOKEN:-}" ] && die "BOT_TOKEN was rejected by Telegram."
                ex_token=""
                ;;
            *) warn "Telegram e connect kore token verify kora gelo na (network?). Tao cholbe - token bhul hole bot log e dekhabe."; break ;;
        esac
    done

    log "Optional setup (na lagle Enter dao)"
    ask_optional MONGODB_URI "MongoDB URI dao (restart e data na harate chaile)" "$ex_mongo" 1
    if [ -n "$MONGODB_URI_V" ]; then
        while true; do
            ask_optional DATA_KEY "DATA KEY dao (30+ okkhorer gopon lekha, space chara - hariye felle DB data khola jabe na)" "$ex_key" 1
            [ "${#DATA_KEY_V}" -ge 30 ] && break
            warn "DATA KEY kompokkhe 30 okkhor hote hobe. Abar dao."
            ex_key=""
            [ -n "${DATA_KEY:-}" ] && die "DATA_KEY environment variable is shorter than 30 characters."
        done
    else
        DATA_KEY_V=""
    fi
    ask_optional WEBAPP_URL "WEBAPP URL dao (https domain thakle, Mini App panel er jonno)" "$ex_webapp" 0
    if [ -n "$WEBAPP_URL_V" ] && [[ "$WEBAPP_URL_V" != https://* ]]; then
        warn "WEBAPP_URL https diye suru na hole Mini App panel cholbe na, bot normal bhabei cholbe."
    fi

    write_env
}

# ------------------------------------------------------------------- run
stop_service_if_running() {
    if command -v systemctl >/dev/null 2>&1 \
        && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        log "Stopping the $SERVICE_NAME service first (only one bot instance can run)..."
        $SUDO systemctl stop "$SERVICE_NAME" || warn "Could not stop the service; the bot may hit a Telegram Conflict error."
    fi
}

load_env() {
    set -a
    # shellcheck disable=SC1091
    . ./.env
    set +a
}

run_foreground() {
    stop_service_if_running
    load_env
    log "Starting bot: python bot.py   (Ctrl+C to stop)"
    exec .venv/bin/python -u bot.py
}

run_background() {
    stop_service_if_running
    if [ -f bot.pid ] && kill -0 "$(cat bot.pid)" 2>/dev/null; then
        log "Bot is already running in the background (PID $(cat bot.pid))."
        echo "    Logs:  tail -f $APP_DIR/bot.log"
        echo "    Stop:  ./stop.sh"
        return
    fi
    log "Starting bot in the background: python bot.py"
    nohup ./start.sh >>bot.log 2>&1 &
    echo $! >bot.pid
    sleep 3
    if kill -0 "$(cat bot.pid)" 2>/dev/null; then
        log "Bot is running (PID $(cat bot.pid)). It keeps running after you close SSH."
        echo "    Logs:  tail -f $APP_DIR/bot.log"
        echo "    Stop:  ./stop.sh"
        echo "    Note:  after a VPS reboot, run ./install.sh again (or use the service mode)."
    else
        warn "Bot stopped right away. Last log lines:"
        tail -n 30 bot.log >&2 || true
        die "Fix the problem above, then run ./install.sh again."
    fi
}

run_service() {
    if ! command -v systemctl >/dev/null 2>&1; then
        warn "systemd is not available on this VPS."
        run_background
        return
    fi
    if [ "$(id -u)" -ne 0 ] && [ -z "$SUDO" ]; then
        warn "No sudo, so a systemd service cannot be installed."
        run_background
        return
    fi

    local dir_escaped="${APP_DIR//%/%%}"
    log "Installing systemd service: $SERVICE_NAME"
    $SUDO tee "/etc/systemd/system/$SERVICE_NAME.service" >/dev/null <<EOF
[Unit]
Description=Shourov Dadu VC Bot (live joiner)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$(id -un)
WorkingDirectory=$dir_escaped
EnvironmentFile=$dir_escaped/.env
ExecStart=$dir_escaped/.venv/bin/python -u $dir_escaped/bot.py
Restart=always
RestartSec=5
Environment=PYTHONUNBUFFERED=1

[Install]
WantedBy=multi-user.target
EOF
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable "$SERVICE_NAME" >/dev/null
    $SUDO systemctl restart "$SERVICE_NAME"
    sleep 3
    if systemctl is-active --quiet "$SERVICE_NAME"; then
        log "Bot is running as a service. It auto-starts on VPS reboot and auto-restarts on crash."
        echo "    Logs:    journalctl -u $SERVICE_NAME -f"
        echo "    Restart: ${SUDO_TXT}systemctl restart $SERVICE_NAME"
        echo "    Stop:    ${SUDO_TXT}systemctl stop $SERVICE_NAME"
    else
        warn "Service did not stay up. Recent logs:"
        $SUDO journalctl -u "$SERVICE_NAME" -n 30 --no-pager >&2 || true
        die "Fix the problem above, then run ./install.sh again."
    fi
}

choose_mode() {
    if [ -n "${RUN_MODE:-}" ]; then
        MODE="$RUN_MODE"
        return
    fi
    echo
    echo "Bot kivabe cholbe?"
    echo "  1) Foreground  - ekhanei python bot.py cholbe (Ctrl+C dile bondho)"
    echo "  2) Service     - systemd, VPS reboot holeo auto on, crash hole auto restart (VPS er jonno best)"
    echo "  3) Background  - SSH bondho korleo cholte thakbe (nohup)"
    local choice=""
    read -rp "Choose koro [1/2/3, Enter = 1]: " choice || choice="1"
    case "${choice:-1}" in
        1) MODE="foreground" ;;
        2) MODE="service" ;;
        3) MODE="background" ;;
        *) warn "Unknown choice '$choice', using foreground mode."; MODE="foreground" ;;
    esac
}

# ------------------------------------------------------------------- main
echo "=================================================="
echo "  SHOUROV DADU VC BOT - live joiner (VPS setup)"
echo "=================================================="

install_system_packages
setup_venv
configure
choose_mode

case "$MODE" in
    foreground) run_foreground ;;
    service)    run_service ;;
    background) run_background ;;
    none)       log "Setup complete. Start the bot any time with: ./start.sh" ;;
    *)          die "Unknown RUN_MODE: $MODE (use foreground, service, background or none)" ;;
esac
