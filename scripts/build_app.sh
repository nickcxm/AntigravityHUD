#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="AntigravityHUD"
BUILD_DIR="${PROJECT_ROOT}/.build/release"
APP_BUNDLE="${PROJECT_ROOT}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${PROJECT_ROOT}"

echo "🔨 Building ${APP_NAME} (release)..."
swift build -c release

BINARY_PATH="${BUILD_DIR}/${APP_NAME}"
if [[ ! -f "${BINARY_PATH}" ]]; then
    echo "❌ Binary not found at ${BINARY_PATH}"
    exit 1
fi

echo "📦 Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BINARY_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp "${PROJECT_ROOT}/Info.plist" "${CONTENTS_DIR}/Info.plist"

echo "🔏 Signing ${APP_BUNDLE}..."
SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/{print $2; exit}')"
if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "   Using certificate: ${SIGN_IDENTITY}"
    codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
else
    echo "   No Apple Development cert found, using ad-hoc signing (-)"
    codesign --force --deep --sign - "${APP_BUNDLE}"
fi

echo "✅ Done! App bundle created at: ${APP_BUNDLE}"
echo "   Run with: open \"${APP_BUNDLE}\""
