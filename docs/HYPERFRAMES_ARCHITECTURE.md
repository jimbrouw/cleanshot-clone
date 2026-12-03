# Catch × HyperFrames AI Video-Editing Architecture

> **Status:** Active design specification for Milestones 1–3 (`feat/hyperframes-video-editing`)
>
> **Scope:** Local-first, Tella-inspired, non-destructive AI video-editing engine for **Catch**, powered by **HyperFrames** and the vendored toolkit in `Tools/video-editor-agent/`.

---

## 0. Architectural Invariants

1. **Non-destructive raw media:** Raw Catch Studio recordings (`.mp4`, `-screen.mp4`, `-camera.mp4`, `-mic.wav`, `-system-audio.wav`) are immutable after finalization. Every edit project, EDL, remapped transcript, HyperFrames composition, rendered MP4 version, QA report, and review bundle lives in a versioned sidecar project folder linked to the source take.
2. **One cumulative EDL against the original source:** Cuts are stored in source time in `edl.json` and remapped programmatically (`remap-transcript.py`). We never re-encode cuts-of-cuts or re-transcribe concatenated renders.
3. **Opt-in local security boundary:** The Unix-socket MCP bridge (`/tmp/catch-studio-<uid>/bridge.sock`, `0700` dir, `0600` socket, `getpeereid` UID check) stays **off on launch**. Capture-control actions require a per-session `CATCH_CAPTURE_KEY`. Non-destructive editing actions are permitted only while the user has enabled the local MCP bridge in Catch Settings and are constrained to known Catch takes.
4. **Local Mac first, distributable-ready:** All toolchain lookups flow through the `VideoEditingRuntime` protocol so Phase 1 discovers installed local Mac binaries (with Settings overrides) and Phase 2 can plug in `Catch.app`-bundled or managed runtimes without changing callers.
5. **Backwards compatibility:** Legacy single-file `.mp4` takes and early `.handoff.json` files remain playable in Review Take and readable by all MCP tools.

---

## 1. Multi-Stream Capture & `.handoff.json` v2 Schema

### 1.1 Capture Architecture (Catch Studio)

Catch Studio (`Sources/CatchCore/Recording/LoomVideoStudio.swift` + `CameraStudioRecorder.swift`) supports three capture topologies via `RecordingAreaMode` and `CameraRecordingMode`:

| Mode | Screen Stream | Camera Stream | Audio Stems | Playable Composite Preview |
|---|---|---|---|---|
| **Loom Bubble** (`.fullscreen`/`.area` + `.floatingBubble`) | `<base>.mp4` (bubble composited live) | Baked into screen | Optional `<base>-mic.wav`, `<base>-system-audio.wav` | `<base>.mp4` (same as primary) |
| **Multi-Stream / Tella ISO** (`.fullscreen`/`.area` + `.separateFullResFile`) | `<base>-screen.mp4` (clean screen; camera bubble excluded via `SCContentFilter`) | `<base>-camera.mp4` (full-res HEVC/H.264 ISO, synced mic AAC) | `<base>-mic.wav` (48 kHz 24-bit PCM) + optional `<base>-system-audio.wav` | `<base>-composite.mp4` (generated non-destructively from synchronized screen + camera using recorded bubble geometry; optional fallback to `<base>-screen.mp4`) |
| **Camera Podcast** (`.cameraOnly`) | None | `<base>-camera.mp4` (full-res HEVC + mic AAC) | Optional `<base>-mic.wav` | `<base>-camera.mp4` (same as primary) |

