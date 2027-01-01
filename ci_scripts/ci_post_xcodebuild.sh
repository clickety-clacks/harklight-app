#!/bin/sh

if [ "${CI_XCODEBUILD_ACTION:-}" != "archive" ] || [ -n "${CI_PULL_REQUEST_NUMBER:-}" ]; then
    exit 0
fi

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
receipt=$(mktemp)
status=$?
if [ "$status" -eq 0 ]; then
    trap 'rm -f "$receipt"' EXIT
    python3 "$script_dir/check_customer_references.py" "${CI_ARCHIVE_PATH:-}" --receipt "$receipt"
    status=$?
    cat "$receipt" || status=1
fi

if [ "$status" -ne 0 ]; then
    if [ "${CI_WORKFLOW:-}" = "Public testflight" ]; then
        exit "$status"
    fi
    echo "warning: Customer-boundary Check A did not pass for this archive" >&2
fi
