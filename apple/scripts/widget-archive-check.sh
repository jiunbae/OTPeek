#!/usr/bin/env bash
#
# widget-archive-check.sh — guards the OTP List widget against WidgetKit's
# timeline archive limit.
#
# WidgetKit (chronod) rejects a timeline whose archive is too large
# ("too large timeline archive N") and the widget stays a redacted placeholder.
# It happened twice (#20, #25). The Mac desktop archives the same timeline about
# 3x larger than iOS and rejected 12.8MB (#25) while 5.6MB passed, so the iOS
# size is held to a budget that keeps the Mac copy near 10MB or less.
#
# What it does, on one reusable simulator ("otpeek-widget-check"):
#   1. erase + boot it, build and install the iOS app (Debug, ad-hoc signed)
#   2. UI tests (apple/WidgetCheck) create a vault with six accounts and add
#      the OTP List widget in medium and large sizes
#   3. restart the simulator, launch the app to trigger a reload, and wait
#      for fresh timeline archives
#   4. fail if chronod logged "too large" for an OTPeek widget, or if an
#      archive exceeds the budget; shut the simulator down
#
# Usage: apple/scripts/widget-archive-check.sh
#   WIDGET_ARCHIVE_BUDGET_BYTES  iOS budget per archive (default 3500000)
#   WIDGET_CHECK_DEVICE_TYPE     simulator device type (default "iPhone 17")
#   WIDGET_CHECK_KEEP=1          leave the simulator booted for inspection
#   WIDGET_CHECK_SIZES           comma list of medium, large (default "medium,large")
#
# Requires Xcode, XcodeGen, and the aarch64-apple-ios-sim Rust target.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPLE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${APPLE_DIR}/build/widget-check"
BUDGET="${WIDGET_ARCHIVE_BUDGET_BYTES:-3500000}"
DEVICE_NAME="otpeek-widget-check"
DEVICE_TYPE="${WIDGET_CHECK_DEVICE_TYPE:-iPhone 17}"
SIZES="${WIDGET_CHECK_SIZES:-medium,large}"

log() { printf '==> %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

[[ "${BUDGET}" =~ ^[0-9]+$ ]] || fail "WIDGET_ARCHIVE_BUDGET_BYTES must be a whole number of bytes"
FAMILIES=()
IFS=, read -r -a size_list <<< "${SIZES}"
for size in "${size_list[@]}"; do
    case "${size}" in
        medium) FAMILIES+=(systemMedium) ;;
        large) FAMILIES+=(systemLarge) ;;
        *) fail "unknown WIDGET_CHECK_SIZES entry '${size}' (use medium, large)" ;;
    esac
done
[ "${#FAMILIES[@]}" -gt 0 ] || fail "WIDGET_CHECK_SIZES is empty"
mkdir -p "${BUILD_DIR}"

# --- simulator: one named device, reused and erased per run ---------------
UDID="$(xcrun simctl list devices -j | python3 -c '
import json, sys
for devs in json.load(sys.stdin)["devices"].values():
    for d in devs:
        if d["name"] == sys.argv[1] and d.get("isAvailable", True):
            print(d["udid"]); sys.exit()
' "${DEVICE_NAME}")"
if [ -z "${UDID}" ]; then
    log "creating simulator ${DEVICE_NAME} (${DEVICE_TYPE})"
    UDID="$(xcrun simctl create "${DEVICE_NAME}" "${DEVICE_TYPE}")"
