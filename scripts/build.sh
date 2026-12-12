#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"

ANDROID_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ -z "${ANDROID_SDK}" ]]; then
  echo "ERROR: Please set ANDROID_HOME or ANDROID_SDK_ROOT." >&2
  exit 1
fi

ANDROID_JAR="$(find "${ANDROID_SDK}/platforms" -maxdepth 2 -name android.jar | sort -V | tail -n 1)"
BUILD_TOOLS_DIR="$(find "${ANDROID_SDK}/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1)"

if [[ -z "${ANDROID_JAR}" || -z "${BUILD_TOOLS_DIR}" ]]; then
  echo "ERROR: Could not locate android.jar or build-tools under ${ANDROID_SDK}." >&2
  exit 1
fi

AAPT2="${BUILD_TOOLS_DIR}/aapt2"
D8="${BUILD_TOOLS_DIR}/d8"
ZIPALIGN="${BUILD_TOOLS_DIR}/zipalign"
APKSIGNER="${BUILD_TOOLS_DIR}/apksigner"

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}/stubs_classes" "${BUILD_DIR}/app_classes" "${BUILD_DIR}/dex" "${BUILD_DIR}/gen"

echo "[1/6] Compiling Xposed compile-only stubs..."
mapfile -t STUB_SRCS < <(find "${ROOT_DIR}/stubs" -name "*.java" | sort)
javac -encoding UTF-8 --release 11 -d "${BUILD_DIR}/stubs_classes" "${STUB_SRCS[@]}"

echo "[2/6] Compiling resources and linking base APK with aapt2..."
"${AAPT2}" compile --dir "${ROOT_DIR}/src/main/res" -o "${BUILD_DIR}/res_flat.zip"
"${AAPT2}" link \
  -I "${ANDROID_JAR}" \
  --manifest "${ROOT_DIR}/src/main/AndroidManifest.xml" \
  -A "${ROOT_DIR}/src/main/assets" \
  --auto-add-overlay \
  --java "${BUILD_DIR}/gen" \
  --min-sdk-version 29 \
  --target-sdk-version 35 \
  -o "${BUILD_DIR}/base_unaligned.apk" \
  "${BUILD_DIR}/res_flat.zip"

echo "[3/6] Compiling module Java sources..."
mapfile -t APP_SRCS < <(find "${ROOT_DIR}/src/main/java" "${BUILD_DIR}/gen" -name "*.java" | sort)
javac -encoding UTF-8 --release 11 \
  -cp "${ANDROID_JAR}:${BUILD_DIR}/stubs_classes" \
  -d "${BUILD_DIR}/app_classes" \
  "${APP_SRCS[@]}"

echo "[4/6] Running D8 to produce classes.dex..."
mapfile -t CLASS_FILES < <(find "${BUILD_DIR}/app_classes" -name "*.class" | sort)
"${D8}" \
  --min-api 29 \
  --lib "${ANDROID_JAR}" \
  --classpath "${BUILD_DIR}/stubs_classes" \
  --output "${BUILD_DIR}/dex" \
  "${CLASS_FILES[@]}"

echo "[5/6] Packaging classes.dex and aligning APK..."
cp "${BUILD_DIR}/base_unaligned.apk" "${BUILD_DIR}/unsigned.apk"
(cd "${BUILD_DIR}/dex" && zip -q -u "${BUILD_DIR}/unsigned.apk" classes.dex)
"${ZIPALIGN}" -f 4 "${BUILD_DIR}/unsigned.apk" "${BUILD_DIR}/aligned.apk"

echo "[6/6] Signing APK (V1+V2+V3)..."
KEYSTORE="${SIGNING_KEYSTORE:-${BUILD_DIR}/release.keystore}"
KEY_ALIAS="${SIGNING_ALIAS:-hyperoscnsupersavefix}"
STORE_PASS="${SIGNING_STORE_PASS:-android}"
KEY_PASS="${SIGNING_KEY_PASS:-android}"

if [[ ! -f "${KEYSTORE}" ]]; then
  keytool -genkeypair -v \
    -keystore "${KEYSTORE}" \
    -storepass "${STORE_PASS}" \
    -alias "${KEY_ALIAS}" \
    -keypass "${KEY_PASS}" \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=HyperosCN-SupersaveFix,OU=OpenSource,O=th-1056,L=Local,S=Local,C=CN" >/dev/null 2>&1
fi

OUT_APK="${BUILD_DIR}/HyperosCN-SupersaveFix.apk"
"${APKSIGNER}" sign \
  --ks "${KEYSTORE}" \
  --ks-key-alias "${KEY_ALIAS}" \
  --ks-pass "pass:${STORE_PASS}" \
  --key-pass "pass:${KEY_PASS}" \
  --v1-signing-enabled true \
  --v2-signing-enabled true \
  --v3-signing-enabled true \
  --out "${OUT_APK}" \
  "${BUILD_DIR}/aligned.apk"

"${APKSIGNER}" verify --print-certs "${OUT_APK}" >/dev/null
ls -lh "${OUT_APK}"
