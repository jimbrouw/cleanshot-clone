# Catch — Technical Spec, Computer-Use QA Script & Adversarial Review Handoff Brief

> **Audience:** A high-capability AI agent with **macOS Computer Use** (GUI clicking, typing, screenshots, window inspection) and **source-code audit** capabilities.
> **Goal:** Break the app on purpose, verify every user-facing flow and architectural invariant on live macOS, and output a crisp, evidence-backed **Bug & Fix Report** that a downstream engineering agent can execute on a dedicated fix branch.

---

## 1. Repository, Target Build & Branching Model

- **GitHub Repository:** `https://github.com/jimbrouw/cleanshot-clone`
- **Authoritative Branch:** `main` (HEAD at handoff: `3dd7e21`, synced with `origin/main`)
- **Installed App Bundle:** `/Applications/Catch.app` (built & signed from `3dd7e21`)
- **Deployment Target:** macOS 14.0+ (`Package.swift` uses Swift 5.10 toolchain syntax; built on Apple Silicon macOS 26 with SDK 27.2; Liquid Glass gated behind `if #available(macOS 26, *)`)
- **Rebuild & Reinstall Command (from repo root):**
  ```bash
  bash scripts/build-app.sh
  pkill -x Catch || true
  rm -rf "/Applications/Catch.app"
  ditto "build/Catch.app" "/Applications/Catch.app"
  codesign --verify --deep --strict "/Applications/Catch.app"
  open "/Applications/Catch.app"
  ```
- **Branch Strategy for Auditing vs. Fixing:**
  - **Auditor (this brief):** Do **not** commit fixes directly to `main`. Inspect `main` (`3dd7e21`) and `/Applications/Catch.app`, write findings into `docs/QA_BUG_REPORT_<YYYY-MM-DD>.md` (or hand back directly).
  - **Downstream Fix Agent:** Branch off `main` as `fix/qa-audit-<YYYY-MM-DD>`, fix P0 → P1 → P2 issues with regression tests, pass all 7 verification gates (§7), run `scrub-check.sh --staged`, push the fix branch, and open a PR (or fast-forward merge into `main` once verified).

---

## 2. Non-Negotiable Architectural Invariants & Hygiene Rules

Any violation of these invariants is automatically **P0 / P1**:

1. **Raw media is immutable:** Source recordings (`composite`, `screen`, `camera`, `mic`, `system_audio`) and imported episodes (`.mp4`, `.mov`, `.m4v`, `.mkv`, `.wav`, `.m4a`) must **never** be overwritten, moved, or copied into Catch storage. All edits live inside `<Name>.catch-edit/` sidecar directories.
2. **Single cumulative source-time EDL:** Cuts are stored in source timestamps inside `<Name>.catch-edit/edl.json` and remapped programmatically (`remap-transcript.py`). Never re-encode cuts-of-cuts or re-transcribe concatenated renders.
3. **Opt-in local security boundary (`LocalStudioBridge`):**
   - Disabled by default on every app launch.
   - Unix socket at `/tmp/catch-studio-<uid>/bridge.sock` (`0700` dir, `0600` socket, `getpeereid` UID check).
   - Non-destructive editing MCP tools work without `CATCH_CAPTURE_KEY` (when bridge is enabled); live capture tools (`load_script`, `screenshot`, `start`, `pause`, `resume`, `stop`, `status`) **must** refuse without the per-session `CATCH_CAPTURE_KEY`.
   - All file/directory arguments (`destination_dir`, `brief_path`, `transcript_path`, `take_path`) must reject `..` path traversal and null bytes.
4. **Centralized binary discovery:** Every external CLI lookup (`ffmpeg`, `ffprobe`, `node`, `npx`, `hyperframes`, `python3`, `whisper-cli`, `video-qa`, `claude`, `codex`) flows through `VideoEditingRuntime` (`LocalMacVideoEditingRuntime`) with Settings overrides.
5. **Zero-copy exports:** FCP7 XMEML (`<slug>-selects.xml`) and imports reference source media in place (`file://localhost/…` percent-encoded).
6. **Repository hygiene:**
   - Never stage/commit local untracked `founder/` or gitignored `catch-all-files/`.
   - Never commit personal home paths, client names, raw email addresses, API keys, or real media.
   - `bash Tools/video-editor-agent/scripts/scrub-check.sh --staged` must report clean before every commit.

