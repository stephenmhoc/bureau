# Things 3 parity checklist

> Bureau has had no Someday since 0.6, by choice: what was there is in Anytime. Mentions of it below describe Things.

Bureau aims to replace Things 3 for to-dos. This file lists Things 3 behaviours to compare hands-on against Bureau.

- **Mac** behaviours are compared during **M1**; items tagged **(iOS)** are compared during **M2**.
- Written from memory of Things 3. Anything marked **(verify)** is a shortcut or detail that must be confirmed in Things itself before comparing.

## How to use this file

1. Before the milestone ends, Claude opens Things 3 and Bureau side by side (using computer use) and works through every item in the relevant sections.
2. For each item, perform the behaviour in Things, then try the same in Bureau, and update the status at the end of the line.
3. Every gap must end the milestone in one of two states: **fixed** (status becomes "matches") or **recorded as a deliberate choice** (status becomes "deliberate difference: <reason>").
4. Tick the checkbox once the item has a final status (matches or deliberate difference). "gap — fixing" stays unticked.
5. Add items as you discover behaviours not listed here.

## Status legend

| Status | Meaning |
| --- | --- |
| `— not yet compared` | Nobody has checked this item yet |
| `— matches` | Bureau behaves the same (or better) |
| `— gap — fixing` | Bureau differs and a fix is planned/in progress (link the task) |
| `— deliberate difference: <reason>` | Bureau differs on purpose; reason recorded |

---

## 1. Capture

- [ ] Quick Entry opens from anywhere with ⌃Space, as a floating panel over the current app — not yet compared
- [ ] Quick Entry with Autofill (⌃⌥Space) pre-fills title/notes with a link back to the current app's item (Safari page, Mail message, Finder file) (verify) — built, not yet compared side by side, and not yet tried against the real apps. Choices made: ⌃⌥⇧Space, as ⌃⌥Space is Bureau's plain Quick Entry; off by default, as macOS asks before Bureau can read from each app. Safari and Chrome-family browsers give the front tab's title and URL; Mail the first selected message's subject and a message:// link to each selected one (up to 20); Finder the first selected file's name and a file URL to each (up to 20); any other app its focused window's title and document, only if Bureau already has Accessibility (it never asks). The link goes in the notes. The filled-in title is literal, so "#Work" or "tomorrow" in a page title isn't read; what I type after it is. Incognito windows in Chrome-family browsers aren't read. **Safari's scripting doesn't say whether a window is private, so a private Safari window is read like any other.** Other browsers are only recognised as private by an English window title. No answer within 1 s, or a refusal, opens it empty, with a note on how to allow it after a refusal
- [ ] Quick Entry panel supports When, Tags, Checklist, Deadline and destination list before saving — not yet compared
- [ ] Quick Entry saves to Inbox by default; Return saves, Esc dismisses without saving — "Quick Entry saves to: Inbox / Today / Anytime" built in Settings › General (default Inbox; key `quickEntrySavesTo`). A typed date wins over it; with Today, a typed #project keeps When = Today. The panel's hint says where it will save. Return/Esc not yet compared
- [ ] Quick Entry hotkey is customisable in Settings — built ("Shortcut for Quick Entry:" recorder in Settings › General); Things has an "Enable shortcut for Quick Entry" checkbox and ⌃Space by default, Bureau has no checkbox and defaults to ⌃⌥Space. Not yet compared side by side
- [ ] ⌘N creates a new to-do in the current list, inline, with title field focused — not yet compared
- [ ] Space with a to-do selected creates a new to-do directly below it (verify) — not yet compared
- [ ] New to-do inherits context: created in Today gets When = Today; in a project gets that project; under a heading gets that heading — not yet compared
- [ ] Pasting multiple lines of text into a new to-do title offers/creates one to-do per line — not yet compared
- [ ] ⌥⌘N creates a new project (verify) — not yet compared
- [ ] ⇧⌘N creates a new heading inside a project (verify) — not yet compared
- [ ] Mail to Things: forwarding an email to a personal Things address creates an Inbox to-do — not yet compared
- [ ] (iOS) Magic Plus button: tap to create a to-do in the current list — not yet compared
- [ ] (iOS) Magic Plus button: drag it to a precise position in the list to insert there — not yet compared
- [ ] (iOS) Magic Plus button: drag it to the left edge to drop into Inbox; in a project, drag to create a heading — not yet compared
- [ ] (iOS) Pull down on a list to open search / quick find (verify) — not yet compared

