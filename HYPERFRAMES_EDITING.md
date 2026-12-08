# Catch + HyperFrames Local-First AI Video Editing

Catch includes a local-first, Tella-inspired AI video-editing engine powered by **HyperFrames**, FFmpeg, Whisper, and the vendored editing & 4-layer QA toolkit under `Tools/video-editor-agent/`.

> **Non-destructive guarantee:** Raw Catch Studio recordings (`composite`, `screen`, `camera`, `mic`, `system_audio`) are never overwritten. Every edit project, EDL, composition, QA report, and rendered version (`v1.mp4`, `v2.mp4`, ...) lives in a versioned `<TakeName>.catch-edit/` sidecar linked from `<TakeName>.handoff.json` (v2) and Catch's SQLite History store (`edited_versions`).

For full internals, schemas, and protocol contracts, see [`docs/HYPERFRAMES_ARCHITECTURE.md`](docs/HYPERFRAMES_ARCHITECTURE.md).

---

## 1. Quick Setup on macOS (Phase 1: Local Mac)

### Prerequisites

Install the local media and runtime tools (Homebrew recommended):

```bash
brew install node ffmpeg python whisper-cpp
```

Recommended minimum versions:
- **Node.js** `20+` (verified locally on `v24.22.0`)
- **FFmpeg & ffprobe** (verified locally on `9.0.2`)
- **Python** `3.10+` (macOS system `/usr/bin/python3` is 3.9; Homebrew `python3` is auto-discovered first)
- **Whisper CLI** (`whisper-cli` or `whisper`; optional when using Catch's built-in `.catch-captions.json` sidecar)

### Install Local Toolkit Dependencies (Gitignored)

Install the Node dependencies for `tools/video-qa` and a local `hyperframes` binary (both `node_modules/` directories are gitignored):

```bash
# 1. Install tools/video-qa dependencies (Layer 1-4 QA runner)
npm --prefix Tools/video-editor-agent/tools/video-qa ci

# 2. Install local HyperFrames CLI (used directly without cold npx fetches)
npm install --prefix Tools/video-editor-agent/tools/hyperframes \
  --no-save --no-package-lock hyperframes
```

Verify everything is green:

```bash
# Offline Catch + MCP + Review UI tests
swift test

# Offline toolkit + video-qa typecheck & unit tests
bash Tools/video-editor-agent/scripts/test.sh

# Live end-to-end render + ffprobe + video-qa + History import smoke test
CATCH_LIVE_HYPERFRAMES_SMOKE=1 swift test --filter HyperFramesLiveSmokeTests

# Live 45s 16:9 -> 9:16 Podcast-to-Clips (zoom_to_speaker + blur_pad + QA + Premiere export) smoke test
CATCH_LIVE_PODCAST_CLIPS_SMOKE=1 swift test --filter PodcastClipsLiveSmokeTests
```

### Runtime Doctor & Settings Overrides

Catch's `LocalMacVideoEditingRuntime` automatically discovers Homebrew (`/opt/homebrew/bin`, `/usr/local/bin`), `PATH`, and `Tools/video-editor-agent/`. Open **Review Take** to inspect the **Runtime Status Banner**, or override any binary path in **Catch Settings -> Video Editing** (`node`, `npx`, `hyperframes`, `ffmpeg`, `ffprobe`, `python3`, `whisper`, `videoQA`, `toolkit`).

### MCP Client Configuration (Claude Code, Codex, Cursor, etc.)

1. In Catch, enable **Settings -> Local Agent Bridge** (opt-in; disabled by default).
2. Add the `catch-studio` MCP server to your client's MCP JSON configuration:

```json
{
  "mcpServers": {
    "catch-studio": {
      "command": "/opt/homebrew/bin/python3",
      "args": ["<path-to-catch-repo>/scripts/catch-studio-mcp.py"]
    }
  }
}
```

**Security boundary (Read/Edit vs. Capture):**
- Without `CATCH_CAPTURE_KEY`, the MCP server exposes **29 non-destructive editing, Brand Kit, Project Memory, Cut Brief, Transcript Search, XMEML, and Podcast-to-Clips tools** (`list_takes`, `selected_take`, `init_edit_project`, `transcribe_take`, `cut_by_transcript`, `tighten_pauses`, `set_layout_and_framing`, `add_zoom`, `add_callout`, `set_captions`, `add_motion_graphics`, `render_take`, `qa_take`, `import_edited_take`, `open_review`, `import_media`, `import_brand_folder`, `list_brand_kits`, `save_brand_kit`, `score_episode_moments`, `update_clip_plan`, `render_clip_batch`, `export_clip_deliverables`, `get_project_memory`, `add_project_note`, `get_cut_brief_questions`, `save_cut_brief`, `search_transcript`, `export_timeline_xml`).
- To additionally expose live capture controls (`load_script`, `screenshot`, `start`, `pause`, `resume`, `stop`, `status`), pass the key shown in Catch Settings via the `CATCH_CAPTURE_KEY` environment variable in your MCP client config.

---

## 2. Video Studio UX v2 Tour (Home + 2-Column Review Studio)

Catch's native macOS Video Studio brings together project intake, outcome-driven AI skill lanes, a dark Cinema Stage, interactive word-transcript editing, threaded revision notes, and one-click delivery without ever copying or modifying raw source media:

- **Video Studio Home (`⌘⇧E`):**
  - Drop zone imports `.mp4`, `.mov`, `.m4v`, `.mkv`, `.wav`, and `.m4a` files **in place** via `ExternalMediaImporter`, alongside quick-open pills for recent multi-stream Catch Studio takes.
  - **Reference Reel slot** accepts a local file, path, or URL and arms the `reel-style-clone` workflow (`STYLE-GUIDE.md`).
  - **Visual Brand Kit picker** displays 4-color swatches, primary font, crop badge, `Import Brand Folder…`, and one-page HTML `Preview`.
  - **Recent Projects grid** renders async `AVAssetImageGenerator` poster frames, duration/aspect/QA badges (`Raw` | `v2 · QA PASS`), and a live 6-stage checkpoint strip (`Ingest → Style → Storyboard → Sound → QA → Review`) synced with `.catch-edit/` and `editor.py project status`.
- **2-Column Review Studio (`minWidth 1120 × minHeight 740`):**
  - **Unified Toolbar:** Version pills with QA dots (`Raw`, `v1`, `v2`), synchronized **A/B Compare** (`Raw` vs `vN` or `v1` vs `v2` with editable time offset), **390pt Phone** legibility preview, **Open Timeline Studio** (`⌘E`), and **Export / Share**.
  - **Cinema Stage & Scrubber (Left):** Adaptively frames both `9:16` and `16:9` footage. Beneath it, the Frame.io-style scrubber displays storyboard beat ticks, red EDL cuts, draggable In/Out handles, and numbered comment pins (all click-to-seek).
  - **Studio Keyboard Shortcuts (automatically suppressed while any text field has focus):** `Space` (play/pause), `←`/`→` (±1 frame), `Shift+←`/`Shift+→` (±1 s), `I`/`O` (In/Out), `C` (opens inline comment composer & auto-captures a PNG grab at that exact frame), `⌘E` (Open Timeline Studio).
  - **Create Tab:** 6-stage stepper (`Intake → Style & Crops → Storyboard → Compose & Sound → 4-Layer QA → Ready`), all 9 outcome-named Skill Lanes (`Auto Full Edit`, `Branded Motion-Graphics Ad`, `Clone Reference Reel`, `Creator Signature Reel`, `Screen + Camera Demo`, `Podcast / Hook Splitter`, `Hook A/B Variations`, `Image-Overlay Essay`, `AI Audio Polish`), Cut Brief card & Project Notes disclosure, Reference Reel slot, Brand Kit picker, real-frame **Visual 9:16 Crop A/B** cards (`Zoom to Speaker` vs `Blur-Pad`), offline Quick Presets, and the **Run Skill Edit** local agent runner (`claude` / `codex` with Settings override, streaming logs, Cancel, auto-import of `vN.mp4`, and **Copy Prompt for External IDE** in the overflow menu).
  - **Storyboard Tab:** Green/amber/red **Editor's Summary** cards (cuts, time removed, decisions needing approval), clickable **Beat Map**, and one **Interactive Word Transcript** (click to seek, drag-select or Shift-click to **Cut Selection** into cumulative `edl.json` or **Add Card / Callout / Zoom**, plus inline caption edits).
  - **Review & QA Tab:** Threaded revision notes with `All` / `Open` / `Resolved` filters synced two-way with `revision-ledger.json`, before/after frame evidence, one-click **Run Revision Round from Open Notes** (Stage 6 loop → `v(N+1).mp4` → per-note QA evidence), and 4-layer QA cards whose flagged issues click-to-seek to the exact frame.
  - **Deliver Tab:** Active target selector (`Raw Take` / `HyperFrames vN` / `Trimmed Copy`), trimmed MP4 copy, remapped `.SRT`/`.VTT`, Local & `here.now` Review Canvas (copy/open URL), **Premiere Pro / DaVinci Resolve FCP7 XML**, Premiere CSV/MD edit lists, CapCut draft handoff, and Google Drive sharing.

---

## 2.5 External Media Import, Project Memory, Cut Brief, Brand Kits & Premiere/Resolve XML

Catch supports turning any local video or podcast episode (`.mp4`, `.mov`, `.m4v`, `.mkv`, `.wav`, `.m4a`) into branded vertical `9:16` (and optional horizontal `16:9`) clips or editable NLE timelines completely offline:

1. **Non-Destructive External Import (`File -> Import Video / Episode…`, `⌘I` or `import_media`):**
   - References source files **in place** (never copies or overwrites large multi-GB episode/ProRes files).
   - Probes streams via AVFoundation / `ffprobe`, writes `<Name>.handoff.json` v2 with `TakeMediaStamp` immutability tracking, registers the episode in `HistoryStore`, and optionally attaches an existing `.srt`, `.vtt`, `.txt`, or Whisper `.json` transcript and/or a `.txt`/`.md` project brief (`brief_path`) into `<Name>.catch-edit/`.
2. **Project Memory (`<Episode>.catch-edit/project-memory.json`) & Cut Brief Soft Gate:**
   - Stores the episode's `brief` (≤ 20,000 chars), dated `notes` (≤ 200 notes, ≤ 4,000 chars each, tagged `user` | `agent` | `import`), `referenceLinks` (`http://` / `https://` only — stored as context and never fetched), the validated `cutBrief` (with deterministic SHA-256 `hash`), and the clip `decisions` log (`approved`, `rejected`, `bounds`, `reorder`, `rescored`).
   - **Soft gate before scoring:** `score_episode_moments` (and `ClipPipelineEngine.scoreMoments`) requires a saved `CutBrief` unless `skip_brief: true` is passed. When no brief exists, it returns `{ "ok": false, "error": "missing_cut_brief", "questions": [...] }` containing at most 5 deterministic questions for fields still open (automatically skipping fields implied by the Brand Kit aspect ratio, stated in the project brief, or already answered), with data-derived defaults. Passing `skip_brief: true` preserves Step 1 scoring byte-for-byte.
   - **Brief-aware scoring:** `CutBriefScoring.adjust` runs after base window scoring and before greedy ranking — adding `+15` per matching whole-word `mustInclude` term (capped at `+30`, reason `matches brief: "<term>"`), dropping windows matching any `exclude` term (reported as `"N excluded by brief"`), and adding `+5` for matching `tone`.
   - **Stage & agent integration:** The `Intake` stage completes once a Cut Brief is saved or explicitly skipped, and **Run Skill Edit** injects Project Memory, the active Cut Brief, and recent decisions into the structured agent prompt.
3. **Reusable Brand Kits, Auto-Import from Brand Folder & "No Brand, No Edit" Safeguard:**
   - **Auto-learn from any folder (`File -> Import Brand Folder…`, Review Take -> `Import Brand Folder…`, or `import_brand_folder`):** Scans a local folder of brand assets offline—detecting custom `.ttf`/`.otf`/`.woff2` fonts via CoreText (auto-loaded via `@font-face` without Font Book), logos (`.svg`/`.png`), `#HEX` brand colors from PDF/MD/TXT/CSS brand guides and logo pixels, intro/outro video stings (auto-stitched onto clips when set), music beds, and SFX folders—then shows a 1-screen confirmation sheet before saving and opening the live preview.
   - Stored as open JSON files in `~/Library/Application Support/Catch/BrandKits/<slug>.json` (exportable/importable for shared client folders).
   - Stores palette, background gradient/solid, typography, karaoke caption config, `9:16` / `1:1` / `16:9` / `4:5` safe zones (default `9:16`: top `14%`, bottom `26%`), `cropMode` (`zoom_to_speaker` | `blur_pad` | `center_fill`), optional logo watermark, intro/outro, optional local music bed with FFmpeg sidechain ducking (`-18 dB` default), and `datedRules` for revision learnings.
   - Generates a self-contained **one-page HTML Brand Preview** (`Preview Brand Kit`) showing swatches, typography, sample hook card, sample karaoke caption, safe-zone overlay, and dated rules.
   - Enforces the **"No Brand, No Edit" safeguard**: `render_clip_batch` refuses to render without an assigned Brand Kit (unless `allow_default_brand: true` is explicitly supplied) and returns a structured `missing_brand_kit` payload with recommended setup questions.
4. **Offline Moment Scorer, Inline Audition, Waveform-Snapped Cuts & Batch Export (`Podcast → 9:16 Clips`):**
   - Scores `transcript.source.json` + FFmpeg audio energy stats into ranked, non-overlapping 20–65s self-contained candidates saved to `<Episode>.catch-edit/clips-plan.json` (respecting major silence/topic breaks and rewarding question/stat/story hooks + clean sentence closures).
   - Pads cuts (`120 ms` default), searches `±200 ms` via FFmpeg `silencedetect` to snap to quiet points, adds `15 ms` audio fades, and flags `"tight — check audio"` with one-click `Play Boundary (-2s)` and `Out Seam (-2s)` audition buttons.
   - Inline audition player plays `snappedStart → snappedEnd`, midpoint `9:16` **Zoom to Speaker** vs **Blur-Pad** visual crop cards, editable hook titles, and clickable QA verification stills.
   - Renders approved clips in `9:16` (`1080×1920`) and exports deliverables containing MP4s, `.srt` + `.vtt` captions, `premiere-edit-list.md` + `premiere-edit-list.csv`, `<slug>-selects.xml` (FCP7 XMEML), `revision-ledger.json`, and `qa-stills/`.
5. **Premiere Pro & DaVinci Resolve Timeline Export (FCP7 XMEML v4 — No Render Required):**
   - Available in the **Deliver** tab, the **Podcast Clips** sheet (**Export Premiere/Resolve XML…**), and over MCP (`export_timeline_xml`) as soon as any clip is approved in `clips-plan.json` — no HyperFrames render required.
   - References raw source media in place (`file://localhost/…` with UTF-8 percent-encoding), maps NTSC rates (`23.976` → `24/TRUE`, `29.97` → `30/TRUE`, `59.94` → `60/TRUE`), shares one half-up frame-rounding helper with `premiere-edit-list.csv`/`.md`, links separate mic streams via `<link>`, includes one marker per clip (title, hook, score, reasons, tight warning), and supports layouts `both` (default `<bin>` with Selects string-out + per-clip sequences), `stringOut`, and `perClip`.
   - **Importing into Adobe Premiere Pro:** Open your project → **File → Import…** (`⌘I`) → choose `<slug>-selects.xml`. Premiere opens the bin with the **Selects** string-out sequence (1s gaps between clips) and individual per-clip sequences linked directly to your original media with clip markers intact.
   - **Importing into DaVinci Resolve:** Open your project → **File → Import → Timeline…** (`⇧⌘I`) → choose `<slug>-selects.xml` (or **File → Import → XML…**). Ensure *"Automatically import source clips into media pool"* is checked so Resolve links the original source streams in place with V1 + A1/A2 synced and markers preserved.

---

## 3. Available Catch Studio MCP Tools (36 Tools)

### Recording & Status (Capture tools require `CATCH_CAPTURE_KEY`)
- `status` — Get Studio state and any recording error.
- `load_script` — Load teleprompter script and separate edit notes (does not start recording).
- `screenshot` — Capture current display and return saved path.
- `start` / `pause` / `resume` / `stop` — Control Studio recording and return finalized take path.

### Round-Trip Orchestration
- `list_takes` — List Catch video takes with multi-stream paths, handoff info, project state, and edited versions.
- `selected_take` — Return the explicitly selected finished take, multi-stream paths, timing/geometry, script, edit notes, and edit project state.
- `init_edit_project` — Create or load a versioned `<TakeName>.catch-edit/` HyperFrames + `editor.py` sidecar project.
- `import_edited_take` — Register a rendered MP4 + QA summary + review URL into Catch History and `.handoff.json` as a non-destructive version.
- `open_review` — Open Review Take in Catch, launch a local Review Canvas via `serve-review.py`, or prepare a `here.now` review bundle directory.

### Tella-Style Granular Declarative Editing
- `transcribe_take` — Generate word-level source timestamps via Whisper/HyperFrames (or Catch captions sidecar) and remap through the active EDL.
- `cut_by_transcript` — Cut source time ranges, phrases, or word indices via cumulative EDL and remap transcript + events.
- `tighten_pauses` — Detect and remove long silences and optional filler words with frame-quantized onset protection.
- `set_layout_and_framing` — Configure background, padding, corner radius, shadow, aspect ratio, and timed `screen_with_pip` / `screen_only` / `camera_only` / `split_horizontal` / `split_vertical` switches.
- `add_zoom` — Add timed normalized region zoom keyframes (`x`, `y`, `scale`, `ease_in`, `ease_out`).
- `add_callout` — Add timed callout overlays with stable IDs to composition and storyboard.
- `set_captions` — Configure word-synced karaoke or styled captions (`karaoke`, `clean_bottom`, `bold_pop`, `minimal`).
- `add_motion_graphics` — Add HyperFrames motion-graphics scenes or full-frame takeovers with stable IDs.
- `render_take` — Deterministically render the composition via `hyperframes render` to a new immutable versioned MP4 (`renders/vN.mp4`).
- `qa_take` — Run `tools/video-qa --lane hyperframes` against a rendered MP4, returning structured verdict, issues, and report/evidence paths.

### External Media Import, Brand Kits & 9:16 Podcast-to-Clips
- `import_media` — Non-destructively register a local video/audio episode in place (`.handoff.json` v2 + `HistoryStore` + optional `.srt`/`.vtt`/`.txt`/Whisper `.json` transcript and optional `.txt`/`.md` `brief_path`).
- `import_brand_folder` — Offline-scan a local folder of logos, custom fonts (`.ttf`/`.otf`/`.woff2`), PDF/text brand guides, intro/outro stings, music beds, and SFX to auto-build a Brand Kit + one-page HTML preview.
- `list_brand_kits` — List saved local Brand Kit JSON files.
- `save_brand_kit` — Create/update a Brand Kit JSON (palette, typography, captions, crop mode, safe zones, local assets, `dated_rules` / `append_rule`) and generate its one-page HTML specimen preview.
- `score_episode_moments` — Score a transcribed episode offline into ranked, non-overlapping, waveform-snapped clip candidates (`clips-plan.json`); enforces the Cut Brief soft gate (`missing_cut_brief` with open questions) unless `skip_brief: true` is passed.
- `update_clip_plan` — Approve, reject, reorder, assign a Brand Kit, or adjust clip bounds, hooks, crop modes (`zoom_to_speaker` / `blur_pad` / `center_fill`), and aspect ratios (logging every decision to `project-memory.json`).
- `render_clip_batch` — Render approved clips locally with Brand Kit + waveform-snapped cuts + `tools/video-qa` + per-card evidence stills (enforcing the "No Brand, No Edit" safeguard).
- `export_clip_deliverables` — Export QA-passed MP4s, `.srt`/`.vtt` captions, `premiere-edit-list.{md,csv}` (`HH:MM:SS:FF` timecodes), `<slug>-selects.xml` (FCP7 XMEML), `revision-ledger.json`, and QA stills.

### Project Memory, Cut Brief, Transcript Search & Premiere/Resolve XMEML
- `get_project_memory` — Return `project-memory.json` (brief, notes, stored `http(s)` reference links, saved Cut Brief, and clip decision log).
- `add_project_note` — Set/update the project brief, append a note (`user` | `agent` | `import`), and/or store an `http(s)` reference link (stored only, never fetched).
- `get_cut_brief_questions` — Deterministically return up to 5 open Cut Brief questions (empty once answered) with data-derived defaults from memory, Brand Kit, and transcript n-grams.
- `save_cut_brief` — Validate and persist a Cut Brief (`platform`, `target_clip_count`, `min_duration`, `max_duration`, `tone`, `must_include`, `exclude`, `call_to_action`) and return its deterministic SHA-256 `hash`.
- `search_transcript` — Search `transcript.source.json` and return up to 50 word-timed hits (`start`, `end`, `text`, `context_before`, `context_after`).
- `export_timeline_xml` — Export approved clips from `clips-plan.json` directly as Premiere Pro / DaVinci Resolve FCP7 XMEML v4 (`both` | `stringOut` | `perClip`), referencing source files in place with no render required.

---

## 4. Vendored Agent Skills (`Tools/video-editor-agent/.claude/skills/`)

The scrubbed editing toolkit includes 21 reusable workflow skills ready for Claude Code, Codex, and MCP agents:

| Category | Skills |
| --- | --- |
| Core Pipeline & Editing | `video-edit-pipeline`, `edl-tighten`, `branded-ad-edit`, `reel-recut`, `reel-style-clone`, `pre-shoot-edit`, `recap-video`, `naming-convention` |
| Hooks, Overlays & B-Roll | `hook-splitter`, `hook-variations`, `edits-hook-overlay`, `talking-head-image-overlays`, `broll-capture`, `arcads-broll`, `arcads-video-edit`, `openart-broll` |
| Audio & Sound Design | `sound-design`, `ai-audio-sound-design` |
| Verification, Review & Export | `video-qa`, `video-review-canvas`, `capcut-export` |

---

## 5. Verification Ladder Report

### Verified Locally (Automated + Live End-to-End on This Mac)

| Gate | Command | Result |
| --- | --- | --- |
| Swift Unit, Multi-Stream, MCP, Brand Kit & Podcast Clips Tests | `swift test` | **PASS** — 94 executed, 0 failures (3 opt-in skips: external fixture + 2 live smoke tests) |
| Release Binary Build | `swift build -c release` | **PASS** — clean production build (`35.76s`) |
| Packaged App Bundle | `bash scripts/build-app.sh` | **PASS** — built & codesigned `build/Catch.app` |
| Toolkit Offline Suites + Video QA Typecheck/Tests | `bash Tools/video-editor-agent/scripts/test.sh` | **PASS** — all offline Python, JS, TypeScript `tsc --noEmit`, and `video-qa` suites passed (0 failures) |
| Diff & Hygiene Checks | `git diff --cached --check` and `bash Tools/video-editor-agent/scripts/scrub-check.sh --staged` | **PASS** — zero whitespace errors, zero leaked paths/secrets |
| Real Single-Take Render + QA + Import Smoke Test | `CATCH_LIVE_HYPERFRAMES_SMOKE=1 swift test --filter HyperFramesLiveSmokeTests` | **PASS** (`11.27s`) — full real pipeline verified |
| Real 45s 9:16 Podcast-to-Clips Batch Smoke Test | `CATCH_LIVE_PODCAST_CLIPS_SMOKE=1 swift test --filter PodcastClipsLiveSmokeTests` | **PASS** (`59.97s`) — real 45s 16:9 episode -> `import_media` -> Brand Kit -> 2 scored clips -> real `1080x1920` `zoom_to_speaker` (`6.1 MB`) & `blur_pad` (`6.9 MB`) HyperFrames renders -> `ffprobe` (`1080x1920`, `h264`, `aac`) -> `tools/video-qa` Layer 1+2 (`PASS_WITH_WARNINGS`) + 3 PNG stills/clip -> deliverables bundle (MP4 + SRT + VTT + Premiere CSV/MD + ledger) -> `raw_episode_unchanged=true` |

#### Live End-to-End Smoke Test Telemetry (`HyperFramesLiveSmokeTests`)
- **Synthetic multi-stream Catch Studio take:** 5.000s (`screen.mp4` 1280x720@30fps + `camera.mp4` 640x360@30fps + `mic.wav` 48kHz stereo with a 1.4s mid-clip silence gap + `composite.mp4` + `.catch-captions.json` + `.handoff.json` v2).
- **Pipeline executed (zero mocks):** `init_edit_project` -> `transcribe_take` (8 words) -> `tighten_pauses` (2 cuts, `1.500s` removed, EDL `output_duration = 3.500s`) -> `set_layout_and_framing` (16:9 gradient frame, `screen_with_pip` -> `split_horizontal`) -> `add_callout` -> `set_captions` (karaoke) -> real `hyperframes render` (`v0.10.8`, `--quality draft`) -> real `ffprobe` -> real `tools/video-qa` -> evidence frame extraction -> `import_edited_take` into `HistoryStore` & `TakeReviewModel`.
- **`ffprobe` output on `renders/v1.mp4`:**
  - `duration`: `3.500s` (exact match to EDL `output_duration = 3.500s`)
  - `size`: `1,571,364` bytes
  - Video track: `h264`, `1920x1080`, `yuv420p`, `30/1` fps
  - Audio track: `aac`, `48000 Hz`, `2` channels
- **`tools/video-qa` report (`qa/v1/qa-report.md`):**
  - **Layer 1 (Technical / ffmpeg):** `pass` — 0 issues (no black frames, freeze frames, duration drift, audio clipping, or loudness off-target)
  - **Layer 2 (Transcript boundary):** `pass` — 0 issues (all cut seams verified against `qa-edl.json` and `qa-source-words.json`)
  - **Layer 3 (Semantic / Gemini):** `skipped` (`--skip-semantic`, no API key in offline smoke)
  - **Verdict:** `PASS_WITH_WARNINGS` (exit `1`, solely due to partial coverage with Layer 3 skipped; `0 critical · 0 high · 0 medium · 0 low`)
- **Evidence frames:** 4 PNG frames extracted (`frame-01.png` .. `frame-04.png`)
- **Non-destructive verification:** `raw_files_unchanged=true` (all 4 raw stream files byte-for-byte identical after render & import).

### Requires Live User Walkthrough (Not Verified Automatically)

1. **Real narrated Screen + Camera + Mic capture in Catch Studio:** Record a live multi-stream take with spoken speech, deliberate pauses, and retakes to confirm end-to-end A/V sync across physical hardware clocks and microphone gain.
2. **Visual & audio spot-check in Review Take:** Visually inspect the rendered MP4 in Catch's Review Take player (switching between **Raw Take** and **HyperFrames v1**) to judge caption typography, PiP/split framing aesthetics, and audio crossfade feel.
3. **Optional cloud QA & delivery integrations:**
   - Run `qa_take` with `GEMINI_API_KEY` (Layer 3 semantic review) and `TYPESAFE_API_KEY` (Layer 4 Jev frame/safe-zone/face checks).
   - Verify **Upload to Google Drive** with an edited `vN.mp4` target and optional `here.now` publishing from `open_review`.

---

## 6. Phase 2 Packaging & Distribution Roadmap (`Catch.app` for Other Macs)

Catch's editing engine is already decoupled behind the `VideoEditingRuntime` protocol, with `BundledAppVideoEditingRuntime` stubbed and unit-tested alongside `LocalMacVideoEditingRuntime`. Moving from Phase 1 (developer Mac with Homebrew) to a zero-setup distributable `Catch.app` requires no caller changes — only packaging the managed runtime layer:

### Option A — First-Run Managed Runtime Bootstrap (Recommended for App Size)
Keep `Catch.app` lean (~25 MB) and download pinned, SHA-256-verified runtime payloads on first use of **Edit with HyperFrames** into `~/Library/Application Support/Catch/Runtime/<version>/`:
1. **Runtime manifest (`runtime-manifest.json`):** Pinned universal/arm64 tarballs + checksums for:
   - Static `ffmpeg` + `ffprobe` (LGPL build or properly licensed distribution)
   - Standalone `node` v22 LTS binary + pre-bundled `hyperframes` & `tools/video-qa` packages (zero `npm install` at runtime)
   - `whisper-cli` + CoreML/Metal `ggml-base.en.bin` model (or Swift `SpeechAnalyzer` / Apple Speech fallback for macOS 26+)
   - Headless Chromium binary managed by Playwright/HyperFrames cache inside `~/Library/Application Support/Catch/Runtime/browsers/`
2. **Progress & Recovery UI:** Extend the existing Review Take **Runtime Status Banner** with a one-click **"Install Video Editing Runtime (~350 MB)"** button showing download/verify progress and falling back gracefully to `LocalMacVideoEditingRuntime` if the user prefers system binaries.

### Option B — Self-Contained Helpers Inside `Catch.app/Contents/Helpers/`
For enterprise/offline distribution (DMG/PKG without first-run downloads):
1. Embed signed binaries in `Catch.app/Contents/Helpers/` (`node`, `ffmpeg`, `ffprobe`, `whisper-cli`) and toolkit scripts in `Catch.app/Contents/Resources/video-editor-agent/`.
2. `BundledAppVideoEditingRuntime` already resolves `Contents/Helpers/` before falling back to system paths.

### macOS Signing, Hardened Runtime & Notarization Checklist
- Sign every bundled Mach-O binary (`node`, `ffmpeg`, `ffprobe`, `whisper-cli`, Chromium helper frameworks, `.node` native addons) inside-out with Developer ID Application + `--options runtime` before signing `Catch.app`.
- Include the required Node/V8/Chromium hardened-runtime entitlements (`com.apple.security.cs.allow-jit`, `com.apple.security.cs.allow-unsigned-executable-memory`, `com.apple.security.cs.disable-library-validation`) **only** on the helper executables (keeping the main `Catch.app` binary tightly sandboxed/entitled).
- Run `xcrun notarytool submit --wait` and `xcrun stapler staple Catch.app` in CI release builds.
- Verify license compliance for redistributed FFmpeg codecs (prefer macOS VideoToolbox `h264_videotoolbox` / LGPL FFmpeg build rather than GPL `libx264` when shipping binaries outside personal machines).
