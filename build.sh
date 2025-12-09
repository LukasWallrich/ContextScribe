#!/bin/bash
set -e

# Configuration
APP_NAME="ContextScribe"
BUNDLE_ID="com.contextscribe.app"
VERSION="0.1.0"
BUILD_CONFIG="release"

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

# Optional: Code sign (ad-hoc signature for local testing)
echo "\n[SIGNING] Applying ad-hoc signature..."
codesign --deep --force --sign - "${BUNDLE_PATH}"

# Success
echo "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  ✓ Build complete: ${BUNDLE_PATH}"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "\nTo run: open ${BUNDLE_PATH}"
echo "Or: ./${BUNDLE_PATH}/Contents/MacOS/${APP_NAME}"
echo ""
