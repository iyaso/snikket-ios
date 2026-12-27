#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)

MAC_HOST="${MAC_HOST:-iyas@MacBookPro.local}"
REMOTE_DIR="${REMOTE_DIR:-~/Projects/snikket-ios}"
REMOTE_SCREENSHOT_DIR="/tmp/snikket-ios-screenshots"
BUNDLE_ID="org.snikket.ios"
SCHEME="Snikket"

die() {
    echo "error: $*" >&2
    exit 1
}

note() {
    echo "==> $*"
}

usage() {
    cat <<'EOF'
Usage: scripts/remote-mac.sh COMMAND [ARGS]

Environment:
  MAC_HOST            SSH target (default: iyas@MacBookPro.local)
  REMOTE_DIR          Remote workspace path (default: ~/Projects/snikket-ios)
  SNIKKET_SIMULATOR   Optional simulator name or UDID

Commands:
  sync                            Rsync local workspace to the Mac
  doctor                          Sync and run ./scripts/snikket doctor
  deps                            Sync and run ./scripts/snikket deps
  build                           Sync and build Snikket for iOS Simulator
  run [LAUNCH_ARGS...]            Sync, build, install, and launch on Simulator
  test [XCODEBUILD_ARGS...]       Sync and run xcodebuild test (SnikketTests + SnikketUITests)
  unit [XCODEBUILD_ARGS...]       Sync and run SnikketTests only (unit, WebRTC loopback, deadlock)
  uitest                          Sync and run SnikketUITests on both iPhone and iPad Simulators
  device-build                    Sync and verify arm64 iphoneos physical device compilation
  verify-static                   Run local static guardrails (no Mac required)
  verify                          Run FULL quality gate: static + doctor + unit + iPhone/iPad UI tests + arm64 device build
  logs                            Stream Snikket logs from the booted Simulator
  screenshot OUT_PNG [ARGS...]    Capture booted Simulator screenshot to OUT_PNG
                                  Pass --clean-statusbar for 9:41 / full signal
  launch [ARGS...]                Relaunch installed Snikket with optional args
                                  (--reset wipes app data container first)
  exec COMMAND...                 Run an arbitrary shell command in REMOTE_DIR
EOF
}

remote_sh() {
    ssh "$MAC_HOST" "cd $REMOTE_DIR && $*"
}

sync_repo() {
    note "Syncing workspace to $MAC_HOST:$REMOTE_DIR"
    ssh "$MAC_HOST" "mkdir -p $REMOTE_DIR"
    rsync -az --delete \
        --exclude '.git' \
        --exclude 'build' \
        --exclude 'Frameworks' \
        --exclude '.env.local' \
        --exclude '.DS_Store' \
        "$ROOT/" "$MAC_HOST:$REMOTE_DIR/"
}

