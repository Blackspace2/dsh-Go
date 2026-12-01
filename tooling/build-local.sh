#!/usr/bin/env bash
# Builds this fork's APK: the same flags as tooling/build-apk.sh, plus the two
# addresses that make it a *local* build.
#
#   bash tooling/build-local.sh                 # release arm64, as a phone wants it
#   bash tooling/build-local.sh --dry-run       # print the command
#   bash tooling/build-local.sh -f x64 --debug  # anything build-apk.sh takes
#   DSH_LOCAL_ORIGIN=http://192.168.1.20:8787 bash tooling/build-local.sh
#
#   --dart-define=DSH_USAGE_ORIGIN=<origin>      where usage reports go
#   --dart-define=DSH_UPDATE_FEED=<origin>/update/update.json   where updates come from
#   --dart-define=DSH_UPDATE_FEED_ONLY=1         ask nothing but that feed
#
# DSH_LOCAL_ORIGIN defaults to this Mac's address on the home LAN. Every build
# here is signed with ~/.android/debug.keystore (see tooling/publish-update.sh),
# so a new build installs over the old one and keeps its data.
set -euo pipefail

cd "$(dirname "$0")/.."

origin="${DSH_LOCAL_ORIGIN:-http://192.168.10.153:8787}"
origin="${origin%/}"

# Where the update manifest lives. Default: this Mac (data/update/, served by
# tooling/local-usage-server.mjs). Put it on GitHub releases instead with
#   DSH_UPDATE_FEED=https://github.com/<you>/dsh-Go/releases/latest/download/update.json \
#     bash tooling/build-local.sh
feed="${DSH_UPDATE_FEED:-$origin/update/update.json}"
feed="${feed%/}"

# build-apk.sh takes `flutter build apk` flags only after `--`, so our defines
# go last; anything before them is a build-apk.sh option (-f, --debug, …).
exec bash tooling/build-apk.sh "$@" -- \
  "--dart-define=DSH_USAGE_ORIGIN=$origin" \
  "--dart-define=DSH_UPDATE_FEED=$feed" \
  "--dart-define=DSH_UPDATE_FEED_ONLY=1"
