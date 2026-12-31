#!/bin/bash
# Builds "SkyDock.app" as a universal (Apple silicon + Intel) bundle, then packages it
# as a DMG and a ZIP with SHA-256 checksums.
#
# Usage: scripts/build-app.sh
#
# Environment:
#   ARCHS            Architectures to build (default: "arm64 x86_64")
#   VERSION          Marketing version (default: SkyDockInfo.version)
#   BUILD_NUMBER     Build number (default: SkyDockInfo.build)
#   SIGN_IDENTITY    Developer ID Application identity. Default "-" (ad-hoc signature).
#   NOTARY_PROFILE   notarytool keychain profile; when set (with a Developer ID identity)
#                    the DMG is notarized, and the DMG and the app are stapled.
#   NOTARY_KEYCHAIN  Keychain that holds NOTARY_PROFILE (default: the login keychain).
#   SKIP_DMG=1       Only build the .app and the ZIP.
#   MIN_SDK          Fail unless the app is built with at least this macOS SDK (CI: 26).
#   REPACKAGE=1      Don't compile: re-sign and repackage the existing dist/SkyDock.app. The
#                    release job uses it to sign the exact app the smoke tests ran.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ARCHS="${ARCHS:-arm64 x86_64}"
DEFAULT_VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/SkyDockKit/SkyDockInfo.swift | head -1)"
DEFAULT_BUILD="$(sed -n 's/.*static let build = "\(.*\)".*/\1/p' Sources/SkyDockKit/SkyDockInfo.swift | head -1)"
VERSION="${VERSION:-$DEFAULT_VERSION}"
BUILD_NUMBER="${BUILD_NUMBER:-$DEFAULT_BUILD}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
DIST="$ROOT/dist"
APP="$DIST/SkyDock.app"
CONTENTS="$APP/Contents"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

# Arranges the mounted DMG's Finder window: background, icon size and positions. The positions
# match the arrow in Resources/dmg-background.png (660 x 400 pt). Needs a logged-in session that
# may script Finder; gives up after 90 seconds so a missing permission can't hang the build.
dmg_layout() { # <volume name> <background file in .background>
    /usr/bin/perl -e 'alarm shift; exec @ARGV' 90 /usr/bin/osascript - "$1" "$2" <<'APPLESCRIPT'
on run argv
    set volumeName to item 1 of argv
    set backgroundName to item 2 of argv
    tell application "Finder"
        tell disk volumeName
            open
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            -- 660 x 400 content plus the title bar.
            set the bounds of container window to {200, 120, 860, 548}
            set viewOptions to the icon view options of container window
            set arrangement of viewOptions to not arranged
            set icon size of viewOptions to 128
            set text size of viewOptions to 13
            set background picture of viewOptions to file (".background:" & backgroundName)
            set position of item "SkyDock.app" of container window to {170, 185}
            set position of item "Applications" of container window to {490, 185}
            close
            open
            update without registering applications
            delay 2
            close
        end tell
    end tell
end run
APPLESCRIPT
}

if [ "${REPACKAGE:-0}" = "1" ]; then
    [ -d "$APP" ] || { echo "error: REPACKAGE=1 needs an existing $APP" >&2; exit 66; }
    APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CONTENTS/Info.plist")"
    [ "$APP_VERSION" = "$VERSION" ] || { echo "error: $APP is $APP_VERSION, expected $VERSION" >&2; exit 65; }
    log "Repackaging SkyDock $VERSION"
    rm -f "$DIST"/SkyDock-*.dmg "$DIST"/SkyDock-*.zip "$DIST/SHA256SUMS.txt" "$DIST/rw.dmg"
else
log "SkyDock $VERSION ($BUILD_NUMBER) for: $ARCHS"
rm -rf "$DIST"
mkdir -p "$DIST"