select_sim_snippet() {
    cat <<'EOF'
choose_udid() {
    local wanted="${SNIKKET_SIMULATOR:-}" devices line udid
    devices=$(xcrun simctl list devices available)
    if [ -n "$wanted" ]; then
        line=$(printf '%s\n' "$devices" | awk -v w="$wanted" '
            {
                v=$0; sub(/^[[:space:]]+/, "", v)
                if (index(v, "iPhone") != 1 && index(v, "iPad") != 1) next
                m=index(v, " (")
                name = m ? substr(v, 1, m - 1) : v
                if (name == w || index(v, "(" w ")") > 0) { print v; exit }
            }
        ')
    else
        line=$(printf '%s\n' "$devices" | awk '/iPhone/ && /\(Booted\)$/ { print; exit }')
        if [ -z "$line" ]; then
            line=$(printf '%s\n' "$devices" | awk '/iPhone/ { print; exit }')
        fi
    fi
    [ -n "$line" ] || { echo "error: no available simulator found" >&2; exit 1; }
    udid=$(printf '%s\n' "$line" | sed -E 's/.*\(([0-9A-Fa-f-]{36})\).*/\1/')
    echo "$udid"
}
choose_ipad_udid() {
    local devices line udid
    devices=$(xcrun simctl list devices available)
    line=$(printf '%s\n' "$devices" | awk '/iPad/ && /\(Booted\)$/ { print; exit }')
    if [ -z "$line" ]; then
        line=$(printf '%s\n' "$devices" | awk '/iPad/ { print; exit }')
    fi
    [ -n "$line" ] || { echo "error: no available iPad simulator found" >&2; exit 1; }
    udid=$(printf '%s\n' "$line" | sed -E 's/.*\(([0-9A-Fa-f-]{36})\).*/\1/')
    echo "$udid"
}
EOF
}

cmd_doctor() {
    sync_repo
    note "Running ./scripts/snikket doctor on $MAC_HOST"
    remote_sh "./scripts/snikket doctor"
}

cmd_deps() {
    sync_repo
    note "Running ./scripts/snikket deps on $MAC_HOST"
    remote_sh "./scripts/snikket deps"
}

cmd_run() {
    sync_repo
    note "Running ./scripts/snikket run on $MAC_HOST"
    local sim_env=""
    if [ -n "${SNIKKET_SIMULATOR:-}" ]; then
        sim_env="SNIKKET_SIMULATOR=$(printf '%q' "$SNIKKET_SIMULATOR") "
    fi
    remote_sh "${sim_env}./scripts/snikket run"
}

cmd_build() {
    sync_repo
    note "Building $SCHEME for iOS Simulator on $MAC_HOST"
    local sim_env="${SNIKKET_SIMULATOR:-}"
    ssh "$MAC_HOST" "SNIKKET_SIMULATOR=$(printf '%q' "$sim_env") bash -s" <<EOF
set -euo pipefail
cd $REMOTE_DIR
$(select_sim_snippet)
if [ ! -d Frameworks/OpenSSL.xcframework ] || [ ! -d Frameworks/WebRTC.xcframework ] || [ ! -d build/DerivedData/SourcePackages/checkouts/tigase-swift ]; then
    ./scripts/snikket deps
fi
UDID=\$(choose_udid)
echo "==> Building for Simulator \$UDID"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$UDID" \
    -derivedDataPath build/DerivedData \
    -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
    -onlyUsePackageVersionsFromResolvedFile \
    build
EOF
}

cmd_test() {
    sync_repo
    note "Running xcodebuild test on $MAC_HOST"
    local sim_env="${SNIKKET_SIMULATOR:-}"
    local extra_args=""
    if [ "$#" -gt 0 ]; then
        extra_args=$(printf '%q ' "$@")
    fi
    ssh "$MAC_HOST" "SNIKKET_SIMULATOR=$(printf '%q' "$sim_env") bash -s" <<EOF
set -euo pipefail
cd $REMOTE_DIR
$(select_sim_snippet)
if [ ! -d Frameworks/OpenSSL.xcframework ] || [ ! -d Frameworks/WebRTC.xcframework ] || [ ! -d build/DerivedData/SourcePackages/checkouts/tigase-swift ]; then
    ./scripts/snikket deps
fi
UDID=\$(choose_udid)
xcrun simctl bootstatus "\$UDID" -b
echo "==> Testing on Simulator \$UDID"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$UDID" \
    -derivedDataPath build/DerivedData \
    -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
    -onlyUsePackageVersionsFromResolvedFile \
    $extra_args \
    test
EOF
}

cmd_unit() {
    cmd_test -only-testing:SnikketTests "$@"
}

cmd_uitest() {
    sync_repo
    note "Running SnikketUITests on BOTH iPhone and iPad Simulators on $MAC_HOST"
    local sim_env="${SNIKKET_SIMULATOR:-}"
    ssh "$MAC_HOST" "SNIKKET_SIMULATOR=$(printf '%q' "$sim_env") bash -s" <<EOF
set -euo pipefail
cd $REMOTE_DIR
$(select_sim_snippet)
if [ ! -d Frameworks/OpenSSL.xcframework ] || [ ! -d Frameworks/WebRTC.xcframework ] || [ ! -d build/DerivedData/SourcePackages/checkouts/tigase-swift ]; then
    ./scripts/snikket deps
fi
IPHONE_UDID=\$(choose_udid)
IPAD_UDID=\$(choose_ipad_udid)
xcrun simctl bootstatus "\$IPHONE_UDID" -b
xcrun simctl bootstatus "\$IPAD_UDID" -b
echo "==> Building for testing once on iPhone Simulator \$IPHONE_UDID"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$IPHONE_UDID" \
    -derivedDataPath build/DerivedData \
    -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
    -onlyUsePackageVersionsFromResolvedFile \
    build-for-testing
echo "==> Running SnikketUITests on iPhone Simulator \$IPHONE_UDID"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$IPHONE_UDID" \
    -derivedDataPath build/DerivedData \
    -only-testing:SnikketUITests \
    test-without-building
echo "==> Running SnikketUITests on iPad Simulator \$IPAD_UDID"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$IPAD_UDID" \
    -derivedDataPath build/DerivedData \
    -only-testing:SnikketUITests \
    test-without-building
EOF
}

cmd_device_build() {
    sync_repo
    note "Verifying arm64 iphoneos physical device build on $MAC_HOST"
    ssh "$MAC_HOST" "bash -s" <<EOF
set -euo pipefail
cd $REMOTE_DIR
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -sdk iphoneos \
    -derivedDataPath build/DerivedDataDevice \
    -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
    -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    build
echo "==> arm64 iphoneos device build SUCCEEDED"
EOF
}

cmd_verify_static() {
    "$ROOT/scripts/verify-static.sh"
}

cmd_verify() {
    note "Step 1/5: Static guardrails"
    cmd_verify_static

    note "Step 2/5: Remote doctor & version check"
    sync_repo
    remote_sh "./scripts/snikket doctor && ./scripts/snikket version check"

    note "Step 3/5: Build for testing + SnikketTests (unit, WebRTC loopback, deadlock stress)"
    local sim_env="${SNIKKET_SIMULATOR:-}"
    ssh "$MAC_HOST" "SNIKKET_SIMULATOR=$(printf '%q' "$sim_env") bash -s" <<EOF
set -euo pipefail
cd $REMOTE_DIR
if [ -f .env.local ]; then
    set -a
    # shellcheck disable=SC1091
    . ./.env.local
    set +a
fi
$(select_sim_snippet)
if [ ! -d Frameworks/OpenSSL.xcframework ] || [ ! -d Frameworks/WebRTC.xcframework ] || [ ! -d build/DerivedData/SourcePackages/checkouts/tigase-swift ]; then
    ./scripts/snikket deps
fi
IPHONE_UDID=\$(choose_udid)
IPAD_UDID=\$(choose_ipad_udid)
xcrun simctl bootstatus "\$IPHONE_UDID" -b
xcrun simctl bootstatus "\$IPAD_UDID" -b

echo "==> Building for testing once"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$IPHONE_UDID" \
    -derivedDataPath build/DerivedData \
    -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
    -onlyUsePackageVersionsFromResolvedFile \
    build-for-testing

echo "==> Running SnikketTests (unit + WebRTC loopback + concurrency stress)"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$IPHONE_UDID" \
    -derivedDataPath build/DerivedData \
    -only-testing:SnikketTests \
    test-without-building

echo "==> Step 4/5: Running SnikketUITests on iPhone Simulator (\$IPHONE_UDID)"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$IPHONE_UDID" \
    -derivedDataPath build/DerivedData \
    -only-testing:SnikketUITests \
    test-without-building

echo "==> Running SnikketUITests on iPad Simulator (\$IPAD_UDID)"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=\$IPAD_UDID" \
    -derivedDataPath build/DerivedData \
    -only-testing:SnikketUITests \
    test-without-building

echo "==> Step 5/5: Verifying arm64 iphoneos physical device build"
xcodebuild \
    -quiet \
    -project Snikket.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -sdk iphoneos \
    -derivedDataPath build/DerivedDataDevice \
    -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
    -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    build
EOF
    note "ALL 5 VERIFICATION STAGES PASSED!"
}

cmd_logs() {
    note "Streaming Snikket logs from $MAC_HOST"
    remote_sh "./scripts/snikket logs"
}

cmd_launch() {
    local reset=0
    local launch_args=()
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --reset)
                reset=1
                shift
                ;;
            *)
                launch_args+=("$1")
                shift
                ;;
        esac
    done
    local quoted_args=""
    if [ "${#launch_args[@]}" -gt 0 ]; then
        quoted_args=$(printf '%q ' "${launch_args[@]}")
    fi
    local sim_env="${SNIKKET_SIMULATOR:-}"
    ssh "$MAC_HOST" "SNIKKET_SIMULATOR=$(printf '%q' "$sim_env") RESET=$reset bash -s" <<EOF
