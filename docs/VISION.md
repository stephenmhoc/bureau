# Bureau: vision and plan

Bureau is a writing desk with drawers for notes, to-dos and letters. It is also an office whose staff (the agents) work for you. The mockups still say "Bureau", the working name.

**Architecture:** [ARCHITECTURE.md](ARCHITECTURE.md). **Build order:** [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md).

**Mockups:** [design canvas, with a user journey and Mac + iPhone screens](https://claude.ai/artifact/SAbdjVskkikWz7Kfk9Q1tm). It's private, so you have to sign in to see it. Renders of each screen are in [`design/mockups/png/`](../design/mockups/png/).

## The problem

I take notes in Apple Notes, track to-dos in Things 3 and blog with [Quill](https://github.com/stephenmhoc/quill). Each has its own problems:

- They are separate apps.
- They don't sync to my work MacBooks.
- Agents and LLMs can't easily read or write to them.

I want one app for all three. Agents should reach it as easily as they reach Notion or Todoist, and the app should always show who made each thing.

## What it is

A native Mac and iPhone app (SwiftUI) that combines:

- **Areas on top:** Work, Personal or whatever else there is. Each has its to-dos, notes in folders, projects and blog, and links go across them. A to-do or a note can start in the Inbox, be given an area, and be put back.
- **To-dos like Things 3:** Today, Upcoming and Logbook, with Projects inside areas. Today is home. To-dos are always visible. What agents finish leaves Today for a section of its own in the Logbook.
- **Notes like Apple Notes:** Markdown, images and tables. Notes agents write sit alongside mine. Any note can be pinned to Today.
- **Blogging like Quill:** any note can be published to Ghost or Micro.blog, reusing Quill's publishing code.
- **reMarkable pages:** pages synced from the tablet become normal notes. Each note keeps the page image plus a transcript, and search finds handwriting.
- **An agent journal:** Nightly's brain dump each night. It looks and works differently from notes (a dark reader) and is kept apart from them.

There's one space, with Work and Personal as Areas. The look is Things' layout with Apple Notes' warmth. It should be a proper Mac app: Liquid Glass on controls only (content stays opaque), a real menu bar, a menu bar extra, Quick Entry on ⌃⌥Space (changeable), and Settings with toolbar tabs. The iPhone follows Things, with a list of lists and an add button at the bottom.

## Sync and access

- **My own sync server.** It runs at home and is reached through a Cloudflare Tunnel, so work Macs and cloud agents can get to it.
- **Cloudflare can't read what my devices send.** Every request is sealed inside the app before it leaves the device, so Cloudflare only carries ciphertext. Images and page scans are encrypted on the device too.
- **The server itself can read the data.** It isn't end-to-end encrypted, so cloud agents work without a device online. Backups are encrypted with a key that's kept off the server.
- **Agents connect through:**
  - `bureau mcp`, a local MCP server in the CLI that does the sealing;
  - the CLI;
  - an optional web address for agents in someone's cloud, such as Muse and Claude Duet. It's off by default, apart from the sealed one. It isn't sealed, and Cloudflare can read it: I'd rather have an address I can read.
- **Each agent has its own key**, limited to particular areas, projects and the journal. On Macs the key lives in the Keychain.
- **Each device also has a scope.** Personal notes never get stored on a work Mac.
- **New devices are approved** by scanning a QR code on a device that's already approved.
- **Notes can be exported** as a read-only folder of Markdown files, for grep and backup.
- **Who else sees content:**
  - Anthropic sees whatever Nightly and my agents read. Whatever reads the handwriting sees those pages, before they reach Bureau.
  - Apple sees only an item id in notifications.

## Agents and attribution

Agents today:

- Claude Code sessions
- Nightly, a scheduled or cloud agent
- my own agents (Scout is the placeholder)
- Muse (Meta)

Rules:

1. **Every item says who made it, once it's open.** Lists don't: there it's only in the way. A small badge gives the agent's name, plus marks like "Edited by", "Transcribed by" and that it finished the to-do. Each change is linked to a session.
2. **An agent's to-dos never reorder my list.** Those that are only suggestions wait in a tray at the bottom of Today, with a quiet **Add** button and a dismiss button.
3. **Only "Needs you" goes straight onto Today and sends a notification.** This is a separate permission for each agent. A view filter never hides a "Needs you" item. Where Focus folds the rest of Today away, its line says how many of them need me.
4. **Each agent has its own permissions:** create, read, update, complete and delete, each by kind (to-dos, notes, journal) and by whose it is (its own, mine, other agents'). It also has daily limits.
5. **Agents can edit my notes.** Their edits stay marked as unreviewed until I keep or undo them in the History inspector. "Undo remaining edits" leaves alone any edit I kept. Publishing checks that every agent edit was reviewed.
6. **Everything an agent does in a session can be undone at once.** An agent can be paused.
7. **The journal's "Needs you" items go onto Today.** I can leave Nightly a note at night, and it reads that note first.

## The user journey (one work day)

The canvas walks through these steps, each with a Mac screen and an iPhone screen:

0. **Setup.** Make a key for Claude Code that can see only Quill 2.0 and Blog. Approve the work Mac from the iPhone.
1. **Morning.** Read Nightly's journal on the iPhone. Check Today and sort through the agent suggestions.
2. **Capture.** On the train with no signal, add a to-do on the iPhone; it syncs later. At my desk, use Quick Entry over Xcode.
3. **Agents at work.** Claude Code finishes its to-do, writes a note and flags one decision as "Needs you". Only that decision notifies me.
4. **An agent gets it wrong.** Scout hits its daily limit. Undo its session and pause it.
5. **reMarkable and search.** Handwritten pages become notes, and search highlights the match on the page.
6. **Review, then publish.** Review Claude Code's edits to a draft, then publish it.
7. **Wrap up.** Finish This Evening from the menu bar extra and leave Nightly a note.

## Plan

See [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md). In short: the core comes first (merging, sync, sealing), then the server and the Mac app for to-dos, then the iPhone, agents, notes, agent edits and review, publishing, reMarkable, Nightly, and the export.

## Design sources

- `design/mockups/build.py` builds the canvas screens (`J*.dc.html`) from shared pieces: one menu bar, sidebar, toolbar, badge and row style. That keeps the Mac look identical on every screen.
- `design/mockups/glass.css` holds the Liquid Glass materials.
- The mockups went through two rounds of review by Fable and by Gemini Neon (via `agy`), plus a pass with the frontend-design skill.
