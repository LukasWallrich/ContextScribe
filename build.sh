#!/bin/bash
set -e

# Configuration
APP_NAME="ContextScribe"
BUNDLE_ID="com.contextscribe.app"
VERSION="0.1.0"
BUILD_CONFIG="release"

# Signing identity resolution:
#   1. Explicit CODESIGN_IDENTITY env var wins
#   2. Otherwise, auto-detect any valid codesigning certificate for stable signing
#   3. Fall back to ad-hoc ("-") if nothing found
if [ -n "${CODESIGN_IDENTITY}" ]; then
    SIGNING_IDENTITY="${CODESIGN_IDENTITY}"
else
    AUTO_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -v "CSSMERR" \
        | head -1 \
        | sed 's/.*"\(.*\)"/\1/')
    if [ -n "${AUTO_IDENTITY}" ]; then
        SIGNING_IDENTITY="${AUTO_IDENTITY}"
    else
        SIGNING_IDENTITY="-"
    fi
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Building ${APP_NAME} v${VERSION}"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Step 1: Build with Swift Package Manager
echo "\n[1/6] Building release binary..."
swift build -c ${BUILD_CONFIG}

# Step 2: Create app bundle structure
echo "\n[2/6] Creating app bundle structure..."
BUNDLE_PATH="${APP_NAME}.app"
rm -rf "${BUNDLE_PATH}"

mkdir -p "${BUNDLE_PATH}/Contents/MacOS"
mkdir -p "${BUNDLE_PATH}/Contents/Resources"

# Step 3: Copy executable
echo "\n[3/6] Copying executable..."
cp ".build/${BUILD_CONFIG}/${APP_NAME}" "${BUNDLE_PATH}/Contents/MacOS/"
chmod +x "${BUNDLE_PATH}/Contents/MacOS/${APP_NAME}"

# Step 4: Copy Info.plist
echo "\n[4/6] Copying Info.plist..."
cp "${APP_NAME}/Info.plist" "${BUNDLE_PATH}/Contents/"

# Step 5: Copy resources (icon, etc.)
echo "\n[5/6] Copying resources..."
if [ -d "${APP_NAME}/Resources" ]; then
    if [ "$(ls -A ${APP_NAME}/Resources)" ]; then
        cp -R "${APP_NAME}/Resources/"* "${BUNDLE_PATH}/Contents/Resources/"
    fi
fi

# Step 6: Create PkgInfo
echo "\n[6/6] Creating PkgInfo..."
echo -n "APPL????" > "${BUNDLE_PATH}/Contents/PkgInfo"

# Code sign
if [ "${SIGNING_IDENTITY}" = "-" ]; then
    echo "\n[SIGNING] Applying ad-hoc signature..."
    echo "  ⚠ Ad-hoc signing: keychain and accessibility prompts will repeat each build."
    echo "  To fix: install an Apple Development certificate (Xcode → Settings → Accounts)"
    echo "  or set CODESIGN_IDENTITY to a persistent identity."
else
    echo "\n[SIGNING] Applying stable signature: ${SIGNING_IDENTITY}"
fi
codesign --deep --force --sign "${SIGNING_IDENTITY}" "${BUNDLE_PATH}"

# Success
echo "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  ✓ Build complete: ${BUNDLE_PATH}"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "\nTo run: open ${BUNDLE_PATH}"
echo "Or: ./${BUNDLE_PATH}/Contents/MacOS/${APP_NAME}"
echo ""
