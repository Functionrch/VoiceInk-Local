#!/usr/bin/env bash

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_PATH="${VOICEINK_LOCAL_APP:-$REPO_ROOT/.local-build/Build/Products/Release/VoiceInk.app}"
REPOSITORY="${GITHUB_REPOSITORY:-}"
SPARKLE_ACCOUNT="${VOICEINK_SPARKLE_ACCOUNT:-VoiceInkLocal}"
OUTPUT_DIR="${VOICEINK_LOCAL_RELEASE_DIR:-$HOME/Downloads/VoiceInk Local Release}"

fail() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

[[ -n "$REPOSITORY" ]] || fail "Set GITHUB_REPOSITORY to owner/repository"
[[ "$REPOSITORY" =~ ^[^/]+/[^/]+$ ]] || fail "GITHUB_REPOSITORY must use owner/repository format"
[[ -d "$APP_PATH" ]] || fail "Application not found: $APP_PATH. Run make local first"

if [[ -z "${SPARKLE_BIN_DIR:-}" ]]; then
    GENERATE_APPCAST="$(find "$REPO_ROOT/.local-build" "$HOME/Library/Developer/Xcode/DerivedData" \
        -path '*/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast' \
        -type f -perm -111 -print -quit 2>/dev/null || true)"
    [[ -n "$GENERATE_APPCAST" ]] || fail "Sparkle tools not found. Resolve VoiceInk's Swift packages first"
    SPARKLE_BIN_DIR="$(dirname "$GENERATE_APPCAST")"
fi

GENERATE_APPCAST="$SPARKLE_BIN_DIR/generate_appcast"
GENERATE_KEYS="$SPARKLE_BIN_DIR/generate_keys"
SIGN_UPDATE="$SPARKLE_BIN_DIR/sign_update"
[[ -x "$GENERATE_APPCAST" ]] || fail "generate_appcast not found"
[[ -x "$GENERATE_KEYS" ]] || fail "generate_keys not found"
[[ -x "$SIGN_UPDATE" ]] || fail "sign_update not found"

INFO_PLIST="$APP_PATH/Contents/Info.plist"
SHORT_VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")"
BUILD_VERSION="$(plutil -extract CFBundleVersion raw "$INFO_PLIST")"
FEED_URL="$(plutil -extract SUFeedURL raw "$INFO_PLIST")"
PUBLIC_KEY="$(plutil -extract SUPublicEDKey raw "$INFO_PLIST")"
EXPECTED_FEED_URL="https://raw.githubusercontent.com/$REPOSITORY/main/appcast.xml"
RELEASE_TAG="${VOICEINK_RELEASE_TAG:-v$SHORT_VERSION-local.$BUILD_VERSION}"
DOWNLOAD_URL="https://github.com/$REPOSITORY/releases/download/$RELEASE_TAG/VoiceInk.zip"

[[ "$FEED_URL" == "$EXPECTED_FEED_URL" ]] || fail "Unexpected update feed: $FEED_URL (expected $EXPECTED_FEED_URL)"
[[ "$BUILD_VERSION" =~ ^[0-9]+$ ]] || fail "CFBundleVersion must be numeric"
KEYCHAIN_PUBLIC_KEY="$("$GENERATE_KEYS" --account "$SPARKLE_ACCOUNT" -p)"
[[ "$PUBLIC_KEY" == "$KEYCHAIN_PUBLIC_KEY" ]] || fail "Sparkle public key does not match the $SPARKLE_ACCOUNT Keychain account"

codesign --verify --deep --strict --verbose=2 "$APP_PATH"
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
ARCHIVE_PATH="$OUTPUT_DIR/VoiceInk.zip"
[[ ! -e "$ARCHIVE_PATH" ]] || fail "Archive already exists: $ARCHIVE_PATH"
ditto -c -k --keepParent "$APP_PATH" "$ARCHIVE_PATH"

WORK_DIR="$(mktemp -d "$OUTPUT_DIR/appcast.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
cp "$ARCHIVE_PATH" "$WORK_DIR/VoiceInk.zip"

APPCAST_ARGS=(
    --account "$SPARKLE_ACCOUNT"
    --download-url-prefix "https://github.com/$REPOSITORY/releases/download/$RELEASE_TAG/"
    --versions "$BUILD_VERSION"
)
if [[ -n "${VOICEINK_RELEASE_NOTES:-}" ]]; then
    [[ -f "$VOICEINK_RELEASE_NOTES" ]] || fail "Release notes not found: $VOICEINK_RELEASE_NOTES"
    NOTES_EXTENSION="${VOICEINK_RELEASE_NOTES##*.}"
    [[ "$NOTES_EXTENSION" == "html" || "$NOTES_EXTENSION" == "md" || "$NOTES_EXTENSION" == "txt" ]] \
        || fail "Release notes must use .html, .md, or .txt"
    cp "$VOICEINK_RELEASE_NOTES" "$WORK_DIR/VoiceInk.$NOTES_EXTENSION"
    APPCAST_ARGS+=(--embed-release-notes)
fi

"$GENERATE_APPCAST" "${APPCAST_ARGS[@]}" "$WORK_DIR"
GENERATED_APPCAST="$WORK_DIR/appcast.xml"
[[ -f "$GENERATED_APPCAST" ]] || fail "Sparkle did not generate appcast.xml"
xmllint --noout "$GENERATED_APPCAST"

APPCAST_URL="$(xmllint --xpath "string(//*[local-name()='item']/*[local-name()='enclosure']/@url)" "$GENERATED_APPCAST")"
APPCAST_SIGNATURE="$(xmllint --xpath "string(//*[local-name()='item']/*[local-name()='enclosure']/@*[local-name()='edSignature'])" "$GENERATED_APPCAST")"
[[ "$APPCAST_URL" == "$DOWNLOAD_URL" ]] || fail "Unexpected Appcast URL: $APPCAST_URL"
[[ -n "$APPCAST_SIGNATURE" ]] || fail "Appcast is missing the Sparkle signature"
"$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" --verify "$ARCHIVE_PATH" "$APPCAST_SIGNATURE"

cp "$GENERATED_APPCAST" "$OUTPUT_DIR/appcast.xml"
cp "$GENERATED_APPCAST" "$REPO_ROOT/appcast.xml"
shasum -a 256 "$ARCHIVE_PATH"
printf '\nLocal release prepared.\nVersion: %s (%s)\nTag: %s\nArchive: %s\nAppcast: %s\n' \
    "$SHORT_VERSION" "$BUILD_VERSION" "$RELEASE_TAG" "$ARCHIVE_PATH" "$OUTPUT_DIR/appcast.xml"
