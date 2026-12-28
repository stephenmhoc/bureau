# Bureau implementation plan

This plan builds what [ARCHITECTURE.md](ARCHITECTURE.md) describes. It's revision 2, reordered after the architecture review.

**The order:** the risky core first (merging, sync, sealing), then **one thin slice that goes from the server to the Mac**, then the iPhone, then agents, then notes. Each milestone ends with a week of me using it every day, not just with code that compiles.

**Testing follows Quill's approach, plus the convergence test:**
- `BureauCore` and `BureauEngine` get fast unit and property tests.
- Several replicas run random operations and must converge.
- End-to-end tests are a few journeys against a real server on `docker-server`.

## M0: Core (about 2 weeks)

**Status: done, 2026-12-20.**
- `BureauCore`, `BureauEngine`, `BureauClient` and `Server/` pass on the Mac and on Linux.
- The convergence soak passes 10,000 runs; it found and fixed lost and doubled note lines on the way.
- An independent review found nine bugs, all fixed with regression tests.
- The sealed round trip, including a 50-second wait, works through the real tunnel from the Mac and from the iPhone Simulator.
- The app targets are empty shells that build; real UI starts in M1.

**Deliverables**
- **Repo layout:** `Packages/BureauCore`, `Packages/BureauEngine`, `Server/`, `CLI/`, `Bureau/`, `BureauMac/`, `BureauWidgets/`, `BureauNotify/`, `agents/`, `scripts/`, `testenv/`.
- **XcodeGen settings copied from Quill.** Default MainActor isolation is set only on the app targets.
- **`BureauCore`:**
  - model types and `Actor`;
  - `Operation` and its validators;
  - hybrid logical clocks;
  - fractional sort keys with id tie-breaks;
  - the line-level three-way merge, with conflicts kept;
  - protocol version types;
  - the sealed envelope (HPKE plus Binary HTTP), tested against the RFC 9180, 9292 and 9458 test vectors.
- **`BureauEngine`** on GRDB:
  - applying operations, including scope checks;
  - the operation log with before-images;
  - the outbox and replaying it.
  - It builds on macOS and on Linux, using GRDB 7.10.
- **The convergence harness:** N in-memory replicas and a server engine run random operations, with partitions, then sync and are checked to be identical.
- **A spike** that proves the sealed `POST /x` round trip from iOS to Hummingbird on Linux through a real Cloudflare Tunnel, including a 50-second long poll.
- **`CLAUDE.md`** for the repo, and **`testenv/`** with `scripts/testenv.sh`.

**Done when:**
- Property tests and 10,000 convergence runs pass on the Mac and on Linux.
- The sealed request works end to end through the tunnel.

## M1: Server and Mac, to-dos (about 4 weeks)

> **Status, 2026-12-20: Mac app and CLI built; hands-on Things comparison and server items still to do.**
> - Done: `BureauKit` (library, Things-style lists, When/repeat/Quick Entry parsers, `SyncEngine`, Keychain connection and `bureau://connect` setup link from `deploy.sh new-token`, FTS5 search, resync); the Mac main window (sidebar, every list, inline to-do cards, checklists, tags, When/Deadline/Repeat/Move pickers, drag to reorder and onto the sidebar, Things shortcuts and menus, search, undo); Quick Entry (⌃⌥Space, configurable); Settings (General, Sync); the CLI (`connect`, `today`, `list`, `add`, `done`, `find`, `--json`).
> - Done since: device registration with setup codes and QR links, approval with a scope, claimed tokens, revoking, agent keys and the recovery command, all in the server's database without restarts; rate limiting per address (behind the tunnel, `CF-Connecting-IP`) and per device, with clients backing off; Settings › Devices on the Mac; `bureau connect` with setup codes; the backup sidecar (`age` to R2) and `scripts/restore-drill.sh`, tested against a local S3; the GitHub Actions image build and `deploy.sh up --tag`; Empty Trash and Delete Immediately (the purge op), with the Trash sorted by deletion time; reminders as Mac notifications; the release script (Developer ID, notarization, Sparkle); the app icon; History for to-dos, projects and areas (`/v1/history`, Items › History… on the Mac), which shows changes that didn't take effect; the four journeys below, end to end against the test server (`scripts/test-journeys.sh`).
> - Still to do: the computer-use comparison with Things (`docs/parity/things.md`); the first signed release (`docs/RELEASING.md`; its DMG and feed go in public GitHub releases).
> - Backups to R2 have run hourly since 2026-12-21, and the first restore drill on production data passed that day.
> - Known issue: an ad-hoc signed CLI keeps its token in the login keychain, and macOS asks again after each rebuild. The released CLI fixes it: `scripts/release-mac.sh` ships it inside Bureau.app as a Developer ID signed `bureau.app` wrapper with its own profile and keychain access group (see `docs/RELEASING.md`, "The CLI and the Keychain"). `swift build` CLIs still prompt.

