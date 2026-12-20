#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

CONFIG="${BUILD_CONFIG:-prod}"
BUNDLE_MODELS="${BUNDLE_MODELS:-0}"
APP_NAME="Margin"
APP_PATH="build/${APP_NAME}.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist 2>/dev/null || echo "0.1.0")
ARCH=$(uname -m)
DMG_NAME="${APP_NAME}-${VERSION}-${ARCH}.dmg"
DMG_FINAL="build/${DMG_NAME}"
DMG_TEMP="build/${APP_NAME}-temp.dmg"
STAGING="build/dmg-staging"
VOL_NAME="${APP_NAME}"

echo "==> 1/5 Building ${APP_NAME}.app (${CONFIG}, bundle_models=${BUNDLE_MODELS})..."
BUILD_CONFIG="$CONFIG" BUNDLE_MODELS="$BUNDLE_MODELS" ./build.sh

echo "==> 2/5 Rendering Retina DMG installer background..."
rm -rf "$STAGING" "$DMG_TEMP" "$DMG_FINAL"
mkdir -p "$STAGING/.background"

BG_SCRIPT="build/render_dmg_bg.swift"
cat <<'SWIFT' > "$BG_SCRIPT"
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let outPath = args[1]
let version = args.count > 2 ? args[2] : "0.1.0"
let lockupPath = args.count > 3 ? args[3] : "Assets/Brand/margin-lockup.png"

let logicalW: CGFloat = 660
let logicalH: CGFloat = 420
let scale: CGFloat = 2.0
let pixelW = Int(logicalW * scale)
let pixelH = Int(logicalH * scale)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pixelW,
    pixelsHigh: pixelH,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else { exit(1) }

rep.size = NSSize(width: logicalW, height: logicalH)

NSGraphicsContext.saveGraphicsState()
guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// Soft light editorial gradient background
let colors = [
    NSColor(calibratedRed: 0.988, green: 0.988, blue: 0.992, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.945, green: 0.949, blue: 0.961, alpha: 1).cgColor,
] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
cg.drawLinearGradient(
    grad,
    start: CGPoint(x: 0, y: logicalH),
    end: CGPoint(x: 0, y: 0),
    options: []
)

// Subtle radial wave micro-pills around the outer perimeter (matching Margin's launch intro)
let pillPalette: [NSColor] = [
    NSColor(calibratedRed: 0.43, green: 0.42, blue: 0.91, alpha: 1),
    NSColor(calibratedRed: 0.05, green: 0.52, blue: 0.95, alpha: 1),
    NSColor(calibratedRed: 0.81, green: 0.31, blue: 0.59, alpha: 1),
    NSColor(calibratedRed: 0.86, green: 0.33, blue: 0.31, alpha: 1),
    NSColor(calibratedRed: 0.83, green: 0.49, blue: 0.02, alpha: 1),
    NSColor(calibratedRed: 0.60, green: 0.35, blue: 0.88, alpha: 1),
    NSColor(calibratedRed: 0.10, green: 0.73, blue: 0.36, alpha: 1),
]
let center = CGPoint(x: logicalW * 0.5, y: logicalH * 0.5)
for ring in 0..<4 {
    let count = 20 + ring * 10
    let rx: CGFloat = 242 + CGFloat(ring) * 44
    let ry: CGFloat = 150 + CGFloat(ring) * 28
    for i in 0..<count {
        // Deterministic pseudo-random per particle for natural length, size & angle variation
        let seed = Double(ring * 97 + i * 31 + 13)
        let h1 = abs(sin(seed * 12.9898) * 43758.5453).truncatingRemainder(dividingBy: 1.0)
        let h2 = abs(sin(seed * 78.233) * 24634.6345).truncatingRemainder(dividingBy: 1.0)
        let h3 = abs(sin(seed * 45.164) * 19191.1919).truncatingRemainder(dividingBy: 1.0)

        let theta = (CGFloat(i) / CGFloat(count)) * .pi * 2 + CGFloat(ring) * 0.31 + CGFloat(h1 - 0.5) * 0.14
        let wave = sin(theta * 3.0 + CGFloat(ring) * 1.4)
        let radialJitter = CGFloat(h2 - 0.5) * 22.0
        let x = center.x + cos(theta) * (rx + wave * 14 + radialJitter)
        let y = center.y + sin(theta) * (ry + wave * 10 + radialJitter * 0.7)
        // Keep header, center cards, and bottom caption crisp and uncluttered
        if x > 80 && x < logicalW - 80 && y > 82 && y < logicalH - 96 { continue }
        if x > 185 && x < logicalW - 185 && y > logicalH - 108 { continue }
        if x > 170 && x < logicalW - 170 && y < 78 { continue }

        let sizeScale = CGFloat(0.45 + pow(h3, 1.4) * 1.35)
        let len: CGFloat = (5.0 + (wave + 1.0) * 4.5) * sizeScale
        let thick: CGFloat = 2.0 + CGFloat(h1) * 1.4
        let alpha: CGFloat = 0.14 + CGFloat(h2) * 0.32
        let color = pillPalette[(i + ring * 3) % pillPalette.count]
        cg.saveGState()
        cg.translateBy(x: x, y: y)
        cg.rotate(by: theta + CGFloat(h3 - 0.5) * 0.25)
        let rect = CGRect(x: -len / 2, y: -thick / 2, width: len, height: thick)
        let pillPath = CGPath(roundedRect: rect, cornerWidth: thick / 2, cornerHeight: thick / 2, transform: nil)
        cg.setFillColor(color.withAlphaComponent(alpha).cgColor)
        cg.addPath(pillPath)
        cg.fillPath()
        cg.restoreGState()
    }
}

