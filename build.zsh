#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"

out="$PWD/build"
if [[ -L "$out" ]]; then
    print -u2 'Use a local build directory. A symbolic link was found.'
    exit 1
fi
/bin/mkdir -p "$out"
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/91M-build.XXXXXXXX")
trap '/bin/rm -rf -- "$work"' EXIT
bundle="$work/91M Audio Check.app"
resources="$bundle/Contents/Resources"
destination="$out/${bundle:t}"
archive="91M-Audio-Check.zip"
identifier=studio.foi.audiocheck91m
if [[ -L "$destination" || -L "$out/$archive" || -d "$out/$archive" ]]; then
    print -u2 'Unexpected build destination. Move the existing build directory aside.'
    exit 1
fi
if [[ -e "$destination" ]]; then
    previous=$(/usr/bin/plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")
    [[ "$previous" = "$identifier" ]] || { print -u2 "Unexpected app in build directory."; exit 1; }
fi
/bin/mkdir -p "$bundle/Contents/MacOS" "$resources"
flags=(-swift-version 5 -target "$(/usr/bin/uname -m)-apple-macosx13.0" -module-cache-path "$work/Modules")
/usr/bin/plutil -lint Info.plist
/usr/bin/swiftc "${flags[@]}" -framework AppKit icon.swift -o "$work/make-icon"
"$work/make-icon" "$work/Track.iconset" "$PWD/Brand.png"
/usr/bin/iconutil -c icns "$work/Track.iconset" -o "$resources/Track.icns"
/usr/bin/swiftc "${flags[@]}" -O -whole-module-optimization \
    -framework AppKit -framework SwiftUI -framework AudioToolbox \
    Meter.swift Session.swift Views.swift main.swift -o "$bundle/Contents/MacOS/AudioCheck91M"

# Package only the files required at runtime.
/bin/cp -X Info.plist "$bundle/Contents/"
/bin/cp -X Brand.png scan.py watch.py prepare.py "$resources/"
/usr/bin/codesign --force --sign - --identifier "$identifier" --timestamp=none "$bundle"
/usr/bin/codesign --verify --strict --deep "$bundle"
/usr/bin/ditto -c -k --norsrc --keepParent "$bundle" "$work/$archive"

# Keep the previous build until the replacement has passed verification.
if [[ -e "$destination" ]]; then
    /bin/mv "$destination" "$work/previous.app"
fi
install_build() {
    /usr/bin/ditto --norsrc "$bundle" "$destination" || return 1
    # Finder can attach a display attribute when writing an app to a synced folder.
    if /usr/bin/xattr -p com.apple.FinderInfo "$destination" >/dev/null 2>&1; then
        /usr/bin/xattr -d com.apple.FinderInfo "$destination" || return 1
    fi
    /usr/bin/codesign --verify --strict --deep "$destination"
}
if ! install_build; then
    if [[ -e "$destination" ]]; then /bin/mv "$destination" "$work/failed.app"; fi
    if [[ -e "$work/previous.app" ]]; then /bin/mv "$work/previous.app" "$destination"; fi
    exit 1
fi
/bin/mv -f "$work/$archive" "$out/$archive"
print -l "$destination" "$out/$archive"