#### Synchronization Contract
- `DualTrackSyncBarrier` holds initial screen and camera buffers until both streams arrive, computing `sharedStartPTS = max(screenPTS, cameraPTS)` on `CMClockGetHostTimeClock()`.
- `StreamClockNormalizer` maps `AVCaptureSession` / input-port clocks onto the host clock and guards against frame-0 epoch jumps.
- Pause/resume accumulates `removedPauseDuration` and subtracts it identically from screen, camera, mic, and system-audio streams so all tracks remain locked across pauses.
- Multi-stream recordings automatically capture timing diagnostics (`sharedStartPTSSeconds`, `removedPauseSeconds`, per-stream start offsets) and camera/display geometry (display pixel dimensions, backing scale, capture rect, camera native resolution, aspect ratio preference, bubble normalized position & shape, mirror state) into `.handoff.json` v2.
- When `separateFullResFile` captures both screen and camera, a non-destructive `TakeCompositePreviewBuilder` can compose `<base>-composite.mp4` (clean screen + PiP camera bubble) using `AVMutableComposition` / `AVMutableVideoComposition` so Review Take has an immediate Tella-style composite preview alongside clean `Screen` and `Camera (Full-Res)` track views — while keeping `<base>-screen.mp4` and `<base>-camera.mp4` completely clean for HyperFrames layout switching (full screen, split screen, camera-only, rounded PiP, animated transitions).

### 1.2 `.handoff.json` v2 Schema

Stored next to the primary recording as `<primary-stem>.handoff.json`.

All top-level fields from early v2 (`version`, `mp4`, `script`, `edit_notes`, `media`, `screen_mp4`, `camera_mp4`, `camera_resolution`, `mic_wav`, `system_audio_wav`) remain at the root for backwards compatibility. Rich v2 fields are additive and optional on decode:

```json
{
  "version": 2,
  "schema": "catch.take.handoff.v2",
  "take_id": "8F3C9A10-1234-4B56-9ABC-112233445566",
  "recorded_at": "2026-12-03T10:30:00Z",
  "mp4": "Catch 2026-12-03 at 10.30.00-A1B2C3-screen.mp4",
  "composite_mp4": "Catch 2026-12-03 at 10.30.00-A1B2C3-composite.mp4",
  "screen_mp4": "Catch 2026-12-03 at 10.30.00-A1B2C3-screen.mp4",
  "camera_mp4": "Catch 2026-12-03 at 10.30.00-A1B2C3-camera.mp4",
  "camera_resolution": "3840×2160",
  "mic_wav": "Catch 2026-12-03 at 10.30.00-A1B2C3-mic.wav",
  "system_audio_wav": "Catch 2026-12-03 at 10.30.00-A1B2C3-system-audio.wav",
  "script": "Hey everyone — here is a quick walkthrough...",
  "edit_notes": "Tighten pauses and switch to full-cam on the intro.",
  "capture_mode": "fullscreen",
  "camera_mode": "separateFullResFile",
  "media": {
    "bytes": 18432910,
    "modified": 786450600.0,
    "inode": 91827364,
    "device": 16777234
  },
  "streams": {
    "screen": {
      "file": "Catch 2026-12-03 at 10.30.00-A1B2C3-screen.mp4",
      "role": "screen",
      "media_type": "video",
      "codec": "h264",
      "width": 2560,
      "height": 1440,
      "fps": 60.0,
      "duration_seconds": 42.5,
      "start_offset_seconds": 0.0,
      "media": { "bytes": 18432910, "modified": 786450600.0, "inode": 91827364, "device": 16777234 }
    },
    "camera": {
      "file": "Catch 2026-12-03 at 10.30.00-A1B2C3-camera.mp4",
      "role": "camera",
      "media_type": "video",
      "codec": "hevc",
      "width": 3840,
      "height": 2160,
      "fps": 30.0,
      "duration_seconds": 42.5,
      "start_offset_seconds": 0.0,
      "media": { "bytes": 32109440, "modified": 786450600.0, "inode": 91827365, "device": 16777234 }
    },
    "mic": {
      "file": "Catch 2026-12-03 at 10.30.00-A1B2C3-mic.wav",
      "role": "mic",
      "media_type": "audio",
      "codec": "lpcm",
      "sample_rate": 48000,
      "channels": 1,
      "duration_seconds": 42.5,
      "start_offset_seconds": 0.0,
      "media": { "bytes": 6120044, "modified": 786450600.0, "inode": 91827366, "device": 16777234 }
    },
    "system_audio": {
      "file": "Catch 2026-12-03 at 10.30.00-A1B2C3-system-audio.wav",
      "role": "system_audio",
      "media_type": "audio",
      "codec": "lpcm",
      "sample_rate": 48000,
      "channels": 2,
      "duration_seconds": 42.5,
      "start_offset_seconds": 0.0,
      "media": { "bytes": 12240044, "modified": 786450600.0, "inode": 91827367, "device": 16777234 }
    },
    "composite": {
      "file": "Catch 2026-12-03 at 10.30.00-A1B2C3-composite.mp4",
      "role": "composite",
      "media_type": "video",
      "codec": "h264",
      "width": 2560,
      "height": 1440,
      "fps": 30.0,
      "duration_seconds": 42.5,
      "start_offset_seconds": 0.0
    }
  },
  "timing": {
    "clock_domain": "CMClockGetHostTimeClock",
    "shared_start_pts_seconds": 14231.482,
    "duration_seconds": 42.5,
    "removed_pause_seconds": 3.2,
    "stream_offsets_seconds": {
      "screen": 0.0,
      "camera": 0.0,
      "mic": 0.0,
      "system_audio": 0.0
    }
  },
  "geometry": {
    "display_width": 2560,
    "display_height": 1440,
    "backing_scale_factor": 2.0,
    "capture_rect": { "x": 0, "y": 0, "width": 1280, "height": 720 },
    "camera_width": 3840,
    "camera_height": 2160,
    "camera_aspect_ratio": "widescreen16x9",
    "camera_bubble_shape": "circle",
    "camera_bubble_normalized_rect": { "x": 0.025, "y": 0.72, "width": 0.16, "height": 0.24 },
    "camera_mirrored_in_preview": true
  },
  "captions": {
    "catch_captions_json": "Catch 2026-12-03 at 10.30.00-A1B2C3-screen.catch-captions.json",
    "srt": null,
    "word_transcript_json": null,
    "cue_count": 14
  },
  "edit_project": {
    "project_dir": "Catch 2026-12-03 at 10.30.00-A1B2C3.catch-edit",
    "current_version": "v1",
    "versions": [
      {
        "version": "v1",
        "mp4": "renders/v1.mp4",
        "qa_verdict": "PASS",
        "qa_report": "qa/v1/qa-report.json",
        "review_url": "http://127.0.0.1:8765/",
        "imported_at": "2026-12-03T10:38:00Z"
      }
    ]
  }
}
```

