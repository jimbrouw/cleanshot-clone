import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import XCTest
@testable import CatchCore

final class ProjectMemoryBriefXMLTests: XCTestCase {

    // MARK: - Helpers

    private func writeSyntheticMP4(
        to url: URL,
        width: Int = 640,
        height: Int = 360,
        durationSeconds: Double = 3.0
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let steps = max(2, Int((durationSeconds / 0.1).rounded()))
        for i in 0...steps {
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(for: .milliseconds(2))
            }
            let pb = try XCTUnwrap(ScreenRecordingStudio.makeSolidPixelBuffer(width: width, height: height))
            XCTAssertTrue(adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i * 60), timescale: 600)))
        }
        input.markAsFinished()
        let ok: Bool = await withCheckedContinuation { cont in
            writer.finishWriting { cont.resume(returning: writer.status == .completed) }
        }
        XCTAssertTrue(ok)
    }

    private func buildTimedWords(segments: [(start: Double, text: String, wordDur: Double)]) -> [TranscriptWord] {
        var words: [TranscriptWord] = []
        for seg in segments {
            var cursor = seg.start
            for raw in seg.text.split(separator: " ") {
                let s = (cursor * 1000).rounded() / 1000
                let e = ((cursor + seg.wordDur) * 1000).rounded() / 1000
                words.append(TranscriptWord(text: String(raw), start: s, end: e))
                cursor += seg.wordDur + 0.04
            }
        }
        return words
    }

    // MARK: - 1. ProjectMemory Round-Trip, Limits & Link Validation

    func testProjectMemoryMissingFileRoundTripLimitsAndLinkValidation() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchMemory-\(UUID().uuidString)", isDirectory: true)
        let projectDir = tmp.appendingPathComponent("Episode.catch-edit", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Missing file -> empty memory
        let empty = ProjectMemoryStore.load(in: projectDir)
        XCTAssertNil(empty.brief)
        XCTAssertTrue(empty.notes.isEmpty)
        XCTAssertTrue(empty.referenceLinks.isEmpty)
        XCTAssertNil(empty.cutBrief)
        XCTAssertTrue(empty.decisions.isEmpty)
        XCTAssertFalse(empty.hasCutBriefOrSkipped)

        // Save/load round-trip
        _ = try ProjectMemoryStore.setBrief("Focus on founder stories for LinkedIn.", in: projectDir)
        _ = try ProjectMemoryStore.appendNote(text: "Speaker prefers warm captions.", source: .user, in: projectDir)
        _ = try ProjectMemoryStore.addReferenceLink(url: "https://example.com/brief", title: "Campaign Brief", note: "Q4 launch", in: projectDir)
        let brief = CutBrief(platform: .linkedin, targetClipCount: 5, minDuration: 30, maxDuration: 90, tone: .story, mustInclude: ["founder"], exclude: ["sponsor"], callToAction: "Comment below")
        _ = try ProjectMemoryStore.setCutBrief(brief, in: projectDir)
        _ = try ProjectMemoryStore.appendDecision(clipID: "clip-01", kind: .approved, summary: "Strong opening hook", source: .user, in: projectDir)

        let loaded = ProjectMemoryStore.load(in: projectDir)
        XCTAssertEqual(loaded.brief, "Focus on founder stories for LinkedIn.")
        XCTAssertEqual(loaded.notes.count, 1)
        XCTAssertEqual(loaded.notes[0].text, "Speaker prefers warm captions.")
        XCTAssertEqual(loaded.referenceLinks.count, 1)
        XCTAssertEqual(loaded.referenceLinks[0].url, "https://example.com/brief")
        XCTAssertEqual(loaded.referenceLinks[0].title, "Campaign Brief")
        XCTAssertEqual(loaded.cutBrief, brief)
        XCTAssertEqual(loaded.decisions.count, 1)
        XCTAssertEqual(loaded.decisions[0].kind, .approved)
        XCTAssertTrue(loaded.hasCutBriefOrSkipped)

        // Limits enforced: brief > 20,000 chars
        let hugeBrief = String(repeating: "a", count: ProjectMemory.maxBriefCharacters + 1)
        XCTAssertThrowsError(try ProjectMemoryStore.setBrief(hugeBrief, in: projectDir)) { err in
            XCTAssertEqual(err as? ProjectMemoryError, .briefTooLong(ProjectMemory.maxBriefCharacters))
        }

        // Limits enforced: note > 4,000 chars
        let hugeNote = String(repeating: "b", count: ProjectMemory.maxNoteCharacters + 1)
        XCTAssertThrowsError(try ProjectMemoryStore.appendNote(text: hugeNote, in: projectDir)) { err in
            XCTAssertEqual(err as? ProjectMemoryError, .noteTooLong(ProjectMemory.maxNoteCharacters))
        }

        // Limits enforced: > 200 notes
        var mem = ProjectMemoryStore.load(in: projectDir)
        mem.notes = (0..<ProjectMemory.maxNotesCount).map { ProjectNote(text: "Note \($0)") }
        _ = try ProjectMemoryStore.save(mem, in: projectDir)
        XCTAssertThrowsError(try ProjectMemoryStore.appendNote(text: "Overflow note", in: projectDir)) { err in
            XCTAssertEqual(err as? ProjectMemoryError, .tooManyNotes(ProjectMemory.maxNotesCount))
        }

        // Non-http(s) links rejected
        for badURL in ["file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/a", "not-a-url", "https://"] {
            XCTAssertThrowsError(try ProjectMemoryStore.addReferenceLink(url: badURL, in: projectDir), "Should reject \(badURL)")
        }
    }

    // MARK: - 2. ExternalMediaImporter briefPath & updateClipPlan Decision Logging

    func testImportWithBriefPathAndUpdateClipPlanDecisionLogging() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchBriefImport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let episodeURL = tmp.appendingPathComponent("PodcastEp1.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 3.0)

        let briefURL = tmp.appendingPathComponent("episode-brief.md")
        try "Make 4 LinkedIn clips (30-60 seconds) with a contrarian tone.".write(to: briefURL, atomically: true, encoding: .utf8)

        let history = HistoryStore(rootDirectory: tmp.appendingPathComponent("History", isDirectory: true))
        let imported = try ExternalMediaImporter.importFile(
            at: episodeURL,
            briefPath: briefURL.path,
            historyStore: history
        )
        let projectDir = try XCTUnwrap(imported.projectDir)
        XCTAssertEqual(imported.attachedBriefSourcePath, briefURL.path)

        let memory = ProjectMemoryStore.load(in: projectDir)
        XCTAssertTrue(memory.brief?.contains("LinkedIn") == true)
        XCTAssertEqual(memory.notes.first?.source, .import)

        // Write a sample clips plan and verify updateClipPlan logs approved/rejected/bounds/reorder decisions
        let engine = CatchEditEngine()
        let pipeline = ClipPipelineEngine(editEngine: engine)
        let plan = EpisodeClipPlan(
            episodePath: episodeURL.path,
            sourceFPS: 30.0,
            clips: [
                ClipCandidate(id: "clip-01", title: "One", hookText: "Hook one", rawStart: 0.2, rawEnd: 1.4, snappedStart: 0.2, snappedEnd: 1.4, score: 80, approved: true),
                ClipCandidate(id: "clip-02", title: "Two", hookText: "Hook two", rawStart: 1.6, rawEnd: 2.8, snappedStart: 1.6, snappedEnd: 2.8, score: 75, approved: false)
            ]
        )
        try pipeline.saveClipPlan(plan, in: projectDir)

        _ = try pipeline.updateClipPlan(
            projectDir: projectDir,
            patches: [
                ClipPipelineEngine.ClipPatch(id: "clip-01", approved: false),
                ClipPipelineEngine.ClipPatch(id: "clip-02", rawStart: 1.5, rawEnd: 2.7, approved: true)
            ],
            reorderIDs: ["clip-02", "clip-01"]
        )

        let updatedMem = ProjectMemoryStore.load(in: projectDir)
        let kinds = updatedMem.decisions.map(\.kind)
        XCTAssertTrue(kinds.contains(.rejected))
        XCTAssertTrue(kinds.contains(.approved))
        XCTAssertTrue(kinds.contains(.bounds))
        XCTAssertTrue(kinds.contains(.reorder))
    }

    // MARK: - 3. Deterministic Cut Brief Question Generator

    func testCutBriefQuestionGeneratorDeterminismCapSkippingAndDefaults() {
        let words = buildTimedWords(segments: [
            (start: 0.0, text: "Growth loops drive retention. Growth loops beat paid ads when retention compounds.", wordDur: 0.35),
            (start: 10.0, text: "Paid ads burn budget fast, while growth loops and organic distribution scale.", wordDur: 0.35),
            (start: 20.0, text: "Organic distribution compounds every month with strong customer retention.", wordDur: 0.35)
        ])
        let transcript = CatchTranscriptDocument(engine: "synthetic", language: "en", sourceAudioPath: "/tmp/ep.mp4", words: words)

        // 1. Determinism & <= 5 cap & data-derived defaults
        let emptyMem = ProjectMemory()
        let q1 = CutBriefQuestionGenerator.questions(memory: emptyMem, transcript: transcript, brandKit: nil, sourceDuration: 3600)
        let q2 = CutBriefQuestionGenerator.questions(memory: emptyMem, transcript: transcript, brandKit: nil, sourceDuration: 3600)
        XCTAssertEqual(q1, q2, "Question generator must be deterministic")
        XCTAssertLessThanOrEqual(q1.count, 5)
        XCTAssertEqual(q1.count, 5)

        let countQ = q1.first(where: { $0.id == "target_clip_count" })
        // 3600s / 480s = 7.5 -> rounded 8, clamped 4..10
        XCTAssertEqual(countQ?.suggestedDefault, "8")
        let mustQ = q1.first(where: { $0.id == "must_include" })
        XCTAssertTrue(mustQ?.options.contains("growth loops") == true)
        XCTAssertLessThanOrEqual(mustQ?.options.count ?? 0, 8)

        // 2. Brand Kit with 16:9 defaultAspectRatio skips `platform`
        let wideKit = BrandKit(slug: "wide", name: "Wide", defaultAspectRatio: "16:9")
        let qBrand = CutBriefQuestionGenerator.questions(memory: emptyMem, transcript: transcript, brandKit: wideKit, sourceDuration: 900)
        XCTAssertFalse(qBrand.contains(where: { $0.id == "platform" }), "16:9 Brand Kit must skip platform question")
        XCTAssertEqual(qBrand.first(where: { $0.id == "duration_range" })?.suggestedDefault, "45-120")

        // 3. Brief text stating LinkedIn, 6 clips, 60 seconds, and contrarian tone skips all 4 fields
        let briefMem = ProjectMemory(brief: "Create 6 clips for LinkedIn under 60 seconds with a contrarian tone.")
        let qBrief = CutBriefQuestionGenerator.questions(memory: briefMem, transcript: transcript, brandKit: nil, sourceDuration: 1800)
        XCTAssertFalse(qBrief.contains(where: { $0.id == "platform" }))
        XCTAssertFalse(qBrief.contains(where: { $0.id == "target_clip_count" }))
        XCTAssertFalse(qBrief.contains(where: { $0.id == "duration_range" }))
        XCTAssertFalse(qBrief.contains(where: { $0.id == "tone" }))
        XCTAssertEqual(qBrief.map(\.id), ["must_include"])

        // 4. Saved CutBrief skips all questions
        let answeredMem = ProjectMemory(cutBrief: CutBrief())
        let qAnswered = CutBriefQuestionGenerator.questions(memory: answeredMem, transcript: transcript, brandKit: nil, sourceDuration: 1800)
        XCTAssertTrue(qAnswered.isEmpty)
    }

    // MARK: - 4. Brief-Aware Scoring, missingCutBrief Gate, skipBrief Step 1 Regression & v1 Plan Decoding

    func testBriefScoringBoostsMustIncludeDropsExcludeEnforcesGateAndSkipBriefMatchesStep1() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchBriefScore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let episodeURL = tmp.appendingPathComponent("EpBrief.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 4.0)

        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: episodeURL, fps: 30.0)
        let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)

        // Segment 1 (high natural hook score, contains excluded word "sponsor")
        let seg1 = "Why do 90 percent of founders fail? Most people ignore sponsor messaging early on, and here is the biggest mistake teams repeat every single quarter until revenue stalls completely."
        // Segment 2 (moderate natural score, no special hook, contains mustInclude "retention" and "onboarding")
        let seg2 = "We rebuilt our onboarding flow from scratch and measured retention every week across thousands of active workspaces so teams could finish setup quickly without getting stuck."
        // Segment 3 (strong natural hook, neutral topic)
        let seg3 = "How can small teams ship three times faster? The truth is that cutting meetings in half frees up deep engineering blocks and eliminates status theater across the company."

        let words = buildTimedWords(segments: [
            (start: 2.0, text: seg1, wordDur: 0.72),
            (start: 40.0, text: seg2, wordDur: 0.72),
            (start: 80.0, text: seg3, wordDur: 0.72)
        ])
        let doc = CatchTranscriptDocument(engine: "synthetic", language: "en", sourceAudioPath: episodeURL.path, words: words)
        try JSONEncoder().encode(doc).write(to: CatchEditEngine.sourceTranscriptURL(in: projectDir))

        let pipeline = ClipPipelineEngine(editEngine: engine)

        // 1. Without a brief and skipBrief == false -> must throw missingCutBrief(questions)
        do {
            _ = try pipeline.scoreMoments(projectDir: projectDir, targetCount: 1, minDuration: 15.0, maxDuration: 35.0, skipBrief: false)
            XCTFail("Expected missingCutBrief error when no Cut Brief is saved")
        } catch ClipPipelineError.missingCutBrief(let questions) {
            XCTAssertFalse(questions.isEmpty)
            XCTAssertLessThanOrEqual(questions.count, 5)
        }

        // 2. skipBrief: true -> Step 1 deterministic output (identical across repeated runs, no cutBriefHash)
        let step1PlanA = try pipeline.scoreMoments(projectDir: projectDir, targetCount: 2, minDuration: 15.0, maxDuration: 35.0, skipBrief: true)
        let step1PlanB = try pipeline.scoreMoments(projectDir: projectDir, targetCount: 2, minDuration: 15.0, maxDuration: 35.0, skipBrief: true)
        XCTAssertEqual(step1PlanA.clips, step1PlanB.clips, "skipBrief: true must produce deterministic Step 1 output")
        XCTAssertNil(step1PlanA.cutBriefHash)
        XCTAssertNil(step1PlanA.excludedByBriefCount)
        // Without exclude, seg1 (starts ~2s) is picked as one of the top 2 high-hook clips
        XCTAssertTrue(step1PlanA.clips.contains(where: { $0.rawStart < 10.0 }))

        // 3. Save CutBrief with mustInclude: ["retention", "onboarding"] and exclude: ["sponsor"]
        let brief = CutBrief(
            platform: .reels,
            targetClipCount: 1,
            minDuration: 15.0,
            maxDuration: 35.0,
            tone: .educational,
            mustInclude: ["retention", "onboarding"],
            exclude: ["sponsor"]
        )
        _ = try ProjectMemoryStore.setCutBrief(brief, in: projectDir)

        let briefPlan = try pipeline.scoreMoments(projectDir: projectDir)
        XCTAssertEqual(briefPlan.cutBriefHash, brief.hash)
        XCTAssertGreaterThan(briefPlan.excludedByBriefCount ?? 0, 0, "Segment containing 'sponsor' must be excluded")
        XCTAssertEqual(briefPlan.clips.count, 1)
        // Must pick segment 2 (~40s) due to +30 mustInclude boost, and never pick excluded segment 1 (~2s)
        XCTAssertGreaterThan(briefPlan.clips[0].rawStart, 35.0)
        XCTAssertLessThan(briefPlan.clips[0].rawStart, 50.0)
        XCTAssertTrue(briefPlan.clips[0].reasons.contains("matches brief: \"retention\""))
        XCTAssertTrue(briefPlan.clips[0].reasons.contains("matches brief: \"onboarding\""))

        // Decision log records rescore
        let memAfter = ProjectMemoryStore.load(in: projectDir)
        XCTAssertTrue(memAfter.decisions.contains(where: { $0.kind == .rescored }))

        // 4. SkillLaneCatalog structured prompt injects Project Memory, Cut Brief, and decisions
        let prompt = SkillLaneCatalog.buildStructuredPrompt(context: SkillEditPromptContext(
            lane: SkillLaneCatalog.lane(for: .podcastHookSplitter),
            takeURL: episodeURL,
            projectDir: projectDir,
            projectMemory: memAfter
        ))
        XCTAssertTrue(prompt.contains("## Project Memory, Cut Brief & Decisions"))
        XCTAssertTrue(prompt.contains("retention"))
        XCTAssertTrue(prompt.contains("sponsor"))
        XCTAssertTrue(prompt.contains("rescored"))

        // 5. Legacy v1 EpisodeClipPlan JSON without cutBriefHash still decodes cleanly
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "episodePath": "/tmp/legacy.mp4",
          "sourceFPS": 30.0,
          "defaultPaddingMs": 120.0,
          "silenceSnapWindowMs": 200.0,
          "clips": [],
          "createdAt": "2026-12-01T12:00:00Z",
          "updatedAt": "2026-12-01T12:00:00Z"
        }
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decodedLegacy = try dec.decode(EpisodeClipPlan.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.schemaVersion, 1)
        XCTAssertNil(decodedLegacy.cutBriefHash)
        XCTAssertNil(decodedLegacy.excludedByBriefCount)
    }

    // MARK: - 5. XMEML Timebase & Exact Frame Math (23.976 / 25 / 29.97 / 60)

    func testXMEMLTimebaseAndExactFrameCalculations() {
        let tb23976 = XMEMLTimebase(fps: 23.976)
        XCTAssertEqual(tb23976.timebase, 24)
        XCTAssertTrue(tb23976.ntsc)
        XCTAssertEqual(tb23976.frames(for: 100.0), 2398) // 100 * 24000/1001 = 2397.6024 -> 2398

        let tb25 = XMEMLTimebase(fps: 25.0)
        XCTAssertEqual(tb25.timebase, 25)
        XCTAssertFalse(tb25.ntsc)
        XCTAssertEqual(tb25.frames(for: 10.0), 250)
        XCTAssertEqual(tb25.frames(for: 10.02), 251) // half-up: 250.5 -> 251

        let tb2997 = XMEMLTimebase(fps: 29.97)
        XCTAssertEqual(tb2997.timebase, 30)
        XCTAssertTrue(tb2997.ntsc)
        XCTAssertEqual(tb2997.frames(for: 100.0), 2997) // 100 * 30000/1001 = 2997.003 -> 2997

        let tb60 = XMEMLTimebase(fps: 60.0)
        XCTAssertEqual(tb60.timebase, 60)
        XCTAssertFalse(tb60.ntsc)
        XCTAssertEqual(tb60.frames(for: 12.5), 750)

        // Integer 24.0 and 30.0 must remain non-NTSC
        XCTAssertFalse(XMEMLTimebase(fps: 24.0).ntsc)
        XCTAssertFalse(XMEMLTimebase(fps: 30.0).ntsc)
    }

    // MARK: - 6. XMEML Well-Formedness, Single File Decl, pathurl Spaces+é, Split Mic Links, Duration, Escaping & Rejected Exclusion

    func testXMEMLExporterProducesValidPremiereResolveXMLWithLinksMarkersAndEscaping() throws {
        let videoURL = URL(fileURLWithPath: "/tmp/Café Session/My Episode 1.mp4")
        let micURL = URL(fileURLWithPath: "/tmp/Café Session/My Episode 1-mic.wav")

        let videoSource = XMEMLMediaSource(
            url: videoURL,
            durationSeconds: 120.0,
            width: 1920,
            height: 1080,
            fps: 29.97,
            hasVideo: true,
            hasAudio: true,
            sampleRate: 48_000,
            channels: 2
        )
        let audioSource = XMEMLMediaSource(
            url: micURL,
            durationSeconds: 120.0,
            width: 1920,
            height: 1080,
            fps: 29.97,
            hasVideo: false,
            hasAudio: true,
            sampleRate: 48_000,
            channels: 2
        )

        let clip1 = ClipCandidate(
            id: "clip-01",
            title: "Q&A <Hook> \"Alpha\" '1'",
            hookText: "Why <speed> & \"focus\" win",
            rawStart: 10.0,
            rawEnd: 20.0,
            snappedStart: 10.0,
            snappedEnd: 20.0,
            tightBoundaryWarning: true,
            score: 91.5,
            reasons: ["Strong question hook", "matches brief: \"focus\""],
            approved: true
        )
        let clip2Rejected = ClipCandidate(
            id: "clip-02",
            title: "Rejected Tangent",
            hookText: "Should not appear",
            rawStart: 30.0,
            rawEnd: 45.0,
            snappedStart: 30.0,
            snappedEnd: 45.0,
            score: 40.0,
            approved: false
        )
        let clip3 = ClipCandidate(
            id: "clip-03",
            title: "Closing Story",
            hookText: "Here is what happened next",
            rawStart: 50.0,
            rawEnd: 65.0,
            snappedStart: 50.0,
            snappedEnd: 65.0,
            tightBoundaryWarning: false,
            score: 84.0,
            reasons: ["Clean sentence closure"],
            approved: true
        )

        let plan = EpisodeClipPlan(
            episodePath: videoURL.path,
            sourceFPS: 29.97,
            clips: [clip1, clip2Rejected, clip3]
        )

        let xml = try XMEMLExporter.export(
            plan: plan,
            videoSource: videoSource,
            audioSource: audioSource,
            layout: .both,
            sequenceName: "Café Launch"
        )

        // 1. Parses cleanly with Foundation XMLDocument
        let doc = try XMLDocument(xmlString: xml, options: [])
        XCTAssertEqual(doc.rootElement()?.name, "xmeml")
        XCTAssertEqual(doc.rootElement()?.attribute(forName: "version")?.stringValue, "4")

        // 2. Rejected clip excluded
        XCTAssertFalse(xml.contains("Rejected Tangent"))
        XCTAssertTrue(xml.contains("Closing Story"))

        // 3. Single full <file> declaration per unique file ID (both video and separate mic)
        let fullFileDecls = try doc.nodes(forXPath: "//file[pathurl]")
        XCTAssertEqual(fullFileDecls.count, 2, "Video and separate mic stream must each be declared fully exactly once")
        let pathURLs = try doc.nodes(forXPath: "//file/pathurl").compactMap(\.stringValue)
        XCTAssertTrue(pathURLs.contains { $0.hasPrefix("file://localhost/") && $0.contains("Caf%C3%A9%20Session/My%20Episode%201.mp4") })
        XCTAssertTrue(pathURLs.contains { $0.hasPrefix("file://localhost/") && $0.contains("Caf%C3%A9%20Session/My%20Episode%201-mic.wav") })

        // Subsequent file references must use empty <file id="..."/>
        let refFiles = try doc.nodes(forXPath: "//file[not(pathurl)]")
        XCTAssertGreaterThan(refFiles.count, 0)

        // 4. Separate video + audio clip items linked via <link>
        let linkNodes = try doc.nodes(forXPath: "//sequence[@id='sequence-selects']//clipitem/link")
        XCTAssertGreaterThanOrEqual(linkNodes.count, 6)

        // 5. String-out duration == sum of clip frame durations + 1-second gap (30 frames for 29.97/30)
        let tb = XMEMLTimebase(fps: 29.97)
        let c1Frames = tb.frames(for: 20.0) - tb.frames(for: 10.0)
        let c3Frames = tb.frames(for: 65.0) - tb.frames(for: 50.0)
        let expectedStringOutDuration = c1Frames + c3Frames + tb.timebase
        let selectsDurationNode = try doc.nodes(forXPath: "//sequence[@id='sequence-selects']/duration").first
        XCTAssertEqual(Int(selectsDurationNode?.stringValue ?? ""), expectedStringOutDuration)

        // 6. Both layout puts 3 sequences (1 Selects + 2 per-clip) inside a <bin>
        let binSequences = try doc.nodes(forXPath: "//bin/children/sequence")
        XCTAssertEqual(binSequences.count, 3)

        // 7. Markers escaped properly and carry hook, score, reasons, and tight flag
        let markerComments = try doc.nodes(forXPath: "//sequence[@id='sequence-selects']/marker/comment").compactMap(\.stringValue)
        XCTAssertEqual(markerComments.count, 2)
        XCTAssertTrue(markerComments[0].contains("Why <speed> & \"focus\" win"))
        XCTAssertTrue(markerComments[0].contains("Score: 91.5"))
        XCTAssertTrue(markerComments[0].contains("tight — check audio"))
        // Verify raw XML escaped &, <, "
        XCTAssertTrue(xml.contains("Q&amp;A &lt;Hook&gt; &quot;Alpha&quot; &apos;1&apos;"))
    }

    // MARK: - 7. Export Without Render, Source Bytes Unchanged & Exact XML == CSV Timecode Agreement

    func testExportTimelineXMLWorksWithoutRenderPreservesSourceAndMatchesCSVTimecodes() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchXMLEngine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let episodeURL = tmp.appendingPathComponent("Episode XML.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 4.0)
        let rawBytesBefore = try Data(contentsOf: episodeURL)

        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: episodeURL, fps: 29.97)
        let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)

        let pipeline = ClipPipelineEngine(editEngine: engine)
        let clipA = ClipCandidate(
            id: "clip-01",
            title: "Opening Hook",
            hookText: "First key idea",
            rawStart: 0.5,
            rawEnd: 2.1,
            snappedStart: 0.533,
            snappedEnd: 2.135,
            score: 88.0,
            approved: true
        )
        let clipB = ClipCandidate(
            id: "clip-02",
            title: "Closing Point",
            hookText: "Second key idea",
            rawStart: 2.4,
            rawEnd: 3.8,
            snappedStart: 2.402,
            snappedEnd: 3.804,
            score: 81.0,
            approved: true
        )
        let plan = EpisodeClipPlan(episodePath: episodeURL.path, sourceFPS: 29.97, clips: [clipA, clipB])
        try pipeline.saveClipPlan(plan, in: projectDir)

        // Export XML directly from clips-plan.json with NO render-results.json present
        let xmlOut = tmp.appendingPathComponent("exports/selects.xml")
        let writtenURL = try pipeline.exportTimelineXML(projectDir: projectDir, destination: xmlOut, layout: .stringOut)
        XCTAssertTrue(FileManager.default.fileExists(atPath: writtenURL.path))

        // Verify source file bytes are 100% unchanged
        XCTAssertEqual(try Data(contentsOf: episodeURL), rawBytesBefore)

        // Verify XML <in>/<out> frames match ClipPipelineEngine.formatPremiereTimecode (used by premiere-edit-list.csv)
        let doc = try XMLDocument(contentsOf: writtenURL, options: [])
        let videoClipItems = try doc.nodes(forXPath: "//sequence[@id='sequence-selects']/media/video/track/clipitem")
        XCTAssertEqual(videoClipItems.count, 2)

        let tb = XMEMLTimebase(fps: plan.sourceFPS)
        func timecodeToFrames(_ tc: String, timebase: Int) -> Int {
            let p = tc.split(separator: ":").compactMap { Int($0) }
            guard p.count == 4 else { return -1 }
            return ((p[0] * 3600) + (p[1] * 60) + p[2]) * timebase + p[3]
        }

        for (idx, clip) in [clipA, clipB].enumerated() {
            let item = videoClipItems[idx]
            let xmlIn = Int(try item.nodes(forXPath: "in").first?.stringValue ?? "") ?? -1
            let xmlOut = Int(try item.nodes(forXPath: "out").first?.stringValue ?? "") ?? -1
            let csvTCIn = ClipPipelineEngine.formatPremiereTimecode(clip.snappedStart, fps: plan.sourceFPS)
            let csvTCOut = ClipPipelineEngine.formatPremiereTimecode(clip.snappedEnd, fps: plan.sourceFPS)
            XCTAssertEqual(xmlIn, timecodeToFrames(csvTCIn, timebase: tb.timebase), "XML <in> frame must equal CSV timecode for \(clip.id)")
            XCTAssertEqual(xmlOut, timecodeToFrames(csvTCOut, timebase: tb.timebase), "XML <out> frame must equal CSV timecode for \(clip.id)")
        }

        // Verify exportClipDeliverables also writes <slug>-selects.xml and sets bundle.xmlPath
        let dummyMP4 = projectDir.appendingPathComponent("dummy-clip.mp4")
        try FileManager.default.copyItem(at: episodeURL, to: dummyMP4)
        let summary = ClipBatchRenderSummary(
            brandKitID: "kit-1",
            brandKitSlug: "starter",
            brandKitName: "Starter",
            outcomes: [
                ClipRenderOutcome(
                    clipID: clipA.id,
                    title: clipA.title,
                    hookText: clipA.hookText,
                    aspectRatio: "9:16",
                    cropMode: "zoom_to_speaker",
                    mp4Path: dummyMP4.path,
                    srtPath: "",
                    vttPath: "",
                    qaVerdict: "PASS",
                    blockedByQA: false,
                    sourceStart: clipA.snappedStart,
                    sourceEnd: clipA.snappedEnd,
                    durationSeconds: clipA.durationSeconds
                )
            ]
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(summary).write(to: ClipPipelineEngine.renderResultsURL(in: projectDir))

        let delivDir = tmp.appendingPathComponent("deliverables", isDirectory: true)
        let bundle = try pipeline.exportClipDeliverables(projectDir: projectDir, destinationDir: delivDir)
        let xmlBundlePath = try XCTUnwrap(bundle.xmlPath)
        XCTAssertTrue(xmlBundlePath.hasSuffix("-selects.xml"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: xmlBundlePath))
    }
}

