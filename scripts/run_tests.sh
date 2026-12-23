#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

tsan="${TSAN:-0}"
swift_version="${SWIFT_VERSION_OVERRIDE:-6}"
extra_swift_flags="${EXTRA_SWIFT_FLAGS:-}"

if [ "$tsan" = "1" ]; then
    out_bin="build/tests/MarginTests-tsan"
    module_cache_dir="build/tests/module-cache-tsan"
else
    out_bin="build/tests/MarginTests"
    module_cache_dir="build/tests/module-cache"
fi

mkdir -p "build/tests" "$module_cache_dir"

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

# Pick the matching CommandLineTools SDK when CLT is active
sdk_path=""
if [ "$(xcode-select -p 2>/dev/null || true)" = "/Library/Developer/CommandLineTools" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" ]; then
    sdk_path="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
fi

# Collect app sources (excluding @main MarginApp.swift) and all test sources
source_files=$(find Sources -type f -name '*.swift' ! -path 'Sources/App/MarginApp.swift' | sort)
test_files=$(find Tests -type f -name '*.swift' | sort)

if [ -z "$test_files" ]; then
    echo "Error: No Swift test files found under Tests/." >&2
    exit 1
fi

set --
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
set -- "$@" -F "$sparkle_dir" -framework Sparkle -Xlinker -rpath -Xlinker "$sparkle_dir"
set -- "$@" \
    -Xlinker -rpath -Xlinker "$whisper_lib_dir"
if [ "$ggml_lib_dir" != "$whisper_lib_dir" ]; then
    set -- "$@" -Xlinker -rpath -Xlinker "$ggml_lib_dir"
fi
if [ -d "$ggml_prefix/libexec" ] && [ "$ggml_prefix/libexec" != "$ggml_lib_dir" ] && [ "$ggml_prefix/libexec" != "$whisper_lib_dir" ]; then
    set -- "$@" -Xlinker -rpath -Xlinker "$ggml_prefix/libexec"
fi
set -- "$@" \
    -swift-version "$swift_version" \
    -parse-as-library \
    -target "arm64-apple-macos15.0" \
    -module-cache-path "$module_cache_dir"

if [ "$tsan" = "1" ]; then
    set -- "$@" -sanitize=thread
fi
if [ -n "$extra_swift_flags" ]; then
    # shellcheck disable=SC2086
    set -- "$@" $extra_swift_flags
fi

# shellcheck disable=SC2086
swiftc "$@" $source_files $test_files -o "$out_bin"
codesign --force --sign - "$out_bin" >/dev/null

exec "./$out_bin" "$@"
