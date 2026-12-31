#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MacClean"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"

BUILD_TMP="${TMPDIR:-/tmp}/macclean-build-cache"
mkdir -p "${BUILD_TMP}/clang"

# Detect stale CommandLineTools duplicate SwiftBridging modulemap and create a non-invasive VFS overlay
VFS_FLAGS=()
if [[ -f "/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap" && -f "/Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap" ]]; then
    echo "==> Detected duplicate CLT SwiftBridging modulemap; using temporary VFS overlay..."
    : > "${BUILD_TMP}/empty.modulemap"
    cat > "${BUILD_TMP}/fix-clt-vfs.yaml" <<EOF
version: 0
roots:
  - name: /Library/Developer/CommandLineTools/usr/include/swift
    type: directory
    contents:
      - name: module.modulemap
        type: file
        external-contents: ${BUILD_TMP}/empty.modulemap
EOF
    VFS_FLAGS=(-vfsoverlay "${BUILD_TMP}/fix-clt-vfs.yaml" -Xcc -ivfsoverlay -Xcc "${BUILD_TMP}/fix-clt-vfs.yaml")
fi

echo "==> Compiling MacCleanCore..."
CLANG_MODULE_CACHE_PATH="${BUILD_TMP}/clang" \
SWIFT_MODULE_CACHE_PATH="${BUILD_TMP}/clang" \
swiftc ${VFS_FLAGS[@]+"${VFS_FLAGS[@]}"} \
    -target arm64-apple-macosx14.0 \
    -O \
    -emit-module -emit-library \
    -module-name MacCleanCore \
    -Xlinker -install_name -Xlinker "@rpath/libMacCleanCore.dylib" \
    -o "${BUILD_TMP}/libMacCleanCore.dylib" \
    -emit-module-path "${BUILD_TMP}/MacCleanCore.swiftmodule" \
    -framework IOKit \
    Sources/MacCleanCore/Models/FileNode.swift \
    Sources/MacCleanCore/Scanner/DiskScanner.swift \
    Sources/MacCleanCore/Layout/BubbleLayout.swift \
    Sources/MacCleanCore/Privilege/PrivilegeHelper.swift \
    Sources/MacCleanCore/Deletion/FileDeleter.swift \
    Sources/MacCleanCore/Fan/FanModels.swift \
    Sources/MacCleanCore/Fan/AppleSMC.swift \
    Sources/MacCleanCore/Fan/TemperatureMonitor.swift \
    Sources/MacCleanCore/Fan/FanCurveEvaluator.swift \
    Sources/MacCleanCore/Fan/FanControlHelper.swift \
    Sources/MacCleanCore/Cleanup/CleanupRule.swift \
    Sources/MacCleanCore/Cleanup/CleanupScanner.swift \
    Sources/MacCleanCore/Cleanup/APFSSnapshotManager.swift

echo "==> Compiling ${APP_NAME}..."
CLANG_MODULE_CACHE_PATH="${BUILD_TMP}/clang" \
SWIFT_MODULE_CACHE_PATH="${BUILD_TMP}/clang" \
swiftc ${VFS_FLAGS[@]+"${VFS_FLAGS[@]}"} \
    -target arm64-apple-macosx14.0 \
    -O \
    -I "${BUILD_TMP}" \
    -L "${BUILD_TMP}" \
    -lMacCleanCore \
    -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
    -o "${BUILD_TMP}/${APP_NAME}" \
    Sources/MacClean/main.swift \
    Sources/MacClean/MacCleanApp.swift \
    Sources/MacClean/ViewModels/SpaceLensViewModel.swift \
    Sources/MacClean/ViewModels/SmartCleanupViewModel.swift \
    Sources/MacClean/ViewModels/SnapshotViewModel.swift \
    Sources/MacClean/ViewModels/FanControlViewModel.swift \
    Sources/MacClean/Views/SidebarView.swift \
    Sources/MacClean/Views/FileListView.swift \
    Sources/MacClean/Views/BubbleCanvasView.swift \
    Sources/MacClean/Views/CleanupBarView.swift \
    Sources/MacClean/Views/APFSSnapshotView.swift \
    Sources/MacClean/Views/SmartCleanupView.swift \
    Sources/MacClean/Views/FanControlView.swift \
    Sources/MacClean/Views/ContentView.swift

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${FRAMEWORKS_DIR}" "${RESOURCES_DIR}"
cp "${BUILD_TMP}/${APP_NAME}" "${MACOS_DIR}/${APP_NAME}"
cp "${BUILD_TMP}/libMacCleanCore.dylib" "${FRAMEWORKS_DIR}/libMacCleanCore.dylib"
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi
chmod +x "${MACOS_DIR}/${APP_NAME}"

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>MacClean</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.macclean</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MacClean</string>
    <key>CFBundleDisplayName</key>
    <string>MacClean</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> Ad-hoc code signing ${APP_BUNDLE}..."
codesign --force --sign - "${FRAMEWORKS_DIR}/libMacCleanCore.dylib"
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "==> Done! App bundle created at: ${APP_BUNDLE}"
echo "    Run with: open \"${APP_BUNDLE}\""
