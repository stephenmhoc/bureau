# Apple Notes parity checklist

Bureau aims to replace Apple Notes for notes. This file lists Apple Notes behaviours to compare hands-on against Bureau during **M4** (Mac first; items tagged **(iOS)** on iPhone).

Written from memory of Apple Notes. Anything marked **(verify)** is a shortcut or detail that must be confirmed in Notes before comparing. Items marked **(likely out of scope)** are Apple-Notes-only features not planned for Bureau v1 — still compare them, then record the outcome (usually "deliberate difference").

## How to use this file

1. Before M4 ends, Claude opens Apple Notes and Bureau side by side (using computer use) and works through every item.
2. For each item, perform the behaviour in Notes, then try the same in Bureau, and update the status at the end of the line.
3. Every gap must end the milestone either **fixed** (status becomes "matches") or **recorded as a deliberate choice** (status becomes "deliberate difference: <reason>").
4. Tick the checkbox once the item has a final status. "gap — fixing" stays unticked.
5. Add items as you discover behaviours not listed here.

## Status legend

| Status | Meaning |
| --- | --- |
| `— not yet compared` | Nobody has checked this item yet |
| `— matches` | Bureau behaves the same (or better) |
| `— gap — fixing` | Bureau differs and a fix is planned/in progress (link the task) |
| `— deliberate difference: <reason>` | Bureau differs on purpose; reason recorded |

## Markdown mapping

Bureau notes are stored as Markdown (CommonMark + GFM tables and task lists). Formatting items carry a `→ md:` note saying how the Notes feature maps to Markdown. `→ md: none` means there is no standard Markdown equivalent; decide whether to drop it, approximate it, or use an extension, and record that as the status.

---

## 1. Capture

- [ ] ⌘N creates a new note in the current folder with the cursor in the title line — not yet compared
- [ ] First line of a note automatically becomes its title (styled as Title by default) — not yet compared
- [ ] Quick Note from hot corner (bottom-right by default) opens a floating note — not yet compared
- [ ] Quick Note with Fn+Q / 🌐+Q (verify) — not yet compared
- [ ] Quick Note captures the current Safari link/selection and shows it as a link card — not yet compared
- [ ] Quick Notes collected in a dedicated "Quick Notes" folder — not yet compared
- [ ] Share sheet "Notes" target: add to new note or append to existing note — not yet compared
- [ ] Drag text/images/files onto the Notes Dock icon or window to create content (verify) — not yet compared
- [ ] (iOS) Lock Screen / Control Center Quick Note control opens a new note directly — not yet compared
- [ ] (iOS) Swipe up from bottom corner with Apple Pencil for Quick Note on iPad (likely out of scope) — not yet compared
- [ ] Siri: "Make a note …" creates a note — not yet compared
- [ ] New note saved automatically; no explicit save — not yet compared

## 2. Organisation

- [x] Folders, including nested folders (drag a folder onto another) — matches, with one difference: folders are in an area or a project, whose own page shows them beside its to-dos (0.8)
- [ ] Move note to folder via drag to sidebar or Move menu — built (0.8), not yet compared
- [ ] Smart Folders built from rules (tags, dates, attachments, checklists, etc.) — not yet compared
- [ ] Tags: typing #tag in a note body creates a tag; tag browser in sidebar — not yet compared
- [ ] Tag browser: select multiple tags to filter (any/all) — not yet compared
- [ ] Pin note (shows in Pinned section at top of list) — not yet compared
- [ ] Sort notes by date edited / date created / title; per-folder override (verify) — not yet compared
- [ ] Group notes by date (Today, Previous 7 Days, …) in list view — not yet compared
- [ ] List view vs Gallery view (thumbnails) toggle — not yet compared
- [ ] Note list preview shows title, date and first line of body; attachment thumbnail — not yet compared
- [x] Folder note counts in sidebar — deliberate difference: the count is on the folder's row in its area and in Notes; the sidebar only counts what's to do
- [ ] "All iCloud" / account-level views across folders — not yet compared
- [ ] Open a note in a separate window (double-click) — not yet compared

## 3. Editing and formatting

