#!/bin/bash
set -e

# Configuration
APP_NAME="ContextScribe"
BUNDLE_ID="com.contextscribe.app"
BUILD_CONFIG="release"
ENTITLEMENTS_PATH="${APP_NAME}/${APP_NAME}.entitlements"

# Version resolution (single source of truth for the shipped bundle):
#   1. Explicit argument:  ./build.sh 0.2.0-alpha
#   2. VERSION env var (set by release.sh)
#   3. Latest git tag (v-prefix stripped)
#   4. Fallback for a dirty/untagged checkout
if [ -n "$1" ]; then
    VERSION="$1"
elif [ -z "${VERSION:-}" ]; then
    VERSION="$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')"
    VERSION="${VERSION:-0.0.0-dev}"
fi
# Monotonic build number from commit count so rebuilds of the same version differ.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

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
echo "  Building ${APP_NAME} v${VERSION} (build ${BUILD_NUMBER})"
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

# Step 4: Copy Info.plist and stamp the resolved version into it
echo "\n[4/6] Copying Info.plist..."
cp "${APP_NAME}/Info.plist" "${BUNDLE_PATH}/Contents/"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${BUNDLE_PATH}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "${BUNDLE_PATH}/Contents/Info.plist"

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

# Remove inherited extended attributes before signing/packaging.
# This avoids carrying provenance/MACL metadata into distributed archives.
xattr -cr "${BUNDLE_PATH}" 2>/dev/null || true

# Code sign
if [ "${SIGNING_IDENTITY}" = "-" ]; then
    ADHOC_ENTITLEMENTS_PATH="$(mktemp /tmp/contextscribe-adhoc-entitlements.XXXXXX)"

    echo "\n[SIGNING] Applying ad-hoc signature with compatibility entitlements..."
    echo "  ⚠ Ad-hoc signing: keychain and accessibility prompts will repeat each build."
    echo "  To fix: install an Apple Development certificate (Xcode → Settings → Accounts)"
    echo "  or set CODESIGN_IDENTITY to a persistent identity."

    # Restricted in unsigned/ad-hoc distribution; causes launch failures on target Macs.
    cp "${ENTITLEMENTS_PATH}" "${ADHOC_ENTITLEMENTS_PATH}"
    /usr/libexec/PlistBuddy -c "Delete :com.apple.developer.login-item" "${ADHOC_ENTITLEMENTS_PATH}" >/dev/null 2>&1 || true

    codesign --deep --force --entitlements "${ADHOC_ENTITLEMENTS_PATH}" --sign "-" "${BUNDLE_PATH}"
    rm -f "${ADHOC_ENTITLEMENTS_PATH}"
else
    echo "\n[SIGNING] Applying stable signature: ${SIGNING_IDENTITY}"
    codesign --deep --force --entitlements "${ENTITLEMENTS_PATH}" --sign "${SIGNING_IDENTITY}" "${BUNDLE_PATH}"
fi

# Success
echo "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  ✓ Build complete: ${BUNDLE_PATH}"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "\nTo run: open ${BUNDLE_PATH}"
echo "Or: ./${BUNDLE_PATH}/Contents/MacOS/${APP_NAME}"
echo ""
