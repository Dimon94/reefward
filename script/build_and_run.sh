#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="Reefward"
BUNDLE_ID="com.dimon.reefward"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="$ROOT_DIR/.build/DerivedData"
APP_BUNDLE="$DERIVED_DATA/Build/Products/Debug/$APP_NAME.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"

VERIFY_HOME="${REEFWARD_VERIFY_HOME:-}"
if [[ "$MODE" != --verify || -z "$VERIFY_HOME" ]]; then
    pkill -x "$APP_NAME" >/dev/null 2>&1 || true
fi

build_app() {
    xcodebuild \
        -project "$ROOT_DIR/Reefward.xcodeproj" \
        -scheme "$APP_NAME" \
        -configuration Debug \
        -destination "platform=macOS,arch=arm64" \
        -derivedDataPath "$DERIVED_DATA" \
        CODE_SIGNING_ALLOWED=NO \
        build
}

open_app() {
    /usr/bin/open -n "$APP_BUNDLE"
}

build_app

case "$MODE" in
    run)
        open_app
        ;;
    --debug|debug)
        lldb -- "$APP_BINARY"
        ;;
    --logs|logs)
        open_app
        /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
        ;;
    --telemetry|telemetry)
        open_app
        /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
        ;;
    --verify|verify)
        if [[ "$MODE" == --verify && -n "$VERIFY_HOME" ]]; then
            VERIFY_HOME="$(cd "$VERIFY_HOME" && pwd -P)"
            env HOME="$VERIFY_HOME" CFFIXED_USER_HOME="$VERIFY_HOME" "$APP_BINARY" &
            verify_pid=$!
            trap 'kill "$verify_pid" 2>/dev/null || true' EXIT
            sleep 1
            kill -0 "$verify_pid"
        else
            open_app
            sleep 1
            pgrep -x "$APP_NAME" >/dev/null
        fi
        ;;
    *)
        echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2
        exit 2
        ;;
esac
