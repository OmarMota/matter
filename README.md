# Matter: capture, dictate and create on your Mac, all local

**Screenshots, screen recordings, dictation, meeting notes and video editing usually live in five
different apps, half of them in the cloud. Matter is one app for all of it, and nothing leaves your Mac.**

Matter sits in the menu bar. Everything you capture, record or save lands in one visual library, the
**Wall**, where an on-device model reads it, names it and tags it so you can find it again. From there
you edit it, cut it into a video or compress it to send. Transcription, OCR, tagging and text polishing
all run locally (WhisperKit, Apple Vision, MLX): no account, no subscription, no server.

<p align="center">
  <a href="https://github.com/OmarMota/matter/releases/latest/download/Matter.dmg"><img alt="Download Matter for Mac" src="https://img.shields.io/badge/Download%20for%20Mac-Matter.dmg-ffffff?style=for-the-badge&logo=apple&logoColor=000000&labelColor=ffffff&color=ff5a1f"></a>
</p>
<p align="center"><sub>Version 2.1.0-beta.8 · macOS 14 or later · Apple silicon (M1 and later)</sub></p>

![Matter preview](docs/preview.gif)

## Features

- **A visual library, not a folder.** Every screenshot, recording and saved file in one masonry wall,
  searchable by the text inside images, with titles, summaries and tags written on-device.
- **Collections that suggest themselves** from what the model saw: add one to keep it, or dismiss it.
- **Dictation in any app.** Hold `Ctrl`, talk, let go: the text is transcribed, polished in your
  language and pasted where the cursor is.
- **Meeting notes** for Meet, Zoom and the others: both sides recorded, transcribed in parts while the
  call runs, notes written at the end.
- **Every kind of screenshot**: area, window, fullscreen, scrolling, a single UI element, just the
  subject, or only the text in it.
- **Screen recording** of an area, a display or one app, controlled from the Matter widget on the
  screen edge.
- **A video editor** for recordings: cut, speed, zooms on details, background, export to MP4, MOV or GIF.
- **An image editor** with arrows, shapes, text, blur, numbered steps and mockups.
- **Studios**: Camera Studio (teleprompter), Sound Studio (UI sounds from your voice), Video Producer.
- **Compress** PDFs, Word documents and images down to the size you need.
- **Clipboard history** on `⌥V` and a searchable **History** of every capture.

## Install

