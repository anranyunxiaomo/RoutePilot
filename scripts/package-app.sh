#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_ROOT}"

export PATH="/opt/homebrew/bin:/usr/local/bin:${PATH}"
export MACOSX_DEPLOYMENT_TARGET="14.0"

MARKETING_VERSION="1.0.0"
BUILD_VERSION="101"
BUNDLE_ID="com.anran.routepilot"
HELPER_LABEL="${BUNDLE_ID}.helper"
SERVICE_PLIST_NAME="${BUNDLE_ID}.service.plist"
APP_BUNDLE_NAME="静态路由助手.app"
OUT_APP="${PROJECT_ROOT}/${APP_BUNDLE_NAME}"
OUT_ZIP="${PROJECT_ROOT}/静态路由助手-${MARKETING_VERSION}.zip"
WORK_DIR="${PROJECT_ROOT}/build/package_work"

rm -rf "${WORK_DIR}"
mkdir -p "${WORK_DIR}/modules"

echo "0/5 Running Swift core logic unit tests..."
"${PROJECT_ROOT}/scripts/test-core.sh"

SDK="$(xcrun --sdk macosx --show-sdk-path)"
CHK=""
for candidate in \
  "${HOME}"/Library/Developer/Xcode/DerivedData/RoutePilot-*/SourcePackages/checkouts \
  "${HOME}"/Library/Developer/Xcode/DerivedData/StaticRouteHelper-*/SourcePackages/checkouts; do
  if [ -d "${candidate}/SecureXPC" ]; then
    CHK="${candidate}"
    break
  fi
done
if [ -z "${CHK}" ]; then
  echo "❌ Missing cached SPM checkouts under ~/Library/Developer/Xcode/DerivedData/(RoutePilot|StaticRouteHelper)-*/SourcePackages/checkouts" >&2
  exit 1
fi

echo "1/5 Building Release Swift dependency modules..."
MOD_DIR="${WORK_DIR}/modules"
xcrun swiftc -O -sdk "${SDK}" -target arm64-apple-macos14.0 -emit-module -emit-library -static \
  -module-name Required $(find "${CHK}/Required/Sources" -name "*.swift") \
  -emit-module-path "${MOD_DIR}/Required.swiftmodule" -o "${MOD_DIR}/libRequired.a"

xcrun swiftc -O -sdk "${SDK}" -target arm64-apple-macos14.0 -I "${MOD_DIR}" -emit-module -emit-library -static \
  -module-name EmbeddedPropertyList $(find "${CHK}/EmbeddedPropertyList/Sources" -name "*.swift") \
  -emit-module-path "${MOD_DIR}/EmbeddedPropertyList.swiftmodule" -o "${MOD_DIR}/libEmbeddedPropertyList.a"

xcrun swiftc -O -sdk "${SDK}" -target arm64-apple-macos14.0 -I "${MOD_DIR}" -emit-module -emit-library -static \
  -module-name Authorized $(find "${CHK}/Authorized/Sources" -name "*.swift") \
  -emit-module-path "${MOD_DIR}/Authorized.swiftmodule" -o "${MOD_DIR}/libAuthorized.a"

xcrun swiftc -O -sdk "${SDK}" -target arm64-apple-macos14.0 -I "${MOD_DIR}" -emit-module -emit-library -static \
  -module-name Blessed $(find "${CHK}/Blessed/Sources" -name "*.swift") \
  -emit-module-path "${MOD_DIR}/Blessed.swiftmodule" -o "${MOD_DIR}/libBlessed.a"

SECUREXPC_SRCS=()
while IFS= read -r f; do SECUREXPC_SRCS+=("$f"); done < <(find "${CHK}/SecureXPC/Sources/SecureXPC" -name "*.swift")
xcrun swiftc -O -sdk "${SDK}" -target arm64-apple-macos14.0 -I "${MOD_DIR}" -emit-module -emit-library -static \
  -module-name SecureXPC "${SECUREXPC_SRCS[@]}" \
  -emit-module-path "${MOD_DIR}/SecureXPC.swiftmodule" -o "${MOD_DIR}/libSecureXPC.a"

echo "2/5 Building Privileged Helper (${HELPER_LABEL})..."
PROCESSED_HELPER_PLIST="${WORK_DIR}/ProcessedHelperInfo.plist"
cp "${PROJECT_ROOT}/RouteHelper/Info.plist" "${PROCESSED_HELPER_PLIST}"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_VERSION}" "${PROCESSED_HELPER_PLIST}"

HELPER_BIN="${WORK_DIR}/${HELPER_LABEL}"
xcrun swiftc -O -whole-module-optimization -DHELPER \
  -sdk "${SDK}" -target arm64-apple-macos14.0 \
  -I "${MOD_DIR}" -L "${MOD_DIR}" \
  -lRequired -lEmbeddedPropertyList -lAuthorized -lBlessed -lSecureXPC \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "${PROCESSED_HELPER_PLIST}" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __launchd_plist -Xlinker "${PROJECT_ROOT}/RouteHelper/${HELPER_LABEL}.plist" \
  RouteHelper/main.swift RouteHelper/PFRouteWriter.swift RouteHelper/ProcessRunner.swift RouteHelper/SelfUninstaller.swift RouteHelper/SplitDNSWriter.swift \
  Shared/CodeInfo.swift Shared/HelperToolInfoPropertyList.swift Shared/HelperToolLaunchdPropertyList.swift Shared/RouterCommand.swift Shared/SharedConstant.swift \
  -o "${HELPER_BIN}"

