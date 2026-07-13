#!/bin/bash
set -e

# Configuration
APP_NAME="ContextScribe"
VERSION="0.1.0"

# Parse optional version argument
if [ -n "$1" ]; then
    VERSION="$1"
fi

TAG="v${VERSION}"
ZIP_NAME="${APP_NAME}-${VERSION}.zip"

echo "Preparing release ${TAG}..."

# Build (pass the release version so the bundle's embedded version matches the tag)
echo "[1/3] Building..."
./build.sh "${VERSION}"

# Package
echo "[2/3] Creating ${ZIP_NAME}..."
rm -f "${ZIP_NAME}"
ditto -c -k --keepParent "${APP_NAME}.app" "${ZIP_NAME}"

# Create GitHub release
echo "[3/3] Creating GitHub release ${TAG}..."
gh release create "${TAG}" "${ZIP_NAME}" \
    --title "${APP_NAME} ${TAG}" \
    --notes "$(cat <<EOF
## Installation

1. Download \`${ZIP_NAME}\` below
2. Unzip and drag `ContextScribe.app` to your Applications folder
3. On first launch, macOS will warn about an unidentified developer:
   - **Right-click** (or Control-click) the app and choose **Open**
   - Click **Open** in the dialog
   - You only need to do this once

## Requirements

- macOS 14.0 (Sonoma) or later
EOF
)"

echo ""
echo "Release created: ${TAG}"
echo "URL: $(gh release view "${TAG}" --json url -q .url)"
