#!/bin/zsh
# Builds, signs and publishes a release: GitHub release asset + Sparkle appcast entry on main.
# Usage: NOTARY_PROFILE=voice-messages-dictate ./scripts/vm-release.sh 1.1
# Signs with the keychain's Developer ID (see vm-build.sh); notarization runs only when NOTARY_PROFILE is set
# (a notarytool keychain profile for team 8Q3CXLX3N4). The Sparkle EdDSA private key is in the login
# keychain under account "voice-messages-dictate" (export a backup with generate_keys -x); SPARKLE_KEY_FILE
# signs with such an exported key instead, without a keychain prompt for sign_update.
set -euo pipefail
cd "${0:A:h}/.."

version=$1
# Explicit: with an "upstream" remote, gh would pick VoiceInk's repository.
repo=gkorepanov/voice-messages-dictate
build=$(git rev-list --count HEAD)
app=".local-build/Build/Products/Release/Voice Messages Dictate.app"
zip=".local-build/VoiceMessagesDictate-$version.zip"

./scripts/vm-build.sh MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build"
ditto -c -k --keepParent "$app" "$zip"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    ditto -c -k --keepParent "$app" "$zip"
fi
sign=(--account voice-messages-dictate)
[[ -n "${SPARKLE_KEY_FILE:-}" ]] && sign=(--ed-key-file "$SPARKLE_KEY_FILE")
signature=$(.local-build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update "${sign[@]}" "$zip")

gh release create "v$version" "$zip" --repo "$repo" --target main --title "Voice Messages Dictate $version" --generate-notes

VERSION=$version BUILD=$build \
MIN_OS=$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$app/Contents/Info.plist") \
URL="https://github.com/$repo/releases/download/v$version/${zip:t}" \
SIGNATURE=$signature \
python3 - <<'PY'
import os, email.utils
e = os.environ
item = f"""        <item>
            <title>{e['VERSION']}</title>
            <pubDate>{email.utils.formatdate(usegmt=True)}</pubDate>
            <sparkle:version>{e['BUILD']}</sparkle:version>
            <sparkle:shortVersionString>{e['VERSION']}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{e['MIN_OS']}</sparkle:minimumSystemVersion>
            <enclosure url="{e['URL']}" {e['SIGNATURE']} type="application/octet-stream"/>
        </item>
"""
s = open('appcast.xml').read()
marker = '<title>Voice Messages Dictate</title>\n'
open('appcast.xml', 'w').write(s.replace(marker, marker + item, 1))
PY

git add appcast.xml
trailer=()
[[ -n "${COMMIT_TRAILER:-}" ]] && trailer=(-m "$COMMIT_TRAILER")
git commit -m "Release $version" "${trailer[@]}"
git push origin main
