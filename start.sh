#!/usr/bin/env bash
# Start the bot in the foreground:  python bot.py
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -x ".venv/bin/python" ] || [ ! -f .env ]; then
    echo "Setup hoyni ekhono. Age run koro:  ./install.sh" >&2
    exit 1
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

exec .venv/bin/python -u bot.py "$@"
