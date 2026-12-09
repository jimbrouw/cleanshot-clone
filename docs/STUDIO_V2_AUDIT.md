# Catch Video Studio UX v2 — Acceptance Audit & Baseline Report

**Branch:** `feat/studio-v2-brief-xml` (created from `feat/video-studio-ux-v2` @ `730157e`)
**Audit Date:** 2026-12-08

---

## 1. Untouched Baseline Gate Results (`730157e`)

All 7 verification gates were executed on the untouched `730157e` commit before any edits:

| Gate | Command | Baseline Result |
| --- | --- | --- |
| Swift Unit / UI / MCP / UX v2 Tests | `swift test` | **PASS** — 104 executed, 3 opt-in skipped, 0 failures (`24.64s`) |
| Live Podcast-to-Clips Smoke Test | `CATCH_LIVE_PODCAST_CLIPS_SMOKE=1 swift test --filter PodcastClipsLiveSmokeTests` | **PASS** — 1 executed, 0 failures (`31.50s`) |
| Release Production Build | `swift build -c release` | **PASS** — clean build (`39.12s`) |
| App Bundle Packaging & Signing | `bash scripts/build-app.sh` | **PASS** — built & signed `build/Catch.app` |
| Vendored Toolkit + Video QA Offline Suites | `bash Tools/video-editor-agent/scripts/test.sh` | **PASS** — 48 tests (47 pass, 1 opt-in live skip, 0 fail) |
| Staged Whitespace / Patch Check | `git diff --cached --check` | **PASS** |
| PII / Secret Scrub Check | `bash Tools/video-editor-agent/scripts/scrub-check.sh --staged` | **PASS** |

---

## 2. UX v2 Acceptance Audit Matrix

Legend: **✅ Verified** (already met criterion), **⚠️ Partial → Fixed** (gap identified during audit and hardened with test), **❌ Missing → Built**.

### Home & Intake

