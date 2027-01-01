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
   printf 'ASC_KEY_ID=%s\nASC_ISSUER_ID=%s\n' <Key ID> <Issuer ID> > ~/.appstoreconnect/appstore.env
   chmod 600 ~/.appstoreconnect/appstore.env
   ```

   Bench and Beanie Baby release with the same file.

2. **The app's record.** Run `scripts/release-ios.sh build` first, which registers the App IDs. Then in App Store Connect →
   Apps → + → New App: iOS, bundle ID `com.merimerimeri.bureau`, any SKU, and a name nobody else in the App Store has,
   such as "Bureau by Merimerimeri" (the Home Screen says Bureau whatever it is). Apple's API can't do this.
3. **A tester.** In the app's TestFlight tab, make an internal testing group with automatic distribution and add
   yourself. Install TestFlight on the iPhone and iPad.

Then connect each device to the server: the first with `scripts/deploy.sh new-token <name>`, which prints its setup link
and copies it, and the rest from Settings › Devices › Add a Device on a device that's already set up.

Signing and uploading worked the first time on 2026-12-22 (build 121), with the four App IDs and the group made by hand first. If archiving says the team has no devices, register one first (developer.apple.com →
Devices → +, or plug the iPhone in and open it in Xcode's Devices window). If Xcode doesn't register the app group by itself, add
`group.com.merimerimeri.bureau` under Identifiers → App Groups and turn it on for `com.merimerimeri.bureau` and its
`.widgets`, `.share` and `.notify` App IDs.

### Notifications

So an agent's question reaches the iPhone and iPad within seconds, the server needs a key for Apple's push service. Once,
as the Account Holder or an Admin:

1. **The App ID.** developer.apple.com → Certificates, Identifiers & Profiles → Identifiers → `com.merimerimeri.bureau` → tick
   **Push Notifications** → Save, Confirm. Xcode's automatic signing should do this by itself; by hand is certain. No certificate
   is needed (Configure, beside it, is for those), and the `.widgets`, `.share` and `.notify` App IDs need nothing.
2. **The key.** In the same place → Keys → **+**. Name it (`Bureau push`), tick **Apple Push Notifications service (APNs)**, and
   Configure: environment **Production**, which TestFlight uses, and either the whole team or only the topic
   `com.merimerimeri.bureau`. Continue, Register, **Download**: the `.p8` can be downloaded only once, so keep a copy in the
   password manager. Note its ten-character **Key ID**. It isn't the App Store Connect key that releases are made with.
3. **The server.** With the key's own ID in both places:

   ```sh
   scp ~/Downloads/AuthKey_<Key ID>.p8 docker-server:/opt/bureau/secrets/apns.p8
   ssh docker-server "printf 'BUREAU_APNS_KEY=./secrets/apns.p8\nBUREAU_APNS_KEY_ID=<Key ID>\n' >> /opt/bureau/.env"
   rm ~/Downloads/AuthKey_<Key ID>.p8
   ```

   The next `scripts/deploy.sh` gives the file to the server's user (mode 600) and turns pushes on. If something about the key is
   wrong the server runs without them, and its log says `notifications are off` or `apple refuses this server's pushes`.
4. **The apps.** Release for iPhone and iPad as usual. `release-ios.sh` stops if the app isn't signed for push. Once it's
   installed, open Bureau once and allow notifications, which it asks when an agent is first connected or given a to-do.

A build run from Xcode takes its pushes from Apple's sandbox, which a Production key can't send to: there Bureau tells me only
when it syncs. The Mac needs none of this.

## Mac

Bureau for Mac ships as a Developer ID signed, notarized DMG that updates itself with Sparkle. It's
never in the App Store. The `bureau` CLI ships inside it, signed with its own keychain access group.
One command makes a release once the one-time setup below is done:

```sh
scripts/release-mac.sh check           # the checks alone, in seconds
scripts/release-mac.sh 0.2.0           # build, sign, notarize, staple, sign the update, write the feed
scripts/release-mac.sh publish 0.2.0   # put them in a public GitHub release
```

Local builds are untouched by all of this: Debug and Release builds from Xcode or `scripts/test-mac.sh` stay
`com.merimerimeri.bureau.mac.dev`, ad-hoc or team signed, and never start Sparkle (`BureauMac/App/Updates.swift`
checks the bundle id, `DEBUG` and that the feed and key are set). Only `release-mac.sh` sets
`BUREAU_BUNDLE_ID=com.merimerimeri.bureau.mac`, and it refuses an archive that comes out as anything else.

## One-time setup

Do these by hand, in order. Nothing here is committed except the public key in step 3. `scripts/release-mac.sh check`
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

### 2. Two App IDs and their Developer ID profiles

Both the app and the CLI claim `keychain-access-groups`, a restricted entitlement that only a provisioning
profile can authorize, so each needs an App ID and a Developer ID profile. With the certificate in the Keychain and the
App Store Connect API key set up (above, "iPhone and iPad", step 1):

