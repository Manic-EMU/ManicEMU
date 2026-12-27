#!/bin/sh
# Xcode supplies the linked executable as the first input, before code signing.
set -eu
case "$CONFIGURATION" in
    ReleaseChecklist|SideloadReleaseChecklist)
        if [ "${ACTION:-}" = build ] && [ "${DEPLOYMENT_LOCATION:-NO}" = NO ]; then
            case "${PLATFORM_NAME:-}" in
                iphoneos|appletvos|watchos) exit 0 ;;
            esac
        fi
        echo "error: Checklist builds are for local physical devices only" >&2
        exit 1 ;;
    Release|SideloadRelease) ;;
    *) exit 0 ;;
esac
flags="${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} ${GCC_PREPROCESSOR_DEFINITIONS:-} ${OTHER_SWIFT_FLAGS:-} ${OTHER_CFLAGS:-} ${OTHER_CPLUSPLUSFLAGS:-}"
if printf '%s\n' "$flags" | LC_ALL=C /usr/bin/grep -Eq '(^|[[:space:]])(-D)?(DEBUG|MANIC_DEBUG_BRIDGE|MANIC_CHECKLIST|MANIC_SIDE_CHECKLIST)(=|[[:space:]]|$)'; then
    echo "error: Debug flag in $TARGET_NAME ($CONFIGURATION)" >&2
    exit 1
fi
binary=$SCRIPT_INPUT_FILE_0
if [ ! -s "$binary" ]; then
    echo "error: Missing linked executable for $TARGET_NAME" >&2
    exit 1
fi
if LC_ALL=C /usr/bin/grep -aEq 'manic_debug_|MANIC_CHECKLIST|MANIC_SIDE_CHECKLIST|ReleaseChecklist|WatchDebugVision|visionBusy|difference100|MANIC_DEBUG_BRIDGE|MANIC_DEBUG_SESSION|MANIC_DEBUG_TRANSPORT|ManicDebugBridge|ManicDebugUI|ManicDebugSkin|manicDebugSkin|manic-skin-|manicDebugPage|ManicDebugPad|ManicChecklistPad|manicChecklistPad|manic-(command|reply)\.json|JITEnabler main pid' "$binary"; then
    echo "error: Debug code detected in $binary ($CONFIGURATION)" >&2
    exit 1
else
    result=$?
    [ "$result" -eq 1 ] || exit "$result"
fi
