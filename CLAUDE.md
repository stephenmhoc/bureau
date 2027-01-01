# Bureau

A personal notes, to-dos and blogging app for Mac and iPhone that agents can use too: one user, many
devices, several agents. iOS 26 and macOS 26 (Liquid Glass), Swift 6, XcodeGen. Read
`docs/VISION.md`, `docs/ARCHITECTURE.md` and `docs/IMPLEMENTATION_PLAN.md` before changing how
things fit together.

## Layout

| Path | What |
|---|---|
| `Packages/BureauCore` | Model types, operations and validation, the `Reducer`, clocks, sort keys, the line-level merge, the sync protocol and the sealed envelope. No I/O; builds on Linux. |
| `Packages/BureauEngine` | Applies operations to SQLite through GRDB. The server and the apps run this same engine. |
| `Packages/BureauKit` | What the apps and CLI share above the engine: the observable `Library` and Things-style lists, the parsers (When, repeat, Quick Entry), `SyncEngine`, and the Keychain connection with its `bureau://connect` setup link. It also builds on Linux, for the CLI. |
| `Packages/GhostKit` | The Ghost and Micropub clients and Markdown to HTML, copied from Quill (commit `7addfaa`). `BureauPublish`, in BureauKit, is built on it: the sites, the publish outbox and the checks. See "Publishing" in `docs/ARCHITECTURE.md`. |
| `Packages/BureauClient` | The sealed-request client, and `BureauWire`, the routes and headers shared with the server. |
| `Server/` | `bureau-server` on Hummingbird, one Docker image on `docker-server` (`Server/Dockerfile`). |
| `CLI/` | `bureau` and `bureau mcp` (M1, M3). |
| `Bureau/` | The iPhone and iPad app, one universal target. `ScreenModel` is each window's state. |
| `Shared/` | What the Mac and iPhone/iPad apps both compile: `AppModel`, `Reminders`, `Palette`, `ListStyle`, badges, the checkbox, sample data. No AppKit or UIKit outside `#if`. |
| `BureauMac/` | The native Mac app (not Catalyst), with its own windows and menus. |
| `BureauSystem/` | What the iOS app and its extensions share: opening the replica in the App Group (`Replica`), `bureau://` links, widget intents. |
| `BureauWidgets/`, `BureauShare/`, `BureauNotify/` | The widget, share sheet and Notification Service extensions. |
| `BureauTests/`, `BureauMacTests/` | App unit tests. |
| `agents/` | Agent prompts, such as Nightly's (M8). |
| `testenv/`, `scripts/` | The end-to-end server environment, and the build and test scripts. |
| `docs/parity/` | Hands-on comparisons with Things 3 and Apple Notes. |

## Commands

```sh
xcodegen generate                         # after changing project.yml or adding files; the .xcodeproj is committed
(cd Packages/BureauCore && swift test -Xswiftc -O)    # optimized, which is much faster; a package on the Mac; likewise BureauEngine, BureauKit, GhostKit, and Server
scripts/test-all.sh                       # everything below that must pass before a commit or release, side by side; --ui adds the agents journey and gestures
scripts/test-linux.sh                     # every package's swift test on Linux (swift:6.2, on docker-server)
scripts/test-linux.sh Packages/BureauCore -- --filter Merge   # one package, some tests
scripts/test-app.sh                       # iPhone app tests, in simulators of its own (scripts/sims.sh), or SIM=<name>
scripts/test-ui.sh                        # iPhone and iPad gesture journeys, both at once; RECORD=<folder> keeps videos
scripts/test-lag.sh                       # late frames while LagTests makes the ordinary moves on an iPhone, optimized; for finding lag, not a pass or fail
scripts/test-mac.sh                       # Mac app tests, ad-hoc signed on the .dev identity
scripts/testenv.sh up|status|logs|down|destroy   # the test bureau-server on docker-server
scripts/test-journeys.sh                  # M1's end-to-end journeys against it: brings it up, runs them, takes it down
(cd CLI && swift build && swift test)     # the `bureau` CLI; .build/debug/bureau --help
scripts/build-cli-linux.sh                # static Linux binaries of it, for cloud agents; docs/RELEASING.md
scripts/deploy.sh up|status|logs|new-token <device> [--print] [--replace]|key-config   # production server + tunnel; new-token prints and copies a setup link, a secret (no restart)
scripts/deploy.sh up --tag v1.2.3|rollback|backup-now|setup-code   # deploy GHCR images; undo the last up; back up now; docs/BACKUPS.md
scripts/restore-drill.sh --env-file <f>  # monthly: restore the newest backup into a throwaway server and check it
scripts/test-connect.sh      # a new iPhone and iPad set up in simulators against the test server
scripts/test-agents.sh       # the agents journey on an iPhone and an iPad, against a throwaway server here; scripts/test-notices.sh likewise for notifications
scripts/release-ios.sh check|build|upload   # TestFlight, internal testers only; docs/RELEASING.md
scripts/release-mac.sh check|profiles|<version>|publish <version>   # Developer ID DMG + Sparkle feed, public on GitHub; docs/RELEASING.md
```

