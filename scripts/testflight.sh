#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/../FamilyCost"
[[ "${GITHUB_REF:-}" == refs/heads/codex/i4-trial-experience && "${RUNNER_OS:-}" == macOS ]]
dir="${RUNNER_TEMP:?}/familycost-tf"
archive="$dir/FamilyCost.xcarchive"
keychain="$dir/signing.keychain-db"
profile_dirs=("$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
              "$HOME/Library/MobileDevice/Provisioning Profiles")
build=$((100 + GITHUB_RUN_NUMBER))
mkdir -p "$dir"
if [[ "$1" == clean ]]; then
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  for index in "${!profile_dirs[@]}"; do
    log="$dir/installed-$index"
    [[ -f "$log" ]] || continue
    while read -r uuid; do
      if [[ "$uuid" =~ ^[a-fA-F0-9-]{36}$ ]]; then rm -f "${profile_dirs[$index]}/$uuid.mobileprovision"; fi
    done < "$log"
    rm -f "$log"
  done
  rm -f "$dir"/*.mobileprovision "$dir"/*.p12 "$dir"/*.p8 "$dir"/*.plist
  exit 0
fi

xcode=$(find /Applications -maxdepth 1 -type d -name 'Xcode_26*.app' | sort -V | tail -1)
if [[ -n "$xcode" ]]; then export DEVELOPER_DIR="$xcode/Contents/Developer"; fi
xcodebuild -version
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
[[ "${sdk%%.*}" -ge 26 ]] || { echo "iOS SDK 26 or newer required"; exit 1; }

case "$1" in
  sign)
    [[ -s "$dir/Package.resolved" ]] || { echo "Simulator dependency lock missing"; exit 1; }
    printf '%s' "${IOS_APP_PROFILE_BASE64:?}" | base64 -D > "$dir/app.mobileprovision"
    printf '%s' "${IOS_WIDGET_PROFILE_BASE64:?}" | base64 -D > "$dir/widget.mobileprovision"
    printf '%s' "${IOS_DIST_P12_BASE64:?}" | base64 -D > "$dir/signing.p12"
    unset IOS_APP_PROFILE_BASE64 IOS_WIDGET_PROFILE_BASE64 IOS_DIST_P12_BASE64
    password=$(openssl rand -hex 32)
    security create-keychain -p "$password" "$keychain"
    security set-keychain-settings -lut 3600 "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    security import "$dir/signing.p12" -k "$keychain" -P "${IOS_DIST_P12_PASSWORD:?}" -T /usr/bin/codesign -T /usr/bin/security
    unset IOS_DIST_P12_PASSWORD
    rm -f "$dir/signing.p12"
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
    unset password
    security list-keychains -d user -s "$keychain"
    for name in app widget; do
      security cms -D -i "$dir/$name.mobileprovision" -o "$dir/$name.plist"
    done
    python3 ../scripts/testflight.py sign "$dir" "${profile_dirs[@]}"
    flags=(CODE_SIGNING_ALLOWED=YES)
    ;;
  upload)
    [[ "${ASC_KEY_ID:?}" =~ ^[A-Za-z0-9]{10}$ && "${ASC_ISSUER_ID:?}" =~ ^[A-Fa-f0-9-]{36}$ ]]
    key="$dir/AuthKey_$ASC_KEY_ID.p8"
    printf '%s' "${ASC_KEY_P8_BASE64:?}" | base64 -D > "$key"
    unset ASC_KEY_P8_BASE64
    openssl pkey -in "$key" -noout -check >/dev/null
    start=$SECONDS
    xcodebuild -exportArchive -archivePath "$archive" -exportPath "$dir/export" \
      -exportOptionsPlist "$dir/ExportOptions.plist" -authenticationKeyPath "$key" \
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    {
      echo "Export and upload: $((SECONDS-start))s"
      echo
      echo "Apple received build $build at $(date -u +%FT%TZ). Check TestFlight processing separately."
    } >> "$GITHUB_STEP_SUMMARY"
    exit 0
    ;;
  check|simulate)
    python3 ../scripts/testflight.py check
    flags=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO) ;;
  *) exit 2 ;;
esac

if [[ "$1" != sign ]]; then
  curl --retry 3 -fsSL https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip -o "$dir/xcodegen.zip"
fi
echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  $dir/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$dir/xcodegen.zip" -d "$dir/gen-$1"
generator=$(find "$dir/gen-$1" -type f -name xcodegen | head -1)
chmod +x "$generator"
"$generator" generate
lock="FamilyCost.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
if [[ "$1" == sign ]]; then
  mkdir -p "$(dirname "$lock")"
  cp "$dir/Package.resolved" "$lock"
  flags+=(-onlyUsePackageVersionsFromResolvedFile)
fi
if [[ "$1" != simulate ]]; then
  # Each target has its own bundle ID and provisioning profile.
  start=$SECONDS
  xcodebuild -quiet archive -project FamilyCost.xcodeproj -scheme FamilyCostVerify \
    -configuration Release -destination 'generic/platform=iOS' -archivePath "$archive" \
    CURRENT_PROJECT_VERSION="$build" "${flags[@]}"
  python3 ../scripts/testflight.py verify "$dir" "$build" "$1"
  echo "Archive ($1): $((SECONDS-start))s" >> "$GITHUB_STEP_SUMMARY"
fi
if [[ "$1" != sign ]]; then
  start=$SECONDS
  python3 ../scripts/testflight_simulator.py
  [[ -s "$lock" ]]
  cp "$lock" "$dir/Package.resolved"
  echo "Simulator build + iPhone and iPad checks: $((SECONDS-start))s" >> "$GITHUB_STEP_SUMMARY"
fi