set -euo pipefail
cd $REMOTE_DIR
$(select_sim_snippet)
UDID=\$(choose_udid)
APP="build/DerivedData/Build/Products/Debug-iphonesimulator/Snikket.app"
APP_BUNDLE_ID=\$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "\$APP/Info.plist" 2>/dev/null || echo "$BUNDLE_ID")
xcrun simctl bootstatus "\$UDID" -b
xcrun simctl terminate "\$UDID" "\$APP_BUNDLE_ID" >/dev/null 2>&1 || true
if [ "\$RESET" = "1" ]; then
    xcrun simctl uninstall "\$UDID" "\$APP_BUNDLE_ID" >/dev/null 2>&1 || true
    [ -d "\$APP" ] || { echo "error: \$APP not built" >&2; exit 1; }
    xcrun simctl install "\$UDID" "\$APP"
fi
xcrun simctl launch "\$UDID" "\$APP_BUNDLE_ID" $quoted_args
EOF
}

cmd_screenshot() {
    [ "$#" -ge 1 ] || die "usage: scripts/remote-mac.sh screenshot OUT_PNG [--clean-statusbar]"
    local out_path=$1
    shift
    local clean_sb=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --clean-statusbar)
                clean_sb=1
                shift
                ;;
            *)
                die "unknown screenshot option: $1"
                ;;
        esac
    done

    local base_name remote_png
    base_name=$(basename "$out_path")
    remote_png="$REMOTE_SCREENSHOT_DIR/${base_name%.png}-$$.png"
    mkdir -p "$(dirname "$out_path")"

    note "Capturing Simulator screenshot to $out_path"
    ssh "$MAC_HOST" "CLEAN_SB=$clean_sb REMOTE_PNG=$(printf '%q' "$remote_png") bash -s" <<'EOF'