// Top header: Margin brand lockup (mark + wordmark) + version subtitle
if let lockup = NSImage(contentsOfFile: lockupPath), lockup.size.height > 0 {
    let targetH: CGFloat = 38
    let targetW = targetH * (lockup.size.width / lockup.size.height)
    let rect = NSRect(x: (logicalW - targetW) / 2, y: logicalH - 66, width: targetW, height: targetH)
    lockup.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
} else {
    let titleAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 22, weight: .bold),
        .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.114, blue: 0.133, alpha: 1),
        .kern: -0.5,
    ]
    let titleStr = NSAttributedString(string: "Margin", attributes: titleAttr)
    let titleSize = titleStr.size()
    titleStr.draw(at: CGPoint(x: (logicalW - titleSize.width) / 2, y: logicalH - 64))
}

let verAttr: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
    .foregroundColor: NSColor(calibratedRed: 0.45, green: 0.46, blue: 0.50, alpha: 1),
]
let verStr = NSAttributedString(string: "Version \(version) Beta · Local Meeting Notebook", attributes: verAttr)
let verSize = verStr.size()
verStr.draw(at: CGPoint(x: (logicalW - verSize.width) / 2, y: logicalH - 86))

// Subtle soft landing cards behind both icon slots
// Note: Finder y=215 from top corresponds to CoreGraphics y = logicalH - 215 = 205
let iconCenterY: CGFloat = logicalH - 215
let leftX: CGFloat = 175
let rightX: CGFloat = 485

for cx in [leftX, rightX] {
    let cardRect = CGRect(x: cx - 78, y: iconCenterY - 82, width: 156, height: 164)
    let path = CGPath(roundedRect: cardRect, cornerWidth: 24, cornerHeight: 24, transform: nil)
    cg.saveGState()
    cg.setFillColor(NSColor(calibratedWhite: 1.0, alpha: 0.72).cgColor)
    cg.addPath(path)
    cg.fillPath()
    cg.setStrokeColor(NSColor(calibratedWhite: 0.0, alpha: 0.065).cgColor)
    cg.setLineWidth(1)
    cg.addPath(path)
    cg.strokePath()
    cg.restoreGState()
}

// Clean modern arrow centered between Margin.app and Applications
let arrowY: CGFloat = iconCenterY + 6
let arrowStartX: CGFloat = 286
let arrowEndX: CGFloat = 374
cg.saveGState()
cg.setStrokeColor(NSColor(calibratedRed: 0.11, green: 0.114, blue: 0.133, alpha: 0.28).cgColor)
cg.setLineWidth(2.4)
cg.setLineCap(.round)
cg.setLineJoin(.round)
cg.move(to: CGPoint(x: arrowStartX, y: arrowY))
cg.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
cg.move(to: CGPoint(x: arrowEndX - 10, y: arrowY + 9))
cg.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
cg.addLine(to: CGPoint(x: arrowEndX - 10, y: arrowY - 9))
cg.strokePath()
cg.restoreGState()

// Bottom instruction caption
let hintAttr: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
    .foregroundColor: NSColor(calibratedRed: 0.36, green: 0.37, blue: 0.41, alpha: 1),
]
let hintStr = NSAttributedString(string: "Drag Margin into Applications to install", attributes: hintAttr)
let hintSize = hintStr.size()
hintStr.draw(at: CGPoint(x: (logicalW - hintSize.width) / 2, y: 42))

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else { exit(1) }
try pngData.write(to: URL(fileURLWithPath: outPath))
SWIFT

