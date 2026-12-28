#!/usr/bin/env bash
# Builds a Bureau for Mac release: a Developer ID signed, notarized and stapled DMG with the `bureau` CLI inside,
# signed for Sparkle, plus the updated feed. Uploads nothing unless asked to with `publish`.
#
#   scripts/release-mac.sh check              only the checks: identity, notarization, Sparkle key, profiles
#   scripts/release-mac.sh profiles           register the two App IDs and make their Developer ID profiles
#   scripts/release-mac.sh <version>          build build/release/mac/Bureau-<version>.dmg and update deploy/mac/appcast.xml
#   scripts/release-mac.sh publish <version>  put that DMG and the feed in a public GitHub release (docs/RELEASING.md, "Hosting")
#
# One-time setup is in docs/RELEASING.md. Settings, all optional:
#   ~/.appstoreconnect/appstore.env  ASC_KEY_ID and ASC_ISSUER_ID, the App Store Connect key release-ios.sh uses; notarizes too
#   BUREAU_NOTARY_PROFILE   a notarytool keychain profile to notarize with instead of that key
#   BUREAU_SPARKLE_ACCOUNT  login Keychain account of the Sparkle EdDSA key (bureau)
#   BUREAU_MAC_PROFILE      Developer ID profile for com.merimerimeri.bureau.mac (.dev/profiles/Bureau_Mac.provisionprofile)
#   BUREAU_CLI_PROFILE      Developer ID profile for com.merimerimeri.bureau.cli (.dev/profiles/Bureau_CLI.provisionprofile)
#   BUREAU_BUILD_NUMBER     CFBundleVersion (default: the commit count of HEAD); must beat every build in the feed
#   BUREAU_RELEASE_NOTES    a file of HTML for the update dialog (default: a generic line)
#   BUREAU_ALLOW_DIRTY=1    release from a checkout with uncommitted changes
#
# Never prints a secret: the signing key and the EdDSA private key stay in the Keychain and the API key in its file,
# and every tool here reads them from there.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

readonly TEAM=8G4H6268W7
readonly APP_ID=com.merimerimeri.bureau.mac
readonly CLI_ID=com.merimerimeri.bureau.cli
readonly MIN_MACOS=26.0
readonly REPO=stephenmhoc/bureau
SETTINGS=$HOME/.appstoreconnect/appstore.env
[[ ! -f $SETTINGS ]] || { set -a; . "$SETTINGS"; set +a; }
export ASC_KEY_PATH=${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID:-}.p8}
if [[ -n ${BUREAU_NOTARY_PROFILE:-} ]]; then NOTARY=(--keychain-profile "$BUREAU_NOTARY_PROFILE")
else NOTARY=(--key "$ASC_KEY_PATH" --key-id "${ASC_KEY_ID:-}" --issuer "${ASC_ISSUER_ID:-}"); fi
SPARKLE_ACCOUNT=${BUREAU_SPARKLE_ACCOUNT:-bureau}
MAC_PROFILE=${BUREAU_MAC_PROFILE:-$ROOT/.dev/profiles/Bureau_Mac.provisionprofile}
CLI_PROFILE=${BUREAU_CLI_PROFILE:-$ROOT/.dev/profiles/Bureau_CLI.provisionprofile}
OUT=$ROOT/build/release
DIST=$OUT/mac
APPCAST=$ROOT/deploy/mac/appcast.xml
PACKAGES=$OUT/packages