Run one app test script at a time: each regenerates the project. `test-linux.sh` rsyncs the repo
to `docker-server:bureau-ci/` and keeps the remote `.build` directories, so later runs are quick.

`testenv.sh up` builds `bureau-server:testenv` from `Server/Dockerfile` on the host, generates the
server key and a test device token there, starts it on the host's loopback and opens an SSH tunnel
to `http://localhost:2380`. Test credentials go to `.dev/testenv.env` (gitignored).

## Testing

- **`BureauCore` and `BureauEngine`:** fast unit and property tests. The merge, clocks, sort keys,
  the envelope against the RFC 9180, 9292 and 9458 test vectors, permissions, scopes and undo.
- **Convergence:** several in-memory replicas and a server engine make random operations while
  partitioned, then sync, and must end up identical without losing anything. This is the main
  defence against sync bugs; a change to operations, the reducer or sync must keep it passing.
- **Packages must pass on the Mac and on Linux** (`scripts/test-linux.sh`) before a commit.
- **End to end:** a few journeys per milestone against a real server from `testenv/`, no mocks
  (`JourneyTests` in BureauKit; run them with `scripts/test-journeys.sh`). The server's data stays between runs.
- **UI:** iPhone and Mac UI tests with screenshots checked by eye. Keep them to journeys that would
  really hurt if they broke, not controls, layouts or settings.
- Tests run locally only. GitHub Actions only builds and publishes; don't add CI testing there.
- Keep the build free of warnings.

## Conventions

- **Swift 6.** Default MainActor isolation only on the app targets. The packages, server, CLI and
  extensions use explicit isolation.
- **GRDB, not SwiftData.** The outbox is written in the same transaction as each change.
- **Every change is an operation** that goes through the shared `Reducer` in `BureauCore` and is
  applied by `BureauEngine`, whether it comes from the apps, the CLI, MCP or a server job. Never
  write records directly, or the server and the devices drift.
- **Publishing never posts twice.** The attempt is on disk before a request that makes a post, and every send first looks for
  what an earlier one left. Blog keys stay in the device's Keychain; tests and sample data never reach a real blog.
- **Every request from the apps and the CLI is sealed** (`POST /x`); Cloudflare must see nothing but ciphertext. Only agents on
  the web aren't (`/mcp`), which I chose.
- **Never log note or to-do content**, titles, search queries, tokens or keys, on the server, in
  the apps or in Sentry.
- **Secrets are never committed.** Device tokens and agent keys live in the Keychain, or in the
  environment (`BUREAU_KEY`) for cloud agents. `.dev/` and `*.p8` are gitignored.
- **Local Mac builds use `com.merimerimeri.bureau.mac.dev`**, so they never touch the installed
  Bureau. Only the release workflow sets `BUREAU_BUNDLE_ID=com.merimerimeri.bureau.mac`.
- **Distribution:** TestFlight for the iPhone, and a Developer ID notarized DMG with Sparkle for the
  Mac. Never the App Store.
- **The repository is public** (PolyForm Noncommercial). Nothing personal, no hostnames beyond those already here, and no
  unfixed weakness of the live server goes in a commit.
- **iPhone data protection** is `NSFileProtectionCompleteUntilFirstUserAuthentication` (not
  Quill's `Complete`), so sync, widgets and Lock Screen actions work after the first unlock.

## When work is done

**Always commit, push and cut a new release once a piece of work is done**, without asking again: `scripts/test-all.sh --ui`
passes, commit and push `main`, then release the Mac and iPhone apps under a new version (`docs/RELEASING.md`). Before the
push, check that nothing personal or secret is in it. If something fails, stop and say so rather than releasing it.

Updating the production server (`scripts/deploy.sh up`) isn't covered by this: ask first. When the new apps need a newer
server, it goes before them, so ask before releasing.

## Parity with Things and Apple Notes

Every UI milestone ends with a hands-on comparison: use Things 3 (M1 on the Mac, M2 on the iPhone)
or Apple Notes (M4) side by side with Bureau, using computer use, and record each behaviour in
`docs/parity/things.md` or `docs/parity/apple-notes.md`. Each gap is either fixed or written down
as a deliberate difference with its reason. A milestone isn't done while either file has open gaps
for it.
