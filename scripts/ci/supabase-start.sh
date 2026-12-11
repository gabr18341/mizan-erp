#!/usr/bin/env bash
# `supabase start` for CI, with up to two retries after `supabase stop --no-backup` when a port is already in use
# (a runner occasionally keeps a container from an earlier step). Unused services are excluded to shorten startup.
# Kept: postgres, kong, gotrue (auth), postgrest, storage-api (logo and payment-proof buckets), mailpit (e2e reads auth
# emails), postgres-meta (supabase gen types --local uses it).
set -o pipefail
EXCLUDE="${SUPABASE_START_EXCLUDE:-imgproxy,realtime,vector,logflare,supavisor,studio,edge-runtime}"
PORT_RE="port is already allocated|address already in use|port already in use"
max_retries=2
attempt=0
while true; do
  log="$(mktemp)"
  supabase start -x "$EXCLUDE" 2>&1 | tee "$log"
  status=$?
  if [ "$status" -eq 0 ]; then rm -f "$log"; exit 0; fi
  if [ "$attempt" -lt "$max_retries" ] && grep -qiE "$PORT_RE" "$log"; then
    attempt=$((attempt + 1))
    echo "::warning::port already in use; supabase stop --no-backup, retry $attempt of $max_retries"
    supabase stop --no-backup || true
    rm -f "$log"
    continue
  fi
  rm -f "$log"
  exit "$status"
done
