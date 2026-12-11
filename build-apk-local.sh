#!/usr/bin/env bash
#
# Local Manager APK builder for the multi-vendor KernelSU fork.
#
# Reuses pre-built .ko files from a cache directory (populated once by CI),
# compiles ksud + ksuinit locally with the Android NDK toolchain, builds the
# Manager with Gradle, and repacks ksud into the APK as libksud.so.
#
# Preconditions
#   - rustup default stable (>= 1.91)
#   - rustup target add aarch64-linux-android
#   - Android SDK installed; export ANDROID_HOME
#   - Android NDK installed under $ANDROID_HOME/ndk/<version>
#   - JDK 21 (JetBrains or Temurin); export JAVA_HOME pointing at it
#   - keystore used for signing must match the keystore CI used to bake the
#     EXPECTED_HASH into the cached .ko files
#
# Example
#   ./build-apk-local.sh \
#       --ko-cache ~/kernelsu-lkm-cache \
#       --keystore ~/keys/kernelsu.jks \
#       --keystore-pass mypass123 \
#       --key-alias ksu-key --key-pass mypass123

set -euo pipefail

# ------------------------------------------------------------- arg parsing ---

usage() {
    cat <<'USAGE'
Usage: build-apk-local.sh [options]

Required
  --ko-cache <dir>       Directory holding *_kernelsu.ko files from a CI build
  --keystore <path>      JKS keystore used to sign Manager APK
  --keystore-pass <pw>   Keystore password
  --key-alias <alias>    Key alias inside the keystore
  --key-pass <pw>        Key password

Optional
  --ndk <version>        NDK version dir under $ANDROID_HOME/ndk (default: auto-pick latest)
  --out <dir>            Output directory (default: dist/)
  --skip-rust            Skip rebuilding ksud/ksuinit (reuse last build)
  --skip-ko              Skip copying .ko from cache (assume already in place)
  -h | --help            Show this help
USAGE
}

KO_CACHE=""
KEYSTORE=""
KEYSTORE_PASS=""
KEY_ALIAS=""
KEY_PASS=""
NDK_VERSION=""
OUT_DIR="dist"
SKIP_RUST=0
SKIP_KO=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ko-cache)      KO_CACHE="$2"; shift 2 ;;
        --keystore)      KEYSTORE="$2"; shift 2 ;;
        --keystore-pass) KEYSTORE_PASS="$2"; shift 2 ;;
        --key-alias)     KEY_ALIAS="$2"; shift 2 ;;
        --key-pass)      KEY_PASS="$2"; shift 2 ;;
        --ndk)           NDK_VERSION="$2"; shift 2 ;;
        --out)           OUT_DIR="$2"; shift 2 ;;
        --skip-rust)     SKIP_RUST=1; shift ;;
        --skip-ko)       SKIP_KO=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *) echo "Unknown option: $1"; usage; exit 1 ;;
    esac
done

for v in KO_CACHE KEYSTORE KEYSTORE_PASS KEY_ALIAS KEY_PASS; do
    if [[ -z "${!v}" ]]; then
        echo "Missing required --$(echo "$v" | tr 'A-Z_' 'a-z-')"
        usage
        exit 1
    fi
done

# -------------------------------------------------------------- env setup ---

REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$REPO_ROOT"

if [[ -z "${ANDROID_HOME:-}" ]]; then
    ANDROID_HOME="$HOME/Library/Android/sdk"
fi
export ANDROID_HOME

if [[ -z "$NDK_VERSION" ]]; then
    NDK_VERSION="$(ls "$ANDROID_HOME/ndk" | grep -E '^[0-9]+\.[0-9]+' | sort -V | tail -1)"
fi
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$NDK_VERSION"
if [[ ! -d "$ANDROID_NDK_HOME" ]]; then
    echo "NDK not found at $ANDROID_NDK_HOME"
    exit 1
fi

HOST_OS="darwin-x86_64"
if [[ "$(uname)" == "Linux" ]]; then HOST_OS="linux-x86_64"; fi
LLVM_PATH="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_OS"
LLVM_BIN="$LLVM_PATH/bin"
CLANG_PATH="$LLVM_BIN/aarch64-linux-android26-clang"

if [[ ! -x "$CLANG_PATH" ]]; then
    echo "NDK clang not found at $CLANG_PATH"
    exit 1
fi

export CC_aarch64_linux_android="$CLANG_PATH"
export CXX_aarch64_linux_android="${CLANG_PATH}++"
export AR_aarch64_linux_android="$LLVM_BIN/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CLANG_PATH"
export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--sysroot=$LLVM_PATH/sysroot -I$LLVM_PATH/sysroot/usr/include/aarch64-linux-android"

if [[ -z "${JAVA_HOME:-}" ]]; then
    if [[ -d "$HOME/Library/Java/JavaVirtualMachines/jbr-21.0.7/Contents/Home" ]]; then
        export JAVA_HOME="$HOME/Library/Java/JavaVirtualMachines/jbr-21.0.7/Contents/Home"
    else
        export JAVA_HOME="$(/usr/libexec/java_home -v 21 2>/dev/null || true)"
    fi
fi
if [[ -z "${JAVA_HOME:-}" || ! -d "$JAVA_HOME" ]]; then
    echo "Need JDK 21 (set JAVA_HOME)"
    exit 1