// MARK: - QA Audit 2026-12-11 Regressions (P1-1 frame rate, P2-1 stream declarations)

extension ProjectMemoryBriefXMLTests {
    private func xmlDocument(_ url: URL) throws -> XMLDocument {
        try XMLDocument(contentsOf: url, options: [])
    }

    private func rates(_ doc: XMLDocument, xpath: String) throws -> [(timebase: Int, ntsc: String)] {
        try doc.nodes(forXPath: xpath).compactMap { node in
            guard let el = node as? XMLElement,
                  let tb = el.elements(forName: "timebase").first?.stringValue.flatMap({ Int($0) }),
                  let ntsc = el.elements(forName: "ntsc").first?.stringValue else { return nil }
            return (tb, ntsc)
        }
    }

    private func approvedPlan(episode: URL, fps: Double, start: Double, end: Double) -> EpisodeClipPlan {
        EpisodeClipPlan(
            episodePath: episode.path,
            sourceFPS: fps,
            clips: [ClipCandidate(id: "clip-01", title: "Late Hook", hookText: "Hook", rawStart: start, rawEnd: end, snappedStart: start, snappedEnd: end, score: 80)]
        )
    }

    private func assertLinksResolve(_ doc: XMLDocument, file: StaticString = #filePath, line: UInt = #line) throws {
        let ids = Set(try doc.nodes(forXPath: "//clipitem/@id").compactMap(\.stringValue))
        let refs = try doc.nodes(forXPath: "//link/linkclipref").compactMap(\.stringValue)
        for ref in refs {
            XCTAssertTrue(ids.contains(ref), "Unresolvable link \(ref)", file: file, line: line)
        }
    }

