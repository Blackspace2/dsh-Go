#!/usr/bin/env bash
# One command, from source to a phone that updates itself:
#
#   bash tooling/release.sh --notes "改了什么"
#
# It builds against the GitHub release feed, signs with ~/.android/debug.keystore,
# creates a release on this fork, uploads the APK and update.json, checks that
# releases/latest/download/update.json answers 200, and leaves nothing behind in
# data/update.
#
# One-time setup: `gh auth login` (device flow, a browser click). After that this
# script never asks for anything — publishing goes through the REST API, so the
# token needs no `workflow` scope.
#
# Anything you pass is handed to publish-update.sh (--notes, --version, --tag,
# --repo). The build itself always uses --no-companion unless DSH_COMPANION_PACK
# is set: the licensed pack is not in this checkout.
set -euo pipefail

cd "$(dirname "$0")/.."

slug=Blackspace2/dsh-Go
origin_url=$(git config --get remote.origin.url || true)
slug=${origin_url#git@github.com:}
slug=${slug#https://github.com/}
slug=${slug%.git}
[ -n "$slug" ] || { echo "cannot tell which repo this is; check remote.origin" >&2; exit 1; }

feed="https://github.com/$slug/releases/latest/download/update.json"

build_flags=()
[ -n "${DSH_COMPANION_PACK:-}" ] || build_flags+=(--no-companion)

echo "== building against $feed =="
DSH_UPDATE_FEED="$feed" bash tooling/build-local.sh "${build_flags[@]}"

echo
echo "== publishing =="
exec bash tooling/publish-update.sh --github --clean "$@"
