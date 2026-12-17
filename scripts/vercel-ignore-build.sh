#!/usr/bin/env bash
# Vercel "Ignored Build Step": exit 0 = skip the build, exit 1 = build. Any doubt (no previous SHA, shallow history, git error, a project this
# script does not know) builds.
#
# Two Vercel projects deploy this repository and both run the root vercel.json ignoreCommand, each from its own Root Directory (Vercel docs,
# "Ignored Build Step": the command runs in the project's Root Directory). The project is told apart by that directory, read from git
# (`git rev-parse --show-prefix`), not from VERCEL_* project variables (they reach this step only when system variables are exposed):
#   ""                   the app (mizan-erp):         skip only when nothing outside docs/, marketing/ and .superpowers/ changed
#   "marketing/landing/" the landing (mizan-landing): build only when marketing/landing/ (or this deploy configuration) changed
#   anything else        unknown:                     build
# `git diff --name-only` lists paths from the repository root whatever the working directory.
set -u
PREV="${VERCEL_GIT_PREVIOUS_SHA:-}"
CUR="${VERCEL_GIT_COMMIT_SHA:-HEAD}"
if ! PREFIX="$(git rev-parse --show-prefix 2>/dev/null)"; then echo "not in a git work tree: build"; exit 1; fi
case "$PREFIX" in
  "") PROJECT="app" ;;
  "marketing/landing/") PROJECT="landing" ;;
  *) echo "unknown project directory '$PREFIX': build"; exit 1 ;;
esac
if [ -z "$PREV" ]; then echo "$PROJECT: no previous deployment SHA: build"; exit 1; fi
if ! CHANGED="$(git diff --name-only --no-renames "$PREV" "$CUR" 2>/dev/null)"; then echo "$PROJECT: git diff failed: build"; exit 1; fi
if [ -z "$CHANGED" ]; then echo "$PROJECT: empty diff (same commit or no file change): build"; exit 1; fi
if [ "$PROJECT" = "landing" ]; then
  if printf '%s\n' "$CHANGED" | grep -qE '^(marketing/landing/|vercel\.json$|scripts/vercel-ignore-build\.sh$)'; then
    echo "landing: marketing/landing/ (or the deploy configuration) changed: build"; exit 1
  fi
  echo "landing: nothing under marketing/landing/ changed: skip"; exit 0
fi
if printf '%s\n' "$CHANGED" | grep -qvE '^(docs|marketing|\.superpowers)/'; then echo "app: app files changed: build"; exit 1; fi
echo "app: only docs/ marketing/ .superpowers/ changed: skip"; exit 0