    func testNTSCSourceRateFlowsFromImportThroughScoringEntryPointToXMEMLAndCSV() async throws {
        let cases: [(num: Int32, den: Int32, timebase: Int)] = [(30000, 1001, 30), (24000, 1001, 24), (60000, 1001, 60)]
        for c in cases {
            let root = try QAAuditFixtures.makeTempDir("ntsc-\(c.timebase)")
            defer { try? FileManager.default.removeItem(at: root) }
            let episode = root.appendingPathComponent("Episode \(c.timebase)p.mp4")
            try await QAAuditFixtures.writeVideoOnlyMP4(
                to: episode,
                frameDuration: CMTime(value: CMTimeValue(c.den), timescale: c.num),
                frameCount: 90
            )
            let exact = Double(c.num) / Double(c.den)

            // Scoring entry point (Podcast Clips "Save & Score") initialises with no fps argument.
            let engine = CatchEditEngine()
            let (fresh, created) = try engine.initEditProject(takeURL: episode)
            XCTAssertTrue(created)
            XCTAssertEqual(fresh.fps, exact, accuracy: 1e-6, "fresh project must use the true source rate")
            XCTAssertEqual(fresh.fpsSource, "source")
            let projectDir = URL(fileURLWithPath: fresh.projectDir, isDirectory: true)

            // Simulate a project created by the old defaulting code, plus a plan scored from it.
            var legacy = fresh
            legacy.fps = Double(c.timebase)
            legacy.fpsSource = nil
            try engine.saveState(legacy, in: projectDir)
            let pipeline = ClipPipelineEngine(editEngine: engine)
            try pipeline.saveClipPlan(approvedPlan(episode: episode, fps: Double(c.timebase), start: 1.25, end: 2.5), in: projectDir)

            let (repaired, reCreated) = try engine.initEditProject(takeURL: episode)
            XCTAssertFalse(reCreated)
            XCTAssertEqual(repaired.fps, exact, accuracy: 1e-6, "defaulted rate must be repaired from source metadata")
            let edl = try engine.loadOrCreateEDL(state: repaired, in: projectDir)
            XCTAssertEqual(edl.fps, exact, accuracy: 1e-6)

            let xmlURL = root.appendingPathComponent("selects.xml")
            try pipeline.exportTimelineXML(projectDir: projectDir, destination: xmlURL, layout: .both)
            let doc = try xmlDocument(xmlURL)

            let fileRates = try rates(doc, xpath: "//file[pathurl]/rate")
            let seqRates = try rates(doc, xpath: "//sequence/rate")
            let clipRates = try rates(doc, xpath: "//clipitem/rate")
            XCTAssertEqual(fileRates.count, 1)
            XCTAssertGreaterThanOrEqual(seqRates.count, 2)
            for r in fileRates + seqRates + clipRates {
                XCTAssertEqual(r.timebase, c.timebase)
                XCTAssertEqual(r.ntsc, "TRUE", "\(c.num)/\(c.den) must export as NTSC everywhere")
            }

            // The plan (which drives the Premiere CSV/MD timecodes) now shares the same basis.
            let plan = try pipeline.loadClipPlan(in: projectDir)
            XCTAssertEqual(plan.sourceFPS, exact, accuracy: 1e-6)
            let tb = XMEMLTimebase(fps: plan.sourceFPS)
            let firstIn = try XCTUnwrap(doc.nodes(forXPath: "(//clipitem/in)[1]").first?.stringValue.flatMap { Int($0) })
            XCTAssertEqual(firstIn, tb.frames(for: 1.25))
            // A marker one hour in agrees with the CSV basis (NTSC drift is ~0.1% per hour).
            XCTAssertEqual(tb.frames(for: 3600), Int(floor(3600 * exact + 0.5)))
            XCTAssertNotEqual(tb.frames(for: 3600), c.timebase * 3600)
        }
    }