| # | Criterion | Initial | Final | Proof (Files & Tests) | Notes / Fixes Applied |
| --- | --- | --- | --- | --- | --- |
| 1.1 | History shows real poster frames for `.video` items (async `AVAssetImageGenerator` cache), duration pill, aspect badge, version/QA badge (`Raw` \| `v2 · QA PASS`). | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/History/HistoryWindowView.swift`, `Sources/CatchCore/History/VideoThumbnailCache.swift`, `VideoStudioUXv2Tests.testVideoThumbnailCacheGeneratesPosterMetadataAndEditBadges` | Hardened `VideoThumbnailCache.cachedEntry` to check both `modifiedAt` and `fileSize`; added explicit cache miss, hit, and file-change invalidation assertions. |
| 1.2 | `⌘⇧E` opens Video Studio Home; drop zone imports `.mp4/.mov/.mkv/.wav/.m4a` in place via `ExternalMediaImporter`; lists recent Studio multi-stream takes. | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/App/CatchAppRunner.swift`, `Sources/CatchCore/Editing/VideoStudioHomeWindow.swift`, `Sources/CatchCore/Editing/ExternalMediaImporter.swift` | Retained `VideoStudioHomeModel` on `VideoStudioHomeWindowController` so re-opening via `⌘⇧E` calls `model.refresh()` instead of showing stale projects/takes. |
| 1.3 | Reference reel slot (file, path, or URL → `reel-style-clone`). | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/VideoStudioHomeWindow.swift` (L390–459), `Sources/CatchCore/Editing/InspectorCreateTabView.swift` (L236–298) | Supports drag-drop, Browse panel, and pasted path/URL; persists `reference-reel.json` and selects `reel-style-clone`. |
| 1.4 | Brand Kit visual picker shows swatches, font, crop badge, `Import Brand Folder…` and `Preview`. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/BrandKitVisualPickerView.swift` | 4-color swatch bar, `primaryFontDisplayName`, `cropModeDisplayLabel` capsule, `Import Brand Folder…`, and `Preview` specimen trigger. |
| 1.5 | Recent projects grid shows stage checkpoints (`Ingest → Style → Storyboard → Sound → QA → Review`) synced with `.catch-edit/` and `editor.py project status`, and resumes in one click. | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/Editing/VideoStudioHomeWindow.swift`, `Sources/CatchCore/Editing/ProjectStageStatus.swift`, `VideoStudioUXv2Tests.testStageStepperDerivesAllSixStagesFromCheckpointsAndEditorPy` | Added dedicated unit test verifying all 6 stage transitions from `.catch-edit/` artifacts, stale-on-open-note detection, and live `editor.py project status --json` invocation. |

### Skill Lanes & Runner

| # | Criterion | Initial | Final | Proof (Files & Tests) | Notes / Fixes Applied |
| --- | --- | --- | --- | --- | --- |
| 2.1 | `SkillLaneCatalog` exposes all 9 outcome-named lanes; every mapped `SKILL.md` path exists in `Tools/video-editor-agent/.claude/skills/` with a test failing on missing paths. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/SkillLaneCatalog.swift`, `VideoStudioUXv2Tests.testSkillLaneCatalogResolvesVendoredSkillsAndBuildsStructuredPrompt` | Added `SkillLaneCatalog.missingSkillPaths(toolkitRoot:)` and negative guard test confirming missing paths are caught. |
| 2.2 | `VideoEditingRuntime` detects `claude`/`codex`, with a Settings override. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/VideoEditingRuntime.swift`, `Sources/CatchCore/Editing/VideoEditingRuntimeSettingsView.swift`, `VideoStudioUXv2Tests.testAgentCLIDetectionStreamingSkillRunnerAndStage6RevisionLoop` | Auto-discovers `claude` and `codex` and honors Settings overrides (`VideoEditingRuntimeSettingsView` L72–73). |
| 2.3 | **Run Skill Edit** launches agent in background with Cancel + streaming logs; structured prompt injects `catch-studio` MCP config, exact `SKILL.md` path, Brand Kit, reference reel, open revision notes (+ Project Memory/Cut Brief in Milestone B). | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/Editing/SkillLaneCatalog.swift`, `Sources/CatchCore/Editing/HyperFramesEditController+Studio.swift`, `VideoStudioUXv2Tests.testSkillLaneCatalogResolvesVendoredSkillsAndBuildsStructuredPrompt`, `VideoStudioUXv2Tests.testStreamingSkillEditCancellationLeavesRawTakeUntouched` | Prompt previously only named MCP tools without injecting the MCP server JSON config; added `## Catch Studio MCP Configuration` (resolved `scripts/catch-studio-mcp.py` + Unix socket path) and added streaming cancellation test. |
| 2.4 | When run finishes, Catch auto-imports `vN.mp4` and switches playback to it; **Copy Prompt for External IDE** sits in overflow menu. | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/Editing/HyperFramesEditController.swift` (`autoImportLatestUnregisteredRender`), `Sources/CatchCore/Editing/HyperFramesEditController+Studio.swift`, `Sources/CatchCore/Editing/InspectorCreateTabView.swift` (L451–454) | Switched render filename sorting to `.localizedStandardCompare` (fixing `v2` vs `v10`) and added detection of versions imported directly by the agent over MCP (`import_edited_take`) so playback switches reliably. |
| 2.5 | 6-stage stepper (`Intake → Style & Crops → Storyboard → Compose & Sound → 4-Layer QA → Ready`) reflects real checkpoints. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/InspectorCreateTabView.swift` (L56–100), `Sources/CatchCore/Editing/ProjectStageStatus.swift`, `VideoStudioUXv2Tests.testStageStepperDerivesAllSixStagesFromCheckpointsAndEditorPy` | Will also incorporate the Cut Brief completion rule for `Intake` in Milestone B. |

### Review Window (2 Columns, `minWidth 1120 × minHeight 740`)

