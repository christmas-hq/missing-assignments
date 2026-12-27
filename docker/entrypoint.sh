#!/usr/bin/env sh
set -eu

if [ "$#" -eq 0 ] || [ "$1" = "cron" ] || [ "$1" = "schedule" ]; then
  CRON_SCHEDULE="${CRON:-0 16 * * 1-5}"
  CRONTAB_FILE="/tmp/canvas-report.crontab"

  printf '%s cd /app && bundle exec /app/bin/canvas-report run\n' "$CRON_SCHEDULE" > "$CRONTAB_FILE"

  echo "[entrypoint] Starting supercronic scheduler"
  echo "[entrypoint] TZ=${TZ:-UTC} CRON=${CRON_SCHEDULE} CONFIG_PATH=${CONFIG_PATH:-/config/config.yml}"
  exec /usr/local/bin/supercronic "$CRONTAB_FILE"
fi

exec bundle exec /app/bin/canvas-report "$@"