#### Backwards Compatibility Rules
- Single-file takes without `.handoff.json` continue to open in Review Take via `TakeReviewWindowController.discoverBundle(for:)`.
- Legacy `.handoff.json` files containing only the original 6–10 keys (`version`, `mp4`, `script`, `edit_notes`, `media`, optional stream filenames) decode cleanly into `TakeHandoff` with nil optional rich metadata.
- `LocalStudioBridge.selectTake(_:)` verifies `mediaStamp(for:)` against `handoff.media` for the primary MP4 to ensure raw media has not been mutated.

---

## 2. Versioned HyperFrames Project Sidecar Layout

Each edited take owns a dedicated sidecar directory `<take-root>/<take-base-name>.catch-edit/` placed alongside the raw take without altering any source file.

```text
<Recordings>/<base>/
├── <base>-screen.mp4                  # IMMUTABLE raw screen recording
├── <base>-camera.mp4                  # IMMUTABLE raw camera ISO recording
├── <base>-mic.wav                     # IMMUTABLE raw 48 kHz 24-bit mic stem
├── <base>-system-audio.wav            # IMMUTABLE raw system audio stem
├── <base>-composite.mp4               # Optional playable composite preview
├── <base>-screen.catch-captions.json  # Catch Review Take captions sidecar
├── <base>-screen.handoff.json         # TakeHandoff v2 metadata
└── <base>.catch-edit/                 # Versioned non-destructive edit project
    ├── project.json                   # Tools/video-editor-agent/tools/editor/editor.py durable state
    ├── catch-edit-state.json          # Catch declarative Tella-style edit graph (layouts, zooms, callouts, captions, MG)
    ├── edl.json                       # Cumulative source-time cuts & keep windows (edl-tighten + video-qa compatible)
    ├── transcript.source.json         # Word-level source-time transcript (immutable once generated)
    ├── transcript.output.json         # Word-level output-time transcript remapped via remap-transcript.py
    ├── composition/
    │   ├── index.html                 # Generated HyperFrames HTML composition
    │   ├── composition.json           # HyperFrames composition config (fps, dimensions, duration, tracks)
    │   ├── manifest.json              # Placement manifest for tools/video-qa (--lane hyperframes)
    │   └── storyboard.json            # Planned scene/callout/MG schedule for qa:storyboard
    ├── renders/
    │   ├── v1.mp4                     # Immutable render version 1
    │   └── v2.mp4                     # Immutable render version 2 (never overwrites v1)
    ├── qa/
    │   ├── v1/
    │   │   ├── qa-report.json         # 4-layer video-qa structured report
    │   │   ├── qa-report.md           # Human-readable QA summary
    │   │   └── inspect/               # Optional Layer-4 inspection packets
    │   └── v2/
    └── review/
        ├── index.html                 # Local review canvas HTML (served via serve-review.py)
        └── review-manifest.json       # Version list, QA badges, and timeline notes
```