| # | Criterion | Initial | Final | Proof (Files & Tests) | Notes / Fixes Applied |
| --- | --- | --- | --- | --- | --- |
| 3.1 | Toolbar: version pills with QA dots, synchronized A/B compare (`Raw` vs `vN` or `v1` vs `v2`, time-offset sync), 390pt phone-width preview, `Open Timeline Studio` (`⌘E`), `Export / Share`. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Recording/TakeReviewWindow.swift` (L786–849), `Sources/CatchCore/Editing/CinemaStageView.swift` (L130–206) | Unified macOS toolbar with all 5 control groups and `minWidth 1120 × minHeight 740`. |
| 3.2 | Left column: cinema stage frames both 9:16 and 16:9 without wasted space; scrubber shows beat ticks, EDL cuts, in/out handles, numbered comment pins (click-to-seek). | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/CinemaStageView.swift`, `Sources/CatchCore/Editing/StudioTimelineScrubberView.swift` | Dynamic `videoAspectRatio` fitting for 9:16 & 16:9; scrubber renders beat ticks, red EDL cuts, draggable In/Out handles, and numbered comment pins. |
| 3.3 | Keys: `Space`, `←/→` (±1 frame), `Shift+←/→` (±1 s), `I`/`O`, `C` (opens inline composer & auto-captures PNG at exact time); shortcuts suppressed while text field has focus. | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/Recording/TakeReviewWindow.swift` (`TakeReviewKeyboardRouter`), `Sources/CatchCore/Editing/CinemaStageView.swift`, `VideoStudioUXv2Tests.testKeyboardShortcutsFireWhenUnfocusedAndAreSuppressedWhileTextFieldHasFocus` | Fixed 3 gaps: (1) scoped local monitor to active Review window with no attached sheet; (2) auto-focused composer text field on `C` press via `.onChange(of: model.isCommentComposerOpen)`; (3) locked exact timestamp + saved PNG grab on `C` press; extracted testable `TakeReviewKeyboardRouter` covering `NSText`/`NSTextView`/`NSTextField` suppression. |
| 3.4 | Create tab: lane cards, reference reel, Brand Kit, crop A/B cards from real extracted frame, quick presets, NL edit box with Run Edit (+ Cut Brief & Project Notes in Milestone B). | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/InspectorCreateTabView.swift`, `Sources/CatchCore/Editing/VisualCropPreviewService.swift`, `VideoStudioUXv2Tests.testVisualCropPreviewServiceGeneratesAndCachesBoth9x16Variants` | All v2 controls verified; Cut Brief + Project Notes integrated in Milestone B. |
| 3.5 | Storyboard tab: Editor's Summary card (green/amber/red), clickable beat map, one interactive word transcript (click to seek, drag-select to Cut Selection or Add Card/Callout/Zoom, inline caption edits, no legacy sliders/duplicate caption UI). | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/Editing/InspectorStoryboardTabView.swift` (`WordTranscriptHitTester`), `Sources/CatchCore/Editing/StudioReviewArtifacts.swift`, `VideoStudioUXv2Tests.testUnifiedTranscriptWordSpanCutUpdatesCumulativeEDLNonDestructively`, `VideoStudioUXv2Tests.testWordTranscriptDragHitTesterSelectsExpectedWordSpan` | Added drag-select gesture across word chips (`PreferenceKey` frames + `WordTranscriptHitTester`) alongside existing click-to-seek and Shift-click; verified zero legacy start/end sliders. |
| 3.6 | Review & QA tab: threaded notes with Open/Resolved filters synced two-way with `revision-ledger.json`, before/after frame evidence, Run Revision Round from Open Notes → Stage 6 → `v(N+1).mp4`, 4-layer QA cards whose issues seek to exact frame. | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/Editing/InspectorReviewQATabView.swift`, `Sources/CatchCore/Editing/RevisionLedgerStore.swift`, `Sources/CatchCore/Editing/StudioReviewArtifacts.swift`, `VideoStudioUXv2Tests.testRevisionLedgerBidirectionalSyncWithCanvasV2ExportAndFrameGrabs`, `VideoStudioUXv2Tests.testQAReportParserExtractsVideoQATimeWindowAndLayerReasons` | Fixed `StudioReviewArtifactsLoader.loadQAReport` to parse `timeWindow.start` and `layers.<name>.reason` from `tools/video-qa`'s actual `qa-report.json` schema so clicking any real QA issue seeks to the exact frame. |
| 3.7 | Deliver tab: MP4, remapped SRT/VTT, Local or `here.now` canvas URL (copy/open), Premiere CSV/MD, CapCut handoff, Google Drive (+ Premiere/Resolve XML in Milestone C). | ⚠️ Partial | ✅ Verified | `Sources/CatchCore/Editing/InspectorDeliverTabView.swift`, `Sources/CatchCore/Editing/HyperFramesEditController+Studio.swift` | Added `model.captions` fallback for `.VTT` export when `sourceWords` is empty so SRT & VTT behave consistently; XML export integrated in Milestone C. |

### Podcast Clips Sheet

| # | Criterion | Initial | Final | Proof (Files & Tests) | Notes / Fixes Applied |
| --- | --- | --- | --- | --- | --- |
| 4.1 | Clicking candidate plays `snappedStart → snappedEnd` in inline audition player. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/PodcastClipsSheetView.swift` (L129–140, L854–856) | Seeks to `snappedStart`, sets `activeAuditionEnd = clip.snappedEnd`, pauses at `snappedEnd`. |
| 4.2 | `Play Boundary (-2s)` appears on tight badges, and in/out seam buttons are available. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/PodcastClipsSheetView.swift` (L113–123, L818–829, L901–917), `VideoStudioUXv2Tests.testAgentCLIDetectionStreamingSkillRunnerAndStage6RevisionLoop` | Tight badge button + In/Out seam audition controls verified. |
| 4.3 | Zoom vs Blur-Pad 9:16 previews taken from clip's midpoint frame. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/PodcastClipsSheetView.swift` (L125–127, L179–199, L952–979), `VisualCropPreviewService.swift` | Uses `PodcastClipsSheetModel.midpointTimestamp(for:)` to render both 9:16 cards. |
| 4.4 | Hook titles editable inline, and rendered QA stills can be clicked. | ✅ Verified | ✅ Verified | `Sources/CatchCore/Editing/PodcastClipsSheetView.swift` (L922–949, L1076–1094) | Inline `TextField`s for title & hook card text; clickable QA verification stills open lightbox modal. |