---

## 3. Technical Architecture & Source Map

### 3.1 App Shell & Main Library Window
| Component | File(s) | Purpose |
| --- | --- | --- |
| App Delegate, Menus, Dock, Hotkeys, Reopen | `Sources/CatchCore/App/CatchAppRunner.swift` | Regular activation policy; 7 HIG menus (Catch, File, Edit, View, Capture, Window, Help — zero duplicate shortcuts); `validateMenuItem`; dynamic `Open Recent`; `applicationDockMenu`; status bar menu; Carbon global hotkeys |
| Main Library Window (3-Column) | `Sources/CatchCore/App/MainWindow/CatchMainWindowController.swift`<br>`MainSidebarView.swift`<br>`LibraryGridView.swift`<br>`LibraryInspectorView.swift`<br>`MainToolbar.swift` | Single `NSWindow` (`min 960×620`, default `1200×780`, unified toolbar, `NavigationSplitView` + `.inspector`); Library/Studio/Clipboard sidebar; Grid/List `Table`; sticky day headers; Quick Look (`Space`); Return-to-Open; Recently Deleted (`⌫`) + `⌘Z` undo; drag-out to Finder & drop-in on sidebar; OCR/transcript search; macOS 26 Liquid Glass with macOS 14/15 & Reduce Transparency fallbacks |
| Legacy Window Wrappers | `Sources/CatchCore/History/HistoryWindowView.swift`<br>`Sources/CatchCore/Editing/VideoStudioHomeWindow.swift` | Thin wrappers routing `HistoryWindowController.show()` → Main Window `.allCaptures` and `VideoStudioHomeWindowController.show()` (`⌘⇧E`) → Main Window `.videoProjects` |
| Native Toolbar-Tab Settings | `Sources/CatchCore/Settings/SettingsWindowView.swift`<br>`Sources/CatchCore/Core/SettingsStore.swift` | `NSToolbar` (`toolbarStyle = .preference`), fixed `680pt` width, `.formStyle(.grouped)`, 8 panes (General, Capture, Recording, Video Studio, Clipboard, Shortcuts, Cloud, Advanced) covering 100% of `SettingsStore.allSettingKeys` |
| Persistence | `Sources/CatchCore/Core/HistoryStore.swift` | WAL SQLite (`history.sqlite`): `history_items` (with `is_pinned`, `ocr_text`, `tags_json`, `source_app`, `source_window`, `deleted_at`), `entries_search` folded OCR index, `edited_versions` |
| Floating Capture Surfaces | `Sources/CatchCore/Capture/AllInOneHUDController.swift`<br>`Sources/CatchCore/Capture/CaptureEngine.swift`<br>`Sources/CatchCore/Clipboard/ClipboardWindowView.swift` | Floating HUD (`⇧⌘5`), area/window/fullscreen/scrolling capture, Vision OCR, Annotate, Raycast-themed floating clipboard popup (`⌥⇧⌘V`) |

