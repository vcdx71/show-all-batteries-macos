#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="ShowAllBatteries"
DISPLAY_NAME="Show All Batteries"
BUNDLE_ID="com.vcdx71.ShowAllBatteries"
VERSION="${VERSION:-2.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
BUILD_DIR="${REPO_ROOT}/dist"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
INSTALL_TO_APPLICATIONS="${INSTALL_TO_APPLICATIONS:-0}"
UNIVERSAL="${UNIVERSAL:-0}"
PACKAGE_RELEASE="${PACKAGE_RELEASE:-0}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
SIGN_CN="${SIGN_CN:-}"
DEFAULT_SIGN_CN=""
if [[ -f "${REPO_ROOT}/.signing.local" ]]; then
  # Optional gitignored file to pin a persistent local Apple Development cert
  # so macOS TCC Input Monitoring & Bluetooth grants survive rebuilds.
  # shellcheck disable=SC1091
  source "${REPO_ROOT}/.signing.local"
fi
SIGN_CN="${SIGN_CN:-${DEFAULT_SIGN_CN}}"

cd "${REPO_ROOT}"

BUILD_ARGS=(-c release --product "${APP_NAME}")
ARCH_LABEL="$(uname -m)"
if [[ "${UNIVERSAL}" == "1" ]]; then
  BUILD_ARGS+=(--arch arm64 --arch x86_64)
  ARCH_LABEL="universal"
fi

echo "==> Building ${APP_NAME} v${VERSION} (${ARCH_LABEL})..."
swift build "${BUILD_ARGS[@]}"

SHOW_BIN_ARGS=(-c release --show-bin-path)
if [[ "${UNIVERSAL}" == "1" ]]; then
  SHOW_BIN_ARGS+=(--arch arm64 --arch x86_64)
fi
BIN_DIR="$(swift build "${SHOW_BIN_ARGS[@]}")"
BIN_PATH="${BIN_DIR}/${APP_NAME}"
RESOURCE_BUNDLE="${BIN_DIR}/${APP_NAME}_${APP_NAME}Core.bundle"

if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: Built executable not found at ${BIN_PATH}" >&2
  exit 1
fi

echo "==> Generating AppIcon.icns from app_icon.png..."
SRC_ICON="${REPO_ROOT}/Sources/ShowAllBatteriesCore/Resources/app_icon.png"
ICONSET_DIR="${BUILD_DIR}/AppIcon.iconset"
ICNS_PATH="${BUILD_DIR}/AppIcon.icns"
mkdir -p "${BUILD_DIR}"
rm -rf "${ICONSET_DIR}" "${ICNS_PATH}"
mkdir -p "${ICONSET_DIR}"

for sz in 16 32 128 256 512; do
  sips -z "${sz}" "${sz}" "${SRC_ICON}" --out "${ICONSET_DIR}/icon_${sz}x${sz}.png" >/dev/null
  dbl=$((sz * 2))
  sips -z "${dbl}" "${dbl}" "${SRC_ICON}" --out "${ICONSET_DIR}/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "${ICONSET_DIR}" -o "${ICNS_PATH}"
rm -rf "${ICONSET_DIR}"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${ICNS_PATH}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
rm -f "${ICNS_PATH}"

if [[ -d "${RESOURCE_BUNDLE}" ]]; then
  cp -R "${RESOURCE_BUNDLE}" "${APP_BUNDLE}/Contents/Resources/"
else
  echo "Warning: SwiftPM resource bundle not found at ${RESOURCE_BUNDLE}; copying raw Resources..."
  cp "${SRC_ICON}" "${APP_BUNDLE}/Contents/Resources/app_icon.png"
  cp -R "${REPO_ROOT}/Sources/ShowAllBatteriesCore/Resources/Devices" "${APP_BUNDLE}/Contents/Resources/Devices"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Show All Batteries passively reads Apple Continuity Bluetooth LE broadcasts for AirPods battery levels, charging indicators, and hardware colorways.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF

if [[ -z "${SIGN_IDENTITY}" ]]; then
  if [[ -n "${SIGN_CN}" ]]; then
    SIGN_IDENTITY="$(
      security find-identity -v -p codesigning 2>/dev/null \
        | awk -v cn="${SIGN_CN}" 'index($0, cn) { hash = $2 } END { print hash }'
    )"
  fi
  if [[ -z "${SIGN_IDENTITY}" ]]; then
    SIGN_IDENTITY="-"
  fi
fi

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  echo "==> Ad-hoc codesigning ${APP_BUNDLE}..."
  codesign --force --deep --sign - "${APP_BUNDLE}"
else
  echo "==> Codesigning ${APP_BUNDLE} with identity ${SIGN_IDENTITY}..."
  codesign --force --deep --timestamp=none --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
fi
codesign --verify --deep --strict "${APP_BUNDLE}"

if [[ "${PACKAGE_RELEASE}" == "1" ]]; then
  ZIP_PATH="${BUILD_DIR}/${APP_NAME}-v${VERSION}-macOS-${ARCH_LABEL}.zip"
  DMG_PATH="${BUILD_DIR}/${APP_NAME}-v${VERSION}-macOS-${ARCH_LABEL}.dmg"
  DMG_STAGE="${BUILD_DIR}/dmg-stage"

  echo "==> Packaging ${ZIP_PATH}..."
  rm -f "${ZIP_PATH}" "${DMG_PATH}" "${BUILD_DIR}/SHA256SUMS.txt"
  ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

  echo "==> Packaging ${DMG_PATH}..."
  rm -rf "${DMG_STAGE}"
  mkdir -p "${DMG_STAGE}"
  cp -R "${APP_BUNDLE}" "${DMG_STAGE}/${APP_NAME}.app"
  ln -s /Applications "${DMG_STAGE}/Applications"
  hdiutil create \
    -volname "${DISPLAY_NAME} ${VERSION}" \
    -srcfolder "${DMG_STAGE}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"
  rm -rf "${DMG_STAGE}"

  (cd "${BUILD_DIR}" && shasum -a 256 "$(basename "${ZIP_PATH}")" "$(basename "${DMG_PATH}")" > SHA256SUMS.txt)
  echo "Packaged release assets:"
  ls -lh "${ZIP_PATH}" "${DMG_PATH}" "${BUILD_DIR}/SHA256SUMS.txt"
fi

if [[ "${INSTALL_TO_APPLICATIONS}" == "1" ]]; then
  TARGET="/Applications/${APP_NAME}.app"
  echo "==> Installing to ${TARGET}..."
  rm -rf "${TARGET}"
  cp -R "${APP_BUNDLE}" "${TARGET}"
  echo "Installed ${TARGET}"
else
  echo "Built ${APP_BUNDLE}"
fi
