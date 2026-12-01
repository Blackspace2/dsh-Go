#!/usr/bin/env bash
# Publishes a built APK so the app can update itself from this Mac.
#
#   bash tooling/publish-update.sh                     # sign + publish what flutter just built
#   bash tooling/publish-update.sh --notes "改了什么"    # with release notes shown in the app
#   bash tooling/publish-update.sh --apk /path/to.apk  # another file
#   bash tooling/publish-update.sh --github            # put it on GitHub releases instead
#   bash tooling/publish-update.sh --github --clean    # …and keep nothing on this Mac
#
# What it does:
#   1. zipaligns and signs the APK with ~/.android/debug.keystore (the key every
#      build here uses, so a new build installs over the old one and keeps data);
#   2. copies it to data/update/dsh-go-<version>-arm64.apk;
#   3. writes data/update/update.json — the manifest the app asks for;
#   4. with --github: creates a release on the fork and uploads both files, so
#      the phone downloads from GitHub and this Mac stores nothing (--clean
#      removes the local copies afterwards);
#   5. prints what to do on the phone.
#
# tooling/local-usage-server.mjs serves data/update/ at /update/. The app has to
# have been built with:
#   --dart-define=DSH_UPDATE_FEED=http://192.168.10.153:8787/update/update.json
#   --dart-define=DSH_UPDATE_FEED_ONLY=1
set -euo pipefail

cd "$(dirname "$0")/.."
repo=$(pwd)

apk=""
notes=""
flavor=arm64
version_override=""
github=""
clean=""
tag_override=""
repo_override=""

while [ $# -gt 0 ]; do
  case "$1" in
    --apk) apk="${2:?--apk needs a path}"; shift 2 ;;
    --notes) notes="${2:?--notes needs text}"; shift 2 ;;
    --flavor) flavor="${2:?--flavor needs arm64 or x64}"; shift 2 ;;
    --version) version_override="${2:?--version needs e.g. 1.6.1}"; shift 2 ;;
    --github) github=1; shift ;;
    --clean) clean=1; shift ;;
    --tag) tag_override="${2:?--tag needs a tag, e.g. v1.6.1}"; shift 2 ;;
    --repo) repo_override="${2:?--repo needs owner/name}"; shift 2 ;;
    -h | --help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# apksigner is a JVM tool; this Mac has no system java, only the one in ~/dev.
: "${JAVA_HOME:=$HOME/dev/jdk/jdk-21.0.13.1+2/Contents/Home}"
export JAVA_HOME
[ -x "$JAVA_HOME/bin/java" ] || { echo "no java under JAVA_HOME=$JAVA_HOME" >&2; exit 1; }

sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
build_tools=$(ls -d "$sdk"/build-tools/*/ 2>/dev/null | sort -V | tail -1)
[ -n "$build_tools" ] || { echo "no Android build-tools under $sdk" >&2; exit 1; }
zipalign="${build_tools}zipalign"
apksigner="${build_tools}apksigner"
aapt2="${build_tools}aapt2"
for tool in "$zipalign" "$apksigner" "$aapt2"; do
  [ -x "$tool" ] || { echo "missing $tool" >&2; exit 1; }
done

apk="${apk:-app/build/app/outputs/flutter-apk/app-${flavor}-release.apk}"
[ -f "$apk" ] || { echo "no APK at $apk — build first (see docs/fork/local-usage.md)" >&2; exit 1; }

keystore="$HOME/.android/debug.keystore"
if [ ! -f "$keystore" ]; then
  echo "no $keystore; the app updates in place only while every build shares one key." >&2
  echo "create it with:" >&2
  echo "  keytool -genkeypair -keystore $keystore -storepass android -keypass android \\" >&2
  echo "    -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 -dname CN=Android Debug,O=Android,C=US" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# versionName / versionCode straight from the APK: whatever was built is what
# the manifest has to describe.
# No pipe to `head`: aapt2 keeps writing and the SIGPIPE would trip pipefail.
badging=$("$aapt2" dump badging "$apk" 2>/dev/null)
badging=${badging%%$'\n'*}
version_name=$(sed -n "s/.*versionName='\([^']*\)'.*/\1/p" <<<"$badging")
version_code=$(sed -n "s/.*versionCode='\([^']*\)'.*/\1/p" <<<"$badging")
[ -n "$version_name" ] && [ -n "$version_code" ] || { echo "could not read the version out of $apk" >&2; exit 1; }
version_name="${version_override:-$version_name}"
asset="dsh-go-${version_name}-${flavor}.apk"

echo "== $apk =="
echo "   $version_name+$version_code  ->  $asset"

echo "== aligning and signing =="
"$zipalign" -f -P 16 4 "$apk" "$work/aligned.apk"
"$apksigner" sign --ks "$keystore" --ks-pass pass:android --key-pass pass:android \
  --ks-key-alias androiddebugkey --out "$work/signed.apk" "$work/aligned.apk"
"$apksigner" verify --print-certs "$work/signed.apk" | head -4
"$zipalign" -c -P 16 4 "$work/signed.apk" && echo "   aligned ok"

mkdir -p data/update
cp "$work/signed.apk" "data/update/$asset"

size=$(stat -f %z "data/update/$asset")
sha=$(shasum -a 256 "data/update/$asset" | cut -d' ' -f1)

python3 - "$version_name" "$version_code" "$asset" "$size" "$sha" "$notes" <<'PY'
import json, sys, datetime, pathlib
version, code, asset, size, sha, notes = sys.argv[1:7]
manifest = {
    'schema': 1,
    'version': f'{version}+{code}',
    'tag': f'v{version}',
    'title': f'dsh-go {version}',
    'notes': notes or '',
    'publishedAt': datetime.datetime.now(datetime.timezone.utc).isoformat(timespec='seconds').replace('+00:00', 'Z'),
    'assets': {
        'arm64': {
            'name': asset,
            'url': asset,
            'size': int(size),
            'sha256': sha,
        },
    },
}
path = pathlib.Path('data/update/update.json')
path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(f'== wrote {path} ({int(size)} bytes, sha256 {sha[:16]}…)')
PY

if [ -n "$github" ]; then
  # The REST API, not `gh release create`: gh pushes the tag with git, and
  # GitHub then refuses that push on a repo that carries workflows unless the
  # token has the `workflow` scope too — a scope to re-approve whenever it
  # changes. A release created through the API makes the tag server-side, needs
  # no extra scope, and keeps publishing unattended.
  command -v curl > /dev/null || { echo "no curl" >&2; exit 1; }
  command -v gh > /dev/null || { echo "no gh on PATH; brew install gh" >&2; exit 1; }
  token=$(gh auth token 2>/dev/null) || { echo "gh is not logged in; run: gh auth login" >&2; exit 1; }

  if [ -n "$repo_override" ]; then
    slug="$repo_override"
  else
    origin_url=$(git config --get remote.origin.url || true)
    slug=${origin_url#git@github.com:}
    slug=${slug#https://github.com/}
    slug=${slug%.git}
  fi
  [ -n "$slug" ] || { echo "cannot tell which repo to publish to; pass --repo owner/name" >&2; exit 1; }

  tag="${tag_override:-v${version_name}-${version_code}}"
  notes_file="$work/notes.md"
  printf '%s\n' "${notes:-dsh-go ${version_name}（build ${version_code}）}" > "$notes_file"

  echo
  echo "== creating release $tag on github.com/$slug =="
  payload=$(python3 - "$tag" "$version_name" "$version_code" "$notes_file" <<'PY'
import json, sys
tag, name, code, notes_file = sys.argv[1:5]
body = open(notes_file, encoding='utf-8').read()
print(json.dumps({
    'tag_name': tag,
    'target_commitish': 'main',
    'name': f'dsh-go {name} ({code})',
    'body': body,
    'draft': False,
    'prerelease': False,
    'make_latest': 'true',
}, ensure_ascii=False))
PY
)
  response=$(curl -sS -X POST "https://api.github.com/repos/$slug/releases" \
    -H "Authorization: Bearer $token" \
    -H "Accept: application/vnd.github+json" \
    --data-binary "$payload")
  upload_url=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("upload_url",""))' <<<"$response")
  if [ -z "$upload_url" ]; then
    echo "release creation failed:" >&2
    python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("message"), d.get("errors"))' <<<"$response" >&2
    exit 1
  fi
  upload_base=${upload_url%%\{*}
  echo "   ok"

  # The manifest's tag has to name the release it ships with, not v<version>.
  python3 -c 'import json,sys,pathlib; p=pathlib.Path("data/update/update.json"); d=json.loads(p.read_text(encoding="utf-8")); d["tag"]=sys.argv[1]; p.write_text(json.dumps(d, ensure_ascii=False, indent=2)+"\n", encoding="utf-8")' "$tag"

  for pair in "$asset:application/vnd.android.package-archive" "update.json:application/json"; do
    file=${pair%%:*}
    mime=${pair##*:}
    echo "== uploading $file =="
    code=$(curl -sS -o "$work/upload.json" -w '%{http_code}' -X POST \
      "$upload_base?name=$file" \
      -H "Authorization: Bearer $token" \
      -H "Content-Type: $mime" \
      --data-binary "@data/update/$file")
    [ "$code" = "201" ] || { echo "   upload of $file failed ($code)" >&2; cat "$work/upload.json" >&2; exit 1; }
    echo "   ok"
  done

  feed="https://github.com/$slug/releases/latest/download/update.json"
  code=$(curl -sL -o /dev/null -w '%{http_code}' "$feed")
  echo "   $feed -> $code"
  [ "$code" = "200" ] || { echo "   the manifest is not reachable yet; check the release" >&2; exit 1; }

  if [ -n "$clean" ]; then
    rm -f "data/update/$asset" "data/update/update.json"
    echo "   removed the local copies (--clean)"
  fi

  echo
  echo "== published to GitHub =="
  echo "   https://github.com/$slug/releases/tag/$tag"
  echo
  echo "The app has to be built against that feed:"
  echo "   DSH_UPDATE_FEED=$feed bash tooling/build-local.sh"
  echo
  echo "On the phone: 设置 → 关于 → 检查更新  →  立即更新."
  echo "Away from home it works too, and downloads go through the accelerators."
  exit 0
fi

echo
echo "== published =="
echo "   data/update/$asset"
echo "   data/update/update.json"
echo
echo "Serve it (the collector does this too):"
echo "   node tooling/local-usage-server.mjs"
echo
echo "On the phone, with the app built against this feed"
echo "(DSH_UPDATE_FEED=http://192.168.10.153:8787/update/update.json):"
echo "   设置 → 关于 → 检查更新  →  立即更新  →  Android 装一次"
echo "Data stays: same package, same signing key, higher versionCode."
echo
echo "Or keep it on GitHub instead: bash tooling/publish-update.sh --github --clean"