---

## 3. Native Main Window & App Shell + Step 2 Integration Summary

All milestones on `feat/studio-v2-brief-xml` are implemented and verified:

- **Milestone A (`5c1f2a7`):** Video Studio UX v2 audit and gap fixes above.
- **Milestone B (Native Main Window & App Shell):**
  - Unified 3-column Apple-style Main Library Window (`Sources/CatchCore/App/MainWindow/`: `CatchMainWindowController.swift`, `MainSidebarView.swift`, `LibraryGridView.swift`, `LibraryInspectorView.swift`, `MainToolbar.swift`) with `minSize 960×620`, default `1200×780`, `setFrameAutosaveName`, native fullscreen, unified toolbar, collapsible vibrant sidebar (`⌃⌘S`), customizable `.toolbar(id:)`, Grid/List switcher (`⌘1`/`⌘2`), sortable `Table`, sticky day headers, multi-selection (click/Shift/⌘), Quick Look (`Space`), Return-to-Open, Recently Deleted (`⌫`) with `⌘Z` undo, Finder drag-out & sidebar drop-to-import, trailing Inspector (`⌥⌘I`) with OCR Copy, tags, transcript excerpt & 6-stage stepper, and `#available(macOS 26, *)` Liquid Glass with macOS 14/15 material & Reduce Transparency fallbacks.
  - `VideoStudioHomeWindowController` and `HistoryWindowController` now act as thin wrappers routing into the unified Main Window (`⌘⇧E` → Video Projects, `⌘0` → All Captures).
  - App Shell (`CatchAppRunner.swift`): complete HIG main menu (Catch, File, Edit, View, Capture, Window, Help — zero duplicate shortcuts, dynamic `validateMenuItem`, dynamic `Open Recent`), `ReopenAction.showMainWindow`, *General → Show main window at launch*, `applicationDockMenu` (capture actions, Import, 5 recent projects), status menu top item **Open Catch Library**, HUD **Library** button, and native 8-tab toolbar Settings window (`SettingsWindowView.swift`, `.toolbarStyle = .preference`, `.formStyle(.grouped)`, 100% of `SettingsStore` keys preserved).
  - Visual inspection screenshots captured in Light & Dark modes at `1200×780` and `960×620` under `docs/screenshots/` and verified free of clipping and personal data.
  - Automated coverage in `Tests/CatchTests/MainWindowShellTests.swift`.
- **Milestone C (`b26a17d`):** Cut Brief card + Project Notes disclosure integrated into `InspectorCreateTabView.swift` and `PodcastClipsSheetView.swift`; `"N excluded by brief"` and brief-match badges displayed in clip rows; `Intake` stage in `ProjectStageStatus.swift` requires a saved or skipped Cut Brief; Project Memory, Cut Brief, and decisions injected into `SkillLaneCatalog.buildStructuredPrompt`.
- **Milestone D (`54a244a`):** **Export Premiere/Resolve XML…** with layout picker (`both` / `stringOut` / `perClip`) integrated into `InspectorDeliverTabView.swift` and `PodcastClipsSheetView.swift` (no render required); `XMEMLTimebase.frames(_:fps:)` shared with `ClipPipelineEngine.formatPremiereTimecode`; `exportClipDeliverables` writes `<slug>-selects.xml`.
- **Milestone E (`99dbbcd`):** All 6 MCP tools (`get_project_memory`, `add_project_note`, `get_cut_brief_questions`, `save_cut_brief`, `search_transcript`, `export_timeline_xml`), `import_media.brief_path`, and `score_episode_moments.skip_brief` / `missing_cut_brief` added to `LocalStudioBridge` and `scripts/catch-studio-mcp.py`, verified in `HyperFramesMCPEditingTests.swift`, and documented in `HYPERFRAMES_EDITING.md`.
