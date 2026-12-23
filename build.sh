#!/bin/sh
set -eu
cd "$(dirname "$0")"

config="${BUILD_CONFIG:-dev}"
app="build/Margin.app"
frameworks_dir="$app/Contents/Frameworks"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$frameworks_dir" build/module-cache

brew_prefix=$(brew --prefix 2>/dev/null || ([ -d /opt/homebrew ] && echo "/opt/homebrew") || echo "/usr/local")

resolve_dir() {
    (cd "$1" 2>/dev/null && pwd) || true
}

has_lib_matching() {
    dir="$1"
    pat="$2"
    [ -d "$dir" ] || return 1
    for f in "$dir"/$pat; do
        if [ -e "$f" ]; then
            return 0
        fi
    done
    return 1
}

# Resolve whisper.cpp prefix (explicit WHISPER_PREFIX -> pkg-config -> Homebrew -> local build/whisper)
whisper_prefix=""
if [ -n "${WHISPER_PREFIX:-}" ]; then
    whisper_prefix=$(resolve_dir "$WHISPER_PREFIX")
    if [ -z "$whisper_prefix" ] || [ ! -f "$whisper_prefix/include/whisper.h" ]; then
        echo "Error: WHISPER_PREFIX='${WHISPER_PREFIX}' does not contain include/whisper.h." >&2
        exit 1
    fi
else
    pkg_whisper=""
    if command -v pkg-config >/dev/null 2>&1; then
        pkg_whisper=$(pkg-config --variable=prefix whisper 2>/dev/null || true)
    fi
    for candidate in \
        "$pkg_whisper" \
        "$brew_prefix/opt/whisper-cpp" \
        "$brew_prefix/opt/whisper.cpp" \
        "./build/whisper" \
        "../PersonAI-prev/build/whisper"
    do
        [ -n "$candidate" ] || continue
        if [ -f "$candidate/include/whisper.h" ]; then
            whisper_prefix=$(resolve_dir "$candidate")
            if [ -n "$whisper_prefix" ]; then
                break
            fi
        fi
    done
fi

if [ -z "$whisper_prefix" ]; then
    cat >&2 <<EOF
Error: Could not find whisper.h in any supported location.
Checked:
  - \$WHISPER_PREFIX (if set)
  - pkg-config --variable=prefix whisper
  - $brew_prefix/opt/whisper-cpp/include/whisper.h
  - $brew_prefix/opt/whisper.cpp/include/whisper.h
  - ./build/whisper/include/whisper.h
  - ../PersonAI-prev/build/whisper/include/whisper.h

Install whisper.cpp with 'brew install whisper-cpp' or set WHISPER_PREFIX=/path/to/whisper.
EOF
    exit 1
fi

whisper_inc_dir="$whisper_prefix/include"
whisper_lib_dir=""
for dir in "$whisper_prefix/lib" "$whisper_prefix/lib64" "$whisper_prefix/libexec/lib"; do
    if has_lib_matching "$dir" "libwhisper*"; then
        whisper_lib_dir="$dir"
        break
    fi
done
if [ -z "$whisper_lib_dir" ]; then
    echo "Error: Found whisper.h in '$whisper_inc_dir', but no libwhisper library under '$whisper_prefix'." >&2
    exit 1
fi

# Resolve ggml prefix (explicit GGML_PREFIX -> alongside whisper.h -> pkg-config -> Homebrew opt/ggml)
ggml_prefix=""
if [ -n "${GGML_PREFIX:-}" ]; then
    ggml_prefix=$(resolve_dir "$GGML_PREFIX")
    if [ -z "$ggml_prefix" ] || [ ! -f "$ggml_prefix/include/ggml.h" ]; then
        echo "Error: GGML_PREFIX='${GGML_PREFIX}' does not contain include/ggml.h." >&2
        exit 1
    fi
else
    pkg_ggml=""
    if command -v pkg-config >/dev/null 2>&1; then
        pkg_ggml=$(pkg-config --variable=prefix ggml 2>/dev/null || true)
    fi
    for candidate in \
        "$whisper_prefix" \
        "$whisper_prefix/libexec" \
        "$pkg_ggml" \
        "$brew_prefix/opt/ggml" \
        "./build/ggml" \
        "../PersonAI-prev/build/ggml"
    do
        [ -n "$candidate" ] || continue
        if [ -f "$candidate/include/ggml.h" ]; then
            ggml_prefix=$(resolve_dir "$candidate")
            if [ -n "$ggml_prefix" ]; then
                break
            fi
        fi
    done
fi

if [ -z "$ggml_prefix" ]; then
    echo "Error: Could not find ggml.h (checked '$whisper_prefix/include', '$brew_prefix/opt/ggml/include', and \$GGML_PREFIX)." >&2
    exit 1
