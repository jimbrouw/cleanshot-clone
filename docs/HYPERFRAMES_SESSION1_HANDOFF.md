# HyperFrames AI Video-Editing — Session 1 Handoff

**Branch:** `feat/hyperframes-video-editing` (branched from `main` at `a334239`)
**Status:** Milestones 1–3 complete, verified, and committed cleanly (`founder/` untouched).

---

## 1. Commits on `feat/hyperframes-video-editing`

1. `394e1e2` — **Milestone 1:** Scrubbed vendor copy into `Tools/video-editor-agent/`, `docs/HYPERFRAMES_ARCHITECTURE.md`, `.gitignore` hardening, `VideoEditingRuntime` protocol + `LocalMacVideoEditingRuntime` + `BundledAppVideoEditingRuntime` + Settings overrides & Doctor UI.
2. `227c8dd` — **Milestone 2:** Multi-stream composite preview (`TakeCompositePreviewBuilder`), upgraded `TakeHandoff` v2 schema & `TakeHandoffStore`, capture timing/geometry metadata in `ScreenRecordingStudio`, composite track switcher in `TakeReviewWindow`.
3. `d16a031` — **Milestone 3:** `HistoryStore` non-destructive `edited_versions` table, `CatchEditModels`, `CatchEditEngine`, `LocalStudioBridge+Editing`, extended `scripts/catch-studio-mcp.py` (all 15 new/upgraded tools), non-blocking `acceptLoop` fix, and full MCP contract tests.

---

## 2. Exact File Inventory & Swift APIs

### Architecture & Toolkit
- `docs/HYPERFRAMES_ARCHITECTURE.md` — Full architecture spec (multi-stream `.handoff.json` v2, `.catch-edit` sidecar layout, MCP contracts, Phase 1/2 `VideoEditingRuntime`).
- `Tools/video-editor-agent/` — Clean scrubbed copy of the video-editor-agent toolkit (no `.git`, `.env`, `MASTER_CONTEXT.md`, `footage/`, `outputs/`, `node_modules/`, `._*`, `.DS_Store`, `.qa-cache/`, or generated media fixtures).
- `.gitignore` — Ignores local `.env`, `MASTER_CONTEXT.md`, `node_modules/`, caches, generated test fixtures, and `.catch-edit/{renders,qa,_runs}/`.

### Milestone 1 — Runtime Doctor (`Sources/CatchCore/Editing/`)
- `Sources/CatchCore/Editing/VideoEditingRuntime.swift`
  - Protocol: `VideoEditingRuntime` (`runtimeKind`, `diagnose()`, `resolve(_:)`, `subprocessEnvironment()`)
  - Implementations: `LocalMacVideoEditingRuntime` (Phase 1 local Mac auto-discovery + `SettingsStore` overrides), `BundledAppVideoEditingRuntime` (Phase 2 `Catch.app/Contents/Helpers` & managed runtime adapter)
  - Models: `VideoEditingRuntimeKind`, `VideoEditingToolID`, `RuntimeToolRequirement`, `RuntimeToolStatus`, `RuntimeResolutionSource`, `RuntimeRemediationItem`, `RuntimeToolCheck`, `VideoEditingCapabilities`, `VideoEditingDoctorReport`, `ResolvedRuntimeTool`, `VideoEditingRuntimeOverrides`, `RuntimeVersionParser`
  - Testability: `RuntimeCommandProber` + `SystemRuntimeCommandProber`
- `Sources/CatchCore/Editing/VideoEditingRuntimeSettingsView.swift` — SwiftUI Runtime Doctor + binary override editor integrated into `SettingsWindowView.swift` (`recordingTab`).
- `Sources/CatchCore/Core/SettingsStore.swift` — Persisted `@Published public var videoEditingRuntimeOverrides: VideoEditingRuntimeOverrides`.

### Milestone 2 — Multi-Stream Capture & Rich Handoff (`Sources/CatchCore/Recording/`)
- `Sources/CatchCore/Recording/TakeHandoff.swift`
  - Models: `TakeHandoff` (v2, backwards-compatible with early v2 files), `TakeMediaStamp`, `TakeRectMetadata`, `TakeStreamDescriptor`, `TakeStreamsMetadata`, `TakeTimingMetadata`, `TakeGeometryMetadata`, `TakeCaptionsSidecarMetadata`, `TakeEditedVersionRecord`, `TakeEditProjectLink`, `TakeCaptureMetadata`
  - Store: `TakeHandoffStore` (`handoffURL(for:)`, `buildHandoff(for:bundle:script:editNotes:captureMetadata:)`, `write(_:for:)`, `read(for:verifyMediaStamp:)`, `discoverCaptionsSidecar(for:)`, `updateCaptionsSidecarIfPresent(for:cueCount:)`, `linkEditProject(for:projectDirName:versionRecord:)`)