die() { echo "release-mac: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

# A project.yml build setting of BureauMac, as written there.
setting() { awk -v k="$1:" '$1 == k { $1 = ""; sub(/^ +/, ""); gsub(/^"|"$/, ""); print; exit }' project.yml; }
FEED_URL=$(setting BUREAU_SPARKLE_FEED_URL)
PUBLIC_KEY=$(setting BUREAU_SPARKLE_PUBLIC_KEY)

# MARK: Checks

problems=()
problem() { problems+=("$1"); }

IDENTITY=""
check_identity() {
  # The SHA-1 of the one Developer ID Application identity for the team, so codesign never has to guess.
  local found
  found=$(security find-identity -v -p codesigning | grep "\"Developer ID Application: .*($TEAM)\"" || true)
  if [[ -z $found ]]; then
    problem "No \"Developer ID Application: … ($TEAM)\" signing identity in the Keychain. Create one in Xcode: Settings → Accounts → Manage Certificates → + → Developer ID Application. (docs/RELEASING.md, step 1)"
  elif (( $(wc -l <<< "$found") > 1 )); then
    problem "More than one Developer ID Application identity for $TEAM; delete the old one in Keychain Access:
$(sed 's/^/    /' <<< "$found")"
  else
    IDENTITY=$(awk '{ print $2 }' <<< "$found")
  fi
}

check_notary() {
  # Asks Apple, so a revoked key shows up now, not after a 20 minute build.
  if ! xcrun notarytool history "${NOTARY[@]}" --output-format json >/dev/null 2>&1; then
    problem "Apple didn't accept the notarization credentials. Check ASC_KEY_ID and ASC_ISSUER_ID in $SETTINGS, the
  key at $ASC_KEY_PATH, and that this Mac is online. (docs/RELEASING.md, iPhone and iPad, step 1)"
  fi
}

SPARKLE_BIN=""
check_sparkle() {
  # Sparkle's tools ship in its binary package; resolving it fetches them without building anything.
  if [[ ! -x $PACKAGES/artifacts/sparkle/Sparkle/bin/sign_update ]]; then
    xcodebuild -resolvePackageDependencies -project Bureau.xcodeproj -scheme BureauMac \
      -clonedSourcePackagesDirPath "$PACKAGES" > "$OUT/resolve.log" 2>&1 || {
        problem "Couldn't fetch the Sparkle package (see build/release/resolve.log)."; return; }
  fi
  SPARKLE_BIN=$(dirname "$(find "$PACKAGES/artifacts" -path '*/bin/sign_update' -type f | head -1)")
  [[ -x $SPARKLE_BIN/generate_keys ]] || { problem "Sparkle's generate_keys and sign_update weren't found in $PACKAGES."; return; }

  local keychain_key
  if ! keychain_key=$("$SPARKLE_BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -p 2>/dev/null) || [[ -z $keychain_key ]]; then
    problem "No Sparkle EdDSA key in the login Keychain under the account \"$SPARKLE_ACCOUNT\". Make one with
    $SPARKLE_BIN/generate_keys --account $SPARKLE_ACCOUNT
  then put the public key it prints in project.yml as BUREAU_SPARKLE_PUBLIC_KEY. (docs/RELEASING.md, step 3)"
  elif [[ -z $PUBLIC_KEY ]]; then
    problem "BUREAU_SPARKLE_PUBLIC_KEY in project.yml is empty. Set it to the Keychain key's public half:
    $SPARKLE_BIN/generate_keys --account $SPARKLE_ACCOUNT -p"
  elif [[ $keychain_key != "$PUBLIC_KEY" ]]; then
    problem "BUREAU_SPARKLE_PUBLIC_KEY in project.yml isn't the public half of the Keychain's \"$SPARKLE_ACCOUNT\" key, so installed copies would refuse this update. Never change the key of a shipped app; restore the original private key instead."
  fi
  [[ -n $FEED_URL ]] || problem "BUREAU_SPARKLE_FEED_URL in project.yml is empty."
}

# Checks a Developer ID profile for one bundle id, and keeps its name and UUID for xcodebuild.
read -r -d '' PROFILE_PY <<'EOF' || true
import plistlib, sys, datetime
want = sys.argv[1]
try:
    p = plistlib.loads(sys.stdin.buffer.read())
except Exception:
    sys.exit("it isn't a provisioning profile")
ent = p.get("Entitlements", {})
if ent.get("com.apple.application-identifier") != want:
    sys.exit(f"it is for {ent.get('com.apple.application-identifier')}, not {want}")
if not p.get("ProvisionsAllDevices"):
    sys.exit("it isn't a Developer ID profile (it lists devices)")
if "keychain-access-groups" not in ent:
    sys.exit("it doesn't allow keychain-access-groups")
if p["ExpirationDate"].replace(tzinfo=datetime.timezone.utc) <= datetime.datetime.now(datetime.timezone.utc):
    sys.exit("it has expired; make a new one")
print(p["UUID"])
print(p["Name"])
EOF
PROFILE_NAME=(); PROFILE_UUID=()
check_profile() {
  local file=$1 bundle=$2 label=$3 result
  if [[ ! -f $file ]]; then
    problem "No Developer ID provisioning profile for $bundle at $file. Make both with
    scripts/release-mac.sh profiles
  once the Developer ID certificate is in the Keychain. (docs/RELEASING.md, step 2)"
    return
  fi
  if ! result=$(security cms -D -i "$file" 2>/dev/null | python3 -I -c "$PROFILE_PY" "$TEAM.$bundle" 2>&1); then
    [[ -n $result ]] || result="it is not a provisioning profile"
    problem "$file can't be used: $result."
    return
  fi
  PROFILE_UUID[$label]=$(sed -n 1p <<< "$result")
  PROFILE_NAME[$label]=$(sed -n 2p <<< "$result")
}

check_all() {
  mkdir -p "$OUT"
  for tool in xcodebuild xcodegen hdiutil swift python3 xmllint; do
    command -v "$tool" >/dev/null || problem "$tool isn't installed."
  done
  check_identity
  check_notary
  check_sparkle
  check_profile "$MAC_PROFILE" "$APP_ID" 0
  check_profile "$CLI_PROFILE" "$CLI_ID" 1
  if (( ${#problems[@]} )); then
    echo "release-mac: not ready to release:" >&2
    for p in "${problems[@]}"; do printf '\n  - %s\n' "$p" >&2; done
    echo >&2
    exit 1
  fi
  echo "Ready: Developer ID identity, notarization, Sparkle key \"$SPARKLE_ACCOUNT\", both profiles."
}

# MARK: Steps

# Notarizes a file and fails with Apple's log if it isn't accepted.
notarize() {
  local file=$1 result id status
  result=$(xcrun notarytool submit "$file" "${NOTARY[@]}" --wait --output-format json)
  id=$(python3 -I -c 'import json,sys; print(json.load(sys.stdin)["id"])' <<< "$result")
  status=$(python3 -I -c 'import json,sys; print(json.load(sys.stdin)["status"])' <<< "$result")
  if [[ $status != Accepted ]]; then
    xcrun notarytool log "$id" "${NOTARY[@]}" >&2 || true
    die "notarization of $(basename "$file") came back $status (submission $id)"
  fi
  echo "notarized $(basename "$file") ($id)"
}

install_profile() {
  # Where xcodebuild looks for profiles named by PROVISIONING_PROFILE_SPECIFIER in project.yml (Xcode 16 and later).
  local dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
  mkdir -p "$dir"
  cp "$1" "$dir/$2.provisionprofile"
}

# `bureau` in an app-like wrapper, so it can carry the provisioning profile that authorizes its keychain access group.
# See docs/RELEASING.md, "The CLI and the Keychain".
build_cli() {
  local wrapper=$OUT/cli/bureau.app ent=$OUT/cli/bureau.entitlements
  # Apple silicon only, like macOS 26's successors; x86_64 is deprecated and warns.
  local swiftbuild=(swift build -c release --package-path CLI --scratch-path "$OUT/cli-build" --arch arm64)
  step "Building the bureau CLI (release, arm64)"
  "${swiftbuild[@]}" > "$OUT/cli.log" 2>&1 || {
    grep -E "error:" "$OUT/cli.log" | sort -u >&2; die "the CLI didn't build; see build/release/cli.log"; }
  rm -rf "$OUT/cli"; mkdir -p "$wrapper/Contents/MacOS"
  cp "$("${swiftbuild[@]}" --show-bin-path)/bureau" "$wrapper/Contents/MacOS/bureau"
  cp "$CLI_PROFILE" "$wrapper/Contents/embedded.provisionprofile"
  cat > "$wrapper/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>$CLI_ID</string>
	<key>CFBundleName</key><string>bureau</string>
	<key>CFBundleExecutable</key><string>bureau</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>$BUILD</string>
	<key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
	<key>LSUIElement</key><true/>
</dict>
</plist>
EOF
  # The App ID and team are required alongside any entitlement a profile authorizes.
  cat > "$ent" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.application-identifier</key><string>$TEAM.$CLI_ID</string>
	<key>com.apple.developer.team-identifier</key><string>$TEAM</string>
	<key>keychain-access-groups</key><array><string>$TEAM.$CLI_ID</string></array>
</dict>
</plist>
EOF
  codesign --force --sign "$IDENTITY" --options runtime --timestamp --entitlements "$ent" "$wrapper"
  codesign --verify --strict "$wrapper"
}

build_app() {
  local archive=$OUT/Bureau.xcarchive export=$OUT/export built
  step "Archiving Bureau $VERSION ($BUILD) as $APP_ID"
  install_profile "$MAC_PROFILE" "${PROFILE_UUID[0]}"
  rm -rf "$archive" "$export"
  xcodebuild archive -project Bureau.xcodeproj -scheme BureauMac -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$archive" -clonedSourcePackagesDirPath "$PACKAGES" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" DEVELOPMENT_TEAM=$TEAM \
    BUREAU_MAC_PROFILE_NAME="${PROFILE_NAME[0]}" BUREAU_BUNDLE_ID=$APP_ID \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" > "$OUT/archive.log" 2>&1 || {
      grep -E " error:" "$OUT/archive.log" | sort -u >&2; die "archive failed; see build/release/archive.log"; }
  built=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$archive/Products/Applications/Bureau.app/Contents/Info.plist")
  [[ $built == "$APP_ID" ]] || die "archived $built, not $APP_ID"

  step "Exporting for Developer ID"
  cat > "$OUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>developer-id</string>
	<key>teamID</key><string>$TEAM</string>
	<key>signingStyle</key><string>manual</string>
	<key>signingCertificate</key><string>$IDENTITY</string>
	<key>provisioningProfiles</key><dict><key>$APP_ID</key><string>${PROFILE_NAME[0]}</string></dict>
</dict>
</plist>
EOF
  xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$OUT/ExportOptions.plist" \
    -exportPath "$export" > "$OUT/export.log" 2>&1 || { tail -20 "$OUT/export.log" >&2; die "export failed"; }
  APP=$export/Bureau.app

  # The CLI goes in after export, so the app is signed once more around it, with its own entitlements unchanged.
  step "Embedding the CLI and re-signing Bureau.app"
  mkdir -p "$APP/Contents/Helpers"
  ditto "$OUT/cli/bureau.app" "$APP/Contents/Helpers/bureau.app"
  codesign -d --entitlements - --xml "$APP" > "$OUT/app.entitlements" 2>/dev/null
  codesign --force --sign "$IDENTITY" --options runtime --timestamp --entitlements "$OUT/app.entitlements" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
}

notarize_and_package() {
  local dmg=$DIST/Bureau-$VERSION.dmg stage=$OUT/dmg
  step "Notarizing Bureau.app"
  ditto -c -k --keepParent "$APP" "$OUT/Bureau-notarize.zip"
  notarize "$OUT/Bureau-notarize.zip"
  xcrun stapler staple "$APP"

  step "Making and notarizing the DMG"
  rm -rf "$stage"; mkdir -p "$stage" "$DIST"
  ditto "$APP" "$stage/Bureau.app"
  ln -s /Applications "$stage/Applications"
  rm -f "$dmg"
  hdiutil create -volname Bureau -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null
  codesign --sign "$IDENTITY" --timestamp "$dmg"
  notarize "$dmg"
  xcrun stapler staple "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
  spctl --assess --type execute --verbose=2 "$APP"
  cp "$dmg" "$DIST/Bureau.dmg"   # a stable name for a "latest" download link
  DMG=$dmg
}

# The newest build number in the feed, or 0.
feed_build() {
  [[ -f $APPCAST ]] || { echo 0; return; }
  python3 -I - "$APPCAST" <<'EOF'
import sys, xml.etree.ElementTree as ET
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
builds = [int(e.text) for e in ET.parse(sys.argv[1]).iter(ns + "version") if (e.text or "").isdigit()]
print(max(builds, default=0))
EOF
}

update_appcast() {
  local signature notes
  step "Signing the update and writing the feed"
  # sign_update reads the private key from the Keychain itself and prints only the signature and length.
  signature=$("$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$DMG")
  if [[ -n ${BUREAU_RELEASE_NOTES:-} ]]; then notes=$(cat "$BUREAU_RELEASE_NOTES"); else notes="<p>Bug fixes and improvements.</p>"; fi
  mkdir -p "$(dirname "$APPCAST")"
  APPCAST_SIGNATURE=$signature APPCAST_NOTES=$notes python3 -I - "$APPCAST" "$VERSION" "$BUILD" "$MIN_MACOS" \
    "https://github.com/$REPO/releases/download/v$VERSION-mac/Bureau-$VERSION.dmg" "$FEED_URL" <<'EOF'
import os, re, sys, email.utils, xml.etree.ElementTree as ET
path, version, build, min_os, url, feed = sys.argv[1:]
SP = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SP)
m = re.search(r'sparkle:edSignature="([^"]+)"\s+length="(\d+)"', os.environ["APPCAST_SIGNATURE"])
if not m:
    sys.exit("sign_update printed no signature")
if os.path.exists(path):
    tree = ET.parse(path)
else:
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Bureau"
    ET.SubElement(channel, "link").text = feed
    ET.SubElement(channel, "description").text = "Updates for Bureau for Mac."
    ET.SubElement(channel, "language").text = "en"
    tree = ET.ElementTree(rss)
channel = tree.getroot().find("channel")
items = channel.findall("item")
for old in items:                       # a rebuilt version replaces its entry
    if old.findtext(f"{{{SP}}}shortVersionString") == version:
        channel.remove(old)
item = ET.Element("item")
ET.SubElement(item, "title").text = f"Version {version}"
ET.SubElement(item, "pubDate").text = email.utils.formatdate(usegmt=True)
ET.SubElement(item, f"{{{SP}}}version").text = build
ET.SubElement(item, f"{{{SP}}}shortVersionString").text = version
ET.SubElement(item, f"{{{SP}}}minimumSystemVersion").text = min_os
ET.SubElement(item, "description").text = os.environ["APPCAST_NOTES"]   # escaped HTML, which Sparkle reads
ET.SubElement(item, "enclosure", {"url": url, "length": m.group(2), "type": "application/octet-stream",
                                  f"{{{SP}}}edSignature": m.group(1)})
first = next((i for i, e in enumerate(channel) if e.tag == "item"), len(channel))
channel.insert(first, item)
for extra in channel.findall("item")[10:]:  # Sparkle needs only the newest; keep a little history
    channel.remove(extra)
ET.indent(tree, "  ")
tree.write(path, encoding="utf-8", xml_declaration=True)
EOF
  xmllint --noout "$APPCAST"
}

publish() {
  local version=$1 tag=v$1-mac dmg=$DIST/Bureau-$1.dmg base=https://github.com/$REPO/releases feed latest
  [[ -f $dmg ]] || die "no $dmg; run scripts/release-mac.sh $version first"
  grep -q "/$tag/Bureau-$version.dmg" "$APPCAST" || die "deploy/mac/appcast.xml has no entry for $version"
  grep -q "length=\"$(stat -f %z "$dmg")\"" "$APPCAST" || die "$dmg isn't the file deploy/mac/appcast.xml was signed for"
  xcrun stapler validate -q "$dmg" || die "$dmg isn't notarized"
  [[ -z $(git status --porcelain -- deploy/mac/appcast.xml) ]] || die "commit deploy/mac/appcast.xml first"
  [[ $(gh repo view "$REPO" --json visibility --jq .visibility) == PUBLIC ]] ||
    die "$REPO is private, so nobody could download this and no installed copy could update"
  git fetch -q origin main
  git merge-base --is-ancestor HEAD origin/main || die "push main first; the release is tagged from it"
  latest=$(newest_version)
  [[ $latest == "$version" ]] || die "the feed's newest version is $latest; publishing $version would send people back to it"
  ! gh release view "$tag" --repo "$REPO" >/dev/null 2>&1 || die "$tag is already released; make a new version"

  # A draft until every file is up, so the feed never points at one that isn't there. Bureau.dmg is the same file under
  # a name that doesn't change, for a link to whatever is newest.
  cp "$dmg" "$DIST/Bureau.dmg"
  gh release create "$tag" --repo "$REPO" --draft --target "$(git rev-parse HEAD)" --title "Bureau for Mac $version" \
    --notes "Requires macOS 26 on Apple silicon, and your own Bureau server. Open the DMG and drag Bureau to Applications." \
    "$dmg" "$DIST/Bureau.dmg" "$APPCAST"
  gh release edit "$tag" --repo "$REPO" --draft=false --latest

  # As a stranger's Mac sees it: no GitHub sign-in.
  feed=$(curl -fsSL --retry 5 --retry-all-errors "$FEED_URL") || die "released, but $FEED_URL doesn't answer"
  [[ $feed == *"/$tag/Bureau-$version.dmg"* ]] || die "released, but $FEED_URL doesn't have $version yet"
  curl -fsSL --retry 5 --retry-all-errors -o "$OUT/downloaded.dmg" "$base/latest/download/Bureau.dmg"
  cmp "$OUT/downloaded.dmg" "$dmg" || die "released, but the DMG GitHub serves isn't the one built"
  rm "$OUT/downloaded.dmg"
  echo "Published $version: $base/latest/download/Bureau.dmg"
}

newest_version() {
  python3 -I - "$APPCAST" <<'EOF'
import sys, xml.etree.ElementTree as ET
print(ET.parse(sys.argv[1]).findtext(".//{http://www.andymatuschak.org/xml-namespaces/sparkle}shortVersionString"))
EOF
}

# MARK: Main

case ${1:-} in
  check) check_all ;;
  profiles)
    check_identity
    [[ -n $IDENTITY ]] || die "${problems[0]}"
    python3 -I scripts/mac-profiles.py make "$IDENTITY" "$(dirname "$MAC_PROFILE")" ;;
  publish) [[ -n ${2:-} ]] || die "usage: $0 publish <version>"; publish "$2" ;;
  ""|-h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *)
    VERSION=$1
    [[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the version must look like 1.2.3, not \"$VERSION\""
    BUILD=${BUREAU_BUILD_NUMBER:-$(git rev-list --count HEAD)}
    [[ $BUILD =~ ^[0-9]+$ ]] || die "the build number must be a whole number, not \"$BUILD\""
    if [[ -z ${BUREAU_ALLOW_DIRTY:-} && -n $(git status --porcelain) ]]; then
      problem "The checkout has uncommitted changes; commit them, or set BUREAU_ALLOW_DIRTY=1."
    fi
    newest=$(feed_build)
    (( BUILD > newest )) || problem "Build $BUILD isn't newer than build $newest in deploy/mac/appcast.xml, so Sparkle would ignore it. Set BUREAU_BUILD_NUMBER."
    check_all
    xcodegen generate >/dev/null
    build_cli
    build_app
    notarize_and_package
    update_appcast
    step "Done"
    echo "  $DMG"
    echo "  deploy/mac/appcast.xml (build $BUILD)"
    echo "Commit and push the feed, then: scripts/release-mac.sh publish $VERSION"
    ;;
esac
