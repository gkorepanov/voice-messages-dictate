#!/bin/zsh
# Builds "Voice Messages Dictate.app" for Apple Silicon into .local-build/Build/Products/Release.
# SIGN_IDENTITY: a codesigning identity (e.g. "Developer ID Application: …"); ad-hoc ("-") when unset.
# Extra arguments are passed to xcodebuild as build settings, e.g. MARKETING_VERSION=1.1.
set -euo pipefail
cd "${0:A:h}/.."

identity="${SIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
    signing=(CODE_SIGNING_REQUIRED=NO)
else
    # Hardened runtime and a secure timestamp are what notarization checks.
    signing=(CODE_SIGNING_REQUIRED=YES OTHER_CODE_SIGN_FLAGS=--timestamp)
fi

xcodebuild -project VoiceInk.xcodeproj -scheme VoiceInk -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$PWD/.local-build" \
    -xcconfig LocalBuild.xcconfig \
    CODE_SIGN_IDENTITY="$identity" CODE_SIGNING_ALLOWED=YES "${signing[@]}" \
    DEVELOPMENT_TEAM= \
    CODE_SIGN_ENTITLEMENTS="$PWD/VoiceInk/VoiceInk.local.entitlements" \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) LOCAL_BUILD' \
    ONLY_ACTIVE_ARCH=YES \
    -skipPackagePluginValidation -skipMacroValidation \
    "$@" build

app=".local-build/Build/Products/Release/Voice Messages Dictate.app"
codesign --verify --deep --strict "$app"
echo "Built: $PWD/$app"