- `Sources/CatchCore/Recording/TakeCompositePreviewBuilder.swift`
  - `TakeCompositePreviewBuilder.buildCompositePreview(screenURL:cameraURL:outputURL:configuration:)` — Non-destructive AVFoundation composite preview builder (`<base>-composite.mp4`) refusing to overwrite raw sources.
- `Sources/CatchCore/Recording/CameraStudioRecorder.swift` — Extended `RecordedTakeBundle` with `compositePreviewURL` and `captureMetadata`.
- `Sources/CatchCore/Recording/LoomVideoStudio.swift` — Extended `TakeOutputPlan` with `compositePreviewURL`; captures sync barrier `sharedStartPTS`, `removedPauseDuration`, display scale, and camera bubble normalized rect; generates composite preview on dual-track finalization.
- `Sources/CatchCore/Recording/TakeReviewWindow.swift` — Discovers `<base>-composite.mp4` and `.handoff.json` metadata; adds `Composite` track switcher alongside `Screen` and `Camera (Full-Res)`; updates `.handoff.json` captions reference on save.

### Milestone 3 — Declarative Editing Engine & MCP Bridge
- `Sources/CatchCore/Core/HistoryStore.swift`
  - Added `EditedTakeVersion` and SQLite `edited_versions` table (`recordEditedVersion(_:registerInHistory:)`, `editedVersions(forSourceTakePath:)`, `videoTakes(limit:)`).
- `Sources/CatchCore/Editing/CatchEditModels.swift`
  - Declarative sidecar graph: `CatchEditProjectState`, `CatchEditStreamPaths`, `CatchFramingConfig`, `CatchBackgroundStyle`, `CatchLayoutSegment`, `CatchZoomEvent`, `CatchCalloutOverlay`, `CatchCaptionConfig`, `CatchMotionGraphicScene`, `TranscriptWord`, `CatchTranscriptDocument`, `CatchEDLCut`, `CatchEDLWindow`, `CatchEDLFile` (frame-quantized cut merging + source-to-output mapping compatible with both `remap-transcript.py` and `tools/video-qa`).
- `Sources/CatchCore/Editing/CatchEditEngine.swift`
  - Sidecar layout: `<take-dir>/<base>.catch-edit/` (`project.json`, `catch-edit-state.json`, `edl.json`, `transcript.{source,output}.json`, `composition/{index.html,composition.json,manifest.json,storyboard.json}`, `renders/vN.mp4`, `qa/vN/`, `review/`).
  - Operations: `initEditProject`, `transcribeTake`, `cutByTranscript`, `tightenPauses`, `setLayoutAndFraming`, `addZoom`, `addCallout`, `setCaptions`, `addMotionGraphics`, `renderTake`, `qaTake`, `prepareLocalReviewCanvas`, `recordImportedVersion`, `assertNonDestructiveOutput`.
- `Sources/CatchCore/API/LocalStudioBridge.swift` & `Sources/CatchCore/API/LocalStudioBridge+Editing.swift`
  - Preserves off-by-default opt-in toggle and `CATCH_CAPTURE_KEY` gating for capture tools (`load_script`, `screenshot`, `start`, `pause`, `resume`, `stop`, `status`).
  - Fixes `acceptLoop` with non-blocking `poll` so toggling the bridge off/on cleanly releases the socket immediately.
  - Exposes all 15 non-destructive editing/orchestration actions with path-traversal rejection and known-take confinement.
- `scripts/catch-studio-mcp.py` — Updated to server version `0.2.0` exposing 22 total tools (7 capture-key-gated + 15 editing/orchestration tools).

---

## 3. MCP Tool Reference

