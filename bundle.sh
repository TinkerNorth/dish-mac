#!/bin/bash
# Wrap the SwiftPM executable in a minimal .app bundle so macOS treats it
# as a regular application (proper Dock icon, window focus, Cmd-Tab, etc.).
# Re-run after every `swift build`.
set -euo pipefail

CONFIG="${1:-debug}"
BIN="$(swift build --configuration "$CONFIG" --show-bin-path)/Dish"
if [ ! -x "$BIN" ]; then
  echo "Binary not found at $BIN — run 'swift build' first." >&2
  exit 1
fi

# VERSION is the one source of the app's self-reported version; a hardcoded
# plist value would make every build report the same number.
VERSION="$(tr -d '[:space:]' < "$PWD/VERSION")"
case "$VERSION" in
  [0-9]*.[0-9]*) ;;
  *) echo "VERSION file missing or malformed ('$VERSION') — it must hold a semver-ish version." >&2; exit 1 ;;
esac

APP="$PWD/Dish.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Dish"
if [ "$CONFIG" = "release" ]; then
  # Extract full DWARF debug symbols beside Dish.app (outside .build so the
  # SwiftPM CI cache never bloats), then strip DWARF debug sections from the
  # shipped executable while keeping LC_SYMTAB intact so CrashHandler's
  # backtrace_symbols_fd stays symbolicated locally.
  DSYM="$PWD/Dish.dSYM"
  rm -rf "$DSYM"
  dsymutil "$BIN" -o "$DSYM"
  strip -S "$APP/Contents/MacOS/Dish"
fi
cp "$PWD/Resources/Dish.icns" "$APP/Contents/Resources/Dish.icns"

# SwiftPM puts the String Catalog into this resource bundle. The app asks for
# it in Contents/Resources first (ResourceBundle.dish): the `Bundle.module`
# accessor of SwiftPM's native build system looks only in the app's root and
# in the compiling machine's build directory, which no user's Mac has.
RESOURCE_BUNDLE="$(dirname "$BIN")/Dish_Dish.bundle"
if [ ! -d "$RESOURCE_BUNDLE" ]; then
  echo "Resource bundle not found at $RESOURCE_BUNDLE — run 'swift build' first." >&2
  exit 1
fi
cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/Dish_Dish.bundle"

# DishCore's resource bundle carries the controller database the app was
# built with; CoreResourceBundle.core asks Contents/Resources first, for the
# same reason as the String Catalog's.
CORE_BUNDLE="$(dirname "$BIN")/Dish_DishCore.bundle"
if [ ! -d "$CORE_BUNDLE" ]; then
  echo "Resource bundle not found at $CORE_BUNDLE — run 'swift build' first." >&2
  exit 1
fi
cp -R "$CORE_BUNDLE" "$APP/Contents/Resources/Dish_DishCore.bundle"

# Whichever build system ran, the app ships per-language tables.
"$PWD/scripts/compile-catalog.sh" "$APP/Contents/Resources/Dish_Dish.bundle"

# AppIntents looks up `table: "AppIntents"` in the main bundle (`Contents/Resources/<lang>.lproj`).
xcrun xcstringstool compile "$PWD/Sources/Dish/Resources/AppIntents.xcstrings" --output-directory "$APP/Contents/Resources"

# Extract App Intents / Shortcuts metadata into `Contents/Resources/Metadata.appintents`
# when the toolchain provides `appintentsmetadataprocessor` and SwiftPM emitted const values.
if METADATA_TOOL="$(xcrun --find appintentsmetadataprocessor 2>/dev/null)"; then
  AI_TMP="$(mktemp -d)"
  trap 'rm -rf "$AI_TMP"' EXIT
  BIN_DIR="$(dirname "$BIN")"
  CONFIG_CAP="$(printf '%s' "$CONFIG" | awk '{print toupper(substr($0,1,1)) tolower(substr($0,2))}')"
  find "$PWD/Sources/Dish" -name '*.swift' > "$AI_TMP/sources.txt"
  if [ -d "$BIN_DIR/Dish.build" ]; then
    find "$BIN_DIR/Dish.build" -name '*.swiftconstvalues' > "$AI_TMP/constvals.txt"
  elif [ -d "$PWD/.build/out/Intermediates.noindex/Dish.build/${CONFIG_CAP}/Dish-p.build" ]; then
    find "$PWD/.build/out/Intermediates.noindex/Dish.build/${CONFIG_CAP}/Dish-p.build" -name '*.swiftconstvalues' > "$AI_TMP/constvals.txt"
  else
    : > "$AI_TMP/constvals.txt"
  fi
  if [ -s "$AI_TMP/constvals.txt" ]; then
    TOOLCHAIN_DIR="$(dirname "$(dirname "$METADATA_TOOL")")"
    SDK_ROOT="$(xcrun --sdk macosx --show-sdk-path)"
    XCODE_VER="$((xcodebuild -version 2>/dev/null || true) | awk '/Build version/{print $3}')"
    ARCH="$(uname -m)"
    "$METADATA_TOOL" \
      --output "$APP/Contents/Resources" \
      --toolchain-dir "$TOOLCHAIN_DIR" \
      --module-name Dish \
      --sdk-root "$SDK_ROOT" \
      --xcode-version "${XCODE_VER:-16A0}" \
      --platform-family macOS \
      --deployment-target 14.0 \
      --target-triple "${ARCH}-apple-macos14.0" \
      --source-file-list "$AI_TMP/sources.txt" \
      --swift-const-vals-list "$AI_TMP/constvals.txt" \
      --no-app-shortcuts-localization \
      --force
  fi
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>Dish</string>
    <key>CFBundleDisplayName</key>     <string>Dish</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleIdentifier</key>      <string>com.tinkernorth.dish.mac</string>
    <key>CFBundleVersion</key>         <string>${VERSION}</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleExecutable</key>      <string>Dish</string>
    <key>CFBundleIconFile</key>        <string>Dish</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>LSMinimumSystemVersion</key>  <string>14.0</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>CFBundleURLTypes</key>
        <array>
            <dict>
                <key>CFBundleURLName</key>
                <string>com.tinkernorth.dish.mac</string>
                <key>CFBundleURLSchemes</key>
                <array>
                    <string>dish</string>
                </array>
            </dict>
        </array>
    <key>NSLocalNetworkUsageDescription</key>
        <string>Dish discovers Satellite servers on your local network.</string>
    <key>NSMicrophoneUsageDescription</key>
        <string>Dish captures a controller’s own microphone: it sends it to the satellite you paired with only while that controller’s mic switch is on, and the inspector’s microphone test shows its level on this Mac and sends nothing.</string>
    <key>NSBonjourServices</key>
        <array><string>_satellite._udp</string><string>_nvstream._tcp</string></array>
    <!-- The crash-reporting address, from the release secret; empty means the
         build cannot send a report whatever the switch says (PRIVACY.md §3). -->
    <key>DishSentryDSN</key>           <string>${DISH_SENTRY_DSN:-}</string>
</dict>
</plist>
PLIST

# Sign the bundle as a whole (ad hoc): the signature then covers Info.plist
# and the resources, and the signing identifier is the bundle identifier, as
# it is for a release build. The linker's signature on the bare executable
# names it "Dish", which the kernel's Local Network rule for
# com.tinkernorth.dish.mac never matched: every flow to the LAN was refused.
codesign --force --sign - "$APP"

echo "Built $APP"
echo "Launch: open $APP"
