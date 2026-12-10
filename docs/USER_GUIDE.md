# Catch User Guide & FAQ

Welcome to **Catch** — a native macOS app for screenshots, screen & camera recording, and non-destructive video editing.

> **Golden rule:** Catch **never** modifies or copies your original videos. Every trim, cut, caption, and export is stored separately in a `.catch-edit` sidecar folder next to your file.

---

## 1. Quick Start (60 Seconds)

Catch gives you **three ways** to start anything:

1. **Main Library Window (`⌘0` or click the Dock icon)** — Browse all your screenshots, recordings, GIFs, Video Projects, Podcast Clips, and Brand Kits in one Finder/Photos-style window.
2. **Menu Bar Icon** — Quick access to every capture mode and **Open Catch Library**.
3. **All-In-One Floating HUD (`⇧⌘5` or `⌥⇧⌘5`)** — Compact bar to grab an area, window, scrolling page, OCR text, or start a Studio recording.

### Essential Daily Shortcuts

| What you want to do | Shortcut |
| --- | --- |
| Open Main Library window | `⌘0` |
| Open All-In-One HUD | `⇧⌘5` (or `⌥⇧⌘5`) |
| Capture Area | `⇧⌘4` (or `⌥⇧⌘4`) |
| Capture Fullscreen | `⇧⌘3` (or `⌥⇧⌘3`) |
| Capture Text (OCR) | `⇧⌘2` (or `⌥⇧⌘2`) |
| Record Screen + Camera Studio | `⌥⇧⌘L` |
| Open Video Studio (Projects) | `⌘⇧E` |
| Import Video / Podcast Episode | `⌘I` |
| Open Settings | `⌘,` |

---

## 2. Using the Main Library Window

The Main Library has **three columns**:

- **Left Sidebar (`⌃⌘S` to toggle):**
  - **Library:** *All Captures*, *Screenshots*, *Recordings*, *GIFs*, *Pinned*, and *Recently Deleted*.
  - **Studio:**
    - **Video Projects** — Drop any `.mp4`, `.mov`, `.mkv`, `.wav`, or `.m4a` file here (or right onto the sidebar row!) to start editing in place.
    - **Podcast Clips** — Jump straight into scoring & exporting short 9:16 clips from a longer video or podcast.
    - **Brand Kits** — Manage reusable brand colors, fonts, logos, and 9:16 crop styles (or import a whole brand folder in one click).
  - **Clipboard** *(appears when Clipboard History is enabled in Settings → Clipboard)*.
- **Center Browser:** Switch between **Grid (`⌘1`)** and **List (`⌘2`)**, drag the thumbnail size slider at the bottom, or search titles, OCR text, and video transcripts from the toolbar search bar (`⌘F`).
  - **Click** to select, **Shift-click** or **⌘-click** to multi-select.
  - **`Space`** — Quick Look preview.
  - **`Return` (or double-click)** — Opens screenshots in **Annotate** and videos in **Review Studio**.
  - **`⌫` (Delete)** — Moves items to **Recently Deleted**. Press **`⌘Z`** anytime to undo.
  - **Drag** any tile straight out into Finder, Slack, Keynote, or Premiere.
- **Right Inspector (`⌥⌘I` to toggle):** Shows dimensions, size, source app, tags, extracted **OCR text** (with one-click **Copy**), and for videos: transcript excerpt, pipeline progress, and QA status.

---

## 3. How to Use Review Studio (Without Getting Overwhelmed)

When you open a video, **Review Studio** has just **two sides**:

- **Left side = Video Player + Timeline Scrubber**
  - Top toolbar lets you switch between `Raw` and edited versions (`v1`, `v2`), turn on side-by-side **A/B Compare**, or preview at **390pt Phone width** to check caption readability.
  - **Player keys** (pause automatically whenever you're typing in a text box):
    - `Space` — Play / Pause
    - `←` / `→` — Step 1 frame (`Shift+←/→` jumps ±1 second)
    - `I` / `O` — Set Trim In / Out points
    - `C` — Drop a timestamped review note (auto-captures a frame screenshot!)

- **Right side = 4 Tabs (Work Left to Right — You Only Need One at a Time)**

### Tab 1: **Create** — *"Decide what kind of edit you want"*
- **Want a fast 1-click cleanup (no AI agent needed)?** Scroll to **Quick Presets** (e.g., *Tighten Pauses*, *Add Karaoke Captions*, *9:16 Vertical*) and click apply.
- **Want a full AI-edited video?**
  1. Pick a **Skill Lane** (e.g. *Auto Full Edit*, *Branded Motion-Graphics Ad*, *Podcast / Hook Splitter*, *Screen + Camera Demo*).
  2. Pick a **Brand Kit** (and optionally drop a **Reference Reel** if you want to match another video's pacing/style).
  3. Optionally answer the short **Cut Brief** (platform, target clip count, must-include / exclude topics).
  4. Click **Run Skill Edit** (uses your local `claude` or `codex` CLI configured in **Settings → Video Studio**). When it finishes, `v1.mp4` loads automatically.

### Tab 2: **Storyboard** — *"Edit video like a text document"*
- **Editor's Summary** at the top gives you a quick green/amber/red readout of cuts, time saved, and items needing review.
- **Interactive Word Transcript:**
  - **Click any word** to jump the video player to that exact moment.
  - **Drag across words** (or click first word, then `Shift`-click last word) and click **Cut Selection** to remove that phrase non-destructively, or **Add Card / Callout / Zoom** right on that span.
  - Edit caption wording inline.

### Tab 3: **Review & QA** — *"Leave notes and verify quality"*
- Press **`C`** while watching to leave a pinned comment on the exact frame.
- Filter notes by **All / Open / Resolved**.
- Click **Run Revision Round from Open Notes** to have your AI editor fix every open note into `v2.mp4` with before/after frame proof.
- Click any item in the **4-Layer QA** cards to jump straight to that timestamp.

### Tab 4: **Deliver** — *"Export and share"*
- Choose what you're exporting (`Raw Take`, `HyperFrames vN`, or `Trimmed Copy`).
- Export an **MP4**, remapped **`.SRT` / `.VTT` subtitles**, a shareable **Review Canvas**, **Premiere/Resolve XML** (no render wait!), Premiere CSV/MD edit lists, CapCut handoff, or upload to **Google Drive**.

---

## 4. Podcast / Long Video → 9:16 Clips (or Premiere/Resolve Timeline)

1. Press **`⌘I`** (or drop your `.mp4`/`.mov`/`.mkv`/`.wav`/`.m4a` onto **Video Projects** or **Podcast Clips** in the sidebar).
2. Open **Podcast Clips** (from the sidebar or Review Studio).
3. Answer the quick **Cut Brief** (defaults are pre-filled — click **Save & Score**, or **Skip** to score immediately).
4. Click any candidate clip to audition it inline (`snappedStart → snappedEnd`). If a clip shows a *tight* badge, click **Play Boundary (-2s)** to check the seam.
5. Toggle **Zoom to Speaker** vs **Blur-Pad** using the real midpoint frame previews, approve the clips you like, and either:
   - Click **Export Premiere/Resolve XML…** right away (**no rendering required!**) — import into Premiere (**File → Import…**) or DaVinci Resolve (**File → Import → Timeline…**), **or**
   - Click **Render Approved Clips** to export finished `1080×1920` branded MP4s + captions + QA stills.

---

## 5. Frequently Asked Questions (FAQ)

**Q: Does Catch copy or alter my original videos?**
No. Raw recordings and imported files are referenced in place and never overwritten. All edits live inside `<VideoName>.catch-edit/`.

**Q: Why aren't my global shortcuts (`⇧⌘4`, `⇧⌘5`) triggering Catch?**
macOS reserves `⇧⌘3/4/5` for its built-in screenshot tool by default. Either use Catch's conflict-free **`⌥⇧⌘`** shortcuts (`⌥⇧⌘4`, `⌥⇧⌘5`, `⌥⇧⌘L`), or disable the macOS defaults in **System Settings → Keyboard → Keyboard Shortcuts → Screenshots**.

**Q: Which macOS permissions does Catch need?**
- **Screen Recording** — required for screenshots and screen recording.
- **Accessibility** — required for global hotkeys and clipboard sequential paste.
- **Camera & Microphone** — only needed for Studio camera/voice recording.
Open **Help → Privacy & Permissions…** (`⌥⌘P`) anytime to check them.

**Q: Do I need Claude Code or Codex to use Catch?**
No. Screenshots, Annotate, OCR, Clipboard History, Screen/Camera Recording, Timeline Trimming, Quick Presets, Transcript Cuts, Podcast Moment Scoring, and Premiere/Resolve XML Export all work **100% offline without any AI CLI**. Connecting `claude`/`codex` in **Settings → Video Studio** only unlocks full autonomous multi-stage **Run Skill Edit** runs.

**Q: How do I import the exported XML into Premiere Pro or DaVinci Resolve?**
- **Premiere Pro:** **File → Import…** (`⌘I`) → pick `<slug>-selects.xml`. You'll get a bin containing a **Selects** string-out sequence (with 1-second gaps) plus individual per-clip sequences with markers and linked audio.
- **DaVinci Resolve:** **File → Import → Timeline…** (`⇧⌘I`) → pick `<slug>-selects.xml`, and leave *"Automatically import source clips into media pool"* checked.

**Q: Where do I change startup behavior, export folder, or AI CLI paths?**
Press **`⌘,`** (**Catch → Settings…**):
- **General** — *Show main window at launch*, export folder, after-capture actions.
- **Capture** — Screenshot format, Quick Access overlay, Wallpaper, Annotate.
- **Recording** — Camera, mic, 4K ISO, WAV stems, FPS.
- **Video Studio** — Local `ffmpeg`/`node`/`whisper`/`claude`/`codex` paths, opt-in MCP bridge, Google Drive.
- **Clipboard** — Enable/disable clipboard history (which also shows/hides the Clipboard section in the sidebar).