The first slice that goes from the server all the way to the Mac.

**Server**
- **Hummingbird** with the sealed endpoint, and SQLite on a serial executor.
- **Sync:** push, pull, wait, full resync, and the minimum-version gate.
- **Devices:**
  - setup code;
  - QR registration;
  - approval with scope;
  - device tokens;
  - recovery command.
- **Server-side rate limiting.**
- **Backups:** hourly `age`-encrypted snapshots to R2, and `scripts/restore-drill.sh`.
- **Deployment:** a Docker image built by a GitHub Actions workflow on each tag, deployed to `docker-server` behind the Cloudflare Tunnel.

**Mac app**
- **The local replica** and a sync engine (an `actor`).
- **The sidebar:** Inbox, Today, Upcoming, Anytime, Someday, Logbook, Areas, Projects and Headings.
- **Today**, including This Evening.
- **To-do rows** with checklists, tags, repeating to-dos, deadlines and reminders.
- **Drag to reorder.**
- **Keyboard shortcuts in the Things style.**
- **Liquid Glass on controls**, with opaque content.
- **Quick Entry** (⌃⌥Space), with natural-language dates and `#project`.
- **To-do search** using FTS5.
- **Settings:** General, Sync and Devices.

**Other deliverables**
- **CLI:** `today`, `add`, `done`, `list` and `find`, with `--json`.
- **Comparison with Things, using computer use.** Before this milestone ends, Claude uses Things and Bureau side by side on the Mac and keeps a checklist in `docs/parity/things.md`. The checklist covers capture, dates and natural language, This Evening, headings, checklists, repeating to-dos, reordering, keyboard shortcuts, search and Quick Entry. Each gap is either fixed or written down as a deliberate choice.

**Done when:** Bureau has replaced Things on my personal Mac for a week, starting fresh with no import. I've also run one restore drill, and the Things comparison has no open gaps.

**Journeys:**
- Offline edits on two Macs sync and converge.
- A stale offline write is superseded and shows in History.
- A repeating to-do rolls over.
- Search works offline.

## M2: iPhone and iPad (was "Thin iPhone", about 2 weeks; to be re-estimated)

> Scope set by the user on 2026-12-21: best-in-class iPhone and iPad apps, as one universal app. To-dos only at first;
> notes follow on every device together. The iPad must be excellent both by keyboard (menu bar, the Mac's shortcuts,
> several windows) and by touch and Pencil. Mockups, approved 2026-12-21: `design/mockups/mobile-choices.html`: a to-do
> opens in the list, the add button sits in the bottom corner and can be dragged to the exact spot, and the Pencil
> writes in any empty space to add a to-do and strikes one through to complete it.
> Added to the deliverables below: iPad layouts in both orientations and resizable windows, widgets, Lock Screen, Siri
> and Shortcuts, and the share sheet.

**Deliverables**
- **The iPhone target, with:**
  - the Lists home;
  - Today and the other lists;
  - the floating add and search buttons;
  - capture with the input accessory bar;
  - working offline.
- **Device approval:**
  - scan the QR code;
  - the Approve sheet on the phone, with a scope choice;
  - the approved device's code to compare.
- **Data protection** set to `UntilFirstUserAuthentication`, and **`BGAppRefreshTask`**.

**Done when:** the iPhone and the Mac replace Things completely for a week, and Things is retired. The Things comparison is repeated on the iPhone in the Simulator, against Things on the Mac where a feature exists on both.

**Journeys:**
- Capture in Airplane Mode, then sync.
- Approve a new device with a Work-only scope, and check that Personal records never arrive.
- Change a device's scope, and check that records leaving scope are purged.

## M3: Agents (about 3 weeks)