### 3.2 Video Studio UX v2, Project Memory, Cut Brief & XMEML
| Component | File(s) | Purpose |
| --- | --- | --- |
| 2-Column Review Studio | `Sources/CatchCore/Recording/TakeReviewWindow.swift`<br>`Sources/CatchCore/Editing/CinemaStageView.swift`<br>`StudioTimelineScrubberView.swift`<br>`StudioInspectorView.swift` | Dark Cinema Stage (9:16 & 16:9 adaptive), unified toolbar (version pills + QA dots, synchronized A/B compare with time offset, 390pt phone preview, `⌘E` Timeline Studio, Export/Share), beat ticks + EDL cuts + In/Out + comment pins, window-scoped keyboard router (`Space`, `←/→`, `Shift+←/→`, `I`/`O`, `C` with PNG frame grab; suppressed while text field focused) |
| 4 Studio Inspector Tabs | `Sources/CatchCore/Editing/InspectorCreateTabView.swift`<br>`InspectorStoryboardTabView.swift`<br>`InspectorReviewQATabView.swift`<br>`InspectorDeliverTabView.swift` | **Create:** 6-stage stepper, 9 Skill Lanes, Cut Brief + Project Notes, Reference Reel, Brand Kit, 9:16 Crop A/B cards, Quick Presets, streaming `claude`/`codex` runner.<br>**Storyboard:** Editor's Summary, Beat Map, interactive word transcript (drag-select → Cut/Card/Callout/Zoom).<br>**Review & QA:** Two-way `revision-ledger.json` threads, Stage 6 revision round, clickable 4-layer QA issues.<br>**Deliver:** MP4, remapped SRT/VTT, Local/`here.now` Review Canvas, FCP7 XML, Premiere CSV/MD, CapCut handoff, Google Drive |
| Podcast → 9:16 Clips Studio | `Sources/CatchCore/Editing/PodcastClipsSheetView.swift`<br>`ClipPipelineEngine.swift`<br>`ClipPipelineModels.swift` | Standalone resizable `NSWindow` (`PodcastClipsWindowController`), Cut Brief form, Project Memory disclosure, offline moment scorer + FFmpeg `silencedetect` boundary snapping, inline audition player (`snappedStart → snappedEnd`, `Play Boundary (-2s)`, `Out Seam (-2s)`), midpoint 9:16 Zoom vs Blur-Pad previews, batch render, zero-render XML export |
| Project Memory & Cut Brief | `Sources/CatchCore/Editing/ProjectMemory.swift`<br>`CutBrief.swift`<br>`CutBriefFormView.swift`<br>`ProjectMemoryNotesDisclosureView.swift` | `<Episode>.catch-edit/project-memory.json` (brief ≤20k, notes ≤200×4k, http(s)-only reference links never fetched, validated `CutBrief` + SHA-256 hash, decision log); deterministic ≤5-question generator; post-scoring adjustment (`mustInclude` +15 capped +30, `exclude` drops + count, `tone` +5); soft gate (`missingCutBrief` vs `skipBrief: true` byte-identical to Step 1) |
| FCP7 XMEML v4 Exporter | `Sources/CatchCore/Editing/XMEMLExporter.swift` | `xmeml version="4"`; NTSC timebase (`23.976→24/TRUE`, `29.97→30/TRUE`, `59.94→60/TRUE`); shared half-up `frames(_:fps:)` helper with CSV/MD; single `<file>` declaration + percent-encoded `file://localhost/` `pathurl`; separate video/mic `<link>`; V1 + A1/A2; escaped clip markers; approved-only; `both`/`stringOut`/`perClip` layouts; no render required |
| Media Import & Transcription | `Sources/CatchCore/Editing/ExternalMediaImporter.swift`<br>`CatchEditEngine.swift`<br>`VisualCropPreviewService.swift`<br>`VideoThumbnailCache.swift` | Non-destructive in-place media import + `.handoff.json` v2; transcript parsers (`.srt`, `.vtt`, `.txt`, Whisper/Descript/Premiere `.json`, `.catch-captions.json`); local `whisper-cli` auto-discovery (`~/.cache/hyperframes/whisper/models/ggml-*.bin`) + 16 kHz mono WAV FFmpeg staging |
| Skill Lanes & Checkpoints | `Sources/CatchCore/Editing/SkillLaneCatalog.swift`<br>`ProjectStageStatus.swift`<br>`RevisionLedgerStore.swift`<br>`BrandKit.swift`<br>`BrandFolderImporter.swift` | 9 outcome-named lanes mapped to `Tools/video-editor-agent/.claude/skills/*/SKILL.md`; structured prompt builder injecting MCP config, Brand Kit, Reference Reel, open revision notes, Project Memory, Cut Brief & decisions; 6-stage checkpoints synced with `.catch-edit/` & `editor.py project status` |
| MCP Bridge (36 Tools) | `Sources/CatchCore/API/LocalStudioBridge.swift`<br>`LocalStudioBridge+Editing.swift`<br>`scripts/catch-studio-mcp.py` | 7 capture tools (key-gated) + 29 editing/Brand/Memory/Brief/Transcript/XML/Podcast tools (no capture key required, bridge opt-in required) |

