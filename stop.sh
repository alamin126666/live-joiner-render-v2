#!/usr/bin/env bash
# Stop the bot (systemd service and/or background process).
set -uo pipefail
cd "$(dirname "$0")"

stopped=0

if command -v systemctl >/dev/null 2>&1 \
    && systemctl is-active --quiet shourov-dadu-vc-bot 2>/dev/null; then
    if [ "$(id -u)" -eq 0 ]; then
        systemctl stop shourov-dadu-vc-bot
    else
        sudo systemctl stop shourov-dadu-vc-bot
    fi
    echo "Service stopped."
    stopped=1
fi

if [ -f bot.pid ]; then
    pid="$(cat bot.pid)"
    if kill -0 "$pid" 2>/dev/null; then
        kill "$pid"
        echo "Background bot stopped (PID $pid)."
        stopped=1
    fi
    rm -f bot.pid
fi

if [ "$stopped" -eq 0 ]; then
    echo "Bot cholche na (foreground e thakle oi terminal e Ctrl+C dao)."
fi