### Non-Destructive History Linkage
- When `import_edited_take` imports a rendered version (e.g., `renders/v1.mp4`):
  - The raw source `CaptureHistoryItem` in `HistoryStore` (`history.sqlite`) is **never overwritten or deleted**.
  - A new `edited_versions` table in `history.sqlite` (with idempotent migration) links `(id, source_take_path, version, rendered_mp4_path, project_dir, qa_verdict, qa_report_path, review_url, created_at)` AND optionally adds a versioned `CaptureHistoryItem` entry with `projectPath` pointing to `<base>.catch-edit` so Catch History and Review Take can switch between Original and Edited v1/v2/… seamlessly.

---

## 3. Extended Catch MCP Tool Contracts

### 3.1 Transport & Security Boundary

- **Adapter:** `scripts/catch-studio-mcp.py` (JSON-RPC 2.0 over stdio) talking to Catch's `LocalStudioBridge` (`Sources/CatchCore/API/LocalStudioBridge.swift`) over `/tmp/catch-studio-<uid>/bridge.sock`.
- **Opt-in toggle:** Bridge is **off by default on launch**. When disabled, the socket does not exist and every MCP call returns an explicit disabled/unavailable error (`isError: true`).
- **Two-tier authorization:**
  1. **Capture-Key-Gated Tools (`CATCH_CAPTURE_KEY` required in both adapter and Swift bridge):**
     - `load_script`, `screenshot`, `start`, `pause`, `resume`, `stop`, `status`
     - Unchanged from existing Catch security model. Without `CATCH_CAPTURE_KEY`, these tools are omitted from `tools/list` and rejected by the Swift socket handler.
  2. **Non-Destructive Editing & Inspection Tools (available whenever local MCP access is enabled; never start capture or mutate raw takes):**
     - **Orchestration:** `list_takes`, `selected_take`, `init_edit_project`, `import_edited_take`, `open_review`
     - **Declarative Editing:** `transcribe_take`, `cut_by_transcript`, `tighten_pauses`, `set_layout_and_framing`, `add_zoom`, `add_callout`, `set_captions`, `add_motion_graphics`, `render_take`, `qa_take`
- **Path confinement:** All editing tools resolve takes against the selected take, registered `HistoryStore` takes, or validated take paths inside allowed Catch recording directories; path traversal (`..`) and attempts to write over raw source files are rejected.

### 3.2 Tool Contract Reference