1. [Download **Matter.dmg**](https://github.com/OmarMota/matter/releases/latest/download/Matter.dmg), open it and drag
   **Matter** into **Applications**.
2. Open Matter. This build isn't notarized by Apple yet, so macOS says it can't verify the developer:
   click **Done**, then go to **System Settings → Privacy & Security**, scroll down and click
   **Open Anyway** next to Matter. Open it again and the setup guide starts.

To update, download the new DMG and replace the app: your library, dictations, meetings and settings
live outside it, in `~/Library/Application Support/Matter`. From 2.1.0-beta.5 every build is signed
with the same certificate, so the permissions you gave (Screen Recording, Accessibility, Microphone)
stay across updates. Coming from beta.4 or earlier, macOS asks for them one last time, and the
setup guide shows which ones to switch on again.

## Getting started

### 1. The setup guide

The first time Matter opens, a short guide walks you through everything it needs. After a welcome page
that says what Matter is:

![Setup: choose what Matter installs](docs/screenshots/setup-packages.png)

**Choose what Matter installs.** Matter downloads nothing by itself. Each package says what it does
and what it weighs; tick only what you'll use. They download once, then work offline.

| Package | What it gives you | Size |
|---|---|---|
| **Voice** | Dictation with `Ctrl` in any app, meeting transcripts (Whisper large-v3 turbo) | ~650 MB |
| **Writing polish** | Cleans up each dictation in your style, writes meeting notes (Qwen3 4B). Needs Voice | ~2.3 GB |
| **Image understanding** | Titles, tags and searchable text for everything in the Wall (Qwen3-VL 4B) | ~3.1 GB |

Without any package, screenshots, recordings, the editors and Compress all work; the Wall still reads
the text in your images.

![Setup: permissions, a first dictation, ready](docs/screenshots/setup-steps.png)

Then, left to right:

- **Permissions.** macOS asks for each one separately: **Screen Recording** (screenshots and
  recordings), **Accessibility** (hearing `Ctrl`, pasting dictation, shortcuts), **Microphone** and,
  optionally, **Camera**. Click **Allow**, switch Matter on in the pane that opens and come back: the
  page updates by itself. After Screen Recording, Matter offers to restart, as macOS requires.
- **Try it.** Your first dictation, right there: click in the box, hold `Ctrl`, say a sentence, let go.
- **All set.** The three things to remember: `Ctrl` to dictate, `⌘V` to paste anything into the
  Wall, and the menu bar icon for every capture and tool.

You can reopen the guide any time from the Wall's **···** menu → **Setup**, to add or remove a package.

### 2. Your first five minutes

| To… | Do this |
|---|---|
| **Take a screenshot** | Press `⇧⌘4` and drag over the screen. A card appears in the corner: click it to annotate, drag it into any app, or let it go: it's saved in the Wall. |
| **Record the screen** | Click the Matter icon in the menu bar → **Record Screen** (or `⇧⌘5`), drag the area or pick a display, wait for the countdown. To stop, click the time on the Matter widget or the red stop button in the menu bar. The video lands in a card: click it to open the editor. |
| **Dictate** | Click in any text field (Mail, Notes, Slack…), hold `Ctrl`, talk, let go. The text is typed where the cursor is. Double-tap `Ctrl` to talk hands-free, `Esc` to cancel. Past 8 minutes a dictation goes on as meeting notes. |
| **Take meeting notes** | Join a call (Meet, Zoom…): Matter offers to take notes. Or open the Wall → **Voice → Meetings → Start notes**. Notes and transcript are ready when the call ends. |
| **Find something again** | Open the Wall from the menu bar or the Dock and type in **Search**: it also finds the words *inside* your screenshots. |
| **Point at anything** | In the menu bar panel, hover any item to read what it does before you click. |

---

## The Wall

The main window. The rail on the left switches between the library, Voice and the tools.

### Base

![The Base: a masonry wall of every screenshot, recording and saved file](docs/screenshots/base.png)

- Filter by **All / Images / Videos / Doc**, or search: the search also reads the text *inside*
  screenshots (Apple Vision OCR).
- The on-device model gives every item a title, a summary and tags. The **AI READY** pill shows its
  state; without a model, Matter still runs OCR.
- Save into it by drag and drop, `⌘V`, **Import**, **Save URL…** (keeps the page's image and where it
  came from) or automatically as you capture.
- **Favorites**, **Unorganized**, a detail view you flip through with `←` `→`, and **Edit a Copy** to
  open any item in the right editor without touching the original.

### Collections

![Collections: your own and the ones suggested from tags](docs/screenshots/collections.png)

Your collections on top, then the ones **suggested from tags**: groups the on-device model found on its
own (Interface, Dark mode, Typography…). **Add** keeps one, **Dismiss** hides it.

### Voice: meetings

![Meetings: notes for every call, transcribed in parts while it runs](docs/screenshots/meetings.png)

- When a call starts (camera or mic busy with a meeting on screen), Matter offers to take notes. Or
  press **Start notes** yourself.
- Both sides are recorded. Every 3–5 minutes, at a natural pause, the part is transcribed and given a
  topic, so a long call is readable while it is still going.
- At the end you get the notes, the parts and the full transcript, with your lines and the others'
  kept apart.

### Voice: insights

![Voice insights: speed, words dictated, where you dictate, streak](docs/screenshots/voice-insights.png)

How fast you speak compared with typing, how many words the local AI fixed, the minutes saved, the apps
you dictate in and a daily streak. **Your voice** adds a profile and a coach built from your own
dictations: filler words, sentence length and one concrete thing to work on.

---

## Capture

From the menu bar panel or a shortcut. Every capture lands in a floating **Quick Access** card: click it
to edit, drag it into another app, or copy and save it. The **History** (`⇧⌘H`) keeps all of them.

| | |
|---|---|
| **Capture Area** | Drag over any part of the screen |
| **Capture with Markup** | An area, straight into the image editor |
| **Fullscreen** | The whole display under the pointer |
| **Text from the screen** | Select an area and copy the text in it, also from images and videos |
| **Active window** | The window in front, right away, with no selection |
| **An app** | Click a window: that window, edges and shadow included |
| **Scrolling** | Scroll a page while Matter stitches it into one long screenshot |
| **Subject** | Keep only the subject: the background is cut away |
| **Smart element** | Hover a button, panel or card and click: just that element |
| **Delayed** | A countdown first, to open a menu or a hover state |

Screenshots get a descriptive file name from the on-device model, so they're findable outside Matter too.

### Image editor

![The image editor: arrows, shapes, text, blur, steps, mockups](docs/screenshots/annotate.png)

Crop, rotate, rectangles and circles, straight and curved arrows, lines, text, highlighter, blur and
**Censor** for anything private, numbered steps, and a **Mockup** mode.
**Drag to app** sends the result straight into another app.

## Record

- **Record Screen** (`⇧⌘5`): an area you drag, or a whole display.
- **Record an App**: click one window and only that window is recorded; anything passing over it is
  left out.
- **Record Meeting**: the call's audio, yours and theirs, then transcript and notes.
- **The Matter widget**: a slim tab on a screen edge, drawn in dots. Point at it and it opens with
  **Record** and **Dictate**. While recording it shows a countdown, then a red heart that beats with
  your voice and the time: click the time to stop. Drag it to any edge; it follows you to the screen
  you're working on, never takes focus, and stays out of screenshots and recordings.
- While the screen records, the menu bar icon turns into a **stop button**.
- Draw on screen while recording, add the camera as an overlay, pause with `⇧⌘Space`.
- Matter records from the Mac's own microphone by default, so AirPods don't drop into call mode and the
  music in them stays clean.

### Video editor

![The video editor: timeline, zooms, speed and export](docs/screenshots/video-editor.png)

Open a recording, or any video (Finder → Open With → Matter, or `⇧⌘E`):

- **Select** and **Cut** on the timeline, undo and redo.
- **Zooms** on details and **Speed** changes, each on its own track.
- A background behind the recording.
- Export to **MP4, MOV, GIF** or audio only, at the original size, 720p, 1080p, 4K or a custom one, with
  the final file size shown before you convert.

## Studios

### Sound Studio

![Sound Studio: make a sound with your mouth, get clean variants](docs/screenshots/sound-studio.png)

Every sound Matter plays (capture, copied, recording starts…) is listed on the left. Make one with your
mouth (up to 4 seconds, silence cut for you), or **roll** one, and pick a preset: Clean, Tone, Pluck,
Chime, Marimba, Glass… Tune it with pitch, length, brightness, body, space, punch and level, then
**Use for "Capture"**, **Save WAV…** or send it to Video Producer.

### Camera Studio and Video Producer

- **Camera Studio**: record yourself on camera reading your script from a teleprompter (size, lines and
  speed adjustable, mirrored preview), with a blurred, coloured or image background.
- **Video Producer**: a companion web app where Camera Studio takes are edited, with a library of
  animations previewed on hover.

## Tools

### Compress

![Compress: drop a PDF, a Word document or images](docs/screenshots/compress.png)

- **PDF**: six levels, from lossless to greyscale 72 dpi, computed in parallel with the real size and a
  preview of each. Write a **Target ≤ MB** and Matter picks the best level that fits.
- **Word**: `.docx` and `.doc` become a PDF first, also from Finder → Services → *Convert to PDF with
  Matter*.
- **Images**: resized and re-encoded for the web.

Needs `brew install ghostscript qpdf`.

### Clipboard history

`⌥V` opens the last things you copied next to the pointer. Arrows and `Return` (or a click) paste the
item into the app you were in, which keeps the focus.

---

## Keyboard shortcuts

All of them can be changed in **Settings → Shortcuts**; `⇧⌘K` shows the list.

| Key | Action |
|---|---|
| `Ctrl` (hold) | Dictate while held, release to paste · double-tap for hands-free, `Esc` cancels |
| `⇧⌘4` | Capture Area · `⌃⇧⌘4` repeat the last area |
| `⇧⌘7` | Capture with Markup |
| `⇧⌘3` | Fullscreen |
| `⇧⌘9` | Active window |
| `⇧⌘6` | Scrolling capture |
| `⇧⌘2` | Text from the screen |
| `⌥⇧4` | Smart element |
| `⇧⌘1` | Subject (cut out the background) |
| `⇧⌘5` | Record the screen · `⇧⌘Space` pause / resume |
| `⇧⌘A` | Image editor |
| `⇧⌘E` | Video editor |
| `⇧⌘H` | History |
| `⌥V` | Clipboard history |
| `⇧⌘K` | Show all shortcuts |

## Docs

- `docs/MATTER_ARCHITECTURE.md`: the library's asset model, schema and services.
- `docs/MATTER_AI_WORKER.md`: the out-of-process AI worker (MLX + Qwen3-VL).
- `docs/`: capture, recording, image editor, video editor, shortcuts and more.