---

## 4. Recent Commits & Already-Fixed Real-World Regressions

Regression-test these specifically — all three were caught in real usage after initial unit tests passed:

| Commit | Summary | What Broke & What to Re-Verify |
| --- | --- | --- |
| `5c1f2a7` | Milestone A: UX v2 audit & gap fixes | `VideoThumbnailCache` invalidation, MCP config in agent prompt, numeric `v2`/`v10` sort, window-scoped keyboard suppression, drag-select word spans, `qa-report.json` parser, VTT fallback |
| `b26a17d` | Milestone C: Project Memory + Cut Brief | Soft gate, `skipBrief` Step-1 parity, decision logging, Intake stage gating |
| `54a244a` | Milestone D: FCP7 XMEML v4 export | NTSC frame math, CSV/XML frame agreement, split mic `<link>`, zero-render export |
| `99dbbcd` | Milestone E: 6 MCP tools & docs | `get_project_memory`, `add_project_note`, `get_cut_brief_questions`, `save_cut_brief`, `search_transcript`, `export_timeline_xml` |
| `c1f4228` | Milestone B: Native Main Window & App Shell | 3-column library window, HIG 7 menus, Dock menu, toolbar-tab Settings, Light/Dark screenshots |
| `d341272` | **Regression Fix #1:** Sidebar unclickable | `.tag(section)` was inside `.badge()`/`.dropDestination()`, breaking macOS 26 SwiftUI `List` row selection. Verify EVERY sidebar row is clickable, highlights properly, and switches content. |
| `7d3f8bd` | **Regression Fix #2:** Podcast Clips freeze | `TakeReviewWindow` used `NSHostingView` instead of `NSHostingController`, and `PodcastClipsSheetView` opened as a giant modal `.sheet` with `HSplitView` + synchronous `AVPlayer(url:)` + 20 Hz paused redraws. Verify opening Podcast Clips from Review Studio, Main Library, and Inspector never freezes or drops frames. |
| `3dd7e21` | **Regression Fix #3:** Transcript error / Whisper | Selecting `.handoff.json` failed with a cryptic JSON error, and `whisper-cli` ignored local `~/.cache/hyperframes/whisper/models/ggml-*.bin` and failed on non-WAV `.mp4` inputs. Verify zero-config **Save & Score** auto-transcription works end-to-end on a real `.mp4`, AND verify attaching `.srt`/`.vtt`/`.txt`/Whisper `.json`/`.handoff.json` behaves cleanly. |

---

## 5. Part 1 — Computer-Use End-to-End GUI QA Script

Run Catch live (`/Applications/Catch.app`) via Computer Use. Take screenshots on any visual glitch, layout clipping, freeze, or unexpected error. If the app hangs for >3 seconds at any point, immediately run `sample $(pgrep -x Catch) 2 -file /tmp/catch-hang.txt` and attach the main-thread stack trace!

### Suite A: Cold Launch, Dock, Menu Bar & Window Lifecycle
1. Quit Catch completely (`pkill -x Catch`), then launch `/Applications/Catch.app`.
2. **Verify:** Main Library window opens (assuming onboarding completed & *General → Show main window at launch* is ON). Traffic lights untouched, unified toolbar renders cleanly.
3. Close the Main Library window (`⌘W`), then click the **Catch Dock icon**.
   - **Verify:** Main Library window reopens immediately (not just the floating HUD).
4. Right-click the **Dock icon**.
   - **Verify:** Menu shows *Open Catch Library*, capture actions, *Import Video / Episode…*, and up to 5 recent projects.
5. Click the **Menu Bar status icon**.
   - **Verify:** *Open Catch Library* (`⌘0`) is the top item.
6. Walk all 7 top-level menus (**Catch, File, Edit, View, Capture, Window, Help**).
   - **Verify:** No duplicate shortcuts, dynamic titles toggle (*Hide Sidebar* ↔ *Show Sidebar*, *Hide Inspector* ↔ *Show Inspector*), `File → Open Recent` populates, disabled items gray out appropriately when Main Window is closed.