#### Round-Trip Orchestration Tools
| Tool | Inputs | Output / Behavior |
|---|---|---|
| `list_takes` | `limit?: int` (default 20), `include_versions?: bool` (default true) | Returns known Catch video takes (selected take + History video takes) with `take_id`, `mp4_path`, multi-stream paths (`screen_mp4_path`, `camera_mp4_path`, `composite_mp4_path`, `mic_wav_path`, `system_audio_wav_path`), `handoff_path`, `project_dir`, and imported edited versions. |
| `selected_take` | `{}` | Upgraded response for the explicitly selected take: preserves `mp4_path`, `handoff_path`, `script`, `edit_notes`, stream paths, and adds `take_id`, `composite_mp4_path`, `timing`, `geometry`, `captions`, `project_dir`, `project_state`, and `versions`. |
| `init_edit_project` | `take_path?: string` (defaults to selected take), `lane?: string` (default `"hyperframes"`), `fps?: number` (default 30), `width?: int`, `height?: int`, `name?: string` | Creates `<base>.catch-edit/` sidecar, initializes `editor.py` `project.json` (falling back cleanly to equivalent schema if needed), creates `catch-edit-state.json`, initial `edl.json`, and `composition/index.html` + `composition.json`. Idempotent if project already exists (returns existing project state). |
| `import_edited_take` | `take_path?: string`, `rendered_mp4_path: string`, `version?: string`, `qa_verdict?: string`, `qa_report_path?: string`, `review_url?: string`, `notes?: string` | Verifies `rendered_mp4_path` exists and is distinct from raw source files, registers it in `HistoryStore` (`edited_versions` + linked history record), updates `catch-edit-state.json` and `.handoff.json` v2 `edit_project.versions`, and returns the version receipt. Never overwrites raw recordings. |
| `open_review` | `take_path?: string`, `mode?: "review_take" \| "local_canvas" \| "here_now"` (default `"review_take"`), `version?: string`, `port?: int` | Opens Catch's Review Take window for the take/version, generates and serves the local review canvas via `Tools/video-editor-agent/scripts/serve-review.py` on `127.0.0.1`, or returns the `here.now` review handoff command/URL. |

#### Tella-Style Granular Declarative Editing Tools
All declarative tools accept `take_path?: string` (defaults to selected take) or `project_dir?: string`, mutate only the take's `.catch-edit/` sidecar, regenerate `composition/index.html`, `composition/manifest.json`, and `composition/storyboard.json`, and return structured JSON state.