### Non-Destructive Orchestration & Editing Tools (Opt-in Bridge Enabled; No Capture Key Required)
- `list_takes` (`limit?`, `include_versions?`)
- `selected_take` (`{}`)
- `init_edit_project` (`take_path?`, `lane?`, `fps?`, `width?`, `height?`, `name?`)
- `import_edited_take` (`rendered_mp4_path`, `take_path?`, `version?`, `qa_verdict?`, `qa_report_path?`, `review_url?`, `notes?`)
- `open_review` (`take_path?`, `mode?: review_take|local_canvas|here_now`, `version?`, `port?`, `start_server?`)
- `transcribe_take` (`take_path?`, `project_dir?`, `engine?: auto|hyperframes|whisper|captions_sidecar`, `language?`, `force?`)
- `cut_by_transcript` (`take_path?`, `project_dir?`, `remove_ranges?`, `remove_phrases?`, `remove_word_indices?`, `fps?`)
- `tighten_pauses` (`take_path?`, `project_dir?`, `max_pause_seconds?`, `keep_pause_seconds?`, `noise_db?`, `remove_fillers?`, `filler_words?`, `fps?`)
- `set_layout_and_framing` (`take_path?`, `project_dir?`, `background?`, `padding?`, `corner_radius?`, `shadow?`, `aspect_ratio?`, `default_layout?`, `segments?`)
- `add_zoom` (`start`, `end`, `target_x`, `target_y`, `scale`, `easing?`, `id?`, `take_path?`, `project_dir?`)
- `add_callout` (`start`, `end`, `text`, `style?`, `x?`, `y?`, `accent_color?`, `id?`, `take_path?`, `project_dir?`)
- `set_captions` (`enabled`, `style?`, `position?`, `font_family?`, `font_size?`, `highlight_color?`, `max_words_per_line?`, `take_path?`, `project_dir?`)
- `add_motion_graphics` (`start`, `end`, `template`, `title?`, `subtitle?`, `html?`, `takeover?`, `id?`, `take_path?`, `project_dir?`)
- `render_take` (`take_path?`, `project_dir?`, `version?`, `quality?: draft|standard|high`, `dry_run?`)
- `qa_take` (`take_path?`, `project_dir?`, `version?`, `video_path?`, `skip_semantic?`, `skip_frames?`, `require_layers?`)

### Capture-Key-Gated Tools (`CATCH_CAPTURE_KEY` Required)
- `load_script`, `screenshot`, `start`, `pause`, `resume`, `stop`, `status`

---

## 4. Verification Results

- `swift test`: **75 tests executed, 0 failures** (1 pre-existing external-fixture skip in `testTrimExportWithExternalMediaFixture`), including:
  - `VideoEditingRuntimeTests` (5 tests)
  - `TakeHandoffV2Tests` (2 tests)
  - `HyperFramesMCPEditingTests` (3 tests covering all 15 new/upgraded tools, disabled-bridge denial, capture-key enforcement, non-destructive import, and live `serve-review.py`)
  - All existing `CameraStudioRecorderTests` (16), `CatchTests` (19), `RecorderFixesTests` (8), `TakeCaptionsTests` (9), `TeleprompterTests` (13).
- `swift build -c release`: **Passed cleanly**.
- `bash Tools/video-editor-agent/scripts/test.sh`: **58 offline tests passed** (18 `scripts/tests`, 26 `tools/editor/tests`, 14 `video-review-canvas` Node tests).
- `git diff --cached --check`: **Clean**.
- `bash Tools/video-editor-agent/scripts/scrub-check.sh --staged`: **Clean** across all three milestone commits.

---

## 5. Clean Entry Points for Session 2

1. **Review Take UI (`Sources/CatchCore/Recording/TakeReviewWindow.swift`):**
   - Wire `HistoryStore.shared.editedVersions(forSourceTakePath: bundle.primaryVideoURL.path)` into `TakeReviewModel` so users can switch between `Original`, `Composite Preview`, `Screen`, `Camera`, and imported `Edited v1/v2/...` versions, view QA badges (`qaVerdict` / open `qaReportPath`), and launch local review canvas or AI editing actions directly from Review Take.
   - Add a one-click "Select for AI Editing (MCP)" button calling `LocalStudioBridge.shared.selectTake(bundle.primaryVideoURL)` and showing `VideoEditingRuntime.shared.diagnose()` readiness status.
2. **Real-Media End-to-End Smoke Test:**
   - Install `tools/video-qa` npm deps locally (`npm --prefix Tools/video-editor-agent/tools/video-qa ci`) and HyperFrames (`bash Tools/video-editor-agent/scripts/setup.sh --lane hyperframes`).
   - Run a real recorded Catch Studio multi-stream take through `init_edit_project` -> `transcribe_take` -> `tighten_pauses` -> `set_layout_and_framing` -> `add_zoom` / `add_callout` / `set_captions` / `add_motion_graphics` -> `render_take` -> `qa_take` -> `import_edited_take` -> `open_review`.
   - Note: `CatchEditEngine.regenerateComposition` currently emits clean declarative HTML + embedded JSON state (`#catch-edit-state`, `#catch-words`); Session 2 can add the runtime GSAP/HyperFrames frame-timeline controller script inside `composition/index.html` to animate timed layout transitions, zooms, and word-by-word karaoke highlights frame-accurately during `hyperframes render`.