### Suite B: Main Library Window (Sidebar, Grid/List, Search, Keyboard, Drag/Drop, Inspector)
1. Click **every single row** in the left sidebar (`All Captures`, `Screenshots`, `Recordings`, `GIFs`, `Pinned`, `Recently Deleted`, `Video Projects`, `Podcast Clips`, `Brand Kits`, plus `Clipboard History` after enabling it in Settings → Clipboard).
   - **Verify:** Every row highlights immediately, header title/subtitle updates, no freeze, badge counts match visible items.
2. Collapse/expand sidebar groups (`Library`, `Studio`), toggle sidebar (`⌃⌘S`), toggle Inspector (`⌥⌘I`), switch Grid (`⌘1`) ↔ List (`⌘2`), click every column header in List `Table` to sort ascending/descending.
3. In Grid view: drag thumbnail size slider min → max; verify sticky day headers (`Today`, `Yesterday`, dates) don't overlap or clip.
4. Test selection & keyboard:
   - Single-click, `⌘`-click (non-contiguous), `Shift`-click (range).
   - Press `Space` → **Quick Look** opens; press `Space` again → closes.
   - Press `Return` on a screenshot → opens **Annotate**; on a video → opens **Review Studio**.
   - Press `⌫` on a capture → moves to **Recently Deleted**; press `⌘Z` → restores it back!
   - Type in toolbar Search (`⌘F`): verify typing `Space` / `⌫` / `Return` inside the search field does **NOT** trigger Quick Look or delete selected items!
   - Search by: (a) title substring, (b) OCR text word, (c) spoken word from a transcribed video.
5. Test Inspector (`⌥⌘I`):
   - Inspect a screenshot: verify dimensions, size, date, *Location*, **Add Tag** / remove tag, **Extract Text** / **Copy** OCR text.
   - Inspect a video: verify 6-stage pipeline strip, QA/version badge, transcript excerpt, **Open in Review Studio** and **Podcast Clips** buttons.
6. Test Drag & Drop:
   - Drop a local `.mp4` from Finder onto **Video Projects** in the sidebar.
   - **Verify:** Imports in place (verify original file size/mtime unchanged, no copy created inside `~/Library/Application Support/Catch/History/`), opens in Review Studio.
   - Drag a screenshot tile out of the grid onto Desktop/Finder.
7. Test Resizing & Light/Dark Appearance:
   - Resize Main Window down to minimum (`960×620`) and into native Fullscreen (`⌃⌘F`) in both Light and Dark mode. Check for text clipping, overlapping toolbar pills, or broken scrollbars.
8. Test State Persistence:
   - Select `Recordings`, switch to `List`, hide Inspector, quit (`⌘Q`), relaunch. Verify window frame, section, view mode, and inspector state survive relaunch.

### Suite C: Native Toolbar-Tab Settings (`⌘,`)
1. Open `Catch → Settings…` (`⌘,`).
2. Click all 8 toolbar tabs (**General, Capture, Recording, Video Studio, Clipboard, Shortcuts, Cloud, Advanced**).
   - **Verify:** Fixed width, SF Symbol icons, grouped Form style, smooth switching, zero clipping, no dark-only Raycast styling leaking in.
3. Toggle *Clipboard → Monitor system clipboard history* OFF and ON; confirm **Clipboard** section disappears/reappears in the Main Window sidebar live.
4. Check *Video Studio* tab: verify Runtime Doctor paths (`ffmpeg`, `node`, `whisper-cli`, `claude`/`codex`), Local MCP Bridge starts OFF by default, toggling ON/OFF creates/removes socket cleanly.

