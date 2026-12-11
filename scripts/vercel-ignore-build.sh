#!/usr/bin/env bash
# Vercel "Ignored Build Step": exit 0 = skip the build, exit 1 = build.
# Skips only when nothing outside docs/, marketing/ and .superpowers/ changed since the last deployed commit.
# Any doubt (no previous SHA, shallow history, git error) builds.
set -u
PREV="${VERCEL_GIT_PREVIOUS_SHA:-}"
CUR="${VERCEL_GIT_COMMIT_SHA:-HEAD}"
if [ -z "$PREV" ]; then echo "no previous deployment SHA: build"; exit 1; fi
if ! CHANGED="$(git diff --name-only --no-renames "$PREV" "$CUR" 2>/dev/null)"; then echo "git diff failed: build"; exit 1; fi
if [ -z "$CHANGED" ]; then echo "empty diff (same commit or no file change): build"; exit 1; fi
if printf '%s\n' "$CHANGED" | grep -qvE '^(docs|marketing|\.superpowers)/'; then echo "app files changed: build"; exit 1; fi
echo "only docs/ marketing/ .superpowers/ changed: skip"; exit 0
