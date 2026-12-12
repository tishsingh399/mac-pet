#!/bin/zsh
# Builds MacPet.app next to this script. Run: ./build.sh  then  open MacPet.app
set -e
cd "$(dirname "$0")"
APP=MacPet.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target $(uname -m)-apple-macos14.0 -framework AppKit Sources/*.swift -o "$APP/Contents/MacOS/MacPet"
"$APP/Contents/MacOS/MacPet" --selftest
cp Sprites/egg.png Sprites/puppy.png Sprites/adult.png Sprites/adult_*.png "$APP/Contents/Resources/"
# Other pets: each folder in Sprites/ becomes a choice in the paw menu > Pet
for dir in Sprites/*/(N); do
  mkdir -p "$APP/Contents/Resources/pets/${dir:t}" && cp "$dir"*.png "$APP/Contents/Resources/pets/${dir:t}/"
done
# App icon from the sitting dog: pad to a transparent square, then scale (sips ships with macOS; no Pillow)
mkdir -p icon.iconset
side=$(sips -g pixelWidth -g pixelHeight Sprites/adult_idle_0.png | awk '/pixel/{if($2>m)m=$2}END{print m}')
sips -p $side $side Sprites/adult_idle_0.png --out icon.iconset/square.png >/dev/null
for n in 16 32 128 256 512; do
  sips -z $n $n icon.iconset/square.png --out icon.iconset/icon_${n}x${n}.png >/dev/null
  sips -z $((n*2)) $((n*2)) icon.iconset/square.png --out icon.iconset/icon_${n}x${n}@2x.png >/dev/null
done
rm icon.iconset/square.png
iconutil -c icns icon.iconset -o "$APP/Contents/Resources/MacPet.icns" && rm -rf icon.iconset
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MacPet</string>
  <key>CFBundleDisplayName</key><string>MacPet</string>
  <key>CFBundleIconFile</key><string>MacPet</string>
  <key>CFBundleIdentifier</key><string>com.tinasingh.macpet</string>
  <key>CFBundleExecutable</key><string>MacPet</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>MacPet counts your open browser tabs so the dog can nag you.</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>com.tinasingh.macpet</string>
    <key>CFBundleURLSchemes</key><array><string>macpet</string></array>
  </dict></array>
</dict></plist>
EOF
# Stable identity so macOS keeps the Accessibility/Automation grants across rebuilds.
if security find-identity -v -p codesigning | grep -q "MacPet Dev"; then
  codesign --force --sign "MacPet Dev" --identifier com.tinasingh.macpet "$APP" >/dev/null 2>&1 && echo "signed: MacPet Dev"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true; echo "signed: ad hoc"
fi
# Install where Spotlight and Launchpad can find it
mkdir -p "$HOME/Applications" && rm -rf "$HOME/Applications/$APP" && cp -R "$APP" "$HOME/Applications/" && echo "Installed $HOME/Applications/$APP"
echo "Built $APP"
