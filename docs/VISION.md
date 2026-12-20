# Ledger: vision and plan

"Ledger" is a placeholder name.

**Mockups:** [design canvas, with a user journey and Mac + iPhone screens](https://claude.ai/artifact/SAbdjVskkikWz7Kfk9Q1tm). It's private, so you have to sign in to see it. Renders of each screen are in [`design/mockups/png/`](../design/mockups/png/).

## The problem

I take notes in Apple Notes, track to-dos in Things 3 and blog with [Quill](../../quill). Each has its own problems:

- They are separate apps.
- They don't sync to my work MacBooks.
- Agents and LLMs can't easily read or write to them.

I want one app for all three. Agents should reach it as easily as they reach Notion or Todoist, and the app should always show who made each thing.

## What it is

A native Mac and iPhone app (SwiftUI) that combines:

- **To-dos like Things 3:** Today, Upcoming, Anytime, Someday and Logbook, with Areas and Projects. Today is home. To-dos are always visible.
- **Notes like Apple Notes:** Markdown, images and tables. Notes agents write sit alongside mine. Any note can be pinned to Today.
- **Blogging like Quill:** any note can be published to Ghost or Micro.blog, reusing Quill's publishing code.
- **reMarkable pages:** a watched folder of PDF exports becomes normal notes. Each note keeps the page image plus a transcript, and search finds handwriting.
- **An agent journal:** Nightly's brain dump each night. It looks and works differently from notes (a dark reader) and is kept apart from them.

There's one space, with Work and Personal as Areas. The look is Things' layout with Apple Notes' warmth. It should be a proper Mac app: Liquid Glass on controls only (content stays opaque), a real menu bar, a menu bar extra, Quick Entry on ⌃⌥Space (changeable), and Settings with toolbar tabs. The iPhone follows Things, with a list of lists and an add button at the bottom.

## Sync and access

- **My own sync server**, so work Macs get everything.
- **The server can read the data.** It's encrypted in transit and at rest, but not end-to-end, so cloud agents work directly.
- **Agents connect through:**
  - MCP
  - a REST API
  - a CLI
  - a two-way Markdown folder
- **Each agent has its own key**, limited to particular Areas or Projects. Keys are stored in the Keychain.
- **New devices must be approved** from a device that's already signed in.

## Agents and attribution

Agents today:

- Claude Code sessions
- Nightly, a scheduled or cloud agent
- my own agents (Scout is the placeholder)
- Muse (Meta)

Rules:

1. **Every item shows who made it.** A small badge gives the agent's name, plus marks like "Edited by", "Completed by" and "Transcribed by". Each change is linked to a session.
2. **Agent to-dos are suggestions.** They wait in a "From agents" tray at the bottom of Today. They have dashed checkboxes, a quiet **Add** button and a dismiss button. They never reorder my list.
3. **Only "Needs you" goes straight onto Today and sends a notification.** This is a separate permission for each agent. A filter never hides a "Needs you" item.
4. **Each agent has its own permission switches:** read to-dos, suggest to-dos, flag Needs you, complete to-dos it made, write notes, edit my notes, and publish (off by default). Each also has a daily limit on suggestions.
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

1. **Name the app.** Ledger is a placeholder.
2. **Data model and sync server.** Items (to-dos and notes) with author, session and edit history. Areas and Projects. Server-side storage the server can read, plus device approval.
3. **Agent API.** Per-agent keys and permissions, REST plus MCP, daily limits, undo for a whole session, and an audit log. Then the CLI and the Markdown folder.
4. **Mac app.** Today with the "From agents" tray, the sidebar, Quick Entry, notes and the History inspector, Settings › Agents, and the menu bar extra.
5. **iPhone app.** Lists, Today, capture that works offline, the journal reader, notifications and widgets.
6. **Publishing.** Bring over Quill's Ghost and Micro.blog code, with a check that agent edits were reviewed.
7. **reMarkable import.** Watch the folder, transcribe each page and store the page image, and match to-dos on the page against existing ones.
8. **Nightly.** A cloud agent that writes the journal and reads my evening note.

## Design sources

- `design/mockups/build.py` builds the canvas screens (`J*.dc.html`) from shared pieces: one menu bar, sidebar, toolbar, badge and row style. That keeps the Mac look identical on every screen.
- `design/mockups/glass.css` holds the Liquid Glass materials.
- The mockups went through two rounds of review by Fable and by Gemini Neon (via `agy`), plus a pass with the frontend-design skill.
