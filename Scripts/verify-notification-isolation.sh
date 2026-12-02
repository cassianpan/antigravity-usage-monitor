#!/bin/sh
set -eu

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BIN_PATH="${1:-$ROOT_DIR/build/Antigravity Usage Monitor.app/Contents/MacOS/AntigravityUsageMonitor}"

if [ ! -f "$BIN_PATH" ]; then
    echo "Error: binary not found at $BIN_PATH" >&2
    exit 1
fi

TMP_REPORT="$(mktemp)"
trap 'rm -f "$TMP_REPORT"' EXIT

# Disassemble __TEXT,__text with otool -tV so Mach-O symbol stubs resolve to real names
# (e.g. _swift_task_isCurrentExecutor / _swift_task_reportUnexpectedExecutor).
otool -tV "$BIN_PATH" | awk '
    /^[^[:space:]].*:$/ {
        sym = $0
        sub(/:$/, "", sym)
        in_target = (sym ~ /UNNotificationSettings/) ? 1 : 0
        if (in_target) {
            matched++
        }
        next
    }
    in_target && /(swift_task_isCurrentExecutor|swift_task_reportUnexpectedExecutor|swift_task_checkIsolated|dispatch_assert_queue)/ {
        print "HIT|" sym "|" $0
        hits++
    }
    END {
        print "COUNT|" matched + 0 "|" hits + 0
    }
' > "$TMP_REPORT"

SUMMARY="$(grep '^COUNT|' "$TMP_REPORT" | tail -n 1)"
MATCHED="$(printf '%s' "$SUMMARY" | cut -d'|' -f2)"
HITS="$(printf '%s' "$SUMMARY" | cut -d'|' -f3)"

if [ "${MATCHED:-0}" -eq 0 ]; then
    echo "Error: no UNNotificationSettings callback symbols found in $BIN_PATH (unexpected strip or refactor)" >&2
    exit 1
fi

if [ "${HITS:-0}" -ne 0 ]; then
    echo "FAIL: UNNotificationSettings callback contains actor/queue isolation assertion(s) in $BIN_PATH:" >&2
    grep '^HIT|' "$TMP_REPORT" | while IFS='|' read -r _ sym line; do
        demangled="$(printf '%s\n' "$sym" | swift demangle 2>/dev/null || printf '%s' "$sym")"
        echo "  Symbol: $demangled" >&2
        echo "    $line" >&2
    done
    exit 1
fi

echo "OK: verified $MATCHED UNNotificationSettings callback symbol(s) in $BIN_PATH contain no actor isolation assertions."