| Tool | Inputs | Behavior |
|---|---|---|
| `transcribe_take` | `take_path?`, `project_dir?`, `engine?: "auto" \| "hyperframes" \| "whisper" \| "captions_sidecar"`, `language?: string`, `force?: bool` | Produces word-level `transcript.source.json` using `npx hyperframes transcribe`, local `whisper-cli`, or existing Catch captions sidecar as deterministic fallback; maps through existing `edl.json` to `transcript.output.json`. |
| `cut_by_transcript` | `take_path?`, `project_dir?`, `remove_ranges?: [{start, end, reason?}]`, `remove_phrases?: [string]`, `remove_word_indices?: [int]`, `fps?: number` | Appends source-time cuts to cumulative `edl.json`, merges overlapping/adjacent ranges, computes keep windows, remaps `transcript.source.json` → `transcript.output.json` via `edl-tighten/scripts/remap-transcript.py`, and remaps declarative zooms/callouts/layouts/MG times. |
| `tighten_pauses` | `take_path?`, `project_dir?`, `max_pause_seconds?: number` (default 0.35), `keep_pause_seconds?: number` (default 0.14), `noise_db?: number` (default -38), `remove_fillers?: bool`, `filler_words?: [string]`, `fps?: number` | Detects long silences (ffmpeg `silencedetect` + word-gap analysis) and optional filler words (`um`, `uh`, `like`, `you know`), quantizes cut edges to the fps grid protecting speech onsets, updates cumulative `edl.json`, and runs `remap-transcript.py`. |
| `set_layout_and_framing` | `take_path?`, `project_dir?`, `background?: {type, value, gradient?}`, `padding?: number`, `corner_radius?: number`, `shadow?: bool`, `aspect_ratio?: "16:9" \| "9:16" \| "1:1" \| "4:5"`, `default_layout?: "screen_with_pip" \| "screen_only" \| "camera_only" \| "split_horizontal" \| "split_vertical"`, `segments?: [{start, end, layout, camera_position?, camera_scale?, screen_scale?, transition?}]` | Updates Tella-style canvas framing and timed layout switches in `catch-edit-state.json` referencing the separate `screen` and `camera` streams, then regenerates `composition/index.html` and `composition/manifest.json`. |
| `add_zoom` | `take_path?`, `project_dir?`, `start: number`, `end: number`, `target_x: number` (0..1), `target_y: number` (0..1), `scale: number` (1.05..4.0), `easing?: string`, `id?: string` | Adds a timed region zoom keyframe event to `catch-edit-state.json` and regenerates the HyperFrames composition + placement manifest. |
| `add_callout` | `take_path?`, `project_dir?`, `start: number`, `end: number`, `text: string`, `style?: "pill" \| "card" \| "arrow" \| "highlight" \| "lower_third"`, `x?: number`, `y?: number`, `accent_color?: string`, `id?: string` | Adds a timed callout overlay with stable ID to `catch-edit-state.json`, `composition/index.html`, `manifest.json`, and `storyboard.json`. |
| `set_captions` | `take_path?`, `project_dir?`, `enabled: bool`, `style?: "karaoke" \| "clean_bottom" \| "bold_pop" \| "minimal"`, `position?: "bottom" \| "center" \| "top"`, `font_family?: string`, `font_size?: number`, `highlight_color?: string`, `max_words_per_line?: int` | Configures word-synced karaoke/styled captions driven by `transcript.output.json` in the HyperFrames composition and records caption events in `manifest.json`. |
| `add_motion_graphics` | `take_path?`, `project_dir?`, `start: number`, `end: number`, `template: "title_card" \| "chapter_card" \| "stat_card" \| "cta_endcard" \| "custom_html"`, `title?: string`, `subtitle?: string`, `html?: string`, `takeover?: bool`, `id?: string` | Adds a HyperFrames motion-graphics scene or overlay takeover with stable ID to `catch-edit-state.json`, `composition/index.html`, `manifest.json`, and `storyboard.json`. |
| `render_take` | `take_path?`, `project_dir?`, `version?: string`, `quality?: "draft" \| "standard" \| "high"`, `dry_run?: bool` | Allocates the next immutable version (`v1`, `v2`, …), regenerates `composition/index.html`, runs `npx hyperframes render` (or local `hyperframes` binary) to `renders/<version>.mp4`, registers the render with `editor.py project render`, and returns output path + duration + hash. |
| `qa_take` | `take_path?`, `project_dir?`, `version?: string`, `video_path?: string`, `skip_semantic?: bool` (default true for offline speed unless configured), `skip_frames?: bool`, `require_layers?: [string]` | Runs `Tools/video-editor-agent/tools/video-qa` (`qa:video --lane hyperframes --video ... --edl ... --words ... --placement ... --json`) against the rendered MP4, writes `qa/<version>/qa-report.{json,md}`, and returns structured `verdict` (`PASS` / `PASS_WITH_WARNINGS` / `FAIL`), layer statuses, issues, and evidence paths. |

---

## 4. `VideoEditingRuntime` Abstraction (Phase 1 & Phase 2)

Location: `Sources/CatchCore/Editing/VideoEditingRuntime.swift`

### 4.1 Protocol & Data Model

```swift
public protocol VideoEditingRuntime: Sendable {
    var runtimeKind: VideoEditingRuntimeKind { get }
    func diagnose() -> VideoEditingDoctorReport
    func resolveExecutable(for tool: VideoEditingToolID) -> ResolvedRuntimeTool
    func subprocessEnvironment() -> [String: String]
}
```