fi
export PATH="$JAVA_HOME/bin:$PATH"

echo "== Env =="
echo "  ANDROID_HOME     = $ANDROID_HOME"
echo "  ANDROID_NDK_HOME = $ANDROID_NDK_HOME"
echo "  JAVA_HOME        = $JAVA_HOME"
echo "  REPO_ROOT        = $REPO_ROOT"

# ------------------------------------------------------- copy cached .ko ---

KSUD_BIN_DIR="userspace/ksud/bin/aarch64"
mkdir -p "$KSUD_BIN_DIR"

if [[ "$SKIP_KO" -eq 0 ]]; then
    echo "== Copying .ko from cache =="
    rm -f "$KSUD_BIN_DIR"/*_kernelsu.ko
    found=0
    for f in "$KO_CACHE"/*_kernelsu.ko; do
        [[ -f "$f" ]] || continue
        cp -v "$f" "$KSUD_BIN_DIR/"
        found=$((found + 1))
    done
    if [[ "$found" -eq 0 ]]; then
        echo "WARNING: no .ko files found under $KO_CACHE"
        echo "         Manager APK will have no embedded LKMs."
    else
        echo "  $found .ko files staged"
    fi
fi

# --------------------------------------------------------- build ksuinit ---

if [[ "$SKIP_RUST" -eq 0 ]]; then
    echo "== Building ksuinit =="
    BUILTINS="$($CLANG_PATH --print-resource-dir)/lib/linux/libclang_rt.builtins-aarch64-android.a"
    if [[ ! -f "$BUILTINS" ]]; then
        echo "clang builtins not found: $BUILTINS"
        exit 1
    fi
    RUSTFLAGS_KSUINIT="-C target-feature=+crt-static -C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wno-unused-command-line-argument -C link-arg=$BUILTINS"
    env RUSTFLAGS="$RUSTFLAGS_KSUINIT" \
        cargo +stable build --package ksuinit --target aarch64-linux-android --release
    cp target/aarch64-linux-android/release/ksuinit "$KSUD_BIN_DIR/"
fi

# ------------------------------------------------------------ build ksud ---

if [[ "$SKIP_RUST" -eq 0 ]]; then
    echo "== Building ksud (embeds .ko + ksuinit) =="
    env -u RUSTFLAGS \
        cargo +stable build --target aarch64-linux-android --release \
            --manifest-path userspace/ksud/Cargo.toml
fi

KSUD_BIN="target/aarch64-linux-android/release/ksud"
if [[ ! -x "$KSUD_BIN" ]]; then
    echo "ksud binary not found: $KSUD_BIN"
    exit 1
fi
echo "  ksud: $(ls -lh "$KSUD_BIN" | awk '{print $5}')"

# --------------------------------------------- write Manager gradle props ---

GRADLE_PROPS="manager/gradle.properties"
echo "== Updating $GRADLE_PROPS with keystore info =="
{
    if [[ -f "$GRADLE_PROPS" ]]; then
        grep -v -E '^(KEYSTORE_FILE|KEYSTORE_PASSWORD|KEY_ALIAS|KEY_PASSWORD)=' "$GRADLE_PROPS" || true
    fi
    echo "KEYSTORE_FILE=$KEYSTORE"
    echo "KEYSTORE_PASSWORD=$KEYSTORE_PASS"
    echo "KEY_ALIAS=$KEY_ALIAS"
    echo "KEY_PASSWORD=$KEY_PASS"
} > "$GRADLE_PROPS.tmp"
mv "$GRADLE_PROPS.tmp" "$GRADLE_PROPS"

# ------------------------------------------------------- build Manager ---

echo "== Building Manager with Gradle =="
(cd manager && ./gradlew clean assembleRelease --no-daemon)

MANAGER_APK="$(ls manager/app/build/outputs/apk/release/*.apk | head -n 1)"
if [[ -z "$MANAGER_APK" || ! -f "$MANAGER_APK" ]]; then
    echo "Manager APK build failed"
    exit 1
fi
echo "  Manager APK: $MANAGER_APK"

# --------------------------------------------------------- repack APK ---

echo "== Repacking APK with ksud as libksud.so =="
mkdir -p "$OUT_DIR"
python3 repack_apk.py repack \
    -b release \
    -t release \
    -a arm64-v8a \
    -K "$KEYSTORE" \
    -A "$KEY_ALIAS" \
    -P "$KEYSTORE_PASS" \
    -S "$KEY_PASS" \
    -o "$OUT_DIR" \
    --strip

FINAL_APK="$(ls -t "$OUT_DIR"/*.apk | head -n 1)"
echo ""
echo "======================================="
echo "Done."
echo "APK:  $FINAL_APK"
echo "Size: $(ls -lh "$FINAL_APK" | awk '{print $5}')"
echo "Verify:"
APKSIGNER="$(ls "$ANDROID_HOME"/build-tools/*/apksigner 2>/dev/null | tail -1)"
if [[ -n "$APKSIGNER" ]]; then
    "$APKSIGNER" verify --verbose "$FINAL_APK" 2>&1 | head -6
fi
echo ""
echo "Install:  adb install -r \"$FINAL_APK\""
