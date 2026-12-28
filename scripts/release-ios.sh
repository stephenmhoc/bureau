#!/usr/bin/env bash
# Builds Bureau for iPhone and iPad and uploads it to TestFlight, for internal testers only.
#
#   scripts/release-ios.sh check       only the checks: the API key, and that Apple accepts it
#   scripts/release-ios.sh build       sign and archive, and check the result, uploading nothing
#   scripts/release-ios.sh upload      the same, then upload it
#
# One-time setup is in docs/RELEASING.md, "iPhone and iPad". Settings:
#   ~/.appstoreconnect/appstore.env    ASC_KEY_ID and ASC_ISSUER_ID, one per line, for every app; or set them in the environment
#   ASC_KEY_PATH                       the key's .p8 (~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8)
#   BUREAU_BUILD_NUMBER                CFBundleVersion (default: the commit count of HEAD); each upload needs a new one
#   BUREAU_ALLOW_DIRTY=1               release from a checkout with uncommitted changes
#
# Xcode signs with the API key: it registers the App IDs, their app group, push notifications and data protection, and makes the
# certificates and profiles, so none of that is done by hand. The key is read from its file and never printed.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

readonly TEAM=8G4H6268W7 APP_ID=com.merimerimeri.bureau GROUP=group.com.merimerimeri.bureau
OUT=$ROOT/build/release-ios
ARCHIVE=$OUT/Bureau.xcarchive

die() { echo "release-ios: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

SETTINGS=$HOME/.appstoreconnect/appstore.env
[[ ! -f $SETTINGS ]] || { set -a; . "$SETTINGS"; set +a; }

check() {
  [[ ${ASC_KEY_ID:-} =~ ^[A-Z0-9]{8,14}$ ]] || die "ASC_KEY_ID isn't set in $SETTINGS (docs/RELEASING.md, iPhone and iPad, step 1)"
  [[ ${ASC_ISSUER_ID:-} =~ ^[0-9a-fA-F-]{36}$ ]] || die "ASC_ISSUER_ID isn't set in $SETTINGS (docs/RELEASING.md, iPhone and iPad, step 1)"
  KEY=${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}
  [[ -f $KEY ]] || die "the API key isn't at $KEY (docs/RELEASING.md, iPhone and iPad, step 1)"
  AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
  [[ $KEY == /* ]] || die "ASC_KEY_PATH must be a full path"
  # notarytool only asks who the key is; nothing is submitted.
  local answer
  answer=$(xcrun notarytool history --key "$KEY" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --output-format json 2>&1 >/dev/null) ||
    die "couldn't check the API key with Apple: ${answer:-no reason given}. Check this Mac is online, the key's ID and issuer ID, and that it hasn't been revoked"
  echo "the API key works"
}

build() {
  # First: the project is generated, and what's uploaded must be what's committed.
  xcodegen generate >/dev/null
  [[ $(git branch --show-current) == main && $(git rev-parse --is-shallow-repository) == false ]] || [[ -n ${BUREAU_BUILD_NUMBER:-} ]] ||
    die "build numbers count main's commits; switch to a full clone of main, or set BUREAU_BUILD_NUMBER"
  [[ -n ${BUREAU_ALLOW_DIRTY:-} || -z $(git status --porcelain) ]] || die "uncommitted changes; commit them, or set BUREAU_ALLOW_DIRTY=1"
  BUILD=${BUREAU_BUILD_NUMBER:-$(git rev-list --count HEAD)}
  mkdir -p "$OUT"; rm -rf "$ARCHIVE" "$OUT/export" "$OUT/upload"
  step "Archiving build $BUILD"
  xcodebuild archive -project Bureau.xcodeproj -scheme Bureau -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE" -derivedDataPath build/ios-release "${AUTH[@]}" CURRENT_PROJECT_VERSION="$BUILD" > "$OUT/archive.log" 2>&1 || {
      grep -E "error:" "$OUT/archive.log" | sort -u | head -20 >&2 || true; die "archiving failed; see build/release-ios/archive.log"; }

  step "Signing it for TestFlight"
  export_as export || { grep -E "error:|ERROR" "$OUT/export.log" | sort -u | head -20 >&2 || true; die "signing failed; see build/release-ios/export.log"; }
  rm -rf "$OUT/ipa"; ditto -x -k "$OUT/export/Bureau.ipa" "$OUT/ipa"

  # What would only show up on a phone: a part left without the group can't open the to-dos.
  local app=$OUT/ipa/Payload/Bureau.app b signed push
  [[ $(plutil -extract CFBundleIdentifier raw "$app/Info.plist") == "$APP_ID" ]] || die "archived the wrong app"
  for b in "$app" "$app"/PlugIns/Bureau{Widgets,Share,Notify}.appex; do
    [[ -d $b ]] || die "$(basename "$b") is missing"
    signed=$(codesign -d --entitlements - --xml "$b" 2>/dev/null | plutil -convert json -r -o - -)
    [[ $signed == *"$GROUP"* ]] || die "$(basename "$b") isn't signed for the app group $GROUP"
    [[ $signed == *NSFileProtectionCompleteUntilFirstUserAuthentication* ]] || die "$(basename "$b") isn't signed for data protection"
  done
  # Exporting turns the project's `development` into this. Without it no question reaches the phone.
  push=$(codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -extract aps-environment raw -o - - 2>/dev/null) || push=
  [[ $push == production ]] || die "Bureau.app isn't signed for push notifications (aps-environment is '${push:-missing}'); turn on Push Notifications for $APP_ID (docs/RELEASING.md, Notifications)"
  echo "archived and signed: $(plutil -extract CFBundleShortVersionString raw "$app/Info.plist") ($BUILD)"
}

# Signs the archive for TestFlight and leaves it here (`export`), or uploads it (`upload`).
export_as() {
  cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$1</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/ExportOptions.plist" -exportPath "$OUT/$1" \
    "${AUTH[@]}" > "$OUT/$1.log" 2>&1
}

upload() {
  step "Uploading to TestFlight"
  export_as upload || {
      grep -E "error:|ERROR" "$OUT/upload.log" | sort -u | head -20 >&2 || true
      die "the upload failed; see build/release-ios/upload.log. If it says the app wasn't found, make its record in App Store Connect (docs/RELEASING.md, iPhone and iPad, step 2)"; }
  echo "uploaded. Apple takes a few minutes to process it; then TestFlight on the phone offers it."
}

case ${1:-} in
  check) check ;;
  build) check; build ;;
  upload) check; build; upload ;;
  *) sed -n '2,7p' "$0"; exit 1 ;;
esac