- **Tools checked (`VideoEditingToolID`):**
  1. `node` — Node.js >= 20 (required for HyperFrames + `video-qa`)
  2. `npx` — `npx` CLI (required for `npx hyperframes` fallback)
  3. `hyperframes` — local `Tools/video-editor-agent/tools/hyperframes/node_modules/.bin/hyperframes`, global `hyperframes`, or `npx hyperframes`
  4. `ffmpeg` — FFmpeg binary (required for silence detection, cutting, QA L1)
  5. `ffprobe` — FFprobe binary (required for stream probing & QA L1)
  6. `python3` — Python 3.10+ (required for `editor.py`, `remap-transcript.py`, `serve-review.py`)
  7. `whisper` — `whisper-cli` / `whisper` / `npx hyperframes transcribe` (recommended for local word-level transcription)
  8. `videoQA` — `Tools/video-editor-agent/tools/video-qa` package + `node_modules` readiness
  9. `toolkit` — vendored `Tools/video-editor-agent/` root (`tools/editor/editor.py`, `scripts/serve-review.py`, `.claude/skills/edl-tighten/scripts/remap-transcript.py`)

### 4.2 Phase 1: Local Mac Runtime (`LocalMacVideoEditingRuntime`)
- Resolution priority per tool:
  1. Explicit Settings override (`SettingsStore.editingToolOverrides[tool.rawValue]`)
  2. Environment variable override (`FFMPEG_PATH`, `FFPROBE_PATH`, `WHISPER_CLI`, `CATCH_VIDEO_TOOLKIT_ROOT`, etc.)
  3. Vendored toolkit path (`Tools/video-editor-agent/...` relative to bundle/repo/configured root)
  4. Homebrew & standard macOS paths (`/opt/homebrew/bin`, `/usr/local/bin`, `/opt/homebrew/opt/python@*/bin`, `~/.volta/bin`, `~/.nvm/versions/node/*/bin`)
  5. Process `PATH`
- Version validation: parses `node -v` (requires major >= 20), `python3 --version` (requires >= 3.10, preferring Homebrew Python over macOS 3.9 system Python), `ffmpeg -version`, `ffprobe -version`, `whisper-cli --help` / `--version`.
- Never downloads packages or executes network calls during `diagnose()`.

### 4.3 Phase 2: Distributable `Catch.app` Readiness (`BundledAppVideoEditingRuntime`)
- `VideoEditingDoctorReport` includes structured `missingDependencies: [RuntimeRemediationItem]` with machine-readable `toolID`, `severity`, `reason`, `canAutoProvision`, `suggestedInstallCommand`, and `settingsOverrideKey`.
- A future distributable `Catch.app` (`scripts/build-app.sh`) can bundle signed helper binaries under `Catch.app/Contents/Helpers/` or download managed runtimes into `~/Library/Application Support/Catch/Runtime/` and supply a `BundledAppVideoEditingRuntime` conforming to `VideoEditingRuntime`.
- Because `LocalStudioBridge`, `CatchEditProjectService`, Settings UI, and Review Take depend only on `VideoEditingRuntime`, no caller needs to change between Phase 1 and Phase 2.

---

## 5. Milestone Execution Map

- **Milestone 1:** Scrubbed vendor copy into `Tools/video-editor-agent/`, `.gitignore` hardening, `VideoEditingRuntime` + `LocalMacVideoEditingRuntime` + `SettingsStore` path overrides + unit tests.
- **Milestone 2:** Multi-stream capture synchronization metadata, non-destructive `TakeCompositePreviewBuilder`, upgraded `TakeHandoff` v2 with streams/timing/geometry/captions/edit_project (100% backwards-compatible), and unit/fixture tests.
- **Milestone 3:** `CatchEditProjectStore` & `CatchEditEngine` (declarative sidecar project + HyperFrames composition generator + `edl-tighten` / `editor.py` / `video-qa` / `serve-review.py` integration), `HistoryStore` non-destructive `edited_versions` linkage, extended `LocalStudioBridge` + `scripts/catch-studio-mcp.py` for all 15 new/upgraded tools, and full contract tests.
