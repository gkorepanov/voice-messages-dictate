#!/bin/zsh
# Builds "Voice Messages Dictate.app" for Apple Silicon into .local-build/Build/Products/Release.
# SIGN_IDENTITY: a codesigning identity. Defaults to the keychain's "Developer ID Application: …", then to the
# self-signed "Voice Messages Dictate Signing", else ad-hoc ("-").
# A stable identity keeps macOS permissions (Accessibility, Microphone) across rebuilds and updates;
# ad-hoc ties them to one exact build.
# Extra arguments are passed to xcodebuild as build settings, e.g. MARKETING_VERSION=1.1.
set -euo pipefail
cd "${0:A:h}/.."

identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)}
identity=${identity:-Voice Messages Dictate Signing}
security find-identity -v -p codesigning | grep -qF "\"$identity\"" || identity=-
# Hardened runtime and a secure timestamp are what notarization checks.
timestamp=()
[[ "$identity" == "Developer ID"* ]] && timestamp=(--timestamp)
if [[ "$identity" == "-" ]]; then
    signing=(CODE_SIGNING_REQUIRED=NO)
else
    signing=(CODE_SIGNING_REQUIRED=YES OTHER_CODE_SIGN_FLAGS="${timestamp[*]}")
fi
echo "Signing with: $identity"

xcodebuild -project VoiceInk.xcodeproj -scheme VoiceInk -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$PWD/.local-build" \
    -xcconfig LocalBuild.xcconfig \
    CODE_SIGN_IDENTITY="$identity" CODE_SIGNING_ALLOWED=YES "${signing[@]}" \
    DEVELOPMENT_TEAM= \
    CODE_SIGN_ENTITLEMENTS="$PWD/VoiceInk/VoiceInk.local.entitlements" \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) LOCAL_BUILD' \
    ONLY_ACTIVE_ARCH=YES DEPLOYMENT_POSTPROCESSING=YES \
    -skipPackagePluginValidation -skipMacroValidation \
    "$@" build

app=".local-build/Build/Products/Release/Voice Messages Dictate.app"
# Not shipped, all hidden in this app's UI: on-device AI enhancement (VoiceInk Refine) and the local
# whisper.cpp / transcribe.cpp engines with whisper's VAD model. The app weak-links whisper and
# CTranscribe (OTHER_LDFLAGS), so it starts without them. Delete these lines to ship them again.
rm -rf "$app/Contents/XPCServices" "$app/Contents/Frameworks/"{whisper,CTranscribe}.framework \
    "$app/Contents/Resources/ggml-silero-v5.1.2.bin"
# Sparkle ships its helpers ad-hoc signed; notarization needs them signed with our identity, inside out.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
[[ "$identity" == "-" ]] || for code in "$sparkle"/Versions/B/{XPCServices/Installer.xpc,XPCServices/Downloader.xpc,Autoupdate,Updater.app} "$sparkle"; do
    codesign --force --sign "$identity" --options runtime --preserve-metadata=entitlements "${timestamp[@]}" "$code"
done
codesign --force --sign "$identity" --preserve-metadata=entitlements,flags,runtime "${timestamp[@]}" "$app"
codesign --verify --deep --strict "$app"
echo "Built: $PWD/$app"
