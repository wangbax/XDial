#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
make libbox-macos-xcframework

build_client() {
    swiftc -O -target "$(uname -m)-apple-macos15.0" -D XDIAL_LOCAL \
        -F build/frameworks/macos/Libbox.xcframework/macos-arm64_x86_64 \
        -framework Libbox -framework Foundation -framework Security \
        -framework SystemConfiguration -framework IOKit -framework Network \
        -lresolv -lz -lc++ \
        macos/Shared/{JSONValue,ProviderDiagnosticsIPC,LineAddressFamily,NetworkEpochSwitchCoordinator}.swift \
        apple/ClientIdentity.swift apple/Home/ScenarioSelectionPolicy.swift \
        macos/Sources/XDial/{Models,XDialPalette,XDialBrandPalette,RotaryDial}.swift \
        macos/Sources/XDial/{ApplicationLaunchPolicy,SettingsDockProxyProtocol,SettingsDockProxyCoordinator}.swift \
        macos/Sources/XDial/{StandaloneLineLatencyService,SettingsSearchField,LineDiagnosticsView}.swift \
        macos/Sources/XDial/{WiFiSSIDMonitor,WiFiSSIDAccessPolicy,WiFiLinkState}.swift \
        "$@"
}

if [[ "${1:-}" == --test-lifecycle ]]; then
    sources=()
    for file in macos/Local/*.swift; do
        [[ "$file" == macos/Local/LocalApplication.swift ]] || sources+=("$file")
    done
    build_client "${sources[@]}" macos/LocalTests/LocalProxyLifecycleTests.swift -o build/local-lifecycle-tests
    exec build/local-lifecycle-tests
fi

output=build/personal
if [[ -n "${XDIAL_PRIVATE_CONFIG_DIR:-}" ]]; then
    umask 077
    output=build/personal-company
fi
app="$output/XDial.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp macos/Local/Info.plist "$app/Contents/"
cp macos/Local/WorldMap.json "$app/Contents/Resources/"
if [[ -n "${XDIAL_PRIVATE_CONFIG_DIR:-}" ]]; then
    # Use only the validated mobile seed and its offline assets. Never copy a
    # profile library, credentials or unrelated files from the input folder.
    company="$app/Contents/Resources/Company"
    mkdir -p "$company/RuleSets"
    cp "$XDIAL_PRIVATE_CONFIG_DIR/Seed.json" "$company/"
    cp "$XDIAL_PRIVATE_CONFIG_DIR/RuleSets/manifest.json" "$company/RuleSets/"
    # Limit synchronization to generated binary rules in the private product.
    rsync -a --delete --include='*.srs' --exclude='*' \
        "$XDIAL_PRIVATE_CONFIG_DIR/RuleSets/" "$company/RuleSets/"
fi

# Render the local palette without replacing the regular app's tracked icons.
icons="build/local-icons"
mkdir -p "$icons"
xcrun swiftc -D XDIAL_LOCAL macos/Sources/XDial/{XDialBrandPalette,AppIcon,RotaryDial}.swift \
    ios/XDialShared/DialGlyph.swift scripts/generate-macos-app-icon/main.swift -o "$icons/generate"
"$icons/generate" "$icons/AppIcon.iconset"
iconutil -c icns "$icons/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"

# Session-only helper, no setuid bit or privileged installation.
mkdir -p "$app/Contents/Helpers"
xcrun clang -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
    macos/LocalTun/main.c -framework SystemConfiguration -framework CoreFoundation \
    -o "$app/Contents/Helpers/XDialTun"
codesign --force --sign - --timestamp=none "$app/Contents/Helpers/XDialTun"

# The menu-bar host stays alive when the dashboard's Dock icon goes away.
dock="$app/Contents/Helpers/XDial Settings UI.app"
mkdir -p "$dock/Contents/MacOS" "$dock/Contents/Resources"
plist="$dock/Contents/Info.plist"
cp macos/Local/Info.plist "$plist"
host_id=$(plutil -extract CFBundleIdentifier raw "$plist")
plutil -replace CFBundleIdentifier -string "$host_id.settings-ui" "$plist"
plutil -replace CFBundleExecutable -string XDialDock "$plist"
plutil -replace CFBundleIconFile -string SettingsDockIcon "$plist"
plutil -replace LSUIElement -bool false "$plist"
"$icons/generate" "$icons/SettingsDockIcon.iconset" --dock
iconutil -c icns "$icons/SettingsDockIcon.iconset" -o "$dock/Contents/Resources/SettingsDockIcon.icns"
swiftc -O -target "$(uname -m)-apple-macos15.0" \
    macos/Local/LocalBuildIdentity.swift macos/Sources/XDial/SettingsDockProxyProtocol.swift \
    macos/SettingsDockUI/main.swift -o "$dock/Contents/MacOS/XDialDock"
codesign --force --sign - --timestamp=none "$dock"

build_client macos/Local/*.swift -o "$app/Contents/MacOS/XDial"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