### Suite D: Review Studio (2-Column Workspace)
Open both a **16:9** video and a **9:16** video (if available) in Review Studio:
1. Check framing in Cinema Stage (no excessive black dead space, controls accessible at minimum `1120×740` size).
2. Test toolbar controls: Version pills (`Raw` / `v1`), **A/B Compare** toggle + time offset sync, **390pt Phone** preview toggle, **Open Timeline Studio (`⌘E`)**, **Export / Share**.
3. Test keyboard shortcuts AND focus suppression:
   - With player focused: `Space` (play/pause), `←/→` (±1 frame), `Shift+←/→` (±1 s), `I` / `O` (trim handles), `C` (opens inline comment composer, auto-focuses text box, captures PNG frame grab).
   - While typing in the comment box or NL edit box: type spaces, `c`, `i`, `o`, arrows → **must NOT trigger playback/trim/composer shortcuts!**
4. Walk all 4 right-hand tabs:
   - **Create:** Check 6-stage stepper, all 9 Skill Lanes, Reference Reel input, Brand Kit picker + `Preview`, real-frame 9:16 Crop A/B cards (`Zoom to Speaker` vs `Blur-Pad`), Quick Presets, Cut Brief card, Project Notes disclosure, overflow menu → *Copy Prompt for External IDE*.
   - **Storyboard:** Verify Editor's Summary card, clickable Beat Map, unified word transcript (click to seek; drag-select words → **Cut Selection** → verify `edl.json` updates & raw video stays untouched; verify NO legacy start/end sliders).
   - **Review & QA:** Verify comment added via `C` appears with thumbnail evidence, Open/Resolved filter works, `revision-ledger.json` syncs on disk, QA layer issues click-to-seek.
   - **Deliver:** Test MP4 target switch, remapped `.SRT` & `.VTT` export, Local Review Canvas open, **Export Premiere/Resolve XML…** (verify enabled once ≥1 clip approved).

### Suite E: Podcast → 9:16 Clips Studio, Auto-Transcription, Cut Brief & XMEML Export
1. Open **Podcast → 9:16 Clips Studio** from BOTH (a) Review Studio → Create tab button AND (b) Main Window → Podcast Clips section.
   - **Verify:** Opens instantly in its own resizable window with **zero freeze**, parent window remains interactive.
2. Expand **Project Notes & Memory**: save a Project Brief, add a note, try saving a `file:///etc/passwd` link (must reject!) and an `https://example.com` link (must accept without fetching!).
3. Test **Attach Transcript (Optional)…**:
   - Deliberately select a `.handoff.json` file → verify friendly, actionable error message (not cryptic crash).
   - Test with NO transcript attached: fill or accept defaults in **Cut Brief** (`Save & Score`), and also test **Skip**.
   - **Verify:** Auto-transcription runs off the main thread (UI stays responsive with progress/busy indicator, no beachball!), scores ranked non-overlapping clips, populates candidate list!
4. Click a scored clip candidate:
   - **Verify:** Audition player seeks to `snappedStart`, plays to `snappedEnd`, and pauses automatically at `snappedEnd`.
   - Click `Play Boundary (-2s)` and `Out Seam (-2s)`.
   - Verify 9:16 midpoint **Zoom to Speaker** vs **Blur-Pad** previews load without freezing.
   - Edit hook title inline and toggle approval checkboxes.
5. Click **Export Premiere/Resolve XML…** (**without rendering clips first**):
   - Save `<slug>-selects.xml` (test `Selects + Per-Clip Bin` layout).
   - Inspect generated XML with `xmllint --noout` or Python `xml.etree.ElementTree`: verify valid `xmeml version="4"`, approved clips only, exact `file://localhost/` percent-encoded `pathurl`, no duplicate `<file>` definitions, properly escaped markers, raw source bytes unchanged.

---

## 6. Part 2 — Adversarial Code & Security Audit Checklist

Go beyond happy-path testing. Actively hunt for bugs in these high-risk areas:

