#!/bin/sh
set -eu

if [ "${CONFIGURATION:-}" != "Release" ]; then
    exit 0
fi

app_path="${TARGET_BUILD_DIR:?}/${WRAPPER_NAME:?}"
if [ ! -d "$app_path" ]; then
    echo "error: Release secret scan could not find $app_path"
    exit 1
fi

patterns='ASKME_DEVICE_PASSWORD|SUPABASE_SERVICE_ROLE_KEY|Fictional-|maggie-device-dev@|erica-caregiver-dev@'
plist_path="$app_path/Info.plist"
binary_path="$app_path/${EXECUTABLE_NAME:?}"

if [ -f "$plist_path" ] && plutil -p "$plist_path" | grep -E -i "$patterns" >/dev/null; then
    echo "error: Release Info.plist contains development credentials or provisioning values."
    exit 1
fi

if [ -f "$binary_path" ] && strings "$binary_path" | grep -E -i "$patterns" >/dev/null; then
    echo "error: Release executable contains development credentials or provisioning values."
    exit 1
fi

echo "Release secret scan passed."