- [ ] Title style ⇧⌘T → md: `#` — not yet compared
- [ ] Heading style ⇧⌘H → md: `##` — not yet compared
- [ ] Subheading style ⇧⌘J → md: `###` — not yet compared
- [ ] Body style ⇧⌘B (verify) → md: plain paragraph — not yet compared
- [ ] Bold ⌘B → md: `**text**` — not yet compared
- [ ] Italic ⌘I → md: `*text*` — not yet compared
- [ ] Underline ⌘U → md: none (no CommonMark underline) — not yet compared
- [ ] Strikethrough (Format menu; ⇧⌘X (verify)) → md: `~~text~~` (GFM) — not yet compared
- [ ] Bulleted list ⇧⌘7 (verify) → md: `- item` / `* item` — not yet compared
- [ ] Dashed list ⇧⌘8 (verify) → md: `- item` (visual difference from bullets lost) — not yet compared
- [ ] Numbered list ⇧⌘9 (verify) → md: `1. item` — not yet compared
- [ ] Typing "- " or "* " or "1. " at line start auto-converts to a list — not yet compared
- [ ] Return on an empty list item ends the list — not yet compared
- [ ] Tab / ⇧Tab indent and outdent list items → md: nested list indentation — not yet compared
- [ ] ⌘] / ⌘[ indent and outdent (verify) → md: nested list indentation — not yet compared
- [ ] Move line/list item up/down ⌃⌘↑ / ⌃⌘↓ (verify) — not yet compared
- [ ] Collapsible sections: click disclosure arrow on a heading to fold its content → md: none (view state only) — not yet compared
- [ ] Block quote ⌘' (verify) → md: `> quote` — not yet compared
- [ ] Monospaced / code block style (Format menu, ⇧⌘M (verify)) → md: fenced code block ``` — not yet compared
- [ ] Highlight text with colours (Notes 2024+) (verify) → md: none — not yet compared
- [ ] Text colour (likely out of scope) → md: none — not yet compared
- [ ] Add link ⌘K on selected text → md: `[text](url)` — not yet compared
- [ ] Pasted URLs become clickable links automatically → md: autolink (GFM) — not yet compared
- [ ] Paste with/without formatting (⌥⇧⌘V paste and match style) — not yet compared
- [ ] Formatting button (Aa) in toolbar shows style menu — not yet compared
- [ ] Math results: typing "2+2=" offers inline result (Math Notes) (likely out of scope) — not yet compared

## 4. Checklists

- [ ] ⇧⌘L turns line(s) into a checklist → md: `- [ ] item` (GFM task list) — not yet compared
- [ ] Click circle to check off → md: `- [x] item` — not yet compared
- [ ] ⇧⌘U marks the current item checked/unchecked (verify) — not yet compared
- [ ] Return creates the next checklist item; Return on empty item ends the checklist — not yet compared
- [ ] Indent checklist items to nest → md: nested task list — not yet compared
- [ ] Drag checklist items to reorder (verify) — not yet compared
- [ ] Setting: automatically move checked items to the bottom — not yet compared
- [ ] Format > More: Check All / Uncheck All — not yet compared
- [ ] Delete checked items (verify) — not yet compared
- [ ] Smart Folder / filter for notes containing checklists — not yet compared

## 5. Tables

- [ ] Insert table ⌥⌘T → md: GFM table — not yet compared
- [ ] Tab moves to next cell; Tab in the last cell adds a row (verify) — not yet compared
- [ ] Add/delete rows and columns via handles or context menu — not yet compared
- [ ] Drag rows/columns to reorder — not yet compared (on iPhone and iPad the menus move them; there's no dragging)
- [ ] Cell text formatting (bold, italic, links) → md: inline formatting inside cells — not yet compared
- [ ] Multi-line content in a cell → md: none (GFM cells are single-line, so a break is `<br>`: ⌥Return, or Line Break in the bar over the keyboard) — not yet compared
- [ ] Convert table to text — not yet compared
- [ ] Table scrolls horizontally when wider than the note — not yet compared

## 6. Attachments

- [ ] Paste or drag-drop images inline; resize thumbnails (small/large) → md: `![alt](path)` — not yet compared
- [ ] View attachment full-screen / Quick Look — not yet compared
- [ ] Attachments browser (View > Show Attachments) (verify) — not yet compared
- [ ] Scan documents with camera (iPhone / Continuity Camera on Mac) — not yet compared
- [ ] PDFs inline with page preview — not yet compared
- [ ] Other files shown as file icon cards — not yet compared
- [ ] Sketches / drawings (likely out of scope) — not yet compared
- [ ] Links pasted on their own line become rich preview cards (title, image) → md: plain link — not yet compared
- [ ] Audio recordings with transcription (likely out of scope) — not yet compared
- [ ] Attachments sync to all devices; large attachments download lazily — not yet compared

## 7. Links between notes

Built, but not yet used side by side with Apple Notes.

- [ ] Typing ">>" opens a picker to link to another note by title, or to make one: recent notes first, on all three devices, also in a table's cell
- [ ] Note links update when the target note's title changes: a deliberate difference. The words stay as they were written, since changing them would edit every note that links there; the Mac's tooltip shows the title now
- [ ] Clicking a note link opens the target note; ⌘-click opens it in a new window; Back on the iPhone returns to the note it was in
- [ ] Add Link dialog can link to a note (⌘K), or to a to-do or project, with a name; it edits the link the cursor is in
- [ ] Note-to-note links → md: `[Title](bureau://show?id=…)`, described in `docs/ARCHITECTURE.md`
- [ ] "Linked from" under the title lists the notes that link here, which Apple Notes doesn't have

## 8. Search

- [ ] Search field (⌥⌘F (verify)) searches all notes in all folders — not yet compared
- [ ] Full-text search across title and body, live as you type — not yet compared
- [ ] Search finds text inside images, scanned documents and handwriting (likely out of scope) — not yet compared
- [ ] Search suggestions (notes with checklists, attachments, tags, shared notes) — not yet compared
- [ ] Find within the current note ⌘F, with Find and Replace (⌥⌘F in-note? (verify)) — not yet compared
- [ ] Search results highlight matching text in the note — not yet compared
- [ ] Search by #tag — not yet compared

## 9. Deletion, history and undo

- [ ] Delete note (⌫ in list) moves it to Recently Deleted — not yet compared
- [ ] Recently Deleted keeps notes for 30 days; Recover / move to folder — not yet compared
- [ ] Delete permanently from Recently Deleted with confirmation — not yet compared
- [ ] ⌘Z / ⇧⌘Z undo/redo typing and formatting — not yet compared
- [ ] Undo note deletion from the list — not yet compared
- [ ] Version history of a note (Notes has none — Bureau may exceed) — not yet compared

## 10. Typing feel

- [ ] Keystroke-to-glyph latency feels instant, including in long notes (10k+ words) — not yet compared
- [ ] Scrolling smoothness in long notes with images — not yet compared
- [ ] System autocorrect and spellcheck underline — not yet compared
- [ ] Smart quotes and smart dashes (follows system settings) — not yet compared
- [ ] Dictation (Fn Fn / mic key) works in the editor — not yet compared
- [ ] Text replacements from System Settings expand — not yet compared
- [ ] Writing Tools (Apple Intelligence) available in the editor — not yet compared
- [ ] Cursor position and scroll position remembered when returning to a note — not yet compared
- [ ] No visible Markdown syntax noise while typing (WYSIWYG feel) — not yet compared

## 11. Sync

- [ ] Edits appear on the other device within seconds — not yet compared
- [ ] Offline edits merge cleanly when back online — not yet compared
- [ ] Simultaneous edits on two devices do not lose text — not yet compared
- [ ] New notes/folders/deletions propagate across devices — not yet compared

## 12. Locked notes

- [ ] Lock a note with device password / Touch ID / Face ID (likely out of scope) — not yet compared
- [ ] Locked note list preview hides content (likely out of scope) — not yet compared
- [ ] "Lock Now" relocks all notes (likely out of scope) — not yet compared

## 13. Sharing and collaboration (out of scope)

- [ ] Share a note or folder with others via iCloud invitation (likely out of scope) — not yet compared
- [ ] Live collaborative editing with highlights per collaborator (likely out of scope) — not yet compared
- [ ] Export as PDF (File > Export as PDF) → md: Bureau may export Markdown instead — not yet compared
- [ ] Copy note / send note via share sheet (Mail, Messages) as text — not yet compared

## 14. Mentions and activity (out of scope)

- [ ] @mentions of collaborators in shared notes (likely out of scope) — not yet compared
- [ ] Activity view / highlights of changes since last viewed (likely out of scope) — not yet compared
