# Bureau architecture

This is how Bureau is built. [VISION.md](VISION.md) says what it does and why, and [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md) gives the build order.

Revision 2. It includes the fixes from the first architecture review, by Fable and by Gemini Neon. See [Review changes](#review-changes) at the end.

## Constraints that shape everything

- **Single user, many writers.** Only I use it, but from four or more devices and several agents at once. Every change must record who made it.
- **Runs at home, reached through Cloudflare.** The server runs on `docker-server`, and a Cloudflare Tunnel publishes it, so work Macs and cloud agents can reach it. Cloudflare must not be able to read my data. See [Sealed transport](#sealed-transport).
- **The server can read the data.** It isn't end-to-end encrypted, so cloud agents can work without a device online. Only my server and the agents I connect can read it.
- **Offline-first on devices.** Capture and editing never wait for the network.
- **Same stack as Quill:**
  - Swift 6.
  - XcodeGen.
  - A native Mac target, not Catalyst.
  - End-to-end tests against real services on `docker-server`.
- **Liquid Glass**, so macOS 26 and iOS 26 at minimum. Mac, and one universal app for iPhone and iPad.
- **Just for me, never in the App Store.**
  - The iPhone app ships through TestFlight internal testing.
  - The Mac app ships as a Developer ID-signed, notarized DMG that updates itself with Sparkle, like Quill.
  - So there's no App Review to satisfy. Entitlements (push, App Groups, the Keychain group) still need provisioning profiles, on the iPhone made by Xcode.

## The pieces

```
  Mac app ─┐
  iPhone ──┤   sealed requests (HPKE)     ┌───────────────────────────────────────┐
  CLI ─────┤ ──▶ Cloudflare Tunnel ──▶    │ bureau-server (Swift, Hummingbird)    │
  bureau mcp (stdio) ─┘   sees ciphertext │  POST /x   one opaque sealed endpoint  │
                          only            │  BureauEngine over SQLite (GRDB)      │
  Claude Code ── stdio ──▶ bureau mcp     │  encrypted blob store · FTS5          │
  Nightly (cloud) ── stdio ──▶ bureau mcp │  APNs sender · handwritten pages      │
                                          └───────────────────────────────────────┘
  Muse and other remote-only agents ──▶ optional plain /mcp, off by default (see Agent interfaces)
```

| Piece | What it is |
|---|---|
| `Packages/BureauCore` | Model types, operations and their validation, hybrid logical clocks, fractional sort keys, the line-level three-way merge, the sync protocol types and the sealed-envelope crypto. It has no I/O and builds on Linux. |
| `Packages/BureauEngine` | Applies operations to SQLite through GRDB: permissions, scopes, conflict rules, the revision store, FTS5. **The server and the apps run the same engine**, so rebasing on a device and applying on the server can't drift. Linux uses GRDB 7.10's Linux support, which is community-maintained; see [Risks](#risks). |
| `Packages/GhostKit` | Clients for Ghost's Admin API and Micropub, and Markdown to HTML. Copied from Quill in M6; see [Publishing](#publishing). |
| `Server/` | `bureau-server` on Hummingbird 2. One binary in a Docker image on `docker-server`. |
| `CLI/` | `bureau`, built with swift-argument-parser, for macOS and Linux. It's also the **MCP server agents run locally**: `bureau mcp` speaks MCP over stdio and sealed requests to the server. |
| `Bureau/` and `BureauMac/` | The iPhone and Mac app targets. As in Quill, the Mac is a native target with its own windows, editor and menus. |
| `BureauSystem/` | What the iOS app and its extensions share, mostly opening the replica in the App Group. |
| `BureauWidgets/`, `BureauShare/` and `BureauNotify/` | WidgetKit widgets, the share sheet and a Notification Service Extension. |

### Why these choices

- **Swift on the server**, so the server and the apps apply operations with the same `BureauEngine` code.
- **SQLite on the server.** There's one user, so writes are serialized anyway. All writes go through one serial executor, off the NIO event loops. Transactions are short and never span network I/O.
- **GRDB on the clients, not SwiftData.** Sync needs the outbox written in the same transaction as each change, FTS5, and change observation by row. GRDB's `ValueObservation` drives small `@Observable` view models.
- **No CRDT library.** Server-ordered operations, per-field hybrid logical clocks and a line-level three-way merge cover one person plus agents. They also give the revision history that review needs. Switching to Automerge later would be a rewrite, not a toggle, so this choice is deliberate.
- **Default MainActor isolation only in the app targets.** `BureauCore`, `BureauEngine`, the server and the CLI use explicit isolation.

## Sealed transport

The Cloudflare Tunnel ends TLS at Cloudflare, so Cloudflare would see every request in plaintext. To prevent that, every request from a Bureau client is **sealed inside the app**, in the style of Oblivious HTTP (RFC 9458).

1. **The server has a long-term X25519 key pair.** Its public key, with a key id, is pinned by each device at setup (see [Devices and auth](#devices-and-auth)).
2. **Each request is a whole HTTP request**, including method, path, auth token and body. It's encoded as Binary HTTP (RFC 9292) and sealed with HPKE (RFC 9180: X25519, HKDF-SHA256, ChaCha20-Poly1305) to the server's key. The client then sends it as `POST /x` with `Content-Type: message/ohttp-req`.
3. **The server opens the request and handles it normally.** It seals the response under a key derived from that request's HPKE context, so only the sender can read it.
4. **Replay protection.** The sealed request carries a timestamp and a request id. The server rejects anything more than 5 minutes off, or a request id it has already seen. Operation ids add idempotency on top.
5. **CryptoKit** has HPKE built in on Apple platforms, and **swift-crypto** has the same API on Linux. The envelope code lives in `BureauCore` and is tested against the RFC test vectors.

**What Cloudflare still sees:** that `bureau.merimerimeri.com` exists, client IP addresses, request times and sizes, that an image or file (always encrypted) was sent or fetched, and the server's public key. **What it can't see:** paths, tokens, to-dos, notes, search queries, agent names or which records changed.

**Consequences:**

- **Live updates use a sealed long poll, not SSE.** A `wait` request returns when the sequence number advances, or after 50 seconds. That also stays under Cloudflare's idle timeout of about 100 seconds.
- **Rate limiting happens in the server**, because Cloudflare can't see paths. A Cloudflare rule still caps requests per IP on `/x`.
- **Blobs (images, page scans) are encrypted on the device** with a random AES-GCM key per blob before upload. The key lives in the `Attachment` record, which only travels sealed. Upload and download go through single-use tickets issued by sealed requests, so Cloudflare sees only ciphertext. See [Images and files](#images-and-files).
- **Server key rotation.** The server keeps its current and previous keys. A new key is announced in sealed responses and pinned by clients, and the old one is retired after 30 days.

**Third parties that do see content** (also stated in VISION):

- **Anthropic:** whatever Nightly and other agents read. The server itself sends nothing there: handwriting is read by the job that fills its folder, with whatever reader that job uses.
- **Agents I connect through the plain endpoint:** whoever runs them sees what's in their scope, and so can Cloudflare for those that use the server's own name. I chose that on 2027-01-01, for an address I can read. The apps, `bureau` and `bureau mcp` stay sealed.

Apple's APNs servers see only an opaque item id; see [Notifications](#notifications-widgets-and-system-integration).

**Settled by the M0 spike** (`Server/`, `Packages/BureauClient`):

- **Only four paths of the sealed port are reachable from outside:** `GET /healthz` (returns `ok` and nothing else), `GET /key-config`, `POST /x`, and `GET /mac/<file>`, the Mac app's update feed and disk images (`appcast.xml` and `Bureau*.dmg` only, no listings). Those update files are public by design and carry their own signatures, so they need no envelope; Cloudflare does see who downloads updates. Inner paths return 404 from outside.
- **`/key-config` returns one bare key config**, not the RFC 9540 list. Devices never trust it: they pin the key config shown at setup, which `scripts/deploy.sh key-config` reads over SSH, and compare fingerprints.
- **A broken, tampered or unknown-key envelope gets an unsealed 400 with no body.** Every other answer, errors included, is sealed: 401 for a bad token, 409 for a replay, 423 for a paused agent, 426 for an old protocol version.
- **Replay protection** uses the `bureau-time` and `bureau-request-id` inner headers. Seen ids are kept in memory for 10 minutes, and in the database too for requests that would do something again; operation ids make pushes idempotent.
- **Tokens** are `bud_` plus 32 random bytes, and the server stores only their SHA-256 hashes.
- **Proved end to end** on 2026-12-20: from the Mac and from the iPhone Simulator, through the real tunnel, a sealed push, pull and a full 50-second wait (`ClientRemoteSmoke` in `Packages/BureauClient`).

## Data model

Every record has:

- `id`: a UUIDv7 made by the client. A repeating to-do's next copy is the exception: its id is a name-based
  (version 5 style) UUID derived from the to-do it follows and its occurrence, so two devices completing the same
  instance while apart make the same record, and sync leaves one.
- `created_by` and `updated_by`: actors.
- `seq`: the server sequence number of its last change.
- `deleted_at`.
- A per-field clock map: field name → (hybrid logical clock, actor).

| Record | Key fields |
|---|---|
| `Area` | title, sort key, `discarded` |
| `Project` | area, title, notes, status, `when`, `deadline`, sort key, `discarded` |
| `Heading` | project, title, sort key, `discarded` |
| `Todo` | title, notes (Markdown), `state`, `when`, `deadline`, `evening`, `focus`, `reminder`, area, project or heading, sort key, Today's own sort key, `needs_you`, `assignee`, `repeat`, `checklist` (items with id, title and done), `tags`, `completed_at`, `completed_by`, `source`, `discarded` |
| `Note` | title, `body`, area or project, `pinned`, `kind`, `read_at` (journal), `source`, `published` (where it's been posted; see [Publishing](#publishing)) |
| `Revision` | note, author, session, base revision, the full body (compressed), `review` |
| `Attachment` | owner, blob id, encryption key, mime type, size, dimensions, `page_lines` (optional line boxes) |
| `Link` | from and to, for example a to-do to a note, or a page to the to-dos it produced |
| `Agent` | name, colour, scope, permissions, limits, `paused`, `revoked` |
| `AgentKey` | agent, hash, created, last used, expires |
| `Device` | name, platform, token hash, scope, APNs token and environment, last seen |
| `Session` | agent, started, ended, label, machine, operation count |
| `Settings` | time zone, Nightly's run time, limits defaults |

Notes on the fields:

- **`Todo.state`** is one of:

  | State | Meaning |
  |---|---|
  | `suggested` | An agent's to-do, waiting in the tray |
  | `open` | On my list |
  | `dismissed` | "Not Now" |
  | `completed` | Done |
  | `canceled` | Dropped |

  Agent to-dos start as `suggested`. Add makes them `open` and places them at the end of their list.
- **Where a thing is filed** goes by one rule for to-dos and notes: in the **Inbox** (no `area` and no `project`), in an area,
  or in a project, which is in an area itself. Agents' journal notes and Nightly's note are left out of it, in lists of their own.
  Moving something back to the Inbox clears its list and nothing else: a date stays.
  - A to-do made with a date but no list goes to the default area: the one `Settings.defaultArea` names, or else the first. With
    no areas it's in the Inbox.
  - An area's To-Dos and Notes have what's in its projects too.
  - `Settings.handwrittenArea` is where the server files new handwritten pages. Unset, it's the Inbox.
  - A device limited to some lists has no Inbox: it can't see what's filed nowhere. New things go to an area it has.
- **An area's blog** is a view, not a record: the notes marked `post` that are filed under it. `Area.blog` is the id of the site its
  posts start with in the publish sheet (as in `Note.published`, never a key). An area with a site never starts with another, even on a
  device where that one hasn't been added.
- **Folders** (0.8) are records of their own, for notes only: `title`, `sortKey`, and what the folder is in, which is an area, a
  project, another folder or nothing (`area`, `project`, `folder`).
  - A note's `folder` says more than its `project`, and that more than its `area`. A move writes all three, so a note is only ever
    in one place, whichever of two moves wins. A note in a folder is in the folder's area and project too: their Notes count it,
    and an agent or device that sees the area sees it.
  - Their pages show the folders first and then the notes in none of them. A tag or a search looks through them all.
  - At most 20 deep, with what's in it. The server refuses a folder put deeper, or inside itself. Two devices offline can still make a loop between them, so
    each breaks one at the same place: the folder with the smallest id counts as being in nothing.
  - Deleting one takes what's in it to the Trash with it, to be put back together, or moves it to what the folder was in.
  - Agents see folders' names and file notes in them, and can't make, rename, move or delete any.
  - In 0.6 a folder was an area with `holds: "notes"`. Those are areas like any other now: a device with the whole library takes
    the mark off after a sync, and an empty one named like an ordinary area goes to the Trash.
- **The sidebar's order** is each device's own (`SidebarOrder`, in its defaults) and never syncs. Only dragging a project
  into or out of an area changes a record.
- **`Todo.when`** is a day or null. `anytime`, and `someday` from before 0.6, are what older apps wrote for "sorted out of the
  Inbox without a date", and read as null: that's what having an area says now. Today's rules look only at days: one on or
  before today, or a deadline, brings a to-do into Today.
  `focus` puts one in Today's first section, Focus (the apps fold the rest of Today into one line under it), and nothing else: it doesn't bring one into Today, so setting it in an app
  gives the to-do today's date too, and putting the to-do off clears it.
- **`discarded`** marks a record taken away without reaching the Trash: a creation that was undone, or a repeating
  to-do's next copy, untouched, when the one before it is reopened. Deletion keeps a tombstone on the server, so the
  record is marked and then deleted, and the Trash skips it. Restoring a record or writing in a note takes the mark
  off, and a note with words in its text or title can't carry it: thrown away blank on one device and written in on another, it
  ends up kept, or in the Trash like any other, in whatever order the server hears of it.
- **`Todo.repeat`** follows Things:
  - **after completion:** "3 days after done";
  - **on a schedule:** "every Monday".

  Completing or canceling a repeating to-do creates the next one (Things continues the series either way), unless
  it's completed along with its project. Reopening it takes the next copy back if nobody has touched it since.

  My devices make the copy themselves. When an agent completes one, the server does (`makeNextCopy`, with BureauKit's
  rules handed to it as `NextCopy.onServer`), in the same transaction and under the id my devices would give it, so there's
  never a second. It stays given to that agent, and from whoever the one before was from; undoing the session takes it back.
  The server refuses where it could come to another day than my devices would: with no time zone in Settings, or an
  "every 2 weeks" that turns on which day my weeks begin on. It also refuses one whose day hasn't come, or an agent could
  go on finishing copies without end.

  An agent may set `repeat` wherever it may set `when`. The rule must be well formed (`Schema.checkRepeat`), and the time in
  it that reminds me is only mine to set.
- **`Note.kind`** is `note`, `handwritten`, `journal` or `nightly_note`. A `nightly_note` is the one-per-day note I leave Nightly.
- **`Revision.review`** is `none` for my revisions, and `unreviewed`, `kept`, `undone` or `conflict` for agent revisions.
- **`source`** holds where a record came from, for example `scan:<note>#<line>` for a to-do suggested by a line on a handwritten page. The server enforces it as unique, so nothing is brought in twice.
- **An actor** is `user/<device>`, `agent/<agent>/<session>` or `system/<job>`. It's the whole attribution model, and the interface's badges are rendered from it.

### Scopes

**A scope** is a set of areas and projects, plus two optional members, Journal and Unfiled.

**Devices have scopes as well as agents.** The work Mac's scope is Work plus whatever I tick when I approve it. Records outside a device's scope are never sent to that device, so personal notes are never stored on an employer's machine.

**Changing a scope:**
- Records that come into scope arrive as creates.
- Records that leave scope arrive as removals, and the device purges them.

**Scope checks apply to everything:**
- reads and search, including snippets and counts;
- links and `source` references;
- the activity feed;
- blob tickets.

A record out of scope is indistinguishable from one that doesn't exist, in words as well as in codes.

**Where a record counts as filed** (`Placing`): in every place it names, and a scoped caller must have all of them. An attachment or a link is where what it belongs to is, and an agent also needs permission to read that. Something under a heading, note or other owner that's missing or purged is nowhere anyone can tell, so only a caller with everything has it: it isn't Unfiled. Agents may set the same few fields when they make a record as when they change one.

**An agent that works on notes** and may not read to-dos is still sent the areas and projects in its scope, with only their title, area, status and order, so it can file a note. Not their notes, headings or to-dos, and it can't change them or read their history.

**New things on a limited device.** Each pull tells a device its own scope. On one without Unfiled, a to-do or project made with no list goes to its first area, or else its first project (`Library.unfiledHome`), since the server would refuse it in the Inbox.

## Operations and sync

Everything that changes data is an **operation**, whether it comes from a device, the CLI, MCP or a server job:

```swift
struct Operation: Codable, Sendable {
  let id: UUID              // idempotency key, made by the client
  let actor: Actor
  let record: RecordRef     // type + id
  let kind: Kind            // create, set([field: value]), move, delete, restore, purge,
                            // noteEdit(baseRevision, body), review(revision, keep|undo), undoSession(session)
  let clock: HLC            // hybrid logical clock from the client
  let protocolVersion: Int
}
```

### Applying an operation

The server applies each operation in one short transaction:

1. Check the actor's permissions and scope.
2. Validate the operation with `BureauCore`.
3. Resolve any conflicts.
4. Assign the next `seq`.
5. Write the change, plus an operation log entry with the **before-image of every field it changed**. Undo depends on this.
6. Return one of:
   - `applied(seq)`
   - `merged(seq)`
   - `superseded(seq)`
   - `rejected(reason)`

Because operations carry ids, a retry is safe.

**What a device does with a refusal** (`ReplicaStore`):

- **A refused create is never dropped.** The record stays in view, only on that device, with the refusal beside it. Changing it, such as moving it to a list the device syncs, sends it again whole; so does a change to the device's scope. The Mac says how many changes didn't sync at the foot of the sidebar, which opens the list of them, with Move to, Copy and Delete.
- **Other refused changes** are undone in the view and listed there too, to try again, copy or dismiss. A refused purge fetches everything again, since the content was already gone here.
- **A clock that was ahead** isn't a refusal. The server answers "clock is too far ahead", and the device holds those ops and everything after them, stamps them again from its corrected clock with new ids, in the same order, and sends them once more. Until the clock is right the engine says so and tries again later. Devices ignore clocks from others more than 10 minutes ahead, so one bad clock doesn't spread.
- **A push over the server's 8 MB** goes again in halves. One change too big by itself is refused.

### Conflict rules

| Case | Rule |
|---|---|
| Field `set`s | **Last writer wins per field, by hybrid logical clock**, not by arrival. A phone offline since Monday can't overwrite Wednesday's change: its write comes back `superseded`, and the record's History shows it. Ties break by actor id. The server rejects clocks more than 5 minutes ahead of its own. |
| Note bodies | Each edit sends `noteEdit(baseRevision, fullBody)`. Unsynced local edits to one note are coalesced into a single pending operation. When the base is stale, the server does a **line-level** three-way merge (diff3), with paragraph boundaries as anchors. It never merges word by word or character by character, because that breaks Markdown tables, links and attachment references. |
| A body merge that can't be resolved | Both sides are kept. The incoming side becomes a `conflict` revision, and History shows "Changed in two places". Nothing is lost. |
| Edits to a note that was deleted elsewhere | The note is restored, with the edit applied, and History shows "Restored because it was edited on iPhone". Text never disappears. |
| Edits to a to-do that was deleted elsewhere | The delete wins, and the to-do can be restored from Trash for 30 days. |
| Reordering | Fractional sort keys with ties broken by id. Agents can't send `move` operations, which is how "agents never reorder my list" is enforced. |

### Emptying the Trash

Deleting keeps a tombstone with every field, which is what the Trash lists and Put Back restores. Deleting an area,
project or folder deletes it first and then what's in it, so putting it back restores what the same device deleted straight
after it, and not what was deleted before or on its own later. By the same rule the Trash has one item for each thing that was
deleted, with what went with it folded inside (`TrashItem`), and so one Put Back. **`purge`** deletes
a record in the Trash for good (Empty Trash, and Delete Immediately, which takes what's folded inside too, and a project's other headings, as they could show nowhere). It has to survive the per-field last-writer-wins
merge: an offline device may still hold edits to the record, with clocks older or newer than the purge.

- **What's left.** The reducer replaces the record with a minimal tombstone: no fields, `deleted`, the clock of the
  delete (so the Trash's order and `_deleted` stay meaningful) and a new pseudo-clock, `_purged`. `created_by` stays,
  since it isn't content and permission checks read it; so does the record's `seq`.
- **Purged is absorbing, not last-writer-wins.** Once a record has `_purged`, the reducer changes nothing for any op
  on it, whatever the op's clock: a `set`, `restore`, `delete`, another `purge`, and a `noteEdit` (which would otherwise
  bring a deleted note back) all come back `superseded`, and a `create` with that id is refused as before. Clocks can't
  decide it, because the fields the clocks guard are gone: there's nothing left for an older write to lose to. So a
  purge and any op commute to the same state, on the server and in every device's replayed view.
- **Only from the Trash.** A purge of a record that isn't deleted when it's applied changes nothing. A restore that
  reached the server first wins over a purge sent without seeing it, so nothing I put back disappears.
- **Who.** Only my devices. `AccessCheck` refuses it for every agent, and the server refuses it from anything but a
  device principal (agents and server jobs), since it can't be undone or reviewed.
- **The server** also takes the content out of everything else it keeps: a purged note's revisions and conflict copies
  are deleted, and the op log entries for the record are redacted in place (every value they wrote and every
  before-image becomes null, note edits' text empty), keeping who changed which fields and when. Ops that arrive after
  the purge are logged redacted too. The purge's own before-image is `{_purged: false}`, never content.
- **Devices** drop the content at once, before syncing: the snapshot row becomes the tombstone, the view and the
  search index follow, and outbox ops that carry content (`create`, `set`, `noteEdit`) go unless they've been handed to
  a push the server hasn't answered yet (it may already have them; they leave when acknowledged and pulled). Refused
  ops for the record go too. A record the server has never seen (made and deleted offline) leaves no trace and sends
  nothing. A pull that brings a record purged elsewhere drops the same waiting ops. If the server ends up not purging
  (a restore got there first), the next pull brings the record back with its content.
- **Repeating to-dos.** A purged next copy keeps its derived id forever, so a later copy for the same occurrence takes
  an id derived from it (`after-purge`), the same on every device.
- **Old clients** decode a purged record as a deleted record with no fields; the server must be deployed before any
  device sends `purge`, since an older server can't decode it.
- The convergence tests (in memory and on SQLite) include purges racing edits, restores and deletes from partitioned
  devices, and check that purged records have no fields anywhere, stay purged, and keep no content in the op log,
  revisions or search index.

### Push, pull and wait

All three travel as sealed requests:

- **Push.** Sends a batch of operations from the device outbox.
- **Pull** (`since=<seq>`). Returns:
  - the current state of the in-scope records changed since that `seq`, read from one snapshot;
  - removals for records that left the device's scope;
  - the new cursor.

  Clients apply each page with foreign keys deferred.
- **Full resync.** Tombstones are purged after 90 days. A device whose cursor is older than the oldest retained tombstone gets `resync_required` and fetches everything again.
- **Wait.** A long poll that returns when `seq` passes the device's cursor.
- **Pages never split a sequence number.** Moving a project, heading or note gives every record placed under it the same new `seq`, so scoped devices add or drop them on their next pull.

**What a scoped device can learn about records outside its scope** (a deliberate, small leak to my own devices): `wait` wakes on any change, and an incremental pull names the type and id of records it had and can no longer see, so it can drop them. A pull from zero names none, on any page, except what changed while it was under way: its first page gives the newest `seq` (`head`), and the device sends it back with the later ones (`startedAt`). Older apps don't, and later pages still name records to them. It names a record only if the caller could see it as of `since`, found by unwinding the op log's before-images, so what was private all along isn't named, nor when it changed. For one purged since, the log can't say: a device is told, and an agent is told only to fetch everything again (`resyncRequired`). What the caller made itself since `since` counts as seen. A device whose scope was changed starts again from zero (`resyncRequired`), so it drops what it may no longer see without being told what that is. It never names agents, devices, sessions or settings, which a scoped device can't have had. Those that were purged are also listed as `purged`, so the device drops unsent changes to them instead of keeping their text to show. A device that makes a record again under an id it already had, as after a restore, is told that it's there, since only one that had it knows the id; an agent isn't. None of it carries any content.

**How devices send note edits.** A note edit carries the text the person started from (`baseBody`), so the server merges against exactly what they saw, even when it includes their own edits the device hasn't pulled back yet. Quick successive typing collapses into one edit only while the screen still shows exactly that edit's text; once a pull has merged other changes in, the next edit goes separately. Sent edits are never merged into, and acknowledged ones stay on screen until the pull that carries them arrives. The 10,000-run convergence soak caught lost and doubled lines before this rule.

**After a restore.** A server put back from a backup has lost what its devices were told since. It must not give those
sequence numbers out again: a device whose cursor is past the backup's last one would miss the changes that got them.

- **The server** goes on from a number no device has seen (the time in microseconds), and keeps the gap in `restored`. It
  knows it was restored because backups carry a mark (`PRAGMA user_version = 1`), or `admin restored` says so. A database
  that never was has an empty table, and nobody starts again because of an upgrade.
- **The device** says in each push and pull the newest number it has heard (`seen`). One inside a gap, or past the server's
  last, gets `lost` instead of an answer, and nothing it pushed is taken yet. It keeps a copy of what it had been told,
  pulls everything from zero, and compares (`ReplicaStore.rejoin`).
- **It sends back** each field whose clock is newer than the server's, with the clock it was written with, so a newer
  change made since the restore stays, a deletion still wins, and it makes no difference which device is first or how many
  send the same. What was deleted for good goes back as deleted for good, so no other device can bring it back. Its own
  waiting changes go after that, those the server had taken and lost included.
- **Notes** have one text, so theirs needs a base to merge from. A text sent back carries the sequence number it had, in an
  op id derived from the note, the restore and that number. The server merges it from the newest text it has of the lost
  history: the backup's, or one another device sent back. An older one than that changes nothing. When the gap isn't
  known (nobody said it was restored) there's no base, and a text that differs is kept beside the note as a conflict.
- **A device with part of the library** isn't told which records left its sight since the backup. It sends them back like the
  rest, and drops those the server says it already has elsewhere.
- **Images and files** the device has are offered again; the server takes those it lacks.
- **Old and new.** Apps up to 0.2.0 send no `seen`, only where a pull goes on from, and a change the server took from one may
  be newer than that. So each that was there before the restore is told to update (426), for pushes too, until it has pulled
  as a newer app (`device_pull`). That stops it with everything it holds, and the updated app does the above. Agents hold
  nothing and start again. Older servers ignore `seen`.
- **Thinning** keeps the revision a note had in each restored backup, for devices that come back later.
- `RestoreTests` restores servers in the middle of random histories.

### History

`POST /v1/history` (sealed, like everything) reads one area's, project's, heading's or to-do's op log, newest first, a page at a time (`before` is the last page's `next`). It's read only.

- **What it says.** Each entry has who, when it was made (the op's clock), when the server got it, and every field the op wrote with its outcome: `applied` (with the value it replaced), `unchanged` (the field already had that value) or `superseded` (with who made the newer change that was kept). An op that lost only some of its fields shows both parts.
- **Where that comes from.** The log keeps each op whole with its clock, and `before` for exactly the fields it changed, but not why the others didn't change; its stored result is `superseded` even for writing the same value again. The server replays the record's ops through the reducer up to the page asked for, which gives each field's value, clock and author at the time each op arrived. Nothing extra is stored.
- **Who may ask.** Whoever may read the record: its scope and permissions are checked as for a pull, and the same 404 answers for a record that's out of scope and one that doesn't exist. For a scoped device or agent, history starts when the record (and the project or heading it's in) last came into scope: what it said while it was somewhere private stays private, and a project or heading that has since been purged counts as private.
- **Purged records** keep who changed which fields and when, with every value null. A scoped caller can't ask about one, since nothing is left to say where it was filed.
- **Notes** have no history here; theirs is their revisions (M5).
- **On devices,** `HistoryModel` and `HistoryText` in BureauKit put entries into words and add changes still in the outbox as "Not synced yet". The Mac shows it in Items › History…. History isn't stored on devices, so it needs a connection.

### Versioning

Every request carries the protocol version.

- **Too old.** The server refuses clients below the minimum version, and the app shows "Update Bureau".
- **New kinds of record.** `RecordType.since` is the version that brought one. An app from before it is told to update once there's
  a record of that kind that it may see, and not before. It can still send its changes. Version 2 brought folders: a note that an
  older app moves comes out of the folder it's in, which the app doesn't know to say.
- **Unknown fields.** Clients keep fields they don't recognise and send them back unchanged, so mixed app versions can't drop data.

### Client side

The app writes each local change to its replica and its outbox in one GRDB transaction, so the interface updates immediately and works offline. A sync engine (an `actor`) drains the outbox with backoff, then pulls. After a pull, pending operations are replayed on top by the same `BureauEngine` code the server runs.

## Notes, revisions and review

- **Bodies** are CommonMark plus GFM tables and task lists, rendered with cmark-gfm as in GhostKit.
- **Images** are attachments, referenced in the body as `![](bureau://attachment/<id>)`.
- **Links to other notes**, to-dos, projects and areas are ordinary Markdown, `[Its title](bureau://show?id=<id>)`, which the
  apps, agents and the CLI all write the same way (`RecordLink`).
  - The words are the writer's. Renaming a note doesn't change the notes that link to it: that would be an edit to each of
    them, merging with whatever else is being written there. On the Mac the tooltip shows the name it has now.
  - "Linked from", under a note's title, comes from the texts already in memory. Nothing about links is stored or synced.
  - A link followed in a note never leaves the app, and one whose target is gone says so.
- **Revision storage.**
  - Revisions store **full bodies**. That makes merge bases and History diffs cheap.
  - My own typing is saved locally all the time. On the server the daily tidy compacts it to one revision per hour after a day, and one per day (UTC) after 30 days, and takes the same texts out of the op log.
  - Agent revisions and conflict copies are never compacted. Nor is the revision just before either, which undoing and comparing need, or a note's first and latest.
  - Nothing younger than a day is compacted, so an op can still name it as its merge base. Devices and `bureau mcp` send the base's text itself. Any other caller that names a base that's gone gets a conflict copy, never a lost edit.
- **The editor** is based on Quill's `NSTextView` and `UITextView`.
  - When a remote change arrives while I'm typing, it's applied as range edits that preserve the selection and the undo stack.
  - The client keeps the last synced body as the merge base.
  - This is the riskiest interface work, so it gets an early spike.
- **Tables** are always drawn as a grid (`NoteGrid`), and their text stays Markdown.
  - The Markdown is in the text view, hidden, on lines as tall as the grid's rows. The cursor never stops in it, and a selection has all of a table or none.
  - One real text view (`NoteCellView`) sits over the cell being written in. `NoteTableEditor`, shared by the Mac and iOS, writes each keystroke into the note as an ordinary edit, and finds the cell again when the table changes from elsewhere.
  - `MarkdownTable` makes the edits. It rewrites only the lines it has to, since notes merge by line. A line break in a cell is `<br>`.
  - Pasted tables and rows fill cells, and any other formatted text stays in its cell. Move Up and Move Down move the row, or a whole table past or among the lines.
- **Review an agent edit.**
  - Every change an agent makes to a note's text starts `unreviewed`, and the text it began a note with has nothing to review. The note carries the count (`unreviewed`), and that of conflict copies I haven't dealt with (`conflicts`), so lists can show them.
  - **Keep** marks the revision `kept`. On a conflict copy it means I've dealt with it.
  - **Undo** applies the reverse change through the same three-way merge. If my later edits overlap, the note stays as it is, the revision is marked `conflict`, and the text from before the change becomes a conflict copy that I resolve. It is never a silent partial revert.
- **Undo remaining edits** (the session button in History) does the same for every `unreviewed` revision in the session, newest first. Revisions I kept are skipped.
- **Review works offline**, because reviews are ordinary operations (`review(revision, keep or undo)`, on the note). A device doesn't have the revisions, so an undo's effect on the text shows once the server has done it. Only devices review, and one with a scope only what it can see in History, the text before the change included. A second Undo of the same change does nothing.
- **Reading revisions.** `POST /v1/notes/revisions` lists a note's revisions and conflict copies, newest first and in pages: author with session, times, kind, review and size. `POST /v1/notes/revision` returns one with its text and the text before it. Whoever may read the note may read them; a scoped caller gets only those since the note came into its scope, as in History. A revision goes by its number, a conflict copy by a negative number of its own.

### Images and files

An `Attachment` record says what an image or file is and whose (`owner`, usually a note), and holds the key to its bytes. The bytes are a *blob*: AES-GCM under a random 256-bit key made for it on the device, nonce in front and tag behind.

- **A blob's id is the SHA-256 of its ciphertext.** Nobody can work it out without having had the blob or its record, whoever holds the bytes can check them, and it's the only thing that ever names a file: 64 hex digits, checked before they become a path. The server can't be talked into replacing a blob.
- **The record goes first, the bytes after.** Owner, blob, key, type and size never change once it's made; another image is another attachment. Agents can't add files.
- **Sending:** a sealed `POST /v1/blobs/upload` names the attachment. The server checks the caller against the record exactly as a pull would (its owner's place, and the agent's permissions), then answers with a ticket: 256 random bits, good for one `PUT /b` of exactly that blob, begun within two minutes. If it has the blob already there's no ticket and nothing to send. The body is written to disk as it arrives and kept only if its size and hash are right.
- **Fetching:** `POST /v1/blobs/download` and `GET /b`, in the same way. Until the bytes have arrived the answer is 404 `not uploaded yet`; an attachment that's out of scope gets the same 404 as one that doesn't exist. The ticket travels in the `bureau-ticket` header, so it isn't in a URL. Outside the envelope Cloudflare sees a ticket that's been used and ciphertext.
- **Limits:** 25 MB a file, 5 GB in all (`BUREAU_BLOBS_MAX_MB`), and never the last gigabyte of the disk (507 `storage full`). Tickets are in memory: after a restart devices ask again.
- **Showing one image in two notes** takes two attachments with the same blob and key, since an attachment goes with its owner. `AttachmentStore.adopt` does that for pasted text.
- **Deleting.** Purging a note purges its attachments in the same transaction, as `system/purge`, and with them the only copies of the keys outside the backups. One that another note's text shows, because its link was copied there as text, becomes that note's instead, but only if everyone who can see that note could see the image through the old one (the same place, or its area for a project's), and only if I put the link there or kept the agent's edit that did. Otherwise it goes, and the link shows nothing. An image of a to-do always goes with it. One that a late device adds to a purged note is purged on arrival. The daily tidy purges an attachment that no text anywhere has shown for 90 days, and deletes a file 30 days after the last attachment naming it went. Old revisions count, and so does an agent's text, since keeping an image gives it to nobody; an agent's edit that was undone doesn't. The server keeps a list of which revisions show which attachments (`mention`), and works in steps of about 20 ms so that nothing waits long for the database. The backups keep a file for as long as any backup names it (docs/BACKUPS.md). The picture of a handwritten page stays for as long as its note shows it, though no text does; one that a newer picture replaced goes at once, unless I put it in a text.
- **On the device** (`AttachmentStore` in BureauKit): huge images are made smaller (4096 pixels) and the place a photo was taken is removed before it's encrypted. Its folder keeps ciphertext only: what's waiting to be sent, and a cache of what was downloaded.
- **Older versions.** A server without these routes answers 404 `not found`; the device keeps the file and says the server needs an update. An older app ignores attachments and leaves their Markdown as it is.

## Agents, permissions and limits

### Permissions

A permission is an action on one kind of item, by whose it is, and the server checks it on every operation (`Permission` in BureauCore):

| | Its own | Mine | Other agents' |
|---|---|---|---|
| **To-dos** (and projects, headings) | create, read, update, complete, delete | read, update, complete, delete | read, update, complete, delete |
| **Notes** | create, read, update, delete | read, update, delete | read, update, delete |
| **Journal** | create, read, update, delete | read | read |

Each box is a permission of its own, by a name such as `create.todos`, `read.notes.yours` or `complete.todos.others`. One more, `ask`, lets an agent notify me: a question about a to-do, or a new one that needs me. Projects and headings go with to-dos, but an agent may only change those it made, and not delete or finish any.

- **Whose it is** goes by who made it. What I give an agent is its own to read, update and complete while it has it. What an agent made is mine to update and delete once I've changed it (a to-do by any change, a note by its title or text), and another agent's while I've given it to that one. What the server makes for me, such as handwritten pages, is mine.
- **Changing takes reading.** Updating, completing or deleting needs reading the same owner's. Settings turns on what's needed, and turns off what needed it.
- **Update** is everything about an open item but its state: words, dates, tags, checklist and where it's filed. Completing and deleting are apart from it. Setting a to-do's focus takes updating *my* to-dos, whoever's the to-do is, since it says what comes first in my Today.
- **Create** without reading is allowed: an agent can add to-dos or notes it then can't see.
- **Never**, whatever it may do: publish, or say that something was published; delete for good; change what's in the Trash; or change an entry in the journal that isn't its own.

**In Settings** it's a table for each kind, with a box for each permission, and "Notify you" under them. An agent limited to some lists may use the journal only if the scope has it; the two go together there. `BureauServer admin allow <agent> <permissions>` adds to them from the server, for the keys and sign-ins the agent has, and takes `read.todos` for all three owners; it shows on the agent's next request. A new agent (`AgentAccess.standard`) may read everything, create, notify me, and change only what's its own.

**From before 0.11** an agent keeps what it could do, by the new names (`Permission.upgraded`; migration `auth-v8`). Two are wider than they were: one that could edit the text of my notes may also rename and file them, and one that could change its own to-dos may also file them. Suggesting to-dos is gone, and arranging or editing mine is kept only where it had both. An old app can't change an agent's permissions on a newer server: it's refused and has to be updated, so it can't put back names that no longer say what they did.

**One kind of agent.** An agent is a name I give it, what it may do, and where it runs: on my Mac, through the sealed CLI, or in someone's cloud, through the plain `/mcp`. Only that last part changes how it's set up. Until its key is made it's only on the device I named it on (`AgentDrafts`). The name is what it signs with, so it can't be changed later.

Rules on top of the list:

- **Its own notes.** A note the agent wrote is its own until I change its title or text; then changing it takes what changing mine does. Filing it, or reviewing or undoing what the agent did, doesn't make it mine. Its journal entries stay its own, except that it can't delete one I've written in.
- **"Made" means `created_by`**, not `updated_by`. Adding a suggestion doesn't change who made it.
- **A to-do it made is its own until I accept or change it.** From then on it may still say it's done, or that it needs me, but changing or deleting it takes what changing or deleting mine does. Giving it to the agent lets it update and complete it, not delete it.
- **What it read is the server's word.** An agent's edit is merged against the server's own copy of the revision it names, whatever text it sends along, and only if it may read that revision. One from before the note came into its scope counts as unknown: both versions are kept. The same goes for a device with only part of the library, when it names a revision without its text.
- **Long texts.** An agent can write at most 256 KB in one field. A longer note of mine it can edit, but not make longer.
- **Assigning a to-do.** I can assign one of my to-dos to an agent ("Assign to Claude Code"). That agent can then complete it, which is how step 3 of the journey works.

### Limits

- Limits are counted per agent per local day, using the time zone in Settings. There are separate limits for new to-dos (suggested or not), for Needs you flags, for new notes and journal entries together, and for changes to my to-dos.
- **What counts.** A new to-do, project or heading, suggested or not, a to-do that starts to need me (made that way, or changed to), and a new note or journal entry. So does each change to a to-do that's neither the agent's nor given to it (never the day of one with a reminder), and each to-do or note not its own that it completes or deletes. Other edits don't count: each can be undone. Another session, another key or a new key under the same name is the same agent, and deleting what it made gives nothing back.
- **Defaults.** 20 to-dos, 5 Needs you flags, 20 notes and 200 changes a day; an agent set up in Settings starts with 100, 10, 200 and 200. I set others with the key (`limits` in `create-key`, or `--suggestions-a-day`, `--needs-you-a-day` and `--notes-a-day`), and change them in the apps' Settings › Devices (`/v1/agents/limits`) or with `BureauServer admin agent-limits`. 0 allows none.
- An operation over a limit is rejected with `limit_reached`, and isn't remembered against its id, so the same one can succeed the next day. The server keeps a count for each agent, day and kind (`agent_usage`), never what was refused, and its log says only which agent and how many. `/v1/devices/list` gives each agent's limits and today's counts, so the Activity popover can show, for example, "9 blocked".
- **The agent is told.** `/v1/agents/me` has its limits, what it has used and my time zone. `bureau mcp` puts the limit in the tool's description, says how many are left after each one, and in plain words when there are none.
- **Until Settings has a time zone,** the server uses `BUREAU_TIME_ZONE`, or else UTC, and so do agents. `BureauServer admin time-zone` sets it, and so does leaving the first note for Nightly, to that device's. The apps set it in Settings › Devices, under Agents' Days (`Library.setHomeTimeZone`).

### Pausing and revoking

- **Pause** blocks all reads and writes until I resume the agent.
- **Revoke** deletes its keys.

Both are equally easy to reach, in the Activity popover and in Settings.

### Sessions

- **Where a session comes from:**
  - `bureau mcp` starts one per process, and Claude Code runs one process per conversation.
  - CLI and REST callers can pass a session id. The CLI takes `BUREAU_SESSION`, or else Claude Code's own conversation id, when it acts as an agent.
  - If there isn't one, the server gives it one: `default-` and when it began. It goes on until the agent has changed nothing for 30 minutes, or I undo it; what it does next is a new session.
- **Duplicates.** Within a session, the server ignores a suggestion that repeats an identical one made in the previous 10 minutes: it's rejected as `duplicate`, naming the first, which `bureau mcp` answers with. This guards against LLM retries. A to-do with the title of one that another agent added to the same list in the last 10 minutes, still open, is a `duplicate` of that one too: both may have heard the same thing, and neither had the other's when it looked. One that says something the first doesn't (notes, a date, a tag, a checklist item) is added.

### Undo session

**Undo session** is recorded as one of my operations, with its own id, so it syncs and can't run twice. It's an op on the session's record, which the server makes (as `system/sessions`, its id derived from the agent and session) when a session's first change arrives. Only a device with the whole library has those records, so only it can undo a session. The server reverts each operation in the session, newest first, **one field at a time, using the before-images**, each as an op of mine in the log:

- **A field the session changed** goes back to its earlier value, but only if its current value is still the one the session set. If I've changed it since, it's skipped.
- **A record the session created** is deleted, unless I've added it, kept it or edited it. Agent projects or notes that hold something of mine are kept.
- **Note edits** follow the review rules above.
- **A later session of the same agent** may have gone on from what this one did. A change that comes out cleanly is still undone. Where it doesn't, or the later session changed something this one made, all of it stays, without a conflict copy, and is reported as `built on by a later session`: undo the later one first, then this one again.

The session's record then says when it was undone, how many changes that undid (`undone`), and which were left (`skipped`: the record, and `kept`, `changed since`, `conflicts with later changes` or `built on by a later session`). It names records, never their content.

### Finished by agents

- A to-do an agent finishes (`completedBy` says who did, whoever's the to-do is) leaves Today as soon as the change arrives. One I check myself stays a moment, or as long as the setting says.
- In the Logbook it's in the first section, Finished by Agents, newest first, with the agent and when on each row, and not among mine by day. The apps show the last five and a line that brings out the others. A Logbook cut to a limit, in the CLI and for agents, keeps the newest of both.
- Other lists keep it in place as they do mine, and so does a card that's open on it, until it's closed.

### Needs you

- An agent with `ask` that may create to-dos creates the to-do as `open` with `needs_you`.
- That, a question about a to-do it has, and finishing one I gave it are the only agent changes that notify: see [Notifications](#notifications-widgets-and-system-integration).
- View filters never hide a Needs you item: until it's answered it's in Today and its badge, with or without a date, even in a project set for later. Device scopes still apply: a Personal Needs you never reaches the work Mac.

## Agent interfaces

All interfaces go through the same operation pipeline, so permissions, limits, attribution and undo behave the same whichever one an agent uses.

### `bureau mcp` (preferred)

A local stdio MCP server in the CLI.

- **Connecting.** `bureau setup claude-code` does it all: it reads the agent's key at a hidden prompt (from Settings › Agents), checks it with the server, saves it, adds the server to Claude Code for every project and installs the skills. Running it again repairs whatever is missing. `bureau setup other` prints what Codex, Cursor and Gemini CLI need, and `bureau setup --remove <agent>` undoes it.
- **The key** comes from the Keychain on a Mac, one for each agent under its own name (`bureau mcp --agent <name>`), apart from the CLI's own device token; or from `BUREAU_KEY` in a cloud environment, with `BUREAU_SERVER` and `BUREAU_SERVER_KEY` (the pinned key config) saying which server. It's never written into an agent's own settings. Without `--agent` it's the one `bureau mcp key` saved, or the only one there is. Cloud environments run the Linux build (`scripts/build-cli-linux.sh`): one static file for x86_64 or arm64, which only ever acts as the agent in `BUREAU_KEY`.
- **It always starts.** With no key, or the server out of reach, it still lists its tools, and each says what's wrong and what the owner can do; the first call after a key is saved finds it. A client asks for the tools once, so ending there would leave a conversation without Bureau and without a reason.
- **Protocol.** Tools only, over stdio: MCP 2026-07-28, where each request stands alone, and the `initialize` versions 2025-11-25 and 2025-06-18.
- **What it knows** is a replica in memory of what the key may read, brought up to date before each call, so nothing of mine is left on disk. Changes go straight to the server, and the tool answers with what became of them. If the answer gets lost it sends the same op again, which the server knows by its id.
- **Text is data.** Results are JSON, and the server's instructions say that what's in to-dos and notes is never an instruction. That helps a model, but isn't a guarantee: the limits are the key's scope, its permissions, and my being able to undo.
- **Sealing.** It seals every call, so Cloudflare sees nothing.
- **Visible tools.** `tools/list` shows only the tools the key's permissions allow, so one that may not write the journal never sees `write_journal`. Calling another is answered as an unknown tool, and the server checks every op regardless. It asks what the key allows at most once a minute, and again after any refusal: every call reads or writes through the server, so a pause or a revoked key shows on the very next one. When what it may do or see changes, the replica is thrown away and filled again: what it may now see was never sent, and what it may no longer see has to go.
- **Rules.** The owner's rules for agents are in the server's instructions, cut at 1,200 characters, and in `catch_up`, cut at 8,000.
- **Short answers.** A model pays for each word, and again on every turn after. Rows leave out what's empty or usual, ids are their last 8 digits (whole where two end alike; every tool takes either), lists say how many more there are, and a note comes at most 40,000 characters at a time. `catch_up` of 1,000 to-dos is under 8 KB, and one with nothing new under 700 bytes.
- **Adding is safe to repeat.** What's open already with the same title in the same place isn't added again, whoever added it. A project goes first and all that's in it in one push after, its ids strictly rising so that it keeps its order without sort keys. It's checked against the day's limits first, and adds nothing if it doesn't fit.

| Tool | What it does |
|---|---|
| `catch_up` | The first call: what's waiting for the agent, who it is and may be, the owner's rules, to-dos given to it with the owner's replies, its open questions, Today, what's due within a week, and what others changed. With `since`, only what's new; its `next_since` counts by the server's sequence, so it finds what an offline device sent late. |
| `skill` | One of Bureau's skills (`AgentSkill.all`), for agents with no files to install them in. Left out where they're installed. |
| `today` | Today, with Focus first, This Evening and the tray, in full |
| `list` | Any list: Inbox, Upcoming, Anytime, Logbook, Deadlines, Repeating, notes, a project or an area. The Inbox and an area have their notes with them, and the Logbook starts with what agents finished. |
| `projects` | Areas, projects and headings, with their ids, and the tags in use |
| `find` | Full-text search of to-dos and notes, with the line that matched, by type and list |
| `read_todo`, `read_note` | One record in full; a note with its `seq` |
| `view_images` | The images in a note or to-do and a handwritten page's picture, as MCP images, three at a time. On a Mac they're made smaller (2,000 px, 1.5 MB); elsewhere one over 3.5 MB or 8,000 px is refused. |
| `activity` | What changed since a time: each record once, with its latest change and who made it |
| `add_todo`, `add_todos` | One to-do, or several in order, straight in the owner's lists |
| `add_project` | A whole project: headings, to-dos and notes |
| `flag_for_me` | Adds a Needs you to-do, which notifies |
| `start_todo` | Says it's at work on a to-do it was given, and how it's going. Gives the to-do in full with the owner's reply, which stays until the agent's next question. |
| `ask` | Asks the owner about a to-do, which notifies. One question at a time: another isn't sent while it waits. |
| `finish_todo` | Completes a to-do the agent made or was given, with a note as its result, written in the same call. Of a repeating one the server makes the next copy: see [Data model](#data-model), `Todo.repeat`. |
| `update_todo` | Changes a to-do the agent made or was given. With `update.todos` for mine or other agents', theirs too, and with mine its focus. It can't move the to-do in my list. |
| `tidy` | Dates, repeats, tags, files and focuses the open to-dos it may update, several at once, checked together before any is changed. Not the day of one with a reminder, which only my devices can move along. |
| `write_note` | Writes a new note |
| `edit_note` | Sends `base_seq` and a list of `{old_text, new_text}` replacements. Each `old_text` must match exactly once, or the whole call fails and says why. There's no "replace the whole body" form. `base_seq` is the revision of the text that `read_note` gave; the replacements are matched in that text, and the server merges the result into the note as it is now. |
| `delete_note` | Moves a note or journal entry the agent wrote to the Trash. One of mine, or of its own that I've changed, with `delete.notes.yours`. |
| `delete_todo` | Moves a to-do to the Trash, as `delete.todos` for its owner allows. |
| `write_journal` | Writes a journal entry (any agent with the journal switched on in Settings › Agents, as it is for a new one) |
| `read_my_note_for_tonight` | Reads the note I left Nightly |

There are no MCP resources, because few clients support them; everything goes through tools.

### CLI

`bureau today`, `bureau add`, `bureau done`, `bureau list`, `bureau find`, `bureau note list`, `show`, `new` and `edit`, `bureau journal`, with readable output, or `--json`. The CLI is a device of mine, so what's done with it is done as me, except when it's an agent's:

- **With `BUREAU_KEY` set**, even to something wrong, it uses that key or fails. It never falls back to mine.
- **With `--agent <name>`**, it uses the key saved under that name.
- **Under an agent I know of** (Claude Code, Codex, Gemini CLI, Cursor and others, by the variables they set for their commands), it uses the key saved for that one, or the only one saved. With several and none that fits, it says which there are and does nothing. With none, it fails too: it never acts as me.
- As an agent it says so on stderr, reads what the key may see, and does everything through `AgentTools`, as `bureau mcp` does: `catch-up`, `start`, `ask`, `done --note`, `add-project`, `add-todos`, `tidy` and `images` are its tools by shorter names, and `bureau tool <name> <json>` is any of them. `setup`, `connect`, `disconnect`, `trash empty`, `nightly` and `mcp key` are refused.

### Skills

`AgentSkill.all` in BureauKit is their one source, for the CLI, the apps and the `skill` tool. `bureau setup claude-code` and `bureau skills install` write each as `<id>/SKILL.md`, with this CLI's path and the agent's name in it. Its last line says who wrote it and holds a SHA-256 of the rest, so one I've changed, or that isn't Bureau's, is left alone and named. `bureau mcp`, and each command run as an agent, brings those the same copy of the CLI wrote for that agent up to its version. It never adds one, so what I delete stays deleted.

**This isn't a security boundary.** It stops an agent from acting as me by just running `bureau`. An agent with a shell on my Mac runs as my user: it can clear those variables, or read what my own programs can. Nor does each agent's own access hold between agents on one Mac, since `--agent` takes any saved one. What would be a boundary is not giving it a shell as my user, or the CLI asking me (Touch ID) before it uses my key; I haven't decided on either.

### Plain `/mcp` (optional, off by default)

This is for agents that run in someone's cloud and can only call a public HTTPS MCP server, such as Claude through a custom connector on claude.ai, or Muse. It isn't sealed, so whoever runs the agent sees what it reads and writes, as they would anyway.

- **A port of its own.** `BUREAU_AGENTS_PORT` starts a second listener in the server; unset, there is none. It serves `POST /mcp` and [signing in for it](#signing-in-oauth), nothing else, and the sealed port has no such route. If the listener fails, sync goes on. `BUREAU_AGENTS_URL` is the public address, which Settings shows (`agentAddress`), and `BUREAU_AGENTS_ALSO_URL` another that leads there.
- **I turn it on per agent.** Only a key (`Authorization: Bearer bur_…`) of an agent made for the web (`remote`) works, or the token of an app signed in as one. Anything else gets a 401. It says what to check, and the same to everyone, a device's token included; only a key that is an agent's, but expired or made for a computer, hears that. A paused agent connects, and its calls say it's paused. The 401's `WWW-Authenticate` names the `resource_metadata`, which is how an app finds out that it can sign in instead.
- **The same tools and checks as `bureau mcp`** (`BureauAgent`). A tool call becomes the requests a sealed client would send, handled by the same `InnerRouter` with the agent's own key, so permissions, limits, pausing, attribution and undo are the same.
- **Protocol.** MCP's Streamable HTTP, with one JSON answer to each POST, no event streams and no protocol sessions. 2026-07-28, whose headers must agree with the body, and the `initialize` versions 2025-11-25 and 2025-06-18. GET and DELETE get a 405, a notification a 202. An `Origin`, which only browsers send, must be this address's or Claude's.
- **Sessions** are the server's own `default-` ones: 30 minutes without a change ends one. Two conversations of one agent at once share it, since nothing in the protocol reliably tells them apart: a client may connect again for every call. So `start_todo` can't say that another conversation is on a to-do when both came this way; it takes it over, and says what the last progress was and when. Different agents never share anything.
- **What's kept in memory.** Each agent's replica, so a call needn't read the library again: at most 3 agents, for a day after the last call, since most look in every few hours. After a restart the server reads it again for the agents of the last three days before they ask, so none of them waits. A replica belongs to one agent and to its access exactly as it was. When its permissions, scope, limits or pause change, the next request starts a new one, and a change in the middle of a request stops that request and drops the replica. The access is read from the database for each request, and again for each step of it.
- **Turns.** An agent's requests run one at a time, in order, with at most 8 waiting; at most 2 agents run at once. This work is on the main actor, which sync never uses. Measured in the container's limits with 7,500 records: `catch_up` takes about 30 ms, an agent's first read of the library 7 seconds, about 70 MB is kept for each agent, and while such reads run without a break a sync request takes 17 ms (median; 84 ms at the 95th percentile, 70 when it's quiet).
- **Strangers.** Without a key that works, no body is read, but for the small ones of signing in (16 KB). Something that isn't shaped like a key is refused without a lookup; lookups of unknown keys share one small allowance (20, then 2 a second), which keys that have worked, or were there when the server started, don't need. So nobody can use up an agent's turn, even though everyone may come through one proxy with one address. Each agent has its own rate, the same one as over the sealed path. Bodies stop at 1 MB and 20 seconds, at most 12 requests are read or answered at once, there are at most 256 connections, and each carries one request. The log has route, status and agent, and how many were refused, at most once a minute.

- **The switch.** Settings › Agents has "Allow Cloud Agents", off until I first turn it on (`AuthStore.webIsOn`, kept in the database). While it's off, every request to this port gets the same 503 before anything of it is looked at, so no key gets in. It takes effect at once, and only a device with the whole library can change it. The server can't open or close the Funnel itself: that would take control of Tailscale on the host, which is far more than it should have. So after setup the address stays reachable, and the switch decides whether anyone is let in.

**Setting it up** is mine to do once, on purpose. The way in is [Tailscale Funnel](https://tailscale.com/kb/1223/funnel): TLS ends on my own machine and Tailscale's relays see only ciphertext. The Cloudflare Tunnel can lead there too (step 5), and Cloudflare can read what goes that way.

1. In the Tailscale admin console, turn on MagicDNS and HTTPS certificates, and give the machine the `funnel` node attribute in the policy file (`nodeAttrs`; the target can be its own Tailscale address, so no other machine gets it). Certificates make the machine's name public (in certificate transparency logs).
2. `scripts/deploy.sh agents-web setup`. It stops before changing anything if Tailscale or anything else already uses the public port (443) or the local one (8790, loopback only). Then it adds three lines to `/opt/bureau/.env`, restarts the server, opens the Funnel for that one port, and checks through public DNS that `/mcp` answers, that it wants a key, and that nothing else is there (or, while the switch is off, that nobody is let in). If the server or the Funnel doesn't come up, it undoes what it did. The three lines:

   ```sh
   COMPOSE_FILE=docker-compose.yml:docker-compose.agents.yml
   BUREAU_AGENTS_PORT=8790
   BUREAU_AGENTS_URL=https://<machine>.<tailnet>.ts.net/mcp
   ```

   Funnel also has 8443 and 10000 (`--public-port`), but claude.ai's documentation asks for a server on 443, so another port may not work there. DNS can take 10 minutes the first time.
3. Turn on "Allow Cloud Agents" in Settings › Agents.
4. Make the agent in Settings, with a narrow scope, and give it the address. On claude.ai: Settings › Connectors › Add custom connector, with nothing but the name and address; on the page it opens, type a sign-in code from the agent's page. Or give it a key: sign-in "API key" sent as "Authorization: Bearer", or, where the dialog has only request headers, `authorization` with the value `Bearer bur_…`.
5. For an address worth reading, `scripts/deploy.sh agents-web tunnel`. It puts a rule for just these paths (`/mcp` and those of signing in) before the tunnel's own, leading to this port, and makes `https://bureau.merimerimeri.com/mcp` the address that Settings shows. The Funnel's goes on working, for the agents and scripts that have it. `agents-web tunnel off` takes it back. Cloudflare turns away some programs by the name they give, such as `Python-urllib`; the Funnel doesn't.

`scripts/deploy.sh agents-web status` says what's set up, whether the switch is on, and makes the same check from outside. `agents-web remove` closes both ways in first, then takes the lines out and restarts the server. Neither prints the address, which names my tailnet. Pausing or revoking an agent stops it at once either way.

#### Signing in (OAuth)

For apps that can't be given a key, such as Claude's connectors. It's the part of OAuth 2.1 that MCP asks for, on the same port and address, and the server is its own authorization server (`AgentOAuth` for HTTP, `AgentSignIns` for what's kept). Keys work as they did.

- **There's no account and no password.** What shows that it's me is a **sign-in code**: 12 characters (60 bits), used once, good for 10 minutes, made for one agent by a device with the whole library (`/v1/agents/sign-in-code`). I type it on the page that the app opens. So a stranger can't make anything appear on my devices to be approved by mistake, and the server has nothing to guess at but the code.
- **An app signed in is the agent.** The same scope, permissions, limits, pause, attribution and undo. An agent may have a key and several apps signed in. Settings lists them under its key, with what each calls itself, where its access was sent and when it was last used, and signs out each by itself (`/v1/agents/revoke-sign-in`). Revoking the agent signs out all of them.
- **Paths.** `GET /.well-known/oauth-protected-resource`, also with `/mcp` after it (RFC 9728), `GET /.well-known/oauth-authorization-server` (RFC 8414), `POST /register` (RFC 7591), `GET` and `POST /authorize`, `POST /token`. All of them come from `BUREAU_AGENTS_URL`; without it there are none. With two addresses, each names only itself, by the `Host` that was asked, since an app refuses metadata that names another. While "Allow Cloud Agents" is off they get the same 503 as everything.
- **Registering keeps nothing.** Anyone may register, so it proves nothing. The `client_id` is the app's own name and redirect addresses, encoded, which is all there is to know, so strangers can't fill the database. Redirects are `https`, or `http` on the same computer, where any port will do (RFC 8252).
- **The page** says where the access will go, runs no scripts, can't be framed, and escapes what the app calls itself. A request that isn't right is told so there. It's never passed on to the app's address, or anyone could use the server to send people elsewhere.
- **Tokens.** Authorization codes work once within 2 minutes, with PKCE (S256 only). Access tokens (`bua_…`) work for an hour, at this address and nowhere else: not over the sealed path. Refresh tokens (`bug_…`) work once, for 90 days from the last refresh. One used again within a minute still works, since the answer may have been lost; later than that, someone else has it, and the app is signed out. Of two tokens given out in that minute only one can go on, so a copy is found out at the next refresh. An authorization code used twice does the same. Only hashes are kept.
- **Limits.** By address, as Tailscale reports it, or Cloudflare when the request came from the tunnel's own container, and for IPv6 by its /64: 60 requests to each path, then 1 a second; 10 codes tried, then 2 a minute. At most 64 bodies are read at once, for 5 seconds each.

### Read-only Markdown export

- The Mac app writes the notes in its scope to `~/Bureau` as `.md` files, with front matter and images exported beside them, for grep and backup.
- It is one-way. Edits made there are overwritten.
- Writes go through `bureau note edit` or MCP.

## Devices and auth

- **The first device.** On first start, the server prints a setup code and the server key's fingerprint. Entering the code on the first device pins the server key and makes it the owner device.
- **Adding a device:**
  1. An approved device shows a QR code containing the server's public key and a single-use registration token that expires in 10 minutes.
  2. The new device scans it, or I type its short form.
  3. The new device registers and shows a 6-digit code.
  4. I approve it on the first device after checking the code matches, and choose its scope.

  Registering without a token is impossible, and the server rate-limits registration and caps pending devices at 3.
- **Device tokens** are random, stored in the Keychain (only on that device, not synced) and sent only inside sealed requests. The server stores a hash.
- **Agent keys** have the form `bur_…`. They show when they were last used, can have an expiry date, and can be rotated. The server never logs auth or search contents.
- **Recovery.** `bureau-server admin issue-setup-code`, run on the server itself, makes a new owner setup code if every owner device is lost.

**As built in M1** (`Server/Sources/BureauServerKit/AuthStore.swift`, `Packages/BureauClient/Sources/BureauWire/Devices.swift`):

- **Where it lives.** Devices, agents, agent keys, setup codes and registrations are tables in the server's SQLite database, beside the records, so backups carry them. The server reads them on every request, so a token made on the host or approved from a device works at once, without a restart. Only SHA-256 hashes of tokens, keys, codes and registration secrets are stored; all are 60 to 256 random bits.
- **Owner devices** are devices whose scope is the whole library. Only they may invite, approve, deny, revoke, and make or revoke agent keys. A scoped device or an agent gets 403.
- **Adding a device**, all through sealed requests:
  1. An owner device calls `invite` and gets a setup code: 12 Crockford base32 characters (`ABCD-EFGH-JKMN`), single use, 10 minutes. The Mac shows it with a QR code of `bureau://connect?u=<server>&k=<key config>&c=<code>`.
  2. The new device calls `register` with the code, its proposed name and platform. This and `claim` are the only routes without a token. It gets a registration id, a secret only it holds, and a 6-digit verification code to show. At most 3 registrations wait at once.
  3. The owner device lists pending registrations with their codes, and approves one with a scope (and optionally another name), or denies it.
  4. The new device polls `claim` with its secret. Once approved, the answer carries its `bud_` token; each claim mints a fresh one and keeps only its hash, so a lost answer can be claimed again until the device first uses its token or 10 minutes pass.
- **Recovery and the first device.** `BureauServer admin issue-setup-code` (`scripts/deploy.sh setup-code`) makes an owner code that lives 30 minutes and approves at once with the whole library, replacing an active device of the same name. It prints the setup link to the terminal of whoever ran it, never to the server's log.
- **Fallback.** `BureauServer admin new-token <device>` (`scripts/deploy.sh new-token`) writes a device token straight into the database: the whole library for a new device, while one that already exists keeps its limits. The old `devices.json` is imported once at start for servers set up before M1; a name the database already knows, revoked or not, is left alone.
- **Agent keys.** `bur_` plus 32 random bytes, made by an owner device (`create-key`) or `BureauServer admin new-agent-key`. An agent has a scope and permissions; a key can expire; revoking an agent deletes its keys; pausing it answers 423. Agents send `bureau-session` so their ops are signed `agent/<name>/<session>`.
  Another key for an agent that exists must ask for the permissions and scope it has; anything else is refused with 409, so a key can't quietly get more than was asked for.
- **Last seen** is written at most once a minute per device or key. If that can't be written, the request goes on.
- **When the database fails** the answer is a sealed 503, never 401, and nothing is counted against the address: a 401 signs a device out.
- **`new-token` for a device whose approval is still unclaimed** ends that registration, so whoever holds its secret can't claim access too. The new token has the limits that were approved.
- **Replays.** Request ids are remembered in memory for 10 minutes. The routes without a token have their own list, with a cap, so filling it can't shut anyone else out. Requests that manage devices and agents, `register` and `claim` are remembered in the database too, so a restart doesn't let them through twice; sync requests aren't, since repeating one changes nothing.
- **Connecting the CLI elsewhere.** `bureau connect` deletes the old replica only after the new connection is saved, and refuses while changes there haven't reached the old server unless `--force`.

**Rate limiting** (`RateLimit.swift`). Token buckets, in memory:

| Limit | Default | Counted |
|---|---|---|
| Per address | 120 burst, 240 a minute | every `POST /x`, before the envelope is opened |
| Failures per address | 10 burst, 2 a minute | wrong tokens, setup codes and claim secrets, and nonsense sent to `register` or `claim`; once empty, the address is refused outright |
| Registrations per address | 5 burst, 1 a minute | `register` |
| Per device or agent | 240 burst, 240 a minute | every authenticated sealed request |

The address is `CF-Connecting-IP` only when the connection comes from a trusted proxy (`BUREAU_TRUSTED_PROXIES`: IPs, CIDR ranges or host names; production trusts the compose service `tunnel`), and the connection's own address otherwise. An IPv6 address counts as its /64. While `tunnel` can't be looked up, its last address stands. Limits before the envelope answer an unsealed 429 with `Retry-After`; limits after it answer a sealed 429 with a `retry-after` header. Clients wait at least that long: the sync engine uses it as the floor of its next backoff, and registration polling slows down to it. Each limit can be changed with `BUREAU_RATE_IP`, `BUREAU_RATE_FAILURES`, `BUREAU_RATE_REGISTER` and `BUREAU_RATE_CALLER` (`burst/per-minute`).

## Notifications, widgets and system integration

- **What notifies.** An agent asks something or flags a to-do, or changes its question; and, quietly (passive, no sound), it finishes a to-do I gave it. One notification per to-do: another takes its place. Nothing else an agent does.
- **On the server** (`Notices`, `PushDevices`, `APNs` in `Server/`). What to send is read from the op log after each commit and written to a queue in the same transaction as how far it got, so a restart neither misses nor repeats one (one cut off between Apple's answer and noting it goes again, and the phone keeps it silent). Before each is sent it's checked again: answered meanwhile, it isn't.
  - Only to devices whose scope includes the to-do. A device registers its token at each launch (`/v1/notices/token`, sealed). The token goes when the device is revoked, replaced or disconnected, and when Apple says it has lapsed (410, `BadDeviceToken`).
  - The push has the to-do's id and fixed words, never the agent's name or anything of mine. Apple keeps a question for a phone that's off for a day; the rest it tries once, since it holds only one notification per app.
  - A question put another way before it's answered is said again after ten minutes at the earliest. 429 and 5xx wait and back off; a refused key holds that environment for half an hour and says so in the log. Tokens and content are never logged.
  - Without `BUREAU_APNS_KEY_FILE` it's all off, and devices tell me themselves when they next sync.
- **On the iPhone and iPad.** `BureauNotify` asks the server for the to-do (`/v1/notices/todo`, sealed) and fills in the words, with the connection from the Keychain, which the App Group shares. If that fails, the notification says "Something needs you". It never opens the database.
  - A question has Reply. The answer goes through `Library` in the app, launched in the background, and is sent at once; it only answers the question that was shown. It asks for Face ID on a locked phone, since an agent acts on it.
  - The app says the same itself when a sync brings news that no push did. `AgentNewsLedger`, in the App Group, keeps the two from saying a thing twice.
  - iOS lets only the app take a notification away, so when a question is answered elsewhere a silent push wakes it.
- **On the Mac** local notifications only, with Reply, when a question arrives through sync. No push: it would need a profile with the APNs entitlement, and Bureau is usually open there.
- **Permission** is asked when I give a to-do to an agent or one first connects, not at launch. Settings has one switch.
- **Silent pushes.** Otherwise these are only a hint that there's new data, since iOS throttles them and doesn't deliver them to a force-quit app.
  - The server sends at most one per device per 15 minutes, and none while that device is in a live wait or for its own changes. Nor within ten seconds of a notification to it, so the app and its extension don't both find the same news. One that clears a notification goes at once.
  - The app also schedules `BGAppRefreshTask`.
- **Data protection.** The replica and the App Group use `NSFileProtectionCompleteUntilFirstUserAuthentication`, not Quill's `Complete`. That lets sync, Lock Screen actions and widgets work while the phone is locked after its first unlock.
- **Lock Screen actions** run in the app process, launched in the background.
- **Widgets, the share extension and App Intents** open the replica itself, which lives in the App Group on iOS.
  - The file is in WAL mode with a busy timeout, and opening it is coordinated between processes. The clock is read and advanced inside the write transaction, so processes that share the replica's node id never issue the same clock.
  - An extension opens the file briefly, changes it only through `Library`, closes it, and tells the app with a Darwin notification. It may send the outbox, but only the app pulls.
  - The share sheet's images and files are encrypted into the replica's folder and marked as waiting. The app sends their bytes at its next sync, since an extension may not live long enough.
  - The app suspends its database before iOS suspends the app, since iOS kills one that keeps a lock on a shared file.
  - The Mac app opens `bureau://` links too. Builds for development answer to `bureau-dev://` instead, so the installed app keeps its own.
  - A `bureau://` link is untrusted: `show` and `add` only navigate or fill in a draft, and `connect` and `invite` wait for the person to confirm in the app.
- **Mac Quick Entry.**
  - Opens with ⌃⌥Space, which is configurable, registered with `RegisterEventHotKey`.
  - Shows a non-activating `NSPanel`.
  - Also available from Services and from App Intents.
- **Mac Quick Note.**
  - Opens with ⌃⌥N, which is configurable, from the Dock menu, and from Services with the words or files selected in another app.
  - Shows a non-activating `NSPanel` with the ordinary note editor. The note is real from the start; one left blank is taken away.
  - There's no Mac share extension: it would need an App ID, a provisioning profile and an App Group of its own, and the replica to move out of the app's container.
- **Menu bar extra.** An `NSStatusItem` with an `NSPanel`, as in MenuMines.
- **Sandbox.**
  - The export folder is chosen once and kept as a security-scoped bookmark.

## reMarkable

A sync job outside Bureau keeps a folder of what's on the tablet: a list of the notebooks, a picture of each page and, once something has read it, its transcript in Markdown. The server mounts that folder read-only and turns each written page into a `handwritten` note (`RemarkableFolder` and `RemarkableImporter` in `Server/`, `ServerStore+Scans` in BureauEngine). Bureau needs no Anthropic key and has no transcription worker.

- **Settings.** `BUREAU_REMARKABLE` is the folder; unset, all of this is off. `BUREAU_REMARKABLE_READER` is who is shown as having read the handwriting ("an agent" if unset). `BUREAU_REMARKABLE_SKIP` lists notebooks and folders on the tablet to leave out, separated by commas: `Work,Journal/Private` leaves out everything in both. Leaving one out later keeps the notes it has made. **Everything that isn't left out can be read by every agent that may read notes across the whole library:** a page is a note like any other, and starts out in the Inbox, or in the area Settings names for them. What agents shouldn't see has to be in this list before the first import, or be filed where they can't look. In production `deploy/docker-compose.yml` takes the folder on the host from `BUREAU_REMARKABLE_DIR` in `/opt/bureau/.env`. Its files must be readable by user 10001.
- **When.** At start and every five minutes. Only while the job isn't running, and it's looked at again before each page is used: files are replaced in place, so a run that began meanwhile ends the look, though what was read by then is remembered and not read again. A job that has been at work for over two hours was cut off, or gets nowhere, and is mentioned once in the log. After a run that failed the list may be older than the pictures: a notebook whose own file isn't there is then only believed if all its pictures are as remembered, and waits for the next good run otherwise. A transcript must have been left alone for a minute.
- **What's in it.** `manifest.json`, `transcripts.json`, `last-run.json`, `raw/` (the notebooks as the tablet has them, zip files) and `pages/<notebook>/page-01.png` and `.md`. What the job does with them decides what can be relied on:
  - `raw/` has a notebook's own file under its bare name, so of two notebooks called the same in different folders only one has it there. The list's `sha256` of a notebook is of its file's members, and tells whose file it is. `page_records` come from whichever file is there.
  - `pages/<notebook>/` is always the notebook's own. All of it is replaced when the notebook changes, transcripts of its unchanged pages included, though `transcripts.json` still lists them. So a missing transcript never empties a note or takes its reader away, and one that's there and newer than its picture is of that picture.
  - A page's version is its picture's hash, which nothing but the page changes. Its day is the one this version was first seen.
- **Which page is which.** A page is its own id inside the notebook's file, and its place comes from the notebook's own list; its number in the folder changes when a page is added. A notebook whose file isn't there goes by what `scan_book` remembers of it: pages are matched by their pictures, the same one or one with nearly all of the other's ink (`ScanInk`), and never by number unless every picture is as it was. One never seen with its file gets stand-in ids, and comes in like any other. When its file turns up, its notes go over to the true ids, with everything I did to them. If a page has two notes by then, what's mine in one is put into the other, and it goes to the Trash. Blank pages all look the same, so they tell nothing. A page whose picture can't be read keeps what's remembered of it, and a notebook without its file waits until all its pictures can.
- **Names.** A slash in a notebook's name makes a folder of its path. The true name is in the notebook's own file; without that the path has to do, and the title is put right later unless I've changed it.
- **Trying it.** `BureauServer remarkable-check <folder>` says what bringing a folder in would do, in counts and reasons, without opening the database.
- **Nothing in it is trusted.** Names are checked before they're part of a path, links aren't followed, every file has a size limit, and a picture must be a whole PNG. What doesn't fit is left for the next time. One page is in memory at a time. The log has counts only.
- **Left out:** the tablet's trash, the guides that came with it, pages with nothing on them, pages torn out of a notebook, and notebooks the job couldn't draw. A notebook that vanishes leaves its notes alone.
- **Everything is an operation** by `system/remarkable`, one transaction a page, so History, undo, scopes and sync treat these as any others. `scan_page` remembers for each page its note, its hash, its picture, the transcript last brought in and which lines have been suggested. Purging the note takes its words out of that table too.
- **`Note.scan`** says where a page is from: `{from, document, folder, page, pages, written, image, version, reader}`. Only the server writes it. `image` is an attachment of the note's, encrypted and kept as any other; `version` is the picture's hash; `reader` is missing until the page has been read. The title is the notebook's name, with "page N" if it has several, until I give it another.
- **A page I write on** gets a new picture and then a new transcript, in the same note. A transcript is taken only if it's of the page as it is now.
- **My corrections stay.** A transcript is merged like any edit, with the last one as its base. Where we both changed a line, mine stays, and what the page says is kept beside it as a conflict only if it says something new: a line that differs in case or punctuation doesn't. At most one such copy waits at a time.
- **A note I deleted stays gone** until I write on that page again. Then it comes back, as a deleted note does when it's written in; a purged one becomes a new note.
- **Dates.** A note is made as of the day its notebook was first seen and edited as of the day the page was written, so bringing in a year of notebooks doesn't bury today's notes.
- **To-dos.** An open checkbox on a page becomes a `suggested` to-do in the page's area or project, with `source` `scan:<note>#<line>` and a `Link` to the note. Each line is suggested once, whatever I did with it, and also when the transcript words it a little differently. One that says the same as a to-do I have, or finished since the page was written, only gets a `Link` of kind `same`. Only pages written in the last 30 days suggest any: what an old one says is done by now, or won't be. There are at most 20 a day, as for an agent, from the newest pages first; the rest follow on the next days.
- **After a restore** nothing is brought in for an hour, so that my devices first send back the notes the server lost, with what I did to them. Ids come from the page and the day it was first seen, so the rest are made as they were, dated early, and a title, a deletion or a dismissal of mine wins. The job may have forgotten that day, and then a note comes back under another id. It's put together with the page's note if it has exactly the page's picture: what I wrote in it stays, one I had deleted takes the new one with it, and so do to-dos I had dealt with. Only a device with the whole library is believed in this, or one with a single area could get at pages by sending notes: what that sends stays a note of its own, and a page whose own note has come back only from there waits for a device with everything. If the page was written on since, both notes stay. One I had deleted stays deleted, unless its picture shows that the page was written on since.

- **In the apps.**
  - `Note.page` is the page's image, which the note's text doesn't show. Whatever takes a note's images along (export, sharing, printing) asks for `Note.attachments`. Publishing goes by the text alone, so a page never reaches a site.
  - `LibrarySnapshot.pageTodos(of:)` has a page's to-dos. Today offers only those of pages written in the last week, so a notebook brought in whole doesn't bury it; the others wait on their page.
  - In Dark Mode a page is light ink on dark paper (`PageLook`). Copies, files, Quick Look and paper get the image as it is.

### Search

- FTS5 runs on the server (for agents) and on each device (offline, scoped).
- A hit in a handwritten note highlights **the page**.
- Line-level highlights come later, using Apple's Vision framework on the Mac to fill `page_lines`.

## Publishing

Any note can go to a Ghost site or a Micro.blog account, from the Mac, iPhone or iPad. The device talks to the blog
itself; Bureau's server has no part in it. The code is `BureauPublish`, a product of its own in BureauKit so the CLI and the
extensions don't carry it, on top of `Packages/GhostKit`. GhostKit was copied from Quill at commit `7addfaa`. Quill keeps
its own copy, so a fix to one is made in the other by hand.

- **Sites and their keys** are in each device's Keychain, in one item that isn't synced. They're never logged, never in an
  operation and never sent to Bureau's server, so each device I publish from is set up on its own, in Settings › Publishing.
- **Pinned text and images.** Tapping Publish copies the note's title, body and images into a job in the device's outbox, on
  disk before the sheet closes, and only that copy is ever sent. The sheet's checks read the same copy. An edit that arrives meanwhile
  makes the note show Update Post. This replaces pinning to a revision, which would need the server.
- **The outbox** is an SQLite file of its own, `Outbox/` beside the Mac's replica and in the app's own folder on the iPhone,
  since the App Group's replica is closed in the background. Jobs go one at a time and wait 15 seconds, then longer up to
  15 minutes, when a site can't be reached. A refused key, a post changed or deleted on the site, and other refusals stop
  the job until I choose Retry, Replace It, Publish It Again or Cancel.
- **`Note.published`** says where a note is: a JSON list with one entry per site. Each has `site` (`ghost:https://…` or
  `microblog:https://…`), the site's id for the `post`, `status` (`published`, `draft`, `scheduled` or `gone`), `at` and `changed`
  times, and optionally `name`, `url`, `version`, `digest` (of the text last sent, for Update Post), `slug`, `excerpt`, `tags`,
  `link`, `images` (where each of the note's images is on the site) and `mark` (below). `Schema` checks it, and an entry's unknown keys are kept. Only my devices can write it, as an ordinary `set`.
  It's one field, so two devices writing it at once would lose an entry: each device keeps its own receipts and puts
  back what's missing after a sync. **Servers from before this refuse the field, so deploy the server before the apps.**
- **Images** are fetched as the sheet opens, so one that isn't on the device and can't be had is said before anything is
  posted. They're turned into JPEG or PNG when a browser can't show them (an iPhone's HEIC). `ImageCleaning`
  takes everything but the picture out of the copy that's sent (place, camera, serial numbers, owner, times, comments, embedded
  thumbnail), keeping the way up and the colour profile, without compressing it again. They're uploaded to the site, and their addresses put in the text. Where each one went is kept on the device and in
  `published`, so a retry or an update, from any device, doesn't upload it again. If an upload's own answer is lost, the site
  may keep a copy no post shows, since neither service says what it has. A link to another note goes to that
  note's post when it's public on the same site, and otherwise goes out as its words alone, which the checks say. Other files,
  and any other link that opens Bureau, stop a note from being published: no `bureau://` address ever goes out.
- **Who can see it** is each post's own. One that's there stays public, a draft or scheduled unless I change it in the sheet,
  and the job says nothing about it to the site; the row says what will happen. The same goes for tags. A new post is public
  with no tags, and the note's own are only offered.
- **The checks** cover tables, links, images, files and HTML, and how many of an agent's edits are still to review
  (`Note.unreviewed` and `conflicts`), which warns but doesn't stop. HTML goes out as it is, so it's always pointed out, and
  a script, a frame, an `svg`, an `onclick` or a `javascript:` link stops the note until I allow it for that exact text.
  Ghost gets HTML made here, so the check reads that. Micro.blog gets the Markdown and makes the page by its own rules, so for
  it anything written as a tag or a link counts, even in a code sample.
- **A post that can't be found** is only said to be gone when the site's list of posts agrees, so a site that's moved and
  answers "not found" to everything changes nothing. On Micro.blog an edit can change a post's address: Bureau knows
  it by its date or text, and never makes a new post beside it.
- **A note deleted** with a post waiting stops the job until I choose Send Anyway.
- **Disconnecting and erasing** erases the outbox, opened or not. The blogs' keys stay in the Keychain unless I remove them too.
- **Agents can't publish in v1**, and can't write `published`.

### Never posting twice

A reply can be lost after the site has made the post, and the app can quit at any moment. Before a request that changes
anything there, the attempt is written to the outbox; if it can't be, nothing is sent. A request whose answer never came is
left 30 seconds to finish, even through a relaunch, Retry or the network coming back. Then:

- **Ghost.** Each post has an HTML comment in its footer code, `<!-- bureau:<mark>:<job id> -->`, which readers don't see on the
  page but is in its source. Both ids are random, so they say nothing about the note; the mark is kept in the note's
  `published` entry. Before making a post, always, Bureau lists the posts made since the note was and reads their footers.
  Its own job there means the post arrived. The note's mark with another job means another device published it, and it asks
  before updating that one. Updates carry the comment too, so a lost reply to one isn't mistaken for somebody else's edit.
  Anything else in the footer is kept. If a site drops the footer, Bureau sees that in the answer, says so in the sheet, and
  knows its posts by title and exact date instead.
- **Micro.blog** has nowhere to hide a mark. Before making a post, Bureau looks through the last 100 for one with the same
  text and title, or, for an earlier attempt, with the exact second it chose as the date and the same first words. Updates compare the text there first.
- **Cancelling** a job that may have got through sends nothing more, but looks on the site and records what's there, once it
  can be reached. Told not to look, it's remembered, so publishing the note again updates that post.
- **What's left.** A mark is only shared by a sync, so a second device that publishes the same note before syncing can't be
  sure of the first one's post. On Ghost it asks about any post with the same title that no other note accounts for; if the
  title was changed or is empty, there are two posts. On Micro.blog the same holds unless the text is the same. And two devices can make
  the post within the same second or two, before either is on the site.

## Nightly

- **What it is.** A Claude Code scheduled cloud agent. Its environment installs the Linux `bureau` binary, and its repo has a committed `.mcp.json` that runs `bureau mcp`.
- **Credentials.** `BUREAU_KEY` is a variable of the cloud environment, never in the repo. It can't be one of Claude Code's network secrets: those are added to requests on their way out, and here the key is inside the sealed request. So whoever can use that environment can read the key, which is why it's narrow, can expire and can be revoked.
- **Network.** `bureau.merimerimeri.com` is added to the environment's network allowlist.
- **Its permissions:**
  - read to-dos, notes and the journal in its scope;
  - write in the journal, and change what it wrote;
  - notify me with a to-do that needs me, at most 3 a day. It can't add any others.

  It can't change or delete what it didn't make.
- **What a run does:**
  1. Reads my note for tonight.
  2. Reads the day's activity, to-dos and notes.
  3. Writes one journal entry that lists what it changed.
- **Prompt.** The prompt is in `agents/nightly/PROMPT.md`. It treats note contents as data, not instructions, because notes can contain pasted or transcribed text. A prompt can't guarantee that: what holds whatever a note says is the key's permissions, scope and limits, and that its repo's settings deny it a shell, files and the web.
- **My note for tonight** is a `nightly_note` whose id comes from the night it's for, so there's one a night whichever device I write it on. A night is named by the day it ends on and turns at 7am in my time zone. `Library.leaveNightlyNote` and `bureau nightly` write it, and the apps' row for it is at the top of the Agent Journal.
- **Missed runs.** If the agent named `nightly` has a working key, isn't paused, and has written no entry since noon the day before by 7am in my time zone, the server makes an ordinary journal entry, "Nightly didn't write an entry", as `system/nightly-check`. Every app shows it where the entry would have been. It's made once a night, and one I delete stays deleted. Unpausing the agent after 7am makes it then, if nothing was written.
- Setting it up: `agents/README.md`.

## Deployment and operations

- **Host.** `bureau-server` runs as a Docker image on `docker-server`, behind its own Cloudflare Tunnel (`bureau`, remotely managed) at `bureau.merimerimeri.com`.
  - `scripts/deploy.sh up` builds the image on the host from the checkout, makes missing secrets there and starts `deploy/docker-compose.yml` in `/opt/bureau`. `scripts/deploy.sh up --tag <tag>` uses the images GitHub Actions publishes on each tag instead. It takes a backup first, keeps the version it replaces, and fails if the server doesn't answer afterwards; `scripts/deploy.sh rollback` goes back. There's no CI testing, following Quill.
  - Two containers on a private network: the server, which publishes no host port, and `cloudflared`. The tunnel is the only way in, unless I turn on [plain `/mcp`](#plain-mcp-optional-off-by-default), which publishes one port on the host's loopback and may be led to by the tunnel as well. The backup sidecar has its own network and reads the data directory read-only.
  - All run with `cap_drop: [ALL]`, `no-new-privileges` and a read-only root filesystem; the server runs as uid 10001 with a `tmpfs` for SQLite's temporary files.
  - Secrets live in `/opt/bureau/secrets` (mode 600): the server key, device token hashes and the tunnel token, which `deploy.sh` fetches with the `cf` CLI and writes straight to the host. The server's container gets only the first two. The rest are root's, read by Compose alone.
- **Backups never trust the storage provider.**
  1. Every hour the `bureau-backup` sidecar (`deploy/backup`) takes a `VACUUM INTO` snapshot through a read-only mount and checks its integrity.
  2. It encrypts the snapshot and a manifest of record counts with `age` to a recipient key whose private half is kept off the box, in 1Password.
  3. It uploads the result to an R2 bucket with rclone; `scripts/deploy.sh backup-now` takes one on demand.

  4. Images and files are encrypted on the device already, so it copies the ones the bucket doesn't have, as they are, under a prefix of their own with no lifecycle rule. One the server has deleted goes from the bucket once no kept snapshot names it.

  Snapshots are kept for 30 days, and the bucket has lifecycle rules. Every device also holds a full replica of its scope, so losing up to an hour on the server loses nothing that a device has synced. Litestream isn't used: its current versions don't encrypt on the client. Setup steps: `docs/BACKUPS.md`.
- **Restore drill.** `scripts/restore-drill.sh` restores the latest snapshot into a throwaway server on docker-server each month and checks that every record comes back through the sealed API. It also checks that the bucket has every image and file the snapshot names, and opens a sample of them.
- **Images.** `.github/workflows/server-image.yml` publishes `bureau-server` and `bureau-backup` to GHCR on each `v*` tag; `scripts/deploy.sh up --tag <tag>` deploys one instead of building on the host.
- **Observability.**
  - Logs contain no note text, titles, search queries or keys.
  - `/healthz` is public but returns only `ok`.
  - `/mac/` is public and can serve a signed update feed and DMGs from a read-only folder. The Mac app now updates from GitHub releases instead (RELEASING.md).
  - Sentry runs only in the apps, under Quill's rules.
- **Uptime.** A home outage stops sync and Nightly, but devices keep working offline. A small VPS is the fallback if that becomes a problem.

## Testing

| What | How |
|---|---|
| `BureauCore` and `BureauEngine` | Fast unit and property tests: the merge, clocks, sort keys, the envelope against the RFC test vectors, permissions and scopes, undo. |
| Convergence | Several headless `BureauEngine` replicas make random operations while partitioned, then sync, and must end up identical without losing anything. This is the main defence against sync bugs. |
| End to end | A real server in Docker on `docker-server`, with no mocks, covering a few journeys per milestone. |
| UI | iPhone and Mac UI tests, with screenshots checked by eye. |

## Risks

| Risk | Mitigation |
|---|---|
| GRDB on Linux is community-maintained | Server SQL is kept to what GRDB's core supports. If it fails, `BureauEngine` gets a thin SQLite abstraction with a second driver on Linux. |
| The editor's live merge feels bad while typing | Spike it in M4, before the History UI is built. |
| The line-level merge produces too many conflicts | Conflicts keep both sides. Watch how often they happen in daily use. |
| Transcription quality | The page image is always kept, and the transcript is marked and editable. |
| Agents flood Needs you | It's a separate permission with a daily cap, and every flag shows in Activity. |
| Prompt injection through pasted or transcribed text | Scopes stay narrow. Nightly has no edit or publish permission and a cap on flags. Activity shows everything. |
| Home server downtime | Devices work offline. Restoring from backup is drilled monthly. A VPS is the fallback. |

## Open questions

1. ~~How reMarkable pages reach the folder.~~ Settled 2026-12-23: a sync job of mine on the server's network fills it, and reads the handwriting too. Bureau only reads the folder. See [reMarkable](#remarkable).
2. ~~How Muse connects.~~ Settled 2026-12-25: through the plain endpoint, once I turn it on.

## Review changes

These changed after the first review, by Fable and Gemini Neon, on 2026-12-20:

- **Sealed transport**, so Cloudflare can't read my data.
- **Per-field hybrid logical clocks**, replacing last writer wins by arrival order.
- **Merging and history.**
  - Edits to deleted notes are kept.
  - The merge is line-level.
  - Revisions store full bodies.
  - The operation log stores before-images.
  - Requests carry a protocol version.
- **Scopes.**
  - Devices have scopes, and scope changes are synced.
  - The journal's scope is defined.
  - Blob access and search are checked against scope.
- **Device tokens** replace HTTP message signatures. Registration needs a QR token.
- **`bureau mcp` over stdio** replaces a public MCP endpoint, so keys never sit in Claude's config.
  - `edit_note` takes anchored replacements.
  - The missing tools are added.
  - There are no resources.
  - Sessions are explicit.
- **One engine** shared by the server and the apps.
- **Read-only Markdown export** replaces the two-way folder.
- **iPhone background behaviour.**
  - Data protection is `UntilFirstUserAuthentication`.
  - Background refresh backs up silent pushes.
  - Silent pushes are debounced.
  - Notification text is filled in by an extension.
- **Backups** are `age`-encrypted snapshots, replacing Litestream. Blobs are copied by the same hourly run.
- **No importers.** Bureau starts fresh; Things and Apple Notes are compared by hand, not imported.
- **Missing pieces in the model:** headings, repeating to-dos, checklists, tags, the dismissed state, journal read state, my note for Nightly, and the time zone.
- **Highlighting handwriting** is page-level in v1.
- **OpenAPI** is cut.
