# Releasing Bureau

The iPhone and iPad app goes to TestFlight, for internal testers only. The Mac app is a DMG, below. Neither is ever in
the App Store.

## iPhone and iPad

```sh
scripts/release-ios.sh check     # is the API key there, and does Apple accept it
scripts/release-ios.sh upload    # sign, archive, check and upload the commit checked out
```

The build number is the commit count, so each upload needs a new commit (or `BUREAU_BUILD_NUMBER`). TestFlight builds
stop opening after 90 days; upload again before then. The to-dos are on the server and in the app's own database, and
survive an update.

One-time setup:

1. **An App Store Connect API key.** [App Store Connect](https://appstoreconnect.apple.com) → Users and Access →
   Integrations → App Store Connect API → Team Keys, with the **Admin** role, which signing needs. The key Quill
   releases with will do, if its `.p8` was kept; it can be downloaded only once. Then:

   ```sh
   mkdir -p ~/.appstoreconnect/private_keys && mv ~/Downloads/AuthKey_*.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/*.p8
   printf 'ASC_KEY_ID=%s\nASC_ISSUER_ID=%s\n' <Key ID> <Issuer ID> > .dev/appstore.env
   ```

2. **The app's record.** Run `scripts/release-ios.sh build` first, which registers the App IDs. Then in App Store Connect →
   Apps → + → New App: iOS, bundle ID `com.merimerimeri.bureau`, any SKU, and a name nobody else in the App Store has,
   such as "Bureau by Merimerimeri" (the Home Screen says Bureau whatever it is). Apple's API can't do this.
3. **A tester.** In the app's TestFlight tab, make an internal testing group with automatic distribution and add
   yourself. Install TestFlight on the iPhone and iPad.

Then connect each device to the server: the first with `scripts/deploy.sh new-token <name>`, which puts its setup link
on the clipboard, and the rest from Settings › Devices › Add a Device on a device that's already set up.

Not tried yet: signing with the key. If archiving says the team has no devices, register one first (developer.apple.com →
Devices → +, or plug the iPhone in and open it in Xcode's Devices window). If Xcode doesn't register the app group by itself, add
`group.com.merimerimeri.bureau` under Identifiers → App Groups and turn it on for `com.merimerimeri.bureau` and its
`.widgets`, `.share` and `.notify` App IDs.

## Mac

Bureau for Mac ships as a Developer ID signed, notarized DMG that updates itself with Sparkle. It's
never in the App Store. The `bureau` CLI ships inside it, signed with its own keychain access group.
One command makes a release once the one-time setup below is done:

```sh
scripts/release-mac.sh check           # the checks alone, in seconds
scripts/release-mac.sh 0.2.0           # build, sign, notarize, staple, sign the update, write the feed
scripts/release-mac.sh publish 0.2.0   # copy the DMG and the feed to the server
```

Local builds are untouched by all of this: Debug and Release builds from Xcode or `scripts/test-mac.sh` stay
`com.merimerimeri.bureau.mac.dev`, ad-hoc or team signed, and never start Sparkle (`BureauMac/App/Updates.swift`
checks the bundle id, `DEBUG` and that the feed and key are set). Only `release-mac.sh` sets
`BUREAU_BUNDLE_ID=com.merimerimeri.bureau.mac`, and it refuses an archive that comes out as anything else.

## One-time setup

Do these by hand, in order. Nothing here is committed except the public key in step 4. `scripts/release-mac.sh check`
says which are still missing.

### 1. The Developer ID Application certificate

In Xcode: **Settings → Accounts**, select the Apple ID of team `8G4H6268W7`, **Manage Certificates…**, then **+ →
Developer ID Application**. Only the Account Holder can make one. Xcode puts the certificate and its private key
in the login Keychain. Check:

```sh
security find-identity -v -p codesigning | grep "Developer ID Application"
```

Back it up: in Keychain Access, export "Developer ID Application: … (8G4H6268W7)" with its key as a `.p12` into a
password manager. Apple allows only a few of these per team, and a lost key can't be recovered.

### 2. The notarization credentials

Make an app-specific password at [account.apple.com](https://account.apple.com) → Sign-In and Security →
App-Specific Passwords, then store it in the Keychain as a notarytool profile. It asks for the password; don't put
it on the command line.

```sh
xcrun notarytool store-credentials bureau-notary --apple-id <your Apple ID> --team-id 8G4H6268W7
```

The script uses the profile `bureau-notary`; set `BUREAU_NOTARY_PROFILE` to use another name. (An App Store
Connect API key works too: `store-credentials bureau-notary --key AuthKey_….p8 --key-id … --issuer …`.)

### 3. Two App IDs and their Developer ID profiles

Both the app and the CLI claim `keychain-access-groups`, a restricted entitlement that only a provisioning
profile can authorize, so each needs an App ID and a Developer ID profile. At
[developer.apple.com/account](https://developer.apple.com/account) → Certificates, IDs & Profiles:

1. **Identifiers → +, App IDs, App:** `com.merimerimeri.bureau.mac` ("Bureau for Mac"), and
   `com.merimerimeri.bureau.cli` ("Bureau CLI"). Platform macOS. No extra capabilities are needed; the keychain
   access group is part of every App ID.
2. **Profiles → +, Distribution → Developer ID:** one for each App ID, with the certificate from step 1. Name them
   "Bureau Mac Developer ID" and "Bureau CLI Developer ID".
3. Download both into the repo's gitignored `.dev/profiles/`:

   ```sh
   mkdir -p .dev/profiles
   mv ~/Downloads/Bureau_Mac_Developer_ID.provisionprofile .dev/profiles/Bureau_Mac.provisionprofile
   mv ~/Downloads/Bureau_CLI_Developer_ID.provisionprofile .dev/profiles/Bureau_CLI.provisionprofile
   ```

   Or point `BUREAU_MAC_PROFILE` and `BUREAU_CLI_PROFILE` at them. The script checks each is a Developer ID profile
   for the right App ID, allows keychain groups and hasn't expired, and installs the app's where xcodebuild finds it.

Profiles last as long as the certificate. A new certificate means new profiles.

### 4. The Sparkle update key

Sparkle checks every update against an EdDSA public key built into the app. Make the key pair once; the private
half goes into the login Keychain under the account `bureau`:

```sh
scripts/release-mac.sh check     # fetches Sparkle, which carries the tools
build/release/packages/artifacts/sparkle/Sparkle/bin/generate_keys --account bureau
```

It prints the public key. Put it in `project.yml`, in BureauMac's settings, and commit it:

```yaml
        BUREAU_SPARKLE_PUBLIC_KEY: "<the public key>"
```

then run `xcodegen generate`. That is the only key that goes in the repo; it ends up in `Info.plist` as
`SUPublicEDKey`. The script refuses to release when it doesn't match the Keychain's key.

**Back up the private key**: `generate_keys --account bureau -x bureau-sparkle.key`, into a password manager, then
delete the file. Losing it means every installed copy refuses all later updates, and the only way out is to
download a new DMG by hand. Never change the key of a shipped app. To move it to another Mac:
`generate_keys --account bureau -f bureau-sparkle.key`.

### 5. Hosting

The feed and DMGs are served by the Bureau server at `https://bureau.merimerimeri.com/mac/`: the feed URL is
`https://bureau.merimerimeri.com/mac/appcast.xml` (`BUREAU_SPARKLE_FEED_URL` in `project.yml`), and
`release-mac.sh publish` copies the files over SSH to `docker-server:/opt/bureau/releases/mac/`.

Why not a GitHub release, as Quill does: `stephenmhoc/bureau` is private, and a private repository's release assets
need a GitHub token to download, which Sparkle doesn't send. A separate public repository would work, but adds a
second place to look after for one person's app, and these files need no trust in the host: Sparkle checks the
EdDSA signature and macOS checks the Developer ID signature and the notarization ticket.

How it's served:

- `bureau-server` answers `GET` and `HEAD /mac/<file>` from `BUREAU_RELEASES_DIR` (`Server/Sources/BureauServerKit/Releases.swift`).
  It serves only `appcast.xml`, `Bureau.dmg` and `Bureau-<version>.dmg`, only regular files (no links), with no
  listings; anything else is a 404. The feed and `Bureau.dmg` are `no-cache`; versioned DMGs are cached for good.
  Downloads share the per-address rate limit's rules, in their own bucket.
- `deploy/docker-compose.yml` mounts `/opt/bureau/releases` read-only at `/releases`, and `scripts/deploy.sh up`
  creates `releases/mac` first, so the folder belongs to the deploy user rather than to Docker's root.
- The tunnel already sends every path on `bureau.merimerimeri.com` to the server, so Cloudflare needs no change.

After the first `publish`, check `curl -I https://bureau.merimerimeri.com/mac/appcast.xml`.

## Releasing a version

From a clean checkout of `main`:

```sh
scripts/release-mac.sh 0.2.0
```

It checks everything above first and stops with a list of what's missing. Then it:

1. builds `bureau` (release, arm64) and wraps it as `bureau.app` with its profile and entitlements, signed with
   Developer ID and the hardened runtime;
2. archives BureauMac as `com.merimerimeri.bureau.mac` with Developer ID, manual signing and the app's profile, and
   exports it for Developer ID;
3. puts the CLI in `Bureau.app/Contents/Helpers/bureau.app` and signs `Bureau.app` again with its own entitlements;
4. notarizes and staples the app, then makes, signs, notarizes and staples `build/release/mac/Bureau-<version>.dmg`
   (and a copy as `Bureau.dmg`, for a link that always means the newest), and checks both with `spctl`;
5. signs the DMG for Sparkle with `sign_update`, which reads the key from the Keychain, and adds it to the top of
   `deploy/mac/appcast.xml`, keeping the last ten.

Notarization takes a few minutes per submission, and there are two. The version is `CFBundleShortVersionString`.
The build number (`CFBundleVersion`, which Sparkle compares) is the commit count of `HEAD`, and must beat every
build in the feed; set `BUREAU_BUILD_NUMBER` to override it. For the update dialog's notes, write some HTML to a file
and set `BUREAU_RELEASE_NOTES=<file>`.

Then commit the feed, tag, and publish:

```sh
git add deploy/mac/appcast.xml && git commit -m "Bureau for Mac 0.2.0"
git tag v0.2.0-mac && git push origin main v0.2.0-mac
scripts/release-mac.sh publish 0.2.0
```

`publish` copies the DMG before the feed, so the feed never points at a file that isn't there yet.

Logs are in `build/release/` (`archive.log`, `export.log`, `cli.log`). A rejected notarization prints Apple's log.

## The CLI and the Keychain

**The problem.** The `bureau` CLI keeps its connection (server, pinned key, device token) in the Keychain. Built
with `swift build`, it's ad-hoc signed, so it can't use the data protection keychain and falls back to the login
keychain, where each item trusts the exact binary that made it. Every rebuild is a new binary, so macOS asks again,
and the CLI, which never waits on a dialog, fails instead.

**What's possible.** The data protection keychain needs a `keychain-access-groups` (or application identifier)
entitlement. On macOS that entitlement is restricted: it's honoured only when a provisioning profile authorizes it,
and macOS kills a process that claims it without one. A provisioning profile can only be embedded in a bundle
(`Contents/embedded.provisionprofile`); a bare Mach-O command-line tool has nowhere to put one. Apple's answer, in
[Signing a daemon with a restricted entitlement](https://developer.apple.com/documentation/xcode/signing-a-daemon-with-a-restricted-entitlement),
is to wrap the tool in an app-like bundle, and Apple DTS confirms the same works for command-line tools.

**What we do.** `release-mac.sh` builds that wrapper:

```
Bureau.app/Contents/Helpers/bureau.app/Contents/
  Info.plist                    CFBundleIdentifier com.merimerimeri.bureau.cli, LSUIElement
  MacOS/bureau                  the CLI
  embedded.provisionprofile     the Developer ID profile for com.merimerimeri.bureau.cli
```

signed with Developer ID, the hardened runtime, and these entitlements (the App ID and team must accompany any
profile-authorized entitlement):

```
com.apple.application-identifier   8G4H6268W7.com.merimerimeri.bureau.cli
com.apple.developer.team-identifier 8G4H6268W7
keychain-access-groups             [8G4H6268W7.com.merimerimeri.bureau.cli]
```

`ConnectionKeychain` needs no change: it already tries the data protection keychain first and uses the login
keychain only when the process isn't entitled. With no `kSecAttrAccessGroup` in its queries, items go to the first
group in the entitlement, the CLI's own, so the app (group `8G4H6268W7.com.merimerimeri.bureau.mac`) and the CLI
never see each other's tokens. The item then belongs to the team and App ID, not to one binary, so updates and
rebuilds signed the same way read it without asking.

Shipping it inside Bureau.app means Sparkle updates the CLI with the app. Install it once with a **symlink**, not a
copy; a copied executable is outside its bundle, can't find its profile, and is killed at launch:

```sh
ln -sf /Applications/Bureau.app/Contents/Helpers/bureau.app/Contents/MacOS/bureau /usr/local/bin/bureau
```

After switching from a `swift build` CLI, run `bureau connect` once more (with a new setup link from
`scripts/deploy.sh new-token <device>`): the signed CLI deliberately ignores an item in the login keychain, which
any process of yours could have written. Remove the old one with the old build's `bureau disconnect`, or in
Keychain Access (`com.merimerimeri.bureau.cli.connection`).

**Still true for development builds.** `swift build` gives an ad-hoc signed CLI, which keeps using the login
keychain and still prompts after rebuilds. That's unavoidable without signing each development build with the
Developer ID profile; use the released CLI day to day and point a development build at a separate item with
`BUREAU_CLI_KEYCHAIN_SERVICE` when testing.

**Not verified yet.** No signing identity exists on the Mac this was written on, so the wrapper has been checked
only ad-hoc signed (it runs, through a symlink, and `codesign` reports it as an app bundle). After the first real
release, check that the CLI's entitlements were honoured:

```sh
codesign -d --entitlements - /Applications/Bureau.app/Contents/Helpers/bureau.app
bureau connect    # then rebuild nothing, update the app, and `bureau status` should not prompt
```

If `bureau` is killed at launch (`Killed: 9`, and "Code Signature Invalid" or AMFI in Console), the profile didn't
authorize the entitlements: check the profile is for `com.merimerimeri.bureau.cli` and lists the same certificate.

## Sandbox and Sparkle

BureauMac is sandboxed with the hardened runtime. Sparkle needs, and `project.yml` has:

- `SUEnableInstallerLauncherService: true` in `Info.plist`, so the installer runs outside the sandbox;
- the `com.apple.security.temporary-exception.mach-lookup.global-name` entitlement for
  `$(PRODUCT_BUNDLE_IDENTIFIER)-spks` and `-spki`, to reach it;
- no Downloader service: the app already has `com.apple.security.network.client`.

Quick Entry with Autofill sends Apple Events, which takes `com.apple.security.automation.apple-events` for the
hardened runtime, `com.apple.security.temporary-exception.apple-events` with the bundle id of each app for the
sandbox, and `NSAppleEventsUsageDescription`. None needs the provisioning profile.
`scripts/macdev.entitlements` leaves these out too, so Autofill opens empty in those builds; try it in an Xcode-signed one.

`scripts/macdev.entitlements`, used for ad-hoc test builds, leaves these out, since those builds never start Sparkle.
