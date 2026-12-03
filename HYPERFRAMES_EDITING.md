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
- Without `CATCH_CAPTURE_KEY`, the MCP server exposes **read, status, and non-destructive editing tools** (`status`, `list_takes`, `selected_take`, `init_edit_project`, `transcribe_take`, `cut_by_transcript`, `tighten_pauses`, `set_layout_and_framing`, `add_zoom`, `add_callout`, `set_captions`, `add_motion_graphics`, `render_take`, `qa_take`, `import_edited_take`, `open_review`).
- To additionally expose live capture controls (`load_script`, `screenshot`, `start`, `pause`, `resume`, `stop`), pass the key shown in Catch Settings via the `CATCH_CAPTURE_KEY` environment variable in your MCP client config.

---

## 2. In-App "Edit with HyperFrames" Workflow (Review Take)

Open any recorded take in **Catch Review Take** to use the native editing panel:

- **Runtime Status Banner:** Displays live `VideoEditingRuntime` readiness (Node, HyperFrames, FFmpeg, Whisper, `tools/video-qa`) with expandable per-tool diagnostics and a **Settings** link for path overrides.
- **Quick Deterministic Presets (no LLM required):**
  - **Tighten Silences** — Runs `silencedetect` + `edl-tighten` (`tighten_pauses`), trims dead air via single-pass FFmpeg into `composition/media/`, remaps word timings, renders a new version, and runs QA.
  - **Polish Screen Demo** — Applies Tella-style gradient backdrop, rounded corners, drop shadow, padding, and automatic multi-stream `screen_with_pip` / layout framing, then renders + runs QA.
  - **Burn Karaoke Captions** — Generates or loads word-level timestamps (Catch captions sidecar or Whisper), enables word-highlighted karaoke captions in the HyperFrames composition, renders, and runs QA.
  - **Run QA Check** — Executes `tools/video-qa` on the active version and updates its QA badge and report link.
- **Agent Edit Flow:**
  - Pre-fills custom instructions from the take's `.handoff.json` `edit_notes`.
  - Initializes the `.catch-edit/` sidecar, saves `agent-instructions.md`, and invokes the configured local agent/CLI or hands off cleanly to MCP with live progress, collapsible logs, and **Cancel** support.
  - Auto-registers and selects the newly rendered version on completion; on failure or cancellation, the raw take remains intact and playable.
- **Version Switcher, QA Badges & Delivery:**
  - Switch instantly between **Raw Take** and rendered versions (`v1`, `v2`, ...) directly in the Review Take player.
  - View `PASS` / `PASS_WITH_WARNINGS` / `FAIL` badges and open the generated `qa-report.md` or launch the local Review Canvas (`serve-review.py` on `127.0.0.1`).
  - **Export Copy**, **Reveal in Finder**, and **Upload to Google Drive** explicitly display and honor the selected target (**Raw Take**, **HyperFrames vN**, or **Trimmed Copy**).

---

## 3. Available Catch Studio MCP Tools (22 Tools)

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
| Swift Unit, Multi-Stream, MCP & Review UI Tests | `swift test` | **PASS** — 79 executed, 0 failures (2 opt-in skips: external fixture + live smoke) |
| Release Binary Build | `swift build -c release` | **PASS** — clean production build (`31.41s`) |
| Packaged App Bundle | `bash scripts/build-app.sh` | **PASS** — built & codesigned `build/Catch.app` |
| Toolkit Offline Suites + Video QA Typecheck/Tests | `bash Tools/video-editor-agent/scripts/test.sh` | **PASS** — 106 executed, 104 passed, 2 opt-in skipped, 0 failures (`scripts/tests`: 17/18, `tools/editor/tests`: 26/26, skill JS tests: 14/14, `tools/video-qa` `tsc --noEmit` + tests: 47/48) |
| Diff & Hygiene Checks | `git diff --check` and `bash Tools/video-editor-agent/scripts/scrub-check.sh` | **PASS** — zero whitespace errors, zero leaked paths/secrets |
| Real End-to-End Render + QA + Import Smoke Test | `CATCH_LIVE_HYPERFRAMES_SMOKE=1 swift test --filter HyperFramesLiveSmokeTests` | **PASS** (`11.27s`) — full real pipeline verified (details below) |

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
