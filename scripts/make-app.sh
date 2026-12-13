#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

flags="-c release -Xswiftc -gnone -Xswiftc -file-prefix-map -Xswiftc $PWD=. -Xlinker -S"
swift build $flags
app=build/MaXDR.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build $flags --show-bin-path)/MaXDR" "$app/Contents/MacOS/MaXDR"
cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>io.github.guosasipo.MaXDR</string>
	<key>CFBundleName</key><string>MaXDR</string>
	<key>CFBundleExecutable</key><string>MaXDR</string>
	<key>CFBundleShortVersionString</key><string>0.1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>27.0</string>
	<key>LSUIElement</key><true/>
</dict>
</plist>
EOF
codesign --force --sign - "$app"
echo "$app"