## 2. Lists

- [ ] Inbox: unsorted to-dos with no When and no project; count badge in sidebar — not yet compared
- [ ] Today: to-dos with When = today, plus overdue deadlines and items whose scheduled date arrived — not yet compared
- [ ] Today: newly arrived items appear with a yellow "new" dot / "New to-dos" section until acknowledged (verify) — not yet compared
- [ ] This Evening: separate section at the bottom of Today — not yet compared
- [ ] Today shows calendar events at the top (if calendars are enabled) — not yet compared
- [ ] Upcoming: chronological list grouped by day for the next week, then by month; shows scheduled to-dos, repeating instances, and deadlines — not yet compared
- [ ] Upcoming: dragging a to-do onto a different day reschedules it — not yet compared
- [ ] Anytime: everything actionable now (no future When), grouped by area/project — not yet compared; what has no area is in the Inbox and not here, and one added here goes to the default area (0.7)
- [ ] Anytime: items that are also in Today are marked with a star — not yet compared
- [ ] Someday: items deferred indefinitely, grouped by area/project; hidden from Anytime — not yet compared
- [ ] Logbook: completed and cancelled items grouped by completion date, newest first — not yet compared; deliberately different in one thing: what agents finished is in a section of its own above the days (0.13), so that it doesn't bury mine
- [ ] Trash: deleted items, newest deletion first, restorable with Put Back; an "Empty Trash" button in its header — built (Mac), not yet compared side by side; deliberately different (0.13): everything is in one list, each row says what it was, where, how it starts and when it was deleted, and has a Put Back button; a project, area or folder is one row with what was deleted along with it inside
- [ ] Sidebar count shows number of items in Today (red if deadlines due) (verify) — not yet compared
- [ ] ⌘1–⌘6 jump to Inbox / Today / Upcoming / Anytime / Someday / Logbook (verify) — not yet compared
- [ ] All Projects (View › Go To only, not in the sidebar): projects grouped under their area, then those in no area; each row with its pie, a notes glyph and the open count in a grey box; "Show N later projects" (scheduled or Someday) and "Show logged projects" per group; clicking opens the project — built (Mac, BureauKit `projectGroups`), not yet compared side by side. The menu icon is the SF Symbol `circle.grid.2x1`, as no symbol has Things' two overlapping circles
- [ ] Deadlines (View › Go To only): every open to-do with a deadline, by deadline; "Today" for due and overdue, then by month ("January 2027" once the year changes, as Bureau's Upcoming does, rather than whole years); the tag filter bar under the title; rows show the deadline on the right as in Today; ⌘N is disabled there — built (Mac), not yet compared side by side. A later When shows in the meta line as in Bureau's other lists, not as a weekday chip before the title
- [ ] Repeating (View › Go To only): each series' current to-do, next date first, its rule in words ("Weekly on Mon, Thu") and next date in the meta line; the repeat glyph as the empty state; ⌘N is disabled there — built (Mac), not yet compared side by side. Bureau has no separate repeat templates: the open instance carries the rule

## 3. Areas, projects and headings

- [ ] Create an area; areas group projects and loose to-dos in the sidebar — not yet compared
- [ ] Areas can be collapsed/expanded in the sidebar — not yet compared
- [ ] Create a project inside or outside an area — not yet compared
- [ ] Project has title, notes, When, Deadline and tags just like a to-do — not yet compared
- [ ] Project progress pie in sidebar and header fills as to-dos complete — not yet compared
- [ ] Completing a project with open to-dos prompts to complete or cancel the remaining items — not yet compared
- [ ] Headings divide a project into sections; to-dos can be dragged between headings — not yet compared
- [ ] Archive a heading: moves its completed to-dos (and the heading) to the Logbook (verify exact behaviour) — not yet compared
- [ ] Convert a to-do to a project (checklist items become to-dos) — not yet compared
- [ ] Convert a heading to a project (verify) — not yet compared
- [ ] Move a project to another area via drag or Move (⇧⌘M) (verify) — not yet compared
- [ ] Someday projects appear dimmed/in a separate group in the sidebar — not yet compared
- [ ] Reorder areas and projects by drag in the sidebar — not yet compared

## 4. When and Deadline

- [ ] ⌘S opens the When picker for the selection (verify) — not yet compared
- [ ] When picker offers Today, This Evening, calendar, Someday, and Clear — not yet compared
- [ ] Natural language in the When picker: "tom" → tomorrow — not yet compared
- [ ] Natural language: "next fri" → next Friday — not yet compared
- [ ] Natural language: "in 3 days" → date three days out — not yet compared
- [ ] Natural language: weekday names ("wed"), month/day ("dec 24"), "evening" (verify) — not yet compared
- [ ] Typing in the picker live-previews the resolved date before confirming — not yet compared
- [ ] ⌘T sets When = Today — not yet compared
- [ ] ⌘E sets When = This Evening — not yet compared
- [ ] ⌘R sets When = Someday (verify) — not yet compared
- [ ] ⌘O sets When = Anytime (clears date) (verify) — not yet compared
- [ ] ⌃] / ⌃[ shift the start date forward/back one day (verify) — not yet compared
- [ ] ⇧⌘D opens the Deadline picker (verify) — not yet compared
- [ ] Deadline shows a flag badge with "x days left"; turns red when due today/overdue — not yet compared
- [ ] Overdue-deadline items automatically appear in Today — not yet compared
- [ ] Scheduled date shown as a calendar badge in non-Today lists — not yet compared

## 5. Reminders

- [ ] Add a reminder time when setting When (e.g. "today 6pm") — not yet compared
- [ ] Reminder delivers a notification on Mac and iPhone; notification actions complete or snooze (verify) — Mac built, not yet compared by hand; iPhone not built
  - Mac (`BureauMac/App/Reminders.swift`, plan in BureauKit's `ReminderPlan`): every open to-do with a reminder still to come is a local notification, soonest 64 (the system's limit), kept in step with the library as to-dos change, complete, are deleted or change their reminder, here or through sync. Rescheduled when the day or time zone changes, on waking and after one fires; past 64, again once the last pending one has fired.
  - The notification shows the to-do's title and its project or area. Actions: Complete, Remind Me in 15 Minutes, Remind Me Tomorrow (same time tomorrow, and the to-do moves to that day), each an ordinary synced change. Clicking it brings Bureau forward with the to-do revealed and open (the first main window to see the click; a new one if none is open).
  - A reminder already shown is taken away once its to-do is completed, deleted or snoozed.
  - Permission is asked when there's first a reminder to deliver, not at launch, though a reminder that arrives by sync counts. Denied: a note in Settings › General opens System Settings › Notifications.
  - Repeating to-dos: the next copy carries its own reminder (from the rule's time), so it's scheduled like any other.
  - Only a connected library schedules; `-BureauSampleData` needs `-BureauSampleNotify YES` too.
  - Not checked by hand yet: that a notification appears and its actions and click work, and how it looks beside Things'. Things' own snooze choices and wording are to be confirmed side by side.
  - Each device schedules its own reminders, so a to-do with a reminder rings on every device that has Bureau open (to compare with Things).
- [ ] Reminder bell icon shown on the to-do row — not yet compared
- [ ] Reminders sync across devices and fire once — not yet compared

## 6. Repeating to-dos

- [ ] Make a to-do repeat (daily / weekly / monthly / yearly, with interval) — not yet compared
- [ ] Repeat mode "on a schedule" (fixed dates) vs "after completion" (next date counted from completion) — not yet compared
- [ ] Repeating template lives in Upcoming; instances appear when due — not yet compared
- [ ] Repeat with deadline and reminder carried into each instance — not yet compared
- [ ] Repeat end condition (after N times / on date) — not yet compared
- [ ] Editing the template vs editing a single instance — not yet compared
- [ ] Repeating projects — not yet compared

## 7. Checklists, notes and to-do detail

- [ ] Return / double-click opens a to-do inline as an expanded card — not yet compared
- [ ] Notes field supports Markdown-ish formatting and clickable links — not yet compared
- [ ] Checklist inside a to-do: add items with Return; reorder by drag — not yet compared
- [ ] ⇧⌘C adds a checklist (verify) — not yet compared
- [ ] Pasting multiple lines into a checklist item creates multiple checklist items — not yet compared
- [ ] Checklist progress shown on the collapsed row (verify) — not yet compared
- [ ] Esc / clicking outside collapses the card and saves — not yet compared

## 8. Tags

- [ ] Assign tags via tag button or ⇧⌘T (verify) — not yet compared
- [ ] Tags can be nested (parent/child tags) — not yet compared
- [ ] Tag filter bar appears at the top of a list; click a tag to filter (includes child tags) — not yet compared
- [ ] Tag keyboard shortcuts: assign a shortcut to a tag, then ⌃+key applies/filters (verify) — not yet compared
- [ ] Manage tags window (rename, reorder, delete) — not yet compared
- [ ] Projects and areas can have tags that apply to contained to-dos for filtering — not yet compared

## 9. Reordering and drag and drop

- [ ] Drag to reorder within a list; order persists — not yet compared
- [ ] ⌘↑ / ⌘↓ move selected to-do up/down (verify) — not yet compared
- [ ] Drag a to-do onto a sidebar list/project/area to move or reschedule it — not yet compared
- [ ] Drag onto Today in sidebar sets When = Today — not yet compared
- [ ] Multi-select (⌘-click, ⇧-click) and drag several to-dos at once — not yet compared
- [ ] Drag to-dos to other apps produces text/links; drag text in creates to-dos (verify) — not yet compared
- [ ] Reordering in Today is independent of order in the project — not yet compared
- [ ] (iOS) Long-press drag to reorder; multi-finger/Select mode for several — not yet compared

## 10. Keyboard shortcuts (general)

- [ ] ⌘K completes the selected to-do(s) — not yet compared
- [ ] ⌥⌘K cancels the selected to-do(s) (verify) — not yet compared
- [ ] ⌘D duplicates the to-do (verify) — not yet compared
- [ ] ⌫ / ⌘⌫ deletes the to-do to Trash (verify) — not yet compared
- [ ] ⇧⌘M opens Move to list/project (verify) — not yet compared
- [ ] Arrow keys move selection; Return opens; Esc closes — not yet compared
- [ ] Shortcut cheat sheet available from Help menu — not yet compared

## 11. Type Travel, quick find and search

- [ ] Type Travel: start typing anywhere (nothing editing) to open Quick Find with matching lists, projects, areas, tags and to-dos — not yet compared
- [ ] Quick Find results are ranked; Return jumps to the item — not yet compared
- [ ] ⌘F opens search (verify) — not yet compared
- [ ] Search covers titles, notes and checklist items; includes Logbook results (verify) — not yet compared
- [ ] Search for a tag name shows the tag as a filter result — not yet compared
- [ ] Results update live as you type — not yet compared

## 12. Logbook and completion behaviour

- [ ] Completing a to-do animates the checkbox; item stays in place briefly before leaving the list — not yet compared
- [x] Settings: move completed items to Logbook immediately / daily / manually — matches: "Move completed items to Logbook:" in Settings › General (key `moveCompletedToLogbook`), `ListSession.logMode`.
  - Immediately (default): a checked row stays 1.5 s after the last check (was 3 s; Things measured about 1.5 s), and is logged when you leave the list and at midnight.
  - Daily: everything completed today stays in its lists, checked, until midnight; leaving the list doesn't log. Choosing Daily brings back what was completed earlier today.
  - Manually: checked rows stay until Items › Log Completed (⇧⌘Y), whether you leave the list or the day changes.
  - Assumption, not verified: Cultured Code's support pages don't describe what Daily and Manually do when you leave a list, so only Immediately logs then.
  - Fixed (2026-12-21): Bureau remembers on each device when it last logged (`Library.loggedThrough`, saved in the app's defaults), so with Manually or Daily a relaunch or a new window keeps what was kept, as Things does, and Log Completed in one window logs in all of them. Not synced: another device keeps its own.
- [ ] Undo of a completion restores the item to its position — not yet compared
- [ ] Cancelled items show a crossed checkbox and are logged separately from completed — not yet compared
- [ ] Logbook items can be reopened (uncheck) and return to their original list — not yet compared

## 13. Multi-select and bulk edits

- [ ] Select multiple to-dos and set When / Deadline / tags in one go — not yet compared
- [ ] Select multiple and complete with ⌘K — not yet compared
- [ ] Select multiple and Move to a project — not yet compared
- [ ] ⌘A selects all in the current list — not yet compared
- [ ] (iOS) Select mode with toolbar for bulk When / Move / Delete — not yet compared

## 14. Trash and undo

- [ ] Deleted items go to Trash, restorable by drag back or "Put Back" (verify) — Put Back built (it acted on nothing before: trashed to-dos aren't in the snapshot); drag back not yet compared
- [ ] Empty Trash permanently deletes with confirmation — built (Mac): the header button and Bureau › Empty Trash… ask "Are you sure you want to remove all items in the Trash permanently?" ("You can't undo this action."); the Trash's context menu and ⌘⌫ offer Delete Immediately…, with the same kind of alert. Not undoable. `bureau trash empty --yes` in the CLI. Not yet compared side by side
- [ ] ⌘Z / ⇧⌘Z undo/redo across moves, edits, completions and deletions — not yet compared
- [ ] (iOS) Shake to undo — not yet compared

## 15. Calendar and widgets

- [ ] Calendar events shown in Today and Upcoming, per-calendar toggle in Settings — not yet compared
- [ ] Mac widgets (Today list, project list) in Notification Center / desktop — not yet compared
- [ ] (iOS) Home Screen and Lock Screen widgets; interactive checkboxes in widgets — not yet compared
- [ ] App icon badge count (Today / Today + Inbox, configurable) — built, not yet seen on screen: "Badge count: None / Today / Today + Inbox" in Settings › General (default Today, key `badgeCount`; the options aren't listed in Cultured Code's docs, so they're from the brief). The Dock badge (`DockBadge` in `BureauMac/Settings/GeneralPreferences.swift`) uses the sidebar's own counts and follows the library through edits, sync and midnight; blank at zero.
  - macOS shows a Dock badge only when the app may notify with badges, as Things' support article says (System Settings › Notifications › Badge application icon). So the first badge asks for notifications (alerts, sounds and badges, the same request reminders make, which now includes badges), and the Settings note about notifications being off mentions the badge.
  - Not checked by eye: the test build's notification permission ended up off during the session, so the badge didn't show; the count (10 for the sample's Today + Inbox) was confirmed in a log.

## 16. Share extension, Siri and Shortcuts

- [ ] Share extension adds a to-do from Safari/other apps with link in notes — not yet compared
- [ ] (iOS) Siri: "Remind me in Things to …" adds a to-do — not yet compared
- [ ] Shortcuts actions: add to-do, find items, edit items, show list — not yet compared
- [ ] things:/// URL scheme for adding and showing items — not yet compared
- [ ] AppleScript support on Mac — not yet compared
- [ ] (iOS) Apple Watch app (likely out of scope) — not yet compared

## 17. Appearance

- [x] Sidebar order: Inbox, then Today/Upcoming/Anytime/Someday, then Logbook, then areas/projects — deliberate difference: areas are the top level (0.7). Inbox, Today and Upcoming, then each area with its To-Dos, Notes, Blog and projects, then Agent Notes, Logbook and Trash. Anytime is in the Go menu and search
- [ ] Sidebar counts for Inbox and Today; Today count turns red for due deadlines — not yet compared
- [ ] Row badges: tags, deadline flag, checklist, notes icon, repeat icon, reminder bell — not yet compared
- [x] Light/dark appearance follows system — matches: "Appearance: Automatic / Light / Dark" in Settings › General (key `appearance`) sets `NSApp.appearance` for the whole app, at once and at launch
- [ ] Hide/show sidebar; resizable sidebar — not yet compared
- [ ] Open lists/projects in separate windows (verify) — not yet compared
- [ ] Generous whitespace, smooth animations on complete, expand, reorder — not yet compared

---

## Hands-on session 1 (2026-12-20, Things 3 on macOS 27.3)

Compared with computer use, the same sample library loaded in both apps (Bureau's `-BureauSampleData`
recreated in a temporary Things library). Bureau build: before the Fable-review fixes landed, so
re-check every "gap" below once they merge.

### Verified in Things

- **Menus.** No Go menu: lists are under View › Go To (Inbox, Today, Upcoming, Anytime, Someday,
  Logbook, All Projects, Deadlines, Repeating). Items: When…, Move…, Tags…, Deadline…, Complete ›
  (Mark as Completed / Mark as Canceled), Shortcuts › (When, Today, This Evening, Someday, Clear),
  Get Info, Convert to Project…, Remove From Project/Area, Show in Area, Share…, Log Completed.
  File: New To-Do, New Repeating To-Do, New Heading, New Heading with Selection, New Project, New
  Area, New Things Window. Edit: Duplicate, Quick Find…, Find in Text…, Markdown › (Bold, Italic,
  Strikethrough, Highlight, Heading, List, Numbered List, Task List, Link, Code, Code Block, indent).
- **Bottom toolbar** under the list: New To-Do, When, Move, Quick Find; with a card open it becomes
  Move, Delete, More. In a project it adds New Heading.
- **Space** on a selected row opens a new to-do directly below it.
- **Empty new to-dos** are discarded when the card closes (Things kept one in an edge case when its
  window lost focus).
- **Today** has a tag filter bar (All, Errand, …) under the title when items have tags.
- **Rows** are one 38 pt line pair: 14 pt square checkbox, title, then the project or area as plain
  grey text. Tags sit inline after the title; note and checklist glyphs follow the title; a reminder
  shows a bell. Deadlines are right-aligned: grey "2 days left", red only for "today" and
  "1 day ago".
- **Upcoming**: big day number plus weekday; a to-do with only a deadline appears on its deadline
  day; offers to show calendar events.
- **Project**: progress pie, "…" menu, notes under the title, blue headings with a rule and their own
  "…" menu, a "Sat" chip before titles scheduled later, "Hide later items" and "Show N logged items"
  at the end.
- **Sidebar**: Inbox alone, then Today–Someday, then Logbook; areas with no "Areas" header, area
  names bold, projects with progress pies, not indented.
- **Card**: title caret at the end (not selected); checklist rows with hairline dividers; only the
  fields not yet set show as icons; a "Blog ›" link to the parent under the card.

### Results

- [x] Space on a selected row creates a to-do below it — matches
- [x] Card layout: title, notes, checklist, When chip, field icons — matches
- [x] This Evening section at the bottom of Today — matches
- [x] Upcoming grouped by day with big day numbers — matches
- [x] Project headings — matches
- [x] Upcoming shows deadline-only to-dos on their deadline day — matches
- [x] Project notes appear under the project title — matches
- [x] ⌘↓ / ⌘↑ reorder in Today — matches
- [x] Typing on a list starts Quick Find — matches (⌘F too; full search moved to ⌥⌘F)
- [x] Deadline text: relative ("2 days left"), right-aligned, red only when due or overdue — matches
- [x] Project shows "Show N logged items" and "Hide later items"; later to-dos stay under their heading — matches
- [x] Today tag filter bar — matches
- [x] Opening a card puts the caret at the end of the title — matches
- [x] Card shows a link to the parent project or area — matches
- [x] Menus: View › Go To, Items › Complete › Mark as Canceled, Shortcuts submenu, Get Info,
      Convert to Project, Remove From Project/Area, Duplicate, New Repeating To-Do,
      New Heading with Selection, File › New Bureau Window — matches
- [x] Trash in the sidebar; areas collapse with a disclosure triangle — matches
- [x] Bottom toolbar (New To-Do, When, Move, Quick Find) — deliberate difference (chosen by the user from
      mockups, 2026-12-21): + and Search stay in the title bar, and a glass bar with When, Move, Tags and Deadline
      floats under the list only while to-dos are selected (`SelectionBar`)
- [x] Row density (38 pt, plain grey parent text; a "Sat" chip before the title of a later to-do) — deliberate
      difference (chosen by the user from mockups, 2026-12-21): the roomier 51 pt rows with icons and agent chips
- [x] Sidebar: no "Areas" header, bold areas, projects lined up with areas, collapse chevron at the area's right —
      matches (chosen by the user, 2026-12-21). One flat list (`SidebarOutline`), in any order;
      what a list is decides where there's space, so it's even however they're arranged. The gap between areas is a full
      row, taller than Things'
- [ ] Notes Markdown menu — deliberate difference for M1: notes formatting lands with the notes
      editor in M4

### Hands-on session 2 (2026-12-20): drag, windows and motion

- [x] Dragging a to-do slides the rows apart to open a gap where it will land, instead of drawing an
      insertion line — matches (AppKit's `.gap` feedback; `GapDragFeedback` in `TableTuner.swift`
      stops SwiftUI's assertion when a drag leaves the list)
- [x] Drag to reorder, into This Evening, onto a sidebar list or project — matches
- [x] Drag several selected to-dos at once ("2 To-Dos" badge) — matches
- [x] A cancelled drag puts the rows back — matches
- [x] Double-click a list in the sidebar opens it in its own window; "Open in New Window" in its
      context menu; File › New Bureau Window — matches
- [x] Checking a to-do: the box fills, the row stays a moment (1.5 seconds since session 3), then leaves for the Logbook —
      matches
- [x] Rows slide into place when a done to-do leaves, a to-do moves, is deleted or is added —
      matches. Checked frame by frame in a screen recording: they had not animated at all, because
      the Mac's List only animates row changes made inside `withAnimation`. Row actions now run in
      `WindowModel.animated`, and `ListSession.animating` covers rows leaving for the Logbook.
- [x] Checking a to-do, frame by frame (screen recordings, 50 fps) — matches. Things darkens the box
      while it's held; on release the blue fills in about 0.08s inside a pale blue ring, the box
      swells to about 1.15× and settles, and the tick shows whole as the fill finishes (it scales
      in, it isn't drawn); all over by about 0.16s after release. The title greys at once. Bureau's
      box had filled in a single frame with no ring or swell: a List cell doesn't animate a change
      that arrives with its row's new value, even inside `withAnimation`, so the `.animation` on
      the box never ran. `TodoCheckbox` now animates its own copy of the state (fill 0.08s ease-out,
      one box whose colour changes rather than two crossfading, which flashed white), pops with a
      keyframe swell and ring (`Motion.Pop`), and darkens while pressed. Release to settled: 0.16s
      in both.
- [x] Opening a to-do's card (double-click) — matches. Things grows the card out of the row: the
      card is uncovered downward from the row's height while the rows below slide down, on a
      critically damped spring that reaches 98% in about 0.22s. Bureau's rows already moved on
      about that curve (0.2s), but the table slid the row up out of sight and dropped the card in
      from above it, with the two titles overlapping. Rows now arrive and leave by fading in place,
      not sliding (`FadeInPlace` in `TableTuner.swift`), and the card is uncovered from its row's
      height in step with the rows below (`GrowFromRow`, driven by the time it opened, since a
      SwiftUI animation started as a table row appears never runs). Card changes run inside
      `withAnimation` (`WindowModel.expanded`).
- [x] Closing a card — matches. Things doesn't play the opening backwards: the card's edges and
      footer go at once, and the rows below close up on the same spring in about 0.22s. Bureau had
      slid the card away and the row in, then (fading) showed the two titles doubled; the card now
      goes at once and the rows close up in about 0.2s. Recorded closing by clicking the list in
      both apps, as keys couldn't reach either app during the session; Escape closes through the
      same `WindowModel.expanded`.
- [x] A done to-do leaving for the Logbook fades where it is while the rows below slide up over
      it — matches since `FadeInPlace` (it used to slide up under the row above)
- [x] Things logged a checked to-do about 1.5s after the check — matches: confirmed in session 3, and
      `ListSession.logDelay` is now 1.5s (was 3s)
- [ ] Clicking a checkbox in Bureau also selects its row; in Things the row stays unselected

### Menus and shortcuts compared (2026-12-20, session 3)

Both apps' menu bars read through accessibility, item by item with their key equivalents.

- [x] ⌘N, ⇧⌘N, ⌥⌘N, ⌘S, ⇧⌘M, ⇧⌘T, ⇧⌘D, ⌘K, ⌥⌘K, ⌘T, ⌘E, ⌘O (Someday), ⌘R (Clear), ⌘D, ⌘F, ⌘1–⌘6, ⌘Z / ⇧⌘Z — matches
- [x] ⌫ deletes the selected to-do and selects the next one; ⌘Z puts it back in place — matches (checked by hand)
- [x] Duplicate puts the copy below and selects it — matches (checked by hand); the item is now "Duplicate To-Do", as in Things
- [x] Show in Area (⌘L) and Log Completed (⇧⌘Y) — fixed (were missing)
- [x] New window ⌃⌘N, New Heading with Selection ⌥⇧⌘N, Empty Trash… ⇧⌘⌫ — fixed (had no shortcuts)
- [x] Get Info has no shortcut in Things (⌘I is italic in notes) — fixed: Bureau's ⌘I removed
- [x] Canceled to-do: blue box with a white cross, title struck through and grey; Logbook titles of completed to-dos in full ink — fixed (Bureau drew a grey box and no strikethrough)
- [ ] Hide Sidebar is ⌘/ in Things — deliberate difference: Bureau keeps the system's ⌃⌘S (View › Show Sidebar), which every other Mac app uses; ⇧⌘/ stays Keyboard Shortcuts
- [ ] View › Go To › All Projects, Deadlines, Repeating — gap: being built
- [ ] Window › Tags (⌃⌘T): a dark panel listing tags, each with a keyboard-shortcut box, New Tag and Delete — gap: Bureau's tags are plain strings on to-dos, so nested tags and tag shortcuts need a tag record type in the schema (decide with the user)
- [x] Edit › Move Here (⌥⌘V) — built, not yet tried by hand: ⌘C copies the selected to-dos (text for other apps: titles, with notes and checklist indented; plus their ids for Bureau), ⌘V pastes copies below the selection, ⌥⌘V moves the originals here. ⌘X then ⌘V moves them, as a spreadsheet's cut does, so nothing goes through the Trash. Text from other apps pastes as one to-do per line, without list markers ("- ", "1. ", "- [ ] "). Things' own clipboard format couldn't be read (the tools won't trigger clipboard actions), so this follows the Finder
- [x] File › Print… (⌘P) / Page Setup… (⇧⌘P) — built, not yet printed by hand: the list's title, each section's heading, and its to-dos with a box, their project or area and deadline. Things' printout itself not compared
- [ ] Edit › Find in Text… / Find and Replace in Text… (⇧⌘F, ⌥⇧⌘F) and Edit › Markdown — M4 with the notes editor
- [x] Things › Empty Trash… (⇧⌘⌫, asks) and Empty Trash (⌥⇧⌘⌫, doesn't) sit in the app menu after Settings — fixed (Bureau had only File › Empty Trash…); deliberately different since: the second takes the first one's place only while Option is held, as in the Finder
- [ ] Things' When picker opened from the menu: a "When" text field on top, Today (ticked if set), This Evening, a calendar, Someday, a Reminder row with its time and a clear button, and Clear — compare with Bureau's by hand
- [x] Things' Settings › General and Quick Entry — built; see "Hands-on session 3: Settings" below
- [ ] Windows restored at launch all came back on the same frame (with the sample library, whose ids change every launch, so each fell back to Today) — check with a real library
- Not compared this session: anything that needs typing in either app or Bureau's menus with no key window. Bureau runs in the background only while one of its windows is key, and App Nap stopped it redrawing; the remaining items need full-screen control.

## Hands-on session 3 (2026-12-20): Settings

### Settings

Things › Settings › General and Quick Entry, observed hands-on, against Bureau's Settings › General:

- [x] Move completed items to Logbook: Immediately / Daily / Manually — matches (see section 12)
- [ ] Badge count: None / Today / Today + Inbox — built; not yet seen on screen (see section 15)
- [x] Appearance: Automatic / Light / Dark — matches (see section 17)
- [ ] Group to-dos in the Today list by project or area — built (Mac), not yet compared side by side. A checkbox in Settings › General, off by default (key `groupTodayByProjectOrArea`), applied to every open window at once; Bureau's iPhone app has no such setting yet.
  - From Cultured Code's docs: the setting is in Settings › General, groups by project or area, and syncs to the other devices; This Evening is its own section at the bottom; Anytime puts loose to-dos first and follows the sidebar's order. Bureau's setting is per Mac and doesn't sync, like its other General settings (a gap).
  - Assumed, to check in Things: grouped Today uses Anytime's order (loose to-dos with no header, then projects in no area, then each area and its projects); an area with no to-dos of its own in Today gets no header, even when its projects do; clicking a header opens the project or area (Anytime's and Someday's headers now do too, being the same header).
  - This Evening isn't grouped inside: one section, each row naming its project or area. Rows under a group's header don't repeat it. The docs don't say what Things does.
  - Dragging and ⌘↑/⌘↓ reorder within a group and are kept in Today's one order (`todayKey`), beside the neighbour, so nothing else moves when the setting is turned off. ⌘↑/⌘↓ stop at the group's ends.
  - Dragging never changes a to-do's project or area: a drop on another group does nothing. From This Evening or another list, a to-do dropped on any group comes into Today under its own project or area. This is the cautious choice; Things may move it to that project.
  - ⌘N with nothing selected makes a loose to-do at the top, with no project. ⌘N or Space with a to-do selected, and pasted text, make to-dos below it in its group: its project (and heading) or area, dated today. In This Evening they get no project, as ungrouped. To-dos copied in Bureau, pasted or moved here, keep their own project.
  - Counts, the badge and the tray of agents' suggestions don't change; the tag filter hides groups with nothing left; printing and copying follow the groups.
- [x] Text Size slider — deliberate difference: Bureau follows the system text size rather than keeping its own.
- [x] Enable shortcut for Quick Entry (⌃Space) — Bureau has the shortcut recorder, with no on/off checkbox (see section 1)
- [ ] Enable shortcut for Quick Entry with Autofill (⌃⌥Space) — built, with a shortcut recorder beside the checkbox; off, and ⌃⌥⇧Space, by default. The two shortcuts can't be the same. Not yet compared side by side (see section 1)
- [x] Quick Entry saves to [Inbox ▾] — matches, with Inbox, Today and Anytime (see section 1)

