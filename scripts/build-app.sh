#!/bin/bash
# Builds "Winglet.app" from the Swift package and code-signs it.
#
# Usage: scripts/build-app.sh [debug|release] [--choose-identity]   (default: release)
#
# Signing identity, first match wins:
#   1. CODESIGN_IDENTITY environment variable: a certificate name, its SHA-1, or "-" for ad hoc.
#   2. The choice remembered in .codesign-identity (local file, not committed).
#   3. In a terminal: a list of this Mac's code-signing certificates to choose from; the
#      choice is remembered. --choose-identity asks again.
#   4. Otherwise (no terminal, e.g. CI): ad hoc.
#
# Signing with a certificate (a free Apple ID's "Apple Development" one is enough) keeps the
# app's identity the same across rebuilds, so the Keychain keeps giving it the passwords it
# saved without asking for the Mac password. An ad hoc signature changes with every build.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="release"
CHOOSE=0
for arg in "$@"; do
    case "$arg" in
        debug|release) CONFIG="$arg" ;;
        --choose-identity) CHOOSE=1 ;;
        *) echo "Usage: $0 [debug|release] [--choose-identity]" >&2; exit 2 ;;
    esac
done
APP="build/Winglet.app"
SAVED=".codesign-identity"

# Valid code-signing identities as "SHA1<TAB>Name" lines.
list_identities() {
    security find-identity -v -p codesigning 2>/dev/null \
        | sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "(.*)"$/\1	\2/p'
}

choose_identity() {
    local hashes=() names=() hash name i choice
    while IFS=$'\t' read -r hash name; do
        hashes+=("$hash"); names+=("$name")
    done < <(list_identities)

    {
        echo "選擇用來簽章的憑證（之後會記住；要重選請加 --choose-identity）："
        echo "  0) 不用憑證（ad-hoc：每次重新建置後，鑰匙圈會再要求輸入 Mac 密碼）"
        for i in "${!names[@]}"; do echo "  $((i + 1))) ${names[$i]}"; done
    } >&2
    if [ ${#names[@]} -eq 0 ]; then
        echo "  （這台 Mac 沒有可用的簽章憑證；可在 Xcode › 設定 › 帳號 登入 Apple ID 後建立 Apple Development 憑證）" >&2
    fi
    while true; do
        read -r -p "請輸入編號 [0-${#names[@]}]：" choice </dev/tty >&2
        if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -le ${#names[@]} ]; then break; fi
        echo "無效的編號。" >&2
    done
    if [ "$choice" -eq 0 ]; then echo "-"; else echo "${hashes[$((choice - 1))]}"; fi
}

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
    IDENTITY="$CODESIGN_IDENTITY"
else
    IDENTITY=""
    if [ $CHOOSE -eq 0 ] && [ -f "$SAVED" ]; then
        IDENTITY="$(tr -d '[:space:]' < "$SAVED")"
        # Forget a remembered certificate that has since been removed or expired.
        if [ "$IDENTITY" != "-" ] && ! list_identities | cut -f1 | grep -qx "$IDENTITY"; then
            echo "記住的憑證已不存在或已過期，請重新選擇。" >&2
            IDENTITY=""
        fi
    fi
    if [ -z "$IDENTITY" ]; then
        if [ -t 0 ] || { [ -r /dev/tty ] && [ $CHOOSE -eq 1 ]; }; then
            IDENTITY="$(choose_identity)"
            echo "$IDENTITY" > "$SAVED"
        else
            echo "未指定簽章憑證，改用 ad-hoc 簽章（可設定 CODESIGN_IDENTITY）。" >&2
            IDENTITY="-"
        fi
    fi
fi

swift build -c "$CONFIG" --product Winglet
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Winglet"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Winglet"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# App icon: Resources/AppIcon.icon (Icon Composer format) compiled by actool into Assets.car,
# plus an AppIcon.icns for older systems. macOS 26 shows a plain .icns shrunk inside a grey plate.
PARTIAL="$(mktemp)"
xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" \
    --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist "$PARTIAL" \
    --output-format human-readable-text >/dev/null
rm -f "$PARTIAL"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
# The bundle was deleted and made again: tell Launch Services, so Finder and the Dock pick up
# the new icon instead of showing a blank one from their cache.
touch "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
if [ "$IDENTITY" = "-" ]; then
    echo "Built $APP (ad-hoc signed)"
else
    echo "Built $APP (signed by $(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1))"
fi
