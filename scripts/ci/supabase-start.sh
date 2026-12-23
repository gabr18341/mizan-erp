#!/usr/bin/env bash
# `supabase start` for CI, with up to two retries after `supabase stop --no-backup` when a port is already in use.
# The stack's ports (54320-54329) lie inside Linux's ephemeral range (32768-60999 by default), so an outgoing connection of the runner can be
# given one of them; three tries within 8 seconds then all fail. So they are kept out of that range before the first try, whoever holds the
# port is printed when it happens (the cause was not proved when this was written), and the waits are longer than a closing connection lasts.
# Unused services are excluded to shorten startup.
# Kept: postgres, kong, gotrue (auth), postgrest, storage-api (logo and payment-proof buckets), mailpit (e2e reads auth
# emails), postgres-meta (supabase gen types --local uses it).
set -o pipefail
EXCLUDE="${SUPABASE_START_EXCLUDE:-imgproxy,realtime,vector,logflare,supavisor,studio,edge-runtime}"
PORT_RE="port is already allocated|address already in use|port already in use"
PORTS="54320-54329"
WAITS=(20 65)   # seconds before the second and the third try; a closed connection holds its port for 60
max_retries=${#WAITS[@]}

reserve_ports() {
  local key=net.ipv4.ip_local_reserved_ports now
  now="$(sysctl -n "$key" 2>/dev/null)"
  if sudo -n sysctl -w "$key=${now:+$now,}$PORTS" >/dev/null 2>&1; then
    echo "ports $PORTS are kept out of the ephemeral range ($key=$(sysctl -n "$key"))"
  else
    echo "::warning::could not reserve the ports $PORTS; an outgoing connection may still take one"
  fi
}

# never fails the step: it only says what is seen
who_holds_ports() {
  echo "--- who holds $PORTS"
  sudo -n ss -tanp 2>/dev/null | awk 'NR == 1 || $4 ~ /:5432[0-9]$/' || true
  docker ps -a --format '{{.Names}} {{.Status}} {{.Ports}}' 2>/dev/null || true
  echo "---"
}

reserve_ports
attempt=0
while true; do
  log="$(mktemp)"
  supabase start -x "$EXCLUDE" 2>&1 | tee "$log"
  status=$?
  if [ "$status" -eq 0 ]; then rm -f "$log"; exit 0; fi
  if grep -qiE "$PORT_RE" "$log"; then
    who_holds_ports
    if [ "$attempt" -lt "$max_retries" ]; then
      wait="${WAITS[$attempt]}"
      attempt=$((attempt + 1))
      echo "::warning::port already in use; supabase stop --no-backup, retry $attempt of $max_retries in ${wait}s"
      supabase stop --no-backup || true
      rm -f "$log"
      sleep "$wait"
      continue
    fi
  fi
  rm -f "$log"
  exit "$status"
done