1. **Main-Thread Blocking & UI Freezes:**
   - Search `Sources/CatchCore/` for synchronous `AVURLAsset` property access (`.duration`, `.tracks(withMediaType:)`, `.naturalSize`), `Data(contentsOf:)`, `Process.waitUntilExit()`, `sqlite3` calls, `NSImage(contentsOfFile:)` inside SwiftUI `body` or `@MainActor` init!
   - Note: `VideoThumbnailView` is async, but check `LibraryGridTileView` (`NSImage(contentsOfFile: item.filePath)` inside `body`!) — what happens if a user has 200 high-res 5K Retina PNG screenshots in Grid View?! (Potential major scrolling stutter / memory spike!)
   - Check `LibraryInspectorView.videoStudioSection` calling `ProjectStageReader.readStages` and `VideoThumbnailCache.editBadge` synchronously inside `body`!
   - Check `CatchMainWindowState.displayedItems()` called multiple times per render pass (in `subtitleText`, `libraryContent`, `bottomStatusBar`, `selectedItems()`, `LibraryInspectorView`) — with 500+ items or disk transcript reads, does this cause typing lag in the search bar?
2. **SwiftUI / AppKit Window & Sheet Lifecycle Traps (macOS 26):**
   - Audit EVERY `NSWindow` in `Sources/CatchCore/` for `window.contentView = NSHostingView(...)` vs `NSHostingController` (can break `.sheet` / `.popover` / toolbar / responder chain).
   - Audit EVERY `HSplitView` / `VSplitView` inside sheets or nested inside `NavigationSplitView` for Auto Layout constraint loops (remember the `Conflicting constraints detected` warning seen in `MainWindowShellTests`!).
   - Check `NSCursor.pointingHand.push()` / `NSCursor.pop()` in `LibraryGridTileView` and `welcomeShortcutCard` — if a tile disappears while hovered (e.g., deleted or scrolled out of view), `onHover(false)` may never fire, leaving the cursor permanently stuck as a pointing hand!
   - Check `AVPlayer` retain cycles / leaks when closing Review Studio or Podcast Clips windows (`isReleasedWhenClosed = false` + `windows` arrays + `timeObserver`s).
3. **Transcription & Scoring Edge Cases:**
   - What happens if a video has **no audio track** or **pure silence**?
   - What happens if `whisper-cli` times out on a 2-hour podcast (`timeoutSeconds: 300`) or runs on an `.mp4` with multiple audio streams?
   - What happens if `WHISPER_MODEL` is not present on a fresh Mac (does it fall back to `TakeCaptions.recognize` on-device Apple Speech, or dead-end)?
   - What happens if the user clicks `Score Episode Moments` twice quickly, or clicks `Save & Score` while `isBusy`?
   - Check `CutBriefQuestionGenerator` & `CutBriefScoring` with non-ASCII text, punctuation around `mustInclude`/`exclude` phrases, empty transcripts, very short (<20s) videos.
4. **Concurrency & Thread Safety:**
   - Audit Swift 6 concurrency warnings (`#SendableClosureCaptures`, `#ImplicitStrongCapture`, `@unchecked Sendable`) in `PodcastClipsSheetView.swift`, `HistoryStore.swift`, `CatchEditEngine.swift`, `LocalStudioBridge*.swift`.
   - Check `HistoryStore` SQLite operations when `recordCapture` / `moveToRecentlyDeleted` / `filteredItems` run concurrently from background capture/MCP threads and main UI thread.
   - Check `CatchMainWindowState.deletedUndoStack` if an item is permanently deleted or pruned while still on the undo stack.
5. **Security & Path Validation:**
   - Audit `LocalStudioBridge+Editing.swift` and `scripts/catch-studio-mcp.py`:
     - Can any editing tool write outside a project's `.catch-edit/` or `destination_dir` via symlink or `..`?
     - Can any capture tool be invoked without `CATCH_CAPTURE_KEY`?
     - Does `LocalStudioBridge` reliably stay disabled on launch and clean up `/tmp/catch-studio-<uid>/bridge.sock` on disable/quit?
   - Audit `ProjectMemory` link validator: reject `javascript:`, `file://`, `data:`, oversized strings; confirm zero network requests are made.
6. **XMEML & NLE Compatibility Edge Cases:**
   - Check `XMEMLExporter.swift` when:
     - `sourceFPS` is 23.976, 25, 29.97, 30, 59.94, 60, or 0/NaN.
     - File path contains spaces, `#`, `%`, `&`, `'`, Unicode (`é`, emoji).
     - Video has mono vs stereo vs 0 audio channels, or separate `mic.wav` with different sample rate.
     - Two clips have identical titles or XML special characters (`<>&"'`) in title/hook/reasons.
     - No clips are approved (`noApprovedClips` error handled cleanly in UI).
