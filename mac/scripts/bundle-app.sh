#!/usr/bin/env bash
# Builds mac/build/CodeMap.app with the bundled codemap CLI binary, rendered AppIcon.icns,
# and public demo maps (never web/local-maps/). Ad-hoc signed by default, or signed with
# CODEMAP_SIGN_IDENTITY when set.
# Usage: scripts/bundle-app.sh            -> build/CodeMap.app
#        scripts/bundle-app.sh --install  -> also installs ~/Applications/CodeMap.app
#                                            and symlinks ~/.local/bin/codemap
set -euo pipefail

cd "$(dirname "$0")/.."

INSTALL=false
case "${1:-}" in
    "") ;;
    --install) INSTALL=true ;;
    -h|--help)
        sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "usage: scripts/bundle-app.sh [--install]" >&2
        exit 2
        ;;
esac

APP=build/CodeMap.app
ICON_SVG=assets/AppIcon.svg
DEMO_SRC=../web/public/demo
# Every size iconutil expects in an .iconset: 16–512 at 1x and 2x.
ICON_SIZES=(16 32 128 256 512)

command -v iconutil >/dev/null || {
    echo "error: iconutil not found (install Xcode Command Line Tools)" >&2
    exit 1
}
if ! command -v magick >/dev/null && ! command -v qlmanage >/dev/null; then
    echo "error: need ImageMagick (brew install imagemagick) or macOS qlmanage to render AppIcon.icns" >&2
    exit 1
fi
[[ -d "$DEMO_SRC" ]] || {
    echo "error: public demo maps directory not found at $DEMO_SRC" >&2
    exit 1
}

swift build -c release --product CodeMapApp
swift build -c release --product codemap
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN/CodeMapApp" "$APP/Contents/MacOS/CodeMapApp"
cp "$BIN/codemap" "$APP/Contents/MacOS/codemap"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>CodeMapApp</string>
    <key>CFBundleIdentifier</key><string>com.joellithgow.codemap</string>
    <key>CFBundleName</key><string>CodeMap</string>
    <key>CFBundleDisplayName</key><string>CodeMap</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>com.joellithgow.codemap</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>codemap</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Folder</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Render each size from the SVG. Prefers ImageMagick (`magick`) for crisp per-size vector renders;
# falls back to macOS built-in `qlmanage` + `sips` when ImageMagick is not installed.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
if command -v magick >/dev/null; then
    for size in "${ICON_SIZES[@]}"; do
        magick -background none "$ICON_SVG" -resize "${size}x${size}" -depth 8 "$ICONSET/icon_${size}x${size}.png"
        magick -background none "$ICON_SVG" -resize "$((size * 2))x$((size * 2))" -depth 8 "$ICONSET/icon_${size}x${size}@2x.png"
    done
else
    ICON_TMP="build/icon-tmp"
    rm -rf "$ICON_TMP"
    mkdir -p "$ICON_TMP"
    qlmanage -t -s 1024 -o "$ICON_TMP" "$ICON_SVG" >/dev/null 2>&1
    BASE_PNG="$ICON_TMP/$(basename "$ICON_SVG").png"
    [[ -f "$BASE_PNG" ]] || { echo "error: qlmanage failed to render $ICON_SVG" >&2; exit 1; }
    for size in "${ICON_SIZES[@]}"; do
        sips -z "$size" "$size" "$BASE_PNG" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
        sips -z "$((size * 2))" "$((size * 2))" "$BASE_PNG" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done
    rm -rf "$ICON_TMP"
fi
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# Bundle ONLY public demo maps from ../web/public/demo/ and this repo's public .codemap/guides/.
# NEVER copy ../web/local-maps/ — local scans hold full private repo source and must never ship.
cp -R "$DEMO_SRC" "$APP/Contents/Resources/DemoMaps"
if [[ -d "../.codemap/guides" ]]; then
    cp -R "../.codemap/guides" "$APP/Contents/Resources/DemoGuides"
fi

if [[ -n "${CODEMAP_SIGN_IDENTITY:-}" ]]; then
    SIGN=(--sign "$CODEMAP_SIGN_IDENTITY")
else
    SIGN=(--sign -)
fi

# Sign the embedded CLI binary first, then seal the outer app bundle.
codesign --force "${SIGN[@]}" "$APP/Contents/MacOS/codemap"
codesign --force "${SIGN[@]}" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"

if [[ "$INSTALL" == true ]]; then
    mkdir -p ~/Applications
    rm -rf ~/Applications/CodeMap.app
    cp -R "$APP" ~/Applications/CodeMap.app
    echo "Installed ~/Applications/CodeMap.app"

    mkdir -p ~/.local/bin
    ln -sf ~/Applications/CodeMap.app/Contents/MacOS/codemap ~/.local/bin/codemap
    echo "Linked ~/.local/bin/codemap -> ~/Applications/CodeMap.app/Contents/MacOS/codemap"
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) echo "note: add ~/.local/bin to PATH to run 'codemap' from any shell" ;;
    esac
fi