sdk_flags=""
if [ "$(xcode-select -p 2>/dev/null || true)" = "/Library/Developer/CommandLineTools" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" ]; then
    sdk_flags="-sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
fi
mkdir -p build/module-cache
# shellcheck disable=SC2086
swift $sdk_flags -target arm64-apple-macos15.0 -module-cache-path build/module-cache "$BG_SCRIPT" "$STAGING/.background/background.png" "$VERSION" "Assets/Brand/margin-lockup.png"
rm -f "$BG_SCRIPT"

if command -v dmgbuild >/dev/null 2>&1; then
    echo "==> 3/5 Styling and compressing installer DMG via dmgbuild (headless-safe)..."
    DMG_SETTINGS="build/dmg_settings.py"
    cat <<PY > "$DMG_SETTINGS"
import os

format = "UDZO"
compression_level = 9
files = [os.path.abspath("${APP_PATH}")]
symlinks = {"Applications": "/Applications"}
icon_path = os.path.abspath("${APP_PATH}/Contents/Resources/AppIcon.icns")
if os.path.exists(icon_path):
    icon = icon_path
background = os.path.abspath("${STAGING}/.background/background.png")
window_rect = ((220, 140), (660, 420))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 104
text_size = 13
icon_locations = {
    "${APP_NAME}.app": (175, 215),
    "Applications": (485, 215),
}
PY
    rm -f "$DMG_FINAL"
    dmgbuild -s "$DMG_SETTINGS" "$VOL_NAME" "$DMG_FINAL"
    rm -rf "$STAGING" "$DMG_SETTINGS"
else
    echo "==> 3/5 Staging ${APP_NAME}.app and Applications shortcut..."
    cp -R "$APP_PATH" "$STAGING/${APP_NAME}.app"
    ln -s /Applications "$STAGING/Applications"
    if [ -f "$APP_PATH/Contents/Resources/AppIcon.icns" ]; then
        cp "$APP_PATH/Contents/Resources/AppIcon.icns" "$STAGING/.VolumeIcon.icns"
    fi

    # Calculate generous writable size (app size + 25% + 120 MB headroom for HFS+ catalog)
    size_kb=$(du -sk "$STAGING" | awk '{print $1}')
    size_mb=$(( (size_kb / 1024) + (size_kb / 4096) + 120 ))

    echo "==> 4/5 Creating and styling Finder installer window (${size_mb} MB temp DMG)..."
    hdiutil create -srcfolder "$STAGING" -volname "$VOL_NAME" -fs HFS+ \
        -fsargs "-c c=64,a=16,e=16" -format UDRW -size "${size_mb}m" "$DMG_TEMP" >/dev/null

    # Detach any stale volume from an interrupted previous run before mounting
    if [ -d "/Volumes/${VOL_NAME}" ]; then
        hdiutil detach "/Volumes/${VOL_NAME}" -force >/dev/null 2>&1 || true
    fi

    # Attach and style via Finder AppleScript
    device=$(hdiutil attach -readwrite -noverify -noautoopen "$DMG_TEMP" | awk '/Apple_HFS/ {print $1; exit}')
    mount_point="/Volumes/${VOL_NAME}"
    sleep 1

    # Enable custom volume icon if SetFile is available
    if command -v SetFile >/dev/null 2>&1 && [ -f "${mount_point}/.VolumeIcon.icns" ]; then
        SetFile -a C "$mount_point" 2>/dev/null || true
    fi

    if [ "${CI:-}" != "true" ]; then
    osascript <<APPLESCRIPT || echo "Note: Finder layout styling skipped."
tell application "Finder"
    tell disk "${VOL_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {220, 140, 880, 560}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 104
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.png"
        set position of item "${APP_NAME}.app" of container window to {175, 215}
        set position of item "Applications" of container window to {485, 215}
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT
    else
        echo "Headless CI detected: skipping Finder AppleScript layout."
    fi

    sync
    hdiutil detach "$device" >/dev/null

    echo "==> 5/5 Compressing final installer DMG..."
    hdiutil convert "$DMG_TEMP" -format UDZO -imagekey zlib-level=9 -o "$DMG_FINAL" >/dev/null
    rm -rf "$STAGING" "$DMG_TEMP"
fi

echo "Created installer DMG: ${DMG_FINAL}"
ls -lh "$DMG_FINAL"