echo "3/5 Compiling main app (RoutePilot, pure Swift macOS 14+)..."
APP_SRCS=()
while IFS= read -r f; do APP_SRCS+=("$f"); done < <(find RoutePilot Shared -name "*.swift")

MAIN_BIN="${WORK_DIR}/Static Router"
xcrun swiftc -O -whole-module-optimization -DROUTER \
  -sdk "${SDK}" -target arm64-apple-macos14.0 \
  -I "${MOD_DIR}" -L "${MOD_DIR}" \
  -lRequired -lEmbeddedPropertyList -lAuthorized -lBlessed -lSecureXPC \
  "${APP_SRCS[@]}" \
  -o "${MAIN_BIN}"

echo "4/5 Assembling ${APP_BUNDLE_NAME} bundle & compiling assets..."
rm -rf "${OUT_APP}" "${OUT_ZIP}"
mkdir -p "${OUT_APP}/Contents/MacOS" \
         "${OUT_APP}/Contents/Resources" \
         "${OUT_APP}/Contents/Library/LaunchServices" \
         "${OUT_APP}/Contents/Library/LaunchDaemons"

cp "${MAIN_BIN}" "${OUT_APP}/Contents/MacOS/Static Router"
cp "${HELPER_BIN}" "${OUT_APP}/Contents/Library/LaunchServices/${HELPER_LABEL}"
cp "${PROJECT_ROOT}/RouteHelper/${SERVICE_PLIST_NAME}" "${OUT_APP}/Contents/Library/LaunchDaemons/"
printf "APPL????" > "${OUT_APP}/Contents/PkgInfo"

if [ -f "${PROJECT_ROOT}/Resources/Binaries/tun2socks" ]; then
  cp "${PROJECT_ROOT}/Resources/Binaries/tun2socks" "${OUT_APP}/Contents/Resources/tun2socks"
  chmod +x "${OUT_APP}/Contents/Resources/tun2socks"
fi

cp -R "${PROJECT_ROOT}/Resources/Locale/en.lproj" "${OUT_APP}/Contents/Resources/"
cp -R "${PROJECT_ROOT}/Resources/Locale/zh-Hans.lproj" "${OUT_APP}/Contents/Resources/"

ASSET_PLIST="${WORK_DIR}/assetcatalog_generated_info.plist"
xcrun actool "${PROJECT_ROOT}/RoutePilot/Assets.xcassets" \
  --compile "${OUT_APP}/Contents/Resources" \
  --platform macosx \
  --minimum-deployment-target 14.0 \
  --app-icon AppIcon \
  --output-partial-info-plist "${ASSET_PLIST}" >/dev/null

APP_PLIST="${OUT_APP}/Contents/Info.plist"
cp "${PROJECT_ROOT}/RoutePilot/Info.plist" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Set :CFBundleDevelopmentRegion en" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable 'Static Router'" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Set :CFBundleName 'Static Router'" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string '静态路由助手'" "${APP_PLIST}" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName '静态路由助手'" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Set :CFBundlePackageType APPL" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${MARKETING_VERSION}" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_VERSION}" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion 14.0" "${APP_PLIST}"
/usr/libexec/PlistBuddy -c "Merge ${ASSET_PLIST}" "${APP_PLIST}"

# 优先复用本机固定代码签名证书（防止重打包后 SMAppService 提示重装 Helper），无则回退 Ad-hoc
RESOLVED_SIGN="${SIGN_IDENTITY:-}"
if [ -z "${RESOLVED_SIGN}" ]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"RoutePilot Local Dev"'; then
    RESOLVED_SIGN="RoutePilot Local Dev"
  else
    RESOLVED_SIGN="-"
  fi
fi

echo "5/5 Signing (${RESOLVED_SIGN}) & verifying bundle..."
if [ -f "${OUT_APP}/Contents/Resources/tun2socks" ]; then
  codesign --force --sign "${RESOLVED_SIGN}" "${OUT_APP}/Contents/Resources/tun2socks"
fi
codesign --force --sign "${RESOLVED_SIGN}" "${OUT_APP}/Contents/Library/LaunchServices/${HELPER_LABEL}"
codesign --force --entitlements "${PROJECT_ROOT}/RoutePilot/RoutePilot.entitlements" --sign "${RESOLVED_SIGN}" "${OUT_APP}"
codesign --verify --deep --strict --verbose=2 "${OUT_APP}"

ditto -c -k --keepParent "${OUT_APP}" "${OUT_ZIP}"
rm -rf "${WORK_DIR}"

echo "✅ Packaged successfully:"
ls -lh -d "${OUT_APP}" "${OUT_ZIP}"
