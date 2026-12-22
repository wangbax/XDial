#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
make libbox-macos-xcframework
app="build/XDial Local.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp macos/Local/Info.plist "$app/Contents/"
cp macos/AppIcon.icns "$app/Contents/Resources/"
swiftc -O -target "$(uname -m)-apple-macos15.0" -D XDIAL_LOCAL \
    -F build/frameworks/macos/Libbox.xcframework/macos-arm64_x86_64 \
    -framework Libbox -framework Foundation -framework Security \
    -framework SystemConfiguration -framework IOKit -framework Network \
    -lresolv -lz -lc++ \
    macos/Shared/{JSONValue,ProviderDiagnosticsIPC,LineAddressFamily}.swift \
    apple/Home/ScenarioSelectionPolicy.swift \
    macos/Sources/XDial/{Models,XDialPalette,XDialBrandPalette,RotaryDial}.swift \
    macos/Sources/XDial/{StandaloneLineLatencyService,SettingsSearchField,LineDiagnosticsView}.swift \
    macos/Local/*.swift -o "$app/Contents/MacOS/XDialLocal"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