set -euo pipefail
mkdir -p "$(dirname "$REMOTE_PNG")"
if [ "$CLEAN_SB" = "1" ]; then
    xcrun simctl status_bar booted override \
        --time "9:41" \
        --batteryState charged \
        --batteryLevel 100 \
        --cellularMode active \
        --cellularBars 4 \
        --wifiBars 3 \
        --operatorName "" || true
fi
xcrun simctl io booted screenshot "$REMOTE_PNG"
if [ "$CLEAN_SB" = "1" ]; then
    xcrun simctl status_bar booted clear || true
fi
EOF
    scp -q "$MAC_HOST:$remote_png" "$out_path"
    ssh "$MAC_HOST" "rm -f $(printf '%q' "$remote_png")"
    echo "Saved screenshot: $out_path"
}

main() {
    [ "$#" -gt 0 ] || { usage; exit 2; }
    local cmd=$1
    shift
    case "$cmd" in
        help|-h|--help) usage ;;
        sync) sync_repo ;;
        doctor) cmd_doctor ;;
        deps) cmd_deps ;;
        build) cmd_build ;;
        run) cmd_run "$@" ;;
        test) cmd_test "$@" ;;
        unit) cmd_unit "$@" ;;
        uitest) cmd_uitest ;;
        device-build) cmd_device_build ;;
        verify-static) cmd_verify_static ;;
        verify) cmd_verify ;;
        logs) cmd_logs ;;
        launch) cmd_launch "$@" ;;
        screenshot) cmd_screenshot "$@" ;;
        exec) remote_sh "$*" ;;
        *) usage >&2; die "unknown command: $cmd" ;;
    esac
}

main "$@"