> **Status, 2026-12-25: built, for 0.5.0.** It changed on the way. What an agent adds goes straight in my lists, labelled, so
> there's no tray and nothing to approve; Undo Session, limits and permissions are what holds. I can give an agent a to-do: it
> says how it's going, asks, and hands back a note. Settings › Agents, on every device, sets each one up. Claude Code uses the
> command and `bureau mcp`, with skills that install themselves; agents in a cloud use an address through Tailscale's Funnel
> (`scripts/deploy.sh agents-web`), never Cloudflare, with a switch in Settings that starts off. Notifications have a Reply. **Still to do:** connecting
> the real Claude Duet and Muse, and a week of real use.

**Server**
- **Agents:** permissions, keys (with last used, expiry and rotation) and assignees.
- **Limits** per local day, with rejected operations logged.
- **Sessions:** explicit ones, plus the idle fallback. Duplicate suggestions are dropped.
- **Undo session**, field by field, with the skip report.
- **Pause and revoke.**
- **Needs you:** APNs with item ids only, plus the `BureauNotify` extension. Silent pushes are debounced.

**Agent access**
- **`bureau mcp`** with all the tools in the architecture, and `tools/list` filtered by permission.
- **The optional plain `/mcp` endpoint**, off by default.

**Mac**
- **The "From agents" tray:** dashed checkboxes, Add, Not Now, Add All, and grouping by session.
- **Attribution badges and marks.**
- **The Activity popover:** Undo Session, Pause and Revoke.
- **Settings › Agents:** scope, permissions, limits and the Connect command (`claude mcp add bureau -- bureau mcp`).
- **The Agents menu.**

**iPhone**
- **The tray and badges.**
- **Needs you notifications**, with Mark Done.
- **Widgets:** Today and Needs you.

**Done when:** Claude Code has worked in my real projects for a week, and nothing it did landed in my list without my say-so.

**Journeys:**
- An agent suggests a to-do, I add it, and the agent completes it.
- An assigned to-do is completed by its agent.
- The limit blocks an agent, and Undo Session reverts it, skipping what I've changed.
- A paused agent is refused.
- An agent with a scope never sees what's outside it, in search, links or blobs.
- A Needs you notification shows the real text on the Lock Screen.

## M4: Notes (about 3 weeks)

> **Status, 2026-12-23: built and released (0.3.0 on the Mac and TestFlight), with images, History, publishing, `bureau mcp`, tables edited as grids, note links, Quick Note, tags and export; hands-on Apple Notes comparison and real-device tests still to do.**

**Deliverables**
- **Note bodies and revisions:** full bodies, compaction of my revisions, and merging on the server with conflict revisions.
- **The live editor merge**, built as a spike first: remote changes applied as range edits that keep the selection and the undo stack.
- **The editor, based on Quill's:**
  - live Markdown styling;
  - task lists;
  - tables as grids, edited cell by cell;
  - images (paste, drop, camera), encrypted on the device and uploaded with tickets.
- **All Notes**, pinned notes on Today, and note links on to-dos.
- **Note search.**
- **Comparison with Apple Notes, using computer use.** Claude uses Apple Notes and Bureau side by side and keeps `docs/parity/apple-notes.md`. It covers typing feel, lists, checklists, tables, images, pinning, search, links and the share sheet.

**Done when:** I write in Bureau instead of Apple Notes for a week, and editing the same note on two offline devices never loses text.

**Journeys:**
- Concurrent offline edits merge.
- Edits that conflict keep both sides.
- An edit to a note that was deleted elsewhere restores the note.
- Images sync between devices.

## M5: Agent note edits and review (about 2 weeks)

**Deliverables**
- **`write_note`, `read_note` and `edit_note`**, the last with anchored replacements and `base_seq`.
- **The History inspector:**
  - unreviewed agent edits;
  - Keep and Undo;
  - "Undo remaining edits";
  - "Changed in two places".
- **Undo session extended to note edits.**
- **The "Edited by" marks.**

**Done when:** Claude Code edits my drafts for a week, and I review everything it changed from History.

**Journeys:**
- An agent edits while I type.
- Keep one edit and undo another.
- Undoing an edit under my later edit becomes a conflict.
- Undo session skips edits I kept.

## M6: Publishing (about 1 week)