```sh
scripts/release-mac.sh profiles
```

It registers `com.merimerimeri.bureau.mac` and `com.merimerimeri.bureau.cli` if they aren't yet, and puts a profile for
each in the gitignored `.dev/profiles/`. It keeps profiles that are already there; delete them first after a new
certificate, which needs new ones. The same API key notarizes, so there's no app-specific password to make.

### 3. The Sparkle update key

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

### 4. Hosting

Each version is a public GitHub release, `v<version>-mac`, holding `Bureau-<version>.dmg`, the same file as `Bureau.dmg`,
and the feed. Two links always mean the newest:

- download: `https://github.com/stephenmhoc/bureau/releases/latest/download/Bureau.dmg`
- feed: `https://github.com/stephenmhoc/bureau/releases/latest/download/appcast.xml` (`BUREAU_SPARKLE_FEED_URL` in `project.yml`)

So the repository must stay public, and no other kind of release may be marked "latest". The host needs no trust:
Sparkle checks the EdDSA signature, and macOS checks the Developer ID signature and the notarization ticket.

The server can still serve a feed at `/mac/` (`Server/Sources/BureauServerKit/Releases.swift`); nothing uses it.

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

Then commit the feed, push, and publish:

```sh
git add deploy/mac/appcast.xml && git commit -m "Bureau for Mac 0.2.0"
git push origin main
scripts/release-mac.sh publish 0.2.0
```

`publish` uploads to a draft and shows it only when every file is there, then downloads the feed and the DMG without
signing in and checks they're the ones built. It makes the tag, too.

### The server goes first

An older server refuses what it doesn't know, and doesn't take it later either. Folders for notes and agents' repeating to-dos
(0.6.0) need the new server, and so do an area's blog, notes marked as posts and the areas chosen in Settings (0.7.0), folders (0.8.0),
agents signing in with a code (0.9.0), letting one edit my to-dos (0.9.2), letting one complete and delete what's mine, Focus (0.10.0), and permissions by action and owner (0.11.0). Run `scripts/deploy.sh up` before any device gets the new app.

Taking a field away goes the other way round: the apps first. A new app keeps a field it doesn't know and shows nothing of it, but a
new server refuses it from an old app. A to-do's priority (only in 0.11.0) went this way in 0.11.1.

An app from before 0.9.2 doesn't know it may edit my to-dos, nor one from before 0.10.0 that it may complete and delete them: changing anything of
that agent's access there takes that away again. A
`bureau` CLI from before refuses such an edit itself, so update it too. A server from 0.11.0 refuses any change of an agent's access from an app
before it, and says to update. A `bureau` from before 0.11.0 knows none of the new permissions, so used with an agent's key it offers and does
nothing: update it wherever an agent runs it, Nightly's environment too. Agents that use the web address need nothing.

Once there's a folder, apps and `bureau` CLIs from before 0.8.0 get nothing new and say to update. What's changed on them still
goes out.

### Going back to an older server

One from before 0.9.1 doesn't answer agents through the tunnel. `rollback` checks, and says to run
`scripts/deploy.sh agents-web tunnel off`, after which the Funnel's address works alone.

`scripts/deploy.sh rollback` puts back the server before the last `up`. The database stays as it is, and an older
server can use it. But once new apps are in use, going back has a cost: **the older server refuses what it doesn't
know, such as new fields and image attachments.** The apps show those changes as refused, or keep them and say the
server needs an update, and other devices don't get them. Nothing is lost on the device that made them, but some have to
be sent again by hand after going forward. So roll back only if the new server doesn't work, and go forward again soon.

Logs are in `build/release/` (`archive.log`, `export.log`, `cli.log`). A rejected notarization prints Apple's log.

## The Linux CLI

Cloud agents need `bureau` for Linux: `bureau mcp` and the commands an agent may use, as one static file. It uses
the system's certificates and time zone data (`ca-certificates` and `tzdata`), and no libraries. It has no Keychain and no commands that act as me; its key comes only from `BUREAU_KEY`.

```sh
scripts/build-cli-linux.sh          # x86_64 and arm64, in Docker on docker-server, into CLI/.build/linux
scripts/build-cli-linux.sh clean    # deletes its images and folder there
```

It pins the Swift image, the static SDK and SQLite by version and checksum, and runs each binary in a container
without a network (x86_64 in an empty one, arm64 under emulation).

Publishing is by hand, and hasn't been done yet. The tag starts with `cli-`, so it doesn't build server images, and the
release must not be "latest", or the Mac app would look for its updates there:

```sh
git tag cli-v0.1.0 && git push origin cli-v0.1.0
gh release create cli-v0.1.0 --latest=false --title "bureau for Linux 0.1.0" --notes "For cloud agents: agents/README.md" \
  CLI/.build/linux/bureau-linux-x86_64 CLI/.build/linux/bureau-linux-aarch64 CLI/.build/linux/SHA256SUMS
```

Then put the version and the x86_64 sum in the environment's copy of `agents/nightly/setup.sh`.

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