fi
cleanup() {
    if [ "${WIDGET_CHECK_KEEP:-0}" != 1 ]; then xcrun simctl shutdown "${UDID}" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT

log "erasing and booting ${DEVICE_NAME} (${UDID})"
xcrun simctl shutdown "${UDID}" >/dev/null 2>&1 || true
xcrun simctl erase "${UDID}"
xcrun simctl boot "${UDID}"
xcrun simctl bootstatus "${UDID}" -b >/dev/null
log "runtime: $(xcrun simctl list devices -j | python3 -c '
import json, sys
for rt, devs in json.load(sys.stdin)["devices"].items():
    if any(d["udid"] == sys.argv[1] for d in devs): print(rt.rsplit(".", 1)[-1])
' "${UDID}")"

# --- build ------------------------------------------------------------------
if ! "${SCRIPT_DIR}/build-core.sh" --verify 2>/dev/null; then
    log "building the Rust core"
    "${SCRIPT_DIR}/build-core.sh" > "${BUILD_DIR}/core.log" 2>&1 || fail "build-core.sh failed (see ${BUILD_DIR}/core.log)"
fi
(cd "${APPLE_DIR}" && xcodegen generate --quiet)
(cd "${APPLE_DIR}/WidgetCheck" && xcodegen generate --quiet)

log "building OTPeek for the simulator"
xcodebuild -project "${APPLE_DIR}/Otpeek.xcodeproj" -scheme Otpeek-iOS -configuration Debug \
    -destination "id=${UDID}" -derivedDataPath "${BUILD_DIR}/app" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER= build \
    > "${BUILD_DIR}/app-build.log" 2>&1 || { grep -m5 'error:' "${BUILD_DIR}/app-build.log" >&2; fail "app build failed"; }
APP="${BUILD_DIR}/app/Build/Products/Debug-iphonesimulator/OTPeek.app"
xcrun simctl install "${UDID}" "${APP}"

# --- seed the vault and add the widgets ---------------------------------
log "seeding the vault and adding OTP List (${SIZES})"
TEST_RUNNER_WIDGET_SIZES="${SIZES}" \
xcodebuild test -project "${APPLE_DIR}/WidgetCheck/WidgetCheck.xcodeproj" -scheme WidgetCheckUITests \
    -only-testing:WidgetCheckUITests/WidgetCheckUITests \
    -destination "id=${UDID}" -derivedDataPath "${BUILD_DIR}/uitests" \
    > "${BUILD_DIR}/uitests.log" 2>&1 || { grep -E 'error:|failed' "${BUILD_DIR}/uitests.log" | head -5 >&2; fail "UI setup failed (see ${BUILD_DIR}/uitests.log)"; }

# The widget gallery's live preview of a size already on the Home Screen
# temporarily doubles that size's archive (it clears after ~5 minutes). Adding
# widgets always shows the gallery, so restart the simulator to measure the
# steady state.
log "restarting the simulator"
xcrun simctl shutdown "${UDID}"
xcrun simctl boot "${UDID}"
xcrun simctl bootstatus "${UDID}" -b >/dev/null

# --- trigger a reload and wait for fresh archives ---------------------------
CHRONO_ROOT="$(xcrun simctl getenv "${UDID}" HOME)/Containers/Data/PluginKitPlugin"
sleep 1  # anything written during setup is older than START_EPOCH
START_EPOCH="$(date +%s)"
START_LOG="$(date -r "${START_EPOCH}" '+%Y-%m-%d %H:%M:%S')"
xcrun simctl launch "${UDID}" com.otpeek.app >/dev/null
sleep 5
xcrun simctl terminate "${UDID}" com.otpeek.app >/dev/null 2>&1 || true

fresh_archive() {  # $1 = family prefix; prints the largest archive size written since START_EPOCH
    local f stamp best=""
    while IFS= read -r f; do
        # chronod may replace the file while we look; one stat reads mtime and size together.
        stamp="$(stat -f '%m %z' "$f" 2>/dev/null)" || continue
        [ "${stamp% *}" -ge "${START_EPOCH}" ] || continue
        if [ -z "${best}" ] || [ "${stamp#* }" -gt "${best}" ]; then best="${stamp#* }"; fi
    done < <(find "${CHRONO_ROOT}" -path "*com.apple.chrono/timelines/MultiOtpWidget/$1*" -type f 2>/dev/null)
    printf '%s' "${best}"
}
too_large() {
    xcrun simctl spawn "${UDID}" log show --start "${START_LOG}" --style compact \
        --predicate 'process == "chronod" AND eventMessage CONTAINS "too large"' 2>/dev/null |
        grep -i 'otp' || true
}

log "waiting for the timeline archives"
for _ in $(seq 1 40); do
    ready=1
    for family in "${FAMILIES[@]}"; do
        if [ -z "$(fresh_archive "${family}")" ]; then ready=0; fi
    done
    if [ "${ready}" = 1 ] || [ -n "$(too_large)" ]; then break; fi
    sleep 3
done

# --- verdict ---------------------------------------------------------------
status=0
rejected="$(too_large)"
if [ -n "${rejected}" ]; then
    printf '%s\n' "${rejected}" | grep -oE '(Otp[A-Za-z]*Widget:[a-zA-Z]+|too large timeline archive [0-9]+)' | paste -d' ' - - >&2 || true
    echo "FAIL: chronod rejected an OTPeek timeline archive" >&2
    status=1
fi
for family in "${FAMILIES[@]}"; do
    size="$(fresh_archive "${family}")"
    if [ -z "${size}" ]; then
        echo "FAIL: no fresh OTP List ${family} archive (widget not added, or reload rejected)" >&2
        status=1; continue
    fi
    verdict=ok
    if [ "${size}" -gt "${BUDGET}" ]; then verdict="OVER BUDGET"; status=1; fi
    printf 'OTP List %-12s %9d bytes (budget %d, ~%d on Mac) %s\n' "${family}" "${size}" "${BUDGET}" $((size * 3)) "${verdict}"
done
if [ "${status}" = 0 ]; then echo "PASS: OTP List archives are within budget"; else echo "FAIL: see above" >&2; fi
exit "${status}"