**Deliverables**
- **GhostKit copied from Quill** into `Packages/GhostKit`, rather than moved to a repo of its own.
- **The publish sheet** on the Mac and the iPhone, for Ghost and Micro.blog, pinned to the text as it was when I tapped Publish.
- **Checks before publishing:** agent edits reviewed, and tables convert cleanly.
- **The publish outbox.**

**Done when:** I publish a post from Bureau instead of Quill.

**Journeys:**
- Publish to a throwaway Ghost.
- Publish to Micro.blog drafts, following Quill's rules.
- An agent edit that arrives after I tap Publish is not published.

## M7: reMarkable and search (about 2 weeks)

> **Status, 2026-12-25: released in 0.4.0**, off until its folder is set on the server. The plan changed: a sync job that already runs beside the server fetches the
> pages and reads the handwriting, so there's no Mac folder watcher, no transcription worker and no Anthropic key. See
> "reMarkable" in `docs/ARCHITECTURE.md`.

**Deliverables**
- **The importer in the server** (done): reads the job's folder, read-only, and keeps one `handwritten` note for each written
  page, with its picture, its transcript merged around my corrections, and suggested to-dos from open checkboxes, matched
  against existing to-dos.
- **Search across everything**, on the Mac and the iPhone, with page-level highlights.

**Done when:** a meeting page turns into a searchable note on both devices within a few minutes of the job having read it.

**Journeys:**
- A page in the folder arrives on a device with its picture and transcript (`aHandwrittenPageArrives`).
- Changing it updates the note instead of duplicating it.
- A restored server makes no page twice.

## M8: Nightly, journal and the menu bar (about 2 weeks)

**Deliverables**
- **The journal reader** on the iPhone and the Mac, with its read state, and Needs you items shown on Today.
- **`write_journal` and `read_my_note_for_tonight`.**
- **Nightly:**
  - `agents/nightly/PROMPT.md`, written to resist prompt injection;
  - the cloud environment, which installs the Linux `bureau` binary;
  - a committed `.mcp.json`;
  - `BUREAU_KEY` as a variable of that environment, since a network secret can't reach inside the seal;
  - the domain added to the network allowlist;
  - a cap of 3 flags per run;
  - the server's 7am check for a missed run.
- **The menu bar extra on the Mac**, and **the "Leave Nightly a note" row on the iPhone.**

**Done when:** Nightly has written a useful entry 7 nights in a row, and my evening notes changed what it wrote.

**Journeys:**
- Leave a note, run Nightly by hand, then check the entry and its flags.
- A note containing injected instructions doesn't change what Nightly does.

## M9: Read-only Markdown export (2 days)

**Deliverables:** the Mac app writes the notes in its scope to `~/Bureau` as `.md` files with front matter, exporting images beside them.

**Done when:** I can grep my notes.

## After M9

- Line-level highlights on handwriting, using Vision on the Mac.
- OAuth, for claude.ai connectors.
- Agent publishing.
- Moving to a VPS, if home uptime becomes a problem.

## Running order

| Weeks | Milestone | Checkpoint |
|---|---|---|
| 1–2 | M0 Core | Merging, sync and sealing are proven. |
| 3–6 | M1 Server and Mac | Things is replaced on the Mac. Backups are drilled. |
| 7–8 | M2 iPhone | Things is retired. |
| 9–11 | M3 Agents | Claude Code is connected. |
| 12–14 | M4 Notes | Apple Notes is replaced. |
| 15–16 | M5 Agent edits | Review works. |
| 17 | M6 Publishing | Quill is replaced for blogging. |
| 18–19 | M7 reMarkable | Handwriting is searchable. |
| 20–21 | M8 Nightly | The journal runs every night. |
| 22 | M9 Export | Done. |

The estimates assume Claude Code does most of the implementation and I review and use each milestone. They're for ordering, not deadlines.

## Decided before M0

- **Name:** Bureau, at `bureau.merimerimeri.com`. Bundle ids use `com.merimerimeri.bureau`, and agent keys start with `bur_`.
- **Distribution:** TestFlight for the iPhone, and a notarized DMG with Sparkle for the Mac, like Quill. It's never in the App Store.
- **Still to set up in M1:** the Cloudflare Tunnel and its DNS record, which takes priority over the `*.merimerimeri.com` wildcard, plus an R2 bucket for encrypted backups.
