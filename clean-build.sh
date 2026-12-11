#!/usr/bin/env bash
# 清理工程构建产物
# 不删除：源码、.ko 缓存（exploit/ko/）、keystore、SETUP.md、PLAN.md

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$REPO_ROOT"

echo "== 清理构建产物 =="

# Gradle 构建输出
echo "  → manager/app/build/"
rm -rf manager/app/build/

echo "  → manager/build/"
rm -rf manager/build/

# CMake / NDK 构建缓存（路径含旧工作目录时必须删）
echo "  → manager/app/.cxx/"
rm -rf manager/app/.cxx/

# Rust 编译产物
echo "  → target/"
rm -rf target/

# 最终 APK 输出目录
echo "  → dist/"
rm -rf dist/

# ksud 编译时 stage 的 .ko 和 ksuinit（不删 exploit/ko/ 下的 dfroot-*.ko）
echo "  → userspace/ksud/bin/aarch64/"
rm -rf userspace/ksud/bin/aarch64/

# gradle.properties 里的 keystore 密码（build-apk-local.sh 写入的）
GRADLE_PROPS="manager/gradle.properties"
if grep -qE "^(KEYSTORE_FILE|KEYSTORE_PASSWORD|KEY_ALIAS|KEY_PASSWORD)=" "$GRADLE_PROPS" 2>/dev/null; then
    echo "  → 清理 $GRADLE_PROPS 中的 keystore 条目"
    # 保留其余配置，只删 keystore 相关行
    TMP=$(mktemp)
    grep -vE "^(KEYSTORE_FILE|KEYSTORE_PASSWORD|KEY_ALIAS|KEY_PASSWORD)=" "$GRADLE_PROPS" > "$TMP" || true
    mv "$TMP" "$GRADLE_PROPS"
fi

echo ""
echo "清理完成。保留内容："
echo "  exploit/ko/   — DirtyFrag dfroot-*.ko（来自 CI，重编代价高）"
echo "  kernelsu-lkm-cache/   — KernelSU .ko 缓存（项目外，不受影响）"
echo "  keys/kernelsu.jks     — 签名 keystore（项目外，不受影响）"