# The app records which macOS SDK built it, and macOS gives it that SDK's design: Liquid Glass
# and the current controls need the macOS 26 SDK. SwiftPM hands the SDK to the link step in a
# way clang doesn't read its version from, so the app would claim the macOS 13 SDK (its
# deployment target) and run in the old design. Naming the SDK for the linker fixes that.
SDK_PATH="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
LINK_SDK=(-Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$SDK_PATH")

# 1. Compile every product once per architecture. Each architecture's products are copied out
# before the next build: newer SwiftPM versions put every architecture in the same folder.
STAGE="$DIST/arch"
for arch in $ARCHS; do
    log "Building $arch"
    swift build -c release --arch "$arch" -Xswiftc -Osize "${LINK_SDK[@]}"
    BIN_PATH="$(swift build -c release --arch "$arch" -Xswiftc -Osize "${LINK_SDK[@]}" --show-bin-path)"
    mkdir -p "$STAGE/$arch"
    for product in SkyDockApp skydock skydockd libSkyDockMediaBridge.dylib; do
        cp "$BIN_PATH/$product" "$STAGE/$arch/$product"
        lipo "$STAGE/$arch/$product" -verify_arch "$arch" \
            || { echo "error: $BIN_PATH/$product is not built for $arch" >&2; exit 70; }
    done
done

# 2. Merge into universal binaries.
lipo_merge() { # <product> <destination>
    local inputs=()
    for arch in $ARCHS; do
        inputs+=("$STAGE/$arch/$1")
    done
    mkdir -p "$(dirname "$2")"
    lipo -create "${inputs[@]}" -output "$2"
}

log "Assembling app bundle"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Helpers" "$CONTENTS/Frameworks" "$CONTENTS/Resources"
lipo_merge SkyDockApp "$CONTENTS/MacOS/SkyDock"
lipo_merge skydock "$CONTENTS/Helpers/skydock"
# The agent service, run by launchd from the LaunchAgent below (BundleProgram is relative to
# the bundle). It keeps agent runs going while the app restarts.
lipo_merge skydockd "$CONTENTS/MacOS/skydockd"
lipo_merge libSkyDockMediaBridge.dylib "$CONTENTS/Frameworks/libSkyDockMediaBridge.dylib"

# The SDK the app records, per architecture (see LINK_SDK). With MIN_SDK set (CI sets 26), an
# older one fails the build, so a release can't quietly fall back to the old design.
APP_SDKS="$(otool -arch all -l "$CONTENTS/MacOS/SkyDock" | awk '$1 == "sdk" { print $2 }' | sort -u | tr '\n' ' ')"
log "Built with the macOS SDK: $APP_SDKS"
if [ -n "${MIN_SDK:-}" ]; then
    [ -n "$APP_SDKS" ] || { echo "error: couldn't read which macOS SDK SkyDock was built with" >&2; exit 70; }
    for sdk in $APP_SDKS; do
        [ "${sdk%%.*}" -ge "$MIN_SDK" ] || { echo "error: SkyDock records the macOS $sdk SDK; $MIN_SDK or later is required" >&2; exit 70; }
    done
fi
install_name_tool -id "@rpath/libSkyDockMediaBridge.dylib" "$CONTENTS/Frameworks/libSkyDockMediaBridge.dylib"
strip -x "$CONTENTS/MacOS/SkyDock" "$CONTENTS/Helpers/skydock" "$CONTENTS/MacOS/skydockd" 2>/dev/null || true

sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Resources/Info.plist > "$CONTENTS/Info.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"
cp Resources/media-bridge.pl "$CONTENTS/Resources/media-bridge.pl"
cp THIRD_PARTY_NOTICES.md "$CONTENTS/Resources/THIRD_PARTY_NOTICES.md"
# The agent adapters SkyDock installs: each one's tested version and lockfile (no packages).
mkdir -p "$CONTENTS/Resources/Adapters"
for provider in claude gpt gemini; do
    mkdir -p "$CONTENTS/Resources/Adapters/$provider"
    cp "Resources/Adapters/$provider/package.json" "Resources/Adapters/$provider/package-lock.json" \
        "$CONTENTS/Resources/Adapters/$provider/"
done
mkdir -p "$CONTENTS/Library/LaunchAgents"
cp Resources/app.skydock.daemon.plist "$CONTENTS/Library/LaunchAgents/app.skydock.daemon.plist"
plutil -lint "$CONTENTS/Library/LaunchAgents/app.skydock.daemon.plist" >/dev/null

# 3. Icon: 1024 px master -> iconset -> icns.
ICONSET="$DIST/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size Resources/AppIcon-1024.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double Resources/AppIcon-1024.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns"
rm -rf "$ICONSET" "$STAGE"

for binary in "$CONTENTS/MacOS/SkyDock" "$CONTENTS/MacOS/skydockd" "$CONTENTS/Helpers/skydock" "$CONTENTS/Frameworks/libSkyDockMediaBridge.dylib"; do
    log "$(basename "$binary"): $(lipo -archs "$binary")"
done
fi # REPACKAGE

# 4. Code signing (inside-out). Ad-hoc unless a Developer ID identity is provided.
# Every build uses the hardened runtime, ad-hoc ones too: without it, any program running as the
# user could load its own code into SkyDock (DYLD_INSERT_LIBRARIES) and use the permissions people
# gave SkyDock. The runtime needs the entitlements, or Camera, Calendars and Apple Events stop.
log "Signing with identity: $SIGN_IDENTITY"
if [ "$SIGN_IDENTITY" = "-" ]; then
    SIGN_FLAGS=(--force --options runtime --sign -)
    APP_FLAGS=("${SIGN_FLAGS[@]}" --entitlements Resources/SkyDock.entitlements)
else
    SIGN_FLAGS=(--force --timestamp --options runtime --sign "$SIGN_IDENTITY")
    APP_FLAGS=("${SIGN_FLAGS[@]}" --entitlements Resources/SkyDock.entitlements)
fi
codesign "${SIGN_FLAGS[@]}" "$CONTENTS/Frameworks/libSkyDockMediaBridge.dylib"
codesign "${SIGN_FLAGS[@]}" --identifier app.skydock.cli "$CONTENTS/Helpers/skydock"
# The agent service needs no entitlements: it isn't sandboxed (agents work in your project
# folders), and the hardened runtime doesn't limit the agent processes it starts.
codesign "${SIGN_FLAGS[@]}" --identifier app.skydock.daemon "$CONTENTS/MacOS/skydockd"
codesign "${APP_FLAGS[@]}" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
ARCHS="$ARCHS" scripts/verify-app.sh "$APP"

# 5. Packages: the DMG first, so a notarized build's ZIP holds the stapled app.
if [ "${SKIP_DMG:-0}" != "1" ]; then
    DMG="$DIST/SkyDock-$VERSION.dmg"
    log "Creating $(basename "$DMG")"
    STAGING="$DIST/dmg"
    mkdir -p "$STAGING/.background"
    cp -R "$APP" "$STAGING/"
    ln -s /Applications "$STAGING/Applications"
    # Background with 1x and 2x in one TIFF, so Retina screens get the sharp one.
    BACKGROUND="background.tiff"
    if ! tiffutil -cathidpicheck Resources/dmg-background.png Resources/dmg-background@2x.png \
            -out "$STAGING/.background/$BACKGROUND" >/dev/null 2>&1; then
        BACKGROUND="background.png"
        cp Resources/dmg-background.png "$STAGING/.background/$BACKGROUND"
    fi

    # A writable image first, laid out by Finder, then compressed.
    RW_DMG="$DIST/rw.dmg"
    hdiutil create -volname "SkyDock" -srcfolder "$STAGING" -ov -format UDRW -fs HFS+ "$RW_DMG" >/dev/null
    rm -rf "$STAGING"
    MOUNT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" | sed -n 's|^.*\(/Volumes/.*\)$|\1|p' | head -1 || true)"
    if [ -n "$MOUNT" ]; then
        if dmg_layout "$(basename "$MOUNT")" "$BACKGROUND"; then
            for _ in $(seq 1 10); do [ -f "$MOUNT/.DS_Store" ] && break; sleep 1; done
            log "Finder layout applied"
        else
            log "Finder layout unavailable; the DMG keeps the default window"
        fi
        # Custom volume icon: set the "has custom icon" Finder flag (0x0400) on the volume root,
        # which makes Finder use .VolumeIcon.icns. After the layout, since Finder rewrites the
        # root's Finder info; written directly, as SetFile isn't always installed.
        # The icon goes onto the mounted volume: hdiutil's -srcfolder copy leaves it out.
        cp "$CONTENTS/Resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
        if xattr -wx com.apple.FinderInfo \
                0000000000000000040000000000000000000000000000000000000000000000 "$MOUNT"; then
            log "Volume icon flag: $(xattr -px com.apple.FinderInfo "$MOUNT" | tr -d ' \n' | cut -c1-24)"
        fi
        sync
        for attempt in 1 2 3 4 5; do
            hdiutil detach "$MOUNT" -quiet && break
            sleep 2
            [ "$attempt" = 5 ] && hdiutil detach "$MOUNT" -force -quiet
        done
    fi
    hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
    rm -f "$RW_DMG"
    if [ "$SIGN_IDENTITY" != "-" ]; then
        codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
        if [ -n "${NOTARY_PROFILE:-}" ]; then
            # One submission covers the DMG and the app inside it; both get a stapled ticket,
            # so Gatekeeper accepts them offline too.
            log "Notarizing"
            xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" \
                ${NOTARY_KEYCHAIN:+--keychain "$NOTARY_KEYCHAIN"} --wait --timeout 30m
            xcrun stapler staple "$DMG"
            xcrun stapler staple "$APP"
            xcrun stapler validate "$DMG"
            spctl --assess --type execute --verbose=2 "$APP"
        fi
    fi
fi

ZIP="$DIST/SkyDock-$VERSION.zip"
log "Creating $(basename "$ZIP")"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

(cd "$DIST" && shasum -a 256 SkyDock-* > SHA256SUMS.txt && cat SHA256SUMS.txt)
log "Done: $APP"