fi

ggml_inc_dir="$ggml_prefix/include"
ggml_lib_dir=""
for dir in "$ggml_prefix/lib" "$ggml_prefix/lib64" "$whisper_prefix/lib" "$whisper_prefix/libexec/lib"; do
    if has_lib_matching "$dir" "libggml*"; then
        ggml_lib_dir="$dir"
        break
    fi
done
if [ -z "$ggml_lib_dir" ]; then
    echo "Error: Found ggml.h in '$ggml_inc_dir', but no libggml library under '$ggml_prefix'." >&2
    exit 1
fi

# Resolve Sparkle 2 framework (cached under build/sparkle/ or explicit SPARKLE_DIR)
sparkle_dir="${SPARKLE_DIR:-build/sparkle}"
if [ ! -d "$sparkle_dir/Sparkle.framework" ]; then
    SPARKLE_DIR="$sparkle_dir" ./scripts/fetch_sparkle.sh
fi
sparkle_dir=$(resolve_dir "$sparkle_dir")

# Pick the matching CommandLineTools SDK when CLT is active (avoids mismatches if a newer beta SDK is also installed)
sdk_path=""
if [ "$(xcode-select -p 2>/dev/null || true)" = "/Library/Developer/CommandLineTools" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" ]; then
    sdk_path="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
fi

opt_flag=""
if [ "$config" = "prod" ] || [ "$config" = "release" ]; then
    opt_flag="-O"
fi

extra_swift_flags="${EXTRA_SWIFT_FLAGS:-}"

# Collect all Swift sources across the MVVM directory tree
swift_files=$(find Sources -type f -name '*.swift' | sort)

set --
if [ -n "$opt_flag" ]; then
    set -- "$@" "$opt_flag"
fi
if [ -n "$sdk_path" ]; then
    set -- "$@" -sdk "$sdk_path"
fi
set -- "$@" \
    -import-objc-header Sources/Bridging/WhisperBridge.h \
    -I "$whisper_inc_dir"
if [ "$ggml_inc_dir" != "$whisper_inc_dir" ]; then
    set -- "$@" -I "$ggml_inc_dir"
fi
set -- "$@" -L "$whisper_lib_dir"
if [ "$ggml_lib_dir" != "$whisper_lib_dir" ]; then
    set -- "$@" -L "$ggml_lib_dir"
fi
set -- "$@" -lwhisper -lggml
if [ -e "$ggml_lib_dir/libggml-base.dylib" ] || [ -e "$ggml_lib_dir/libggml-base.a" ]; then
    set -- "$@" -lggml-base
fi
set -- "$@" -F "$sparkle_dir" -framework Sparkle
set -- "$@" \
    -Xlinker -headerpad_max_install_names \
    -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
    -Xlinker -rpath -Xlinker "$whisper_lib_dir"
if [ "$ggml_lib_dir" != "$whisper_lib_dir" ]; then
    set -- "$@" -Xlinker -rpath -Xlinker "$ggml_lib_dir"
fi
if [ "$config" = "prod" ] || [ "$config" = "release" ]; then
    deploy_target="arm64-apple-macos15.0"
else
    macos_major=$(sw_vers -productVersion | cut -d. -f1)
    deploy_target="arm64-apple-macos${macos_major}.0"
fi
set -- "$@" \
    -swift-version 6 \
    -parse-as-library \
    -target "$deploy_target" \
    -module-cache-path build/module-cache
if [ -n "$extra_swift_flags" ]; then
    # shellcheck disable=SC2086
    set -- "$@" $extra_swift_flags
fi

# shellcheck disable=SC2086
swiftc "$@" $swift_files -o "$app/Contents/MacOS/Margin"

# Bundle libwhisper*.dylib and libggml*.dylib (plus any dynamic ggml backend modules) into
# Contents/Frameworks so Margin.app and release .dmg archives run standalone without Homebrew.
rm -rf "$frameworks_dir"
mkdir -p "$frameworks_dir"

bundle_dylibs_from() {
    src_dir="$1"
    pattern="$2"
    [ -d "$src_dir" ] || return 0
    for src in "$src_dir"/$pattern; do
        [ -e "$src" ] || [ -L "$src" ] || continue
        base=$(basename "$src")
        if [ -L "$src" ]; then
            target=$(readlink "$src" || true)
            case "$target" in
                ""|*/*)
                    if [ -f "$src" ]; then
                        cp -fL "$src" "$frameworks_dir/$base"
                        chmod u+w "$frameworks_dir/$base"
                    fi
                    ;;
                libwhisper*.dylib|libggml*.dylib|libggml*.so)
                    if [ -e "$src_dir/$target" ]; then
                        ln -sf "$target" "$frameworks_dir/$base"
                    elif [ -f "$src" ]; then
                        cp -fL "$src" "$frameworks_dir/$base"
                        chmod u+w "$frameworks_dir/$base"
                    fi
                    ;;
                *)
                    if [ -f "$src" ]; then
                        cp -fL "$src" "$frameworks_dir/$base"
                        chmod u+w "$frameworks_dir/$base"
                    fi
                    ;;
            esac
        elif [ -f "$src" ]; then
            cp -f "$src" "$frameworks_dir/$base"
            chmod u+w "$frameworks_dir/$base"
        fi
    done
}

bundle_dylibs_from "$whisper_lib_dir" "libwhisper*.dylib"
bundle_dylibs_from "$ggml_lib_dir" "libggml*.dylib"
if [ -d "$ggml_prefix/libexec" ]; then
    bundle_dylibs_from "$ggml_prefix/libexec" "libggml*.dylib"
    bundle_dylibs_from "$ggml_prefix/libexec" "libggml*.so"
fi

run_install_name_tool() {
    err=$(install_name_tool "$@" 2>&1) || {
        echo "$err" >&2
        return 1
    }
}

rewrite_and_bundle_deps() {
    bin="$1"
    deps=$(otool -L "$bin" | sed -n '2,$s/^[[:space:]]*\(.*\) (compatibility version .*$/\1/p')
    [ -n "$deps" ] || return 0
    while IFS= read -r dep; do
        [ -n "$dep" ] || continue
        case "$dep" in
            /System/Library/*|/usr/lib/*|@rpath/*|@executable_path/*|@loader_path/*)
                continue
                ;;
            /*)
                dep_base=$(basename "$dep")
                if [ ! -e "$frameworks_dir/$dep_base" ]; then
                    if [ -f "$dep" ]; then
                        cp -fL "$dep" "$frameworks_dir/$dep_base"
                        chmod u+w "$frameworks_dir/$dep_base"
                        copied_new=1
                    else
                        echo "Warning: Referenced non-system library '$dep' not found on disk." >&2
                        continue
                    fi
                fi
                run_install_name_tool -change "$dep" "@rpath/$dep_base" "$bin"
                ;;
        esac
    done <<EOF
$deps
EOF
}

# Fixed-point loop: copy & rewrite all transitive non-system dylibs (e.g. libomp.dylib)
# so Hardened Runtime Library Validation never encounters a different-Team-ID Homebrew library.
while :; do
    copied_new=0
    for dylib in "$frameworks_dir"/*; do
        if [ -f "$dylib" ] && [ ! -L "$dylib" ]; then
            case "$dylib" in
                *.dylib)
                    current_id=$(otool -D "$dylib" | sed -n '2p')
                    case "$current_id" in
                        @rpath/*) ;;
                        *) run_install_name_tool -id "@rpath/$(basename "$dylib")" "$dylib" ;;
                    esac
                    ;;
            esac
            rewrite_and_bundle_deps "$dylib"
        fi
    done
    rewrite_and_bundle_deps "$app/Contents/MacOS/Margin"
    [ "$copied_new" -eq 0 ] && break
done

# Embed Sparkle.framework (preserving symlinks & nested XPC/Updater bundles)
cp -R "$sparkle_dir/Sparkle.framework" "$frameworks_dir/Sparkle.framework"

# Model bundling:
# - BUNDLE_MODELS=auto (default): in dev builds, APFS-clone any local build/models/ggml-*.bin if present
#   (zero-cost copy, no error if absent — first-run Setup Wizard downloads into Application Support).
# - BUNDLE_MODELS=1: require and bundle build/models/ggml-*.bin (offline DMG).
# - BUNDLE_MODELS=0: strip bundled models for lean GitHub-release DMG.
bundle_models="${BUNDLE_MODELS:-auto}"
if [ "$bundle_models" = "auto" ]; then
    if [ "$config" = "dev" ] && has_lib_matching "build/models" "ggml-*.bin"; then
        bundle_models="1"
    else
        bundle_models="0"
    fi
fi

if [ "$bundle_models" = "1" ]; then
    copied_any_model=0
    for m in build/models/ggml-*.bin; do
        [ -s "$m" ] || continue
        m_base=$(basename "$m")
        if [ "$m" -nt "$app/Contents/Resources/$m_base" ]; then
            cp -c "$m" "$app/Contents/Resources/$m_base" 2>/dev/null || cp "$m" "$app/Contents/Resources/$m_base"
        fi
        copied_any_model=1
    done
    if [ "$copied_any_model" -eq 0 ]; then
        echo "Download Whisper weights using the setup instructions in README.md or via Margin's Setup Wizard." >&2
        exit 1
    fi
else
    rm -f "$app/Contents/Resources/"ggml-*.bin
fi

# App Icon: Blue blueprint icon for local/open-source dev builds, white icon for prod/release builds
if [ "$config" = "prod" ] || [ "$config" = "release" ]; then
    icon_src="Assets/AppIcon/Prod/AppIcon.icns"
else
    icon_src="Assets/AppIcon/Dev/AppIcon-Dev.icns"
fi
if [ -f "$icon_src" ]; then
    cp "$icon_src" "$app/Contents/Resources/AppIcon.icns"
fi

if [ -d Assets/MenuBar ]; then
    cp Assets/MenuBar/menubar-icon*.png "$app/Contents/Resources/" 2>/dev/null || true
fi
if [ -d Assets/Brand ]; then
    cp Assets/Brand/*.png "$app/Contents/Resources/" 2>/dev/null || true
fi
if [ -d Assets/LangIcons ]; then
    cp Assets/LangIcons/lang-*.png "$app/Contents/Resources/" 2>/dev/null || true
fi

cp PrivacyInfo.xcprivacy "$app/Contents/Resources/PrivacyInfo.xcprivacy"
cp Info.plist "$app/Contents/Info.plist"
if [ -n "${APP_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION}" "$app/Contents/Info.plist"
fi
if [ -n "${APP_BUILD_NUMBER:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${APP_BUILD_NUMBER}" "$app/Contents/Info.plist"
fi
touch "$app"

sign_sparkle_framework() {
    mode="$1"
    id="$2"
    sparkle_fw="$frameworks_dir/Sparkle.framework"
    sparkle_ver="$sparkle_fw/Versions/B"
    [ -d "$sparkle_ver" ] || return 0
    if [ "$mode" = "runtime" ]; then
        for xpc in "$sparkle_ver/XPCServices/Downloader.xpc" "$sparkle_ver/XPCServices/Installer.xpc"; do
            [ -d "$xpc" ] && codesign --force --timestamp --options runtime --sign "$id" "$xpc"
        done
        [ -d "$sparkle_ver/Updater.app" ] && codesign --force --timestamp --options runtime --sign "$id" "$sparkle_ver/Updater.app"
        [ -f "$sparkle_ver/Autoupdate" ] && codesign --force --timestamp --options runtime --sign "$id" "$sparkle_ver/Autoupdate"
        codesign --force --timestamp --options runtime --sign "$id" "$sparkle_fw"
    else
        for xpc in "$sparkle_ver/XPCServices/Downloader.xpc" "$sparkle_ver/XPCServices/Installer.xpc"; do
            [ -d "$xpc" ] && codesign --force --sign - "$xpc"
        done
        [ -d "$sparkle_ver/Updater.app" ] && codesign --force --sign - "$sparkle_ver/Updater.app"
        [ -f "$sparkle_ver/Autoupdate" ] && codesign --force --sign - "$sparkle_ver/Autoupdate"
        codesign --force --sign - "$sparkle_fw"
    fi
}

# Use a stable signing identity if available (prevents macOS TCC from invalidating
# permissions on every rebuild); otherwise fall back to ad-hoc signing.
sign_id="${SIGN_IDENTITY:-}"
if [ -z "$sign_id" ]; then
    sign_id=$(security find-identity -v -p codesigning 2>/dev/null | sed -E -n 's/.*"(Developer ID Application:[^"]*|Apple Development:[^"]*|Margin Dev)".*/\1/p' | head -n 1 || true)
fi
if [ -n "$sign_id" ] && [ "$sign_id" != "-" ]; then
    sign_sparkle_framework "runtime" "$sign_id"
    for dylib in "$frameworks_dir"/*; do
        if [ -f "$dylib" ] && [ ! -L "$dylib" ]; then
            codesign --force --timestamp --options runtime --sign "$sign_id" "$dylib"
        fi
    done
    codesign --force --timestamp --options runtime --entitlements Margin.entitlements --sign "$sign_id" "$app"
    echo "Built $app [$config] and signed with '$sign_id' (Hardened Runtime)."
else
    sign_sparkle_framework "adhoc" "-"
    for dylib in "$frameworks_dir"/*; do
        if [ -f "$dylib" ] && [ ! -L "$dylib" ]; then
            codesign --force --sign - "$dylib"
        fi
    done
    codesign --force --entitlements Margin.entitlements --sign - "$app"
    echo "Built $app [$config] (ad-hoc signed)."
    echo "Note: Ad-hoc signing changes the binary signature on each rebuild, which can cause macOS"
    echo "      System Audio Recording (TCC) to deliver silence until re-toggled or reset via 'make reset'."
    echo "      Create a self-signed 'Margin Dev' code-signing certificate in Keychain Access for persistent permissions."
fi
