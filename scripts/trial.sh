#!/bin/zsh
# Makes "Seal Simple.app" from what is checked out: an optimized build with a
# bundle id, settings and a library of its own (see DemoMode), so it can be open
# next to the installed Seal without reaching its meetings or its keychain.
#
#   scripts/trial.sh <folder to put it in> [<name> <bundle id>]
#
# Its library is ~/Library/Application Support/Seal Simple. To be rid of it,
# throw that folder and the app away.
#
# Two copies can be on one Mac when each has a name and an id of its own. The
# library then goes by that name:
#
#   scripts/trial.sh /Applications "Seal Import" com.yarem.Seal.importtry
#
# DERIVED (build folder) and PACKAGES (checked-out packages) can be set to reuse
# what is already there. Without Xcode's Metal Toolchain the compiled shaders
# are taken from the installed Seal, which only fits while both use the same
# mlx-swift.
set -e
cd "${0:a:h}/.."
out=${1:?where should it go?}
derived=${DERIVED:-$PWD/.derived/trial}
name=${2:-Seal Simple}
id=${3:-com.yarem.Seal.try}
# The library and the settings follow from these two, so neither may be the
# installed Seal's, and a second copy may not share either with the first.
[[ $name == "Seal "[^[:space:]]* && $name != */* ]] || { echo "The name has to be like \"Seal Import\"."; exit 1; }
[[ $id == com.yarem.Seal.?* ]] || { echo "The bundle id has to be like com.yarem.Seal.importtry."; exit 1; }
[[ $# -ne 2 ]] || { echo "A copy with a name of its own needs a bundle id of its own too."; exit 1; }
team=S4M9R72TXR
inside=Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib

extra=()
if ! xcodebuild -showComponent MetalToolchain 2>/dev/null | grep -qi "status: installed"; then
  extra+=("EXCLUDED_SOURCE_FILE_NAMES=*.metal")
  shaders=/Applications/Seal.app/$inside
  [ -f $shaders ] || { echo "No Metal Toolchain, and no installed Seal to take the shaders from."; exit 1; }
fi
[ -n "$PACKAGES" ] && extra+=(-clonedSourcePackagesDirPath "$PACKAGES" -disableAutomaticPackageResolution)

mkdir -p $derived
nice -n 5 xcodebuild -project LocalScribe.xcodeproj -scheme LocalScribe -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath $derived \
  -skipPackagePluginValidation -skipMacroValidation $extra \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SEAL_TRIAL' \
  build > $derived/trial.log 2>&1 || true
grep -q "BUILD SUCCEEDED" $derived/trial.log || { grep "error:" $derived/trial.log | sort -u | head; echo "It didn't build: $derived/trial.log"; exit 1; }

app="$out/$name.app"
mkdir -p "$out" && rm -rf "$app" && ditto $derived/Build/Products/Release/Seal.app "$app"
if [ -n "$shaders" ]; then mkdir -p "$app/${inside:h}" && cp $shaders "$app/$inside"; fi
for pair in "CFBundleIdentifier $id" "CFBundleName $name"; do
  /usr/libexec/PlistBuddy -c "Set :${pair%% *} ${pair#* }" "$app/Contents/Info.plist"
done
/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string $name" "$app/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $name" "$app/Contents/Info.plist"

# Signed inside out, the way macOS checks it, so its permissions stay with it.
# SIGN=- signs without a certificate, for a machine that has none (GitHub's).
# Such a copy goes without the Hardened Runtime, which would refuse to load
# Sparkle into it, and macOS asks for its permissions again after every build.
who=${SIGN:-$(security find-identity -v -p codesigning | grep "Developer ID Application.*$team" | head -1 | awk '{print $2}')}
[ -n "$who" ] || { echo "No Developer ID certificate to sign it with."; exit 1; }
runtime=(--options runtime)
[ "$who" = - ] && runtime=()
sign() { codesign --force $runtime --timestamp=none --sign $who "$@" 2>&1 | grep -v "replacing existing signature" || true; }
for part in "$app"/Contents/Frameworks/**/*.(xpc|app)(N) "$app"/Contents/Frameworks/**/Autoupdate(N) \
            "$app"/Contents/Frameworks/*.framework(N) "$app"/Contents/Resources/*.bundle(N); do sign "$part"; done
sign --entitlements Support/Seal.entitlements "$app"
codesign --verify --deep --strict "$app" && echo "Made $app"