    func testExplicitFrameRateOverrideIsNeverRetimedFromSource() async throws {
        let root = try QAAuditFixtures.makeTempDir("fps-override")
        defer { try? FileManager.default.removeItem(at: root) }
        let episode = root.appendingPathComponent("override.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: episode, frameDuration: CMTime(value: 1001, timescale: 30000), frameCount: 30)
        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: episode, fps: 25)
        XCTAssertEqual(state.fps, 25)
        XCTAssertEqual(state.fpsSource, "override")
        let again = try engine.repairSourceFrameRateIfNeeded(projectDir: URL(fileURLWithPath: state.projectDir))
        XCTAssertEqual(again.fps, 25)
    }

    func testEngineXMLExportDeclaresOnlyProbedStreams() async throws {
        let root = try QAAuditFixtures.makeTempDir("xml-streams")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = CatchEditEngine()
        let pipeline = ClipPipelineEngine(editEngine: engine)

        func export(_ take: URL, mic: URL? = nil) throws -> XMLDocument {
            let (state, _) = try engine.initEditProject(takeURL: take)
            let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
            if let mic {
                var s = state
                s.streams.mic = mic.path
                try engine.saveState(s, in: dir)
            }
            try pipeline.saveClipPlan(approvedPlan(episode: take, fps: state.fps, start: 0.2, end: 0.9), in: dir)
            let out = root.appendingPathComponent("\(take.deletingPathExtension().lastPathComponent).xml")
            try pipeline.exportTimelineXML(projectDir: dir, destination: out, layout: .stringOut)
            return try xmlDocument(out)
        }

        // 1. Video-only footage: one picture track, zero audio tracks.
        let videoOnly = root.appendingPathComponent("video-only.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: videoOnly, frameDuration: CMTime(value: 1, timescale: 30), frameCount: 30)
        let v = try export(videoOnly)
        XCTAssertEqual(try v.nodes(forXPath: "//sequence/media/video/track").count, 1)
        XCTAssertEqual(try v.nodes(forXPath: "//sequence/media/audio/track").count, 0)
        XCTAssertEqual(try v.nodes(forXPath: "//file[pathurl]/media/audio").count, 0)
        try assertLinksResolve(v)

        // 2. Mono audio-only episode: no picture track, exactly one audio track.
        let audioOnly = root.appendingPathComponent("audio-only.wav")
        try QAAuditFixtures.writeSilentMonoWAV(to: audioOnly, seconds: 1.5)
        let a = try export(audioOnly)
        XCTAssertEqual(try a.nodes(forXPath: "//sequence/media/video/track").count, 0)
        XCTAssertEqual(try a.nodes(forXPath: "//sequence/media/audio/track").count, 1)
        XCTAssertEqual(try a.nodes(forXPath: "//file[pathurl]/media/video").count, 0)
        XCTAssertEqual(try a.nodes(forXPath: "//file[pathurl]/media/audio/channelcount").first?.stringValue, "1")
        try assertLinksResolve(a)

        // 3. Picture with a separate mono mic: picture from the MP4, one audio track from the WAV.
        let picture = root.appendingPathComponent("picture.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: picture, frameDuration: CMTime(value: 1, timescale: 30), frameCount: 30)
        let mic = root.appendingPathComponent("picture-mic.wav")
        try QAAuditFixtures.writeSilentMonoWAV(to: mic, seconds: 1.5)
        let pm = try export(picture, mic: mic)
        XCTAssertEqual(try pm.nodes(forXPath: "//sequence/media/video/track").count, 1)
        XCTAssertEqual(try pm.nodes(forXPath: "//sequence/media/audio/track").count, 1)
        XCTAssertEqual(try pm.nodes(forXPath: "//file[pathurl]").count, 2)
        try assertLinksResolve(pm)
    }
}