7. **HIG, Accessibility & Visual Consistency:**
   - Check `CatchAppRunner.buildMainMenu()` vs `validateMenuItem` when *no* window is open vs Review Studio is key vs Main Window is key (`⌘Z` Undo in Edit menu vs Main Window soft-delete undo!).
   - Check VoiceOver labels, Tab focus loops (no keyboard traps), Reduce Motion, Reduce Transparency, and Increase Contrast across Main Window, Settings, Review Studio, and Podcast Clips.

---

## 7. Part 3 — Automated Verification Gates & Debugging Commands

Run all 7 gates to establish whether bugs break automated coverage or represent untested gaps:

```bash
# 1. Full Swift unit, UI, MCP, UX v2, Memory/Brief/XML, and App Shell test suite
swift test

# 2. Live 45s 16:9 -> 9:16 Podcast-to-Clips end-to-end smoke test
CATCH_LIVE_PODCAST_CLIPS_SMOKE=1 swift test --filter PodcastClipsLiveSmokeTests

# 3. Release build
swift build -c release

# 4. App bundle build & code-signature verification
bash scripts/build-app.sh

# 5. Vendored video-editor-agent + 4-layer video-qa offline tests
bash Tools/video-editor-agent/scripts/test.sh

# 6. Patch whitespace check
git diff --cached --check

# 7. PII / secret scrub check
bash Tools/video-editor-agent/scripts/scrub-check.sh --staged
```

### Live Freeze / Crash Diagnostics (during Computer-Use QA)
```bash
# If Catch freezes or beachballs:
sample $(pgrep -x Catch | head -n 1) 2 -file /tmp/catch-hang-sample.txt

# Stream live unified logs from Catch:
log stream --predicate 'process == "Catch"' --style compact

# Re-render synthetic Light/Dark Main Window inspection screenshots:
CATCH_CAPTURE_MAIN_WINDOW_SHOTS=1 swift test --filter testCaptureMainWindowScreenshotsForVisualInspection
```

---

## 8. Part 4 — Required Output Format (Handoff to Downstream Fix Agent)

Deliver your findings as a Markdown report (`docs/QA_BUG_REPORT.md`) using this exact structure so a fixing agent can execute without ambiguity:

```markdown
# Catch QA & Adversarial Audit Report

- **Audited Commit:** `<sha>` (`main`)
- **macOS / Hardware:** `<sw_vers>` / `<arch>`
- **Summary:** X P0 blockers, Y P1 high, Z P2 medium, W P3 polish

## Priority Fix Queue

### [P0-1] <Concise Bug Title>
- **Area:** <Main Window | Review Studio | Podcast Clips | Settings | MCP | XMEML | Performance | Security>
- **Type:** <Freeze/Hang | Crash | Data Loss | Broken Flow | Visual/HIG | Security | Concurrency>
- **Repro Steps (GUI or CLI):**
  1. ...
  2. ...
- **Expected:** ...
- **Actual:** ...
- **Evidence:** `<screenshot path, sample stack trace excerpt, or test output>`
- **Root Cause & Code Location:** `<exact file path>:<line range> (`<symbol>`)` — concise technical explanation
- **Recommended Fix:** Exact architectural change (respecting §2 invariants)
- **Required Regression Test:** Exact test file & assertion to add so this cannot regress

---

## Passing Areas Verified
- Bullet list of flows tested live via Computer Use that worked cleanly.

## Fix-Agent Execution Instructions
1. `git checkout main && git pull && git checkout -b fix/qa-audit-<date>`
2. Fix all P0 and P1 items first (then P2), adding one regression test per bug.
3. Run all 7 gates in §7 + reinstall `/Applications/Catch.app` and re-verify each P0/P1 repro via Computer Use.
4. Run `bash Tools/video-editor-agent/scripts/scrub-check.sh --staged` before every commit.
5. Push branch `fix/qa-audit-<date>` and open a PR against `main` (or fast-forward merge if instructed).
```
