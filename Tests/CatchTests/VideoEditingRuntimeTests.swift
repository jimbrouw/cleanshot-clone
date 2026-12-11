import XCTest
@testable import CatchCore

final class VideoEditingRuntimeTests: XCTestCase {

    private struct FakeProber: RuntimeCommandProber {
        let outputs: [String: RuntimeProbeOutput]

        func run(
            executable: String,
            arguments: [String],
            workingDirectory: URL?,
            environment: [String: String]
        ) -> RuntimeProbeOutput? {
            if let exact = outputs["\(executable) \(arguments.joined(separator: " "))"] {
                return exact
            }
            if let byBin = outputs[URL(fileURLWithPath: executable).lastPathComponent] {
                return byBin
            }
            return nil
        }
    }

    private func makeExecutableStub(in dir: URL, name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func makeFakeToolkit(in root: URL, withVideoQANodeModules: Bool) throws -> URL {
        let toolkit = root.appendingPathComponent("video-editor-agent", isDirectory: true)
        let editorDir = toolkit.appendingPathComponent("tools/editor", isDirectory: true)
        let qaDir = toolkit.appendingPathComponent("tools/video-qa/cli", isDirectory: true)
        try FileManager.default.createDirectory(at: editorDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: qaDir, withIntermediateDirectories: true)
        try "#!/usr/bin/env python3\n".write(to: editorDir.appendingPathComponent("editor.py"), atomically: true, encoding: .utf8)
        try "{}".write(to: toolkit.appendingPathComponent("tools/video-qa/package.json"), atomically: true, encoding: .utf8)
        try "// qa".write(to: qaDir.appendingPathComponent("qa-video.ts"), atomically: true, encoding: .utf8)
        if withVideoQANodeModules {
            try FileManager.default.createDirectory(
                at: toolkit.appendingPathComponent("tools/video-qa/node_modules", isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        return toolkit
    }

    func testSemVerParserHandlesToolVersionStrings() {
        XCTAssertEqual(RuntimeVersionParser.parseSemVer(from: "v24.22.0"), .init(major: 24, minor: 22, patch: 0))
        XCTAssertEqual(RuntimeVersionParser.parseSemVer(from: "Python 3.14.8"), .init(major: 3, minor: 14, patch: 8))
        XCTAssertEqual(RuntimeVersionParser.parseSemVer(from: "ffmpeg version 9.0.2 Copyright"), .init(major: 9, minor: 0, patch: 2))
        XCTAssertTrue(RuntimeVersionParser.SemVer(major: 20, minor: 0, patch: 0) > RuntimeVersionParser.SemVer(major: 18, minor: 19, patch: 1))
        XCTAssertTrue(RuntimeVersionParser.SemVer(major: 3, minor: 10, patch: 0) > RuntimeVersionParser.SemVer(major: 3, minor: 9, patch: 6))
    }

    func testLocalMacRuntimeDiscoversVendoredToolkitAndLocalTools() {
        let runtime = LocalMacVideoEditingRuntime(
            overridesProvider: { VideoEditingRuntimeOverrides() }
        )
        let report = runtime.diagnose()
        XCTAssertEqual(report.runtimeKind, .localMac)
        XCTAssertEqual(report.checks.count, VideoEditingToolID.allCases.count)
        let toolkitCheck = report.check(for: .toolkit)
        XCTAssertEqual(toolkitCheck?.status, .available)
        XCTAssertNotNil(report.toolkitRoot)
        XCTAssertTrue(report.toolkitRoot?.hasSuffix("Tools/video-editor-agent") == true)

        let env = runtime.subprocessEnvironment()
        XCTAssertEqual(env["CATCH_VIDEO_TOOLKIT_ROOT"], report.toolkitRoot)
        XCTAssertNotNil(env["PATH"])
    }

    func testRuntimeDoctorDetectsVersionMismatchAndProvidesStructuredRemediation() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchRuntimeMismatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let binDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let node = try makeExecutableStub(in: binDir, name: "node")
        let npx = try makeExecutableStub(in: binDir, name: "npx")
        let py = try makeExecutableStub(in: binDir, name: "python3")
        let ffmpeg = try makeExecutableStub(in: binDir, name: "ffmpeg")
        let ffprobe = try makeExecutableStub(in: binDir, name: "ffprobe")
        let toolkit = try makeFakeToolkit(in: tmp, withVideoQANodeModules: false)

        let prober = FakeProber(outputs: [
            "node": RuntimeProbeOutput(exitCode: 0, stdout: "v18.19.0"),
            "python3": RuntimeProbeOutput(exitCode: 0, stdout: "Python 3.9.6"),
            "ffmpeg": RuntimeProbeOutput(exitCode: 0, stdout: "ffmpeg version 7.1.0"),
            "ffprobe": RuntimeProbeOutput(exitCode: 0, stdout: "ffprobe version 7.1.0")
        ])

        var overrides = VideoEditingRuntimeOverrides()
        overrides[.node] = node.path
        overrides[.npx] = npx.path
        overrides[.python3] = py.path
        overrides[.ffmpeg] = ffmpeg.path
        overrides[.ffprobe] = ffprobe.path
        overrides[.toolkit] = toolkit.path

        let frozenOverrides = overrides
        let runtime = LocalMacVideoEditingRuntime(
            overridesProvider: { frozenOverrides },
            environment: [:],
            extraSearchDirectories: [],
            includeSystemSearchDirectories: false,
            toolkitSearchRoots: [],
            prober: prober
        )

        let report = runtime.diagnose()
        XCTAssertEqual(report.overallStatus, .missingRequired)
        XCTAssertEqual(report.check(for: .node)?.status, .versionMismatch)
        XCTAssertEqual(report.check(for: .node)?.version, "18.19.0")
        XCTAssertEqual(report.check(for: .python3)?.status, .versionMismatch)
        XCTAssertEqual(report.check(for: .python3)?.version, "3.9.6")
        XCTAssertEqual(report.check(for: .ffmpeg)?.status, .available)
        XCTAssertEqual(report.check(for: .videoQA)?.status, .misconfigured)
        XCTAssertFalse(report.capabilities.canRenderHyperFrames)
        XCTAssertFalse(report.capabilities.canRunVideoQA)

        let missingIDs = Set(report.missingDependencies.map(\.toolID))
        XCTAssertTrue(missingIDs.contains(.node))
        XCTAssertTrue(missingIDs.contains(.python3))
        XCTAssertTrue(missingIDs.contains(.videoQA))
        XCTAssertEqual(report.check(for: .node)?.remediation?.settingsOverrideKey, "videoEditingRuntimeOverrides.node")
    }

    func testRuntimeDoctorReadyWithNpxFallbackAndSettingsOverridePersistence() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchRuntimeReady-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let binDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let node = try makeExecutableStub(in: binDir, name: "node")
        let npx = try makeExecutableStub(in: binDir, name: "npx")
        let py = try makeExecutableStub(in: binDir, name: "python3")
        let ffmpeg = try makeExecutableStub(in: binDir, name: "ffmpeg")
        let ffprobe = try makeExecutableStub(in: binDir, name: "ffprobe")
        let toolkit = try makeFakeToolkit(in: tmp, withVideoQANodeModules: true)

        let suiteName = "com.catchapp.tests.runtime.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults)
        settings.videoEditingRuntimeOverrides = VideoEditingRuntimeOverrides(
            toolkitRootPath: toolkit.path,
            nodePath: node.path,
            npxPath: npx.path,
            ffmpegPath: ffmpeg.path,
            ffprobePath: ffprobe.path,
            python3Path: py.path
        )

        // Verify persistence across SettingsStore reload
        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.videoEditingRuntimeOverrides[.node], node.path)
        XCTAssertEqual(reloaded.videoEditingRuntimeOverrides[.toolkit], toolkit.path)

        let prober = FakeProber(outputs: [
            "\(node.path) -v": RuntimeProbeOutput(exitCode: 0, stdout: "v22.12.0"),
            "\(node.path) -e for (const p of ['tsx','typescript','dotenv','zod']) require.resolve(p)": RuntimeProbeOutput(exitCode: 0, stdout: ""),
            "python3": RuntimeProbeOutput(exitCode: 0, stdout: "Python 3.12.3"),
            "ffmpeg": RuntimeProbeOutput(exitCode: 0, stdout: "ffmpeg version 8.0.1"),
            "ffprobe": RuntimeProbeOutput(exitCode: 0, stdout: "ffprobe version 8.0.1")
        ])

        let reloadedOverrides = reloaded.videoEditingRuntimeOverrides
        let runtime = LocalMacVideoEditingRuntime(
            overridesProvider: { reloadedOverrides },
            environment: [:],
            extraSearchDirectories: [],
            includeSystemSearchDirectories: false,
            toolkitSearchRoots: [],
            prober: prober
        )

        let report = runtime.diagnose()
        XCTAssertEqual(report.overallStatus, .ready)
        XCTAssertTrue(report.missingDependencies.isEmpty)
        XCTAssertTrue(report.capabilities.canEditDeclaratively)
        XCTAssertTrue(report.capabilities.canTranscribeLocally)
        XCTAssertTrue(report.capabilities.canTightenPauses)
        XCTAssertTrue(report.capabilities.canRenderHyperFrames)
        XCTAssertTrue(report.capabilities.canRunVideoQA)
        XCTAssertTrue(report.capabilities.canServeLocalReview)

        let hf = runtime.resolve(.hyperframes)
        XCTAssertEqual(hf.source, .npxFallback)
        XCTAssertEqual(hf.commandArguments(appending: ["render"]), ["hyperframes", "render"])

        let whisper = runtime.resolve(.whisper)
        XCTAssertEqual(whisper.source, .npxFallback)
        XCTAssertEqual(whisper.commandArguments(appending: ["clip.wav"]), ["hyperframes", "transcribe", "clip.wav"])
    }

    func testBundledAppRuntimeAdapterResolvesBundledHelpersWithoutHostPath() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchBundledRuntime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let helpers = tmp.appendingPathComponent("Helpers", isDirectory: true)
        let helpersBin = helpers.appendingPathComponent("bin", isDirectory: true)
        let managed = tmp.appendingPathComponent("Managed", isDirectory: true)
        try FileManager.default.createDirectory(at: helpersBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)

        let bundledFFmpeg = try makeExecutableStub(in: helpersBin, name: "ffmpeg")
        let bundledToolkit = try makeFakeToolkit(in: helpers, withVideoQANodeModules: true)

        let runtime = BundledAppVideoEditingRuntime(
            helpersDirectory: helpers,
            managedRuntimeDirectory: managed,
            fallbackRuntime: nil
        )

        XCTAssertEqual(runtime.runtimeKind, .bundledApp)
        let resolvedFFmpeg = runtime.resolve(.ffmpeg)
        XCTAssertTrue(resolvedFFmpeg.isAvailable)
        XCTAssertEqual(resolvedFFmpeg.source, .bundled)
        XCTAssertEqual(resolvedFFmpeg.path, bundledFFmpeg.path)

        let resolvedToolkit = runtime.resolve(.toolkit)
        XCTAssertTrue(resolvedToolkit.isAvailable)
        XCTAssertEqual(resolvedToolkit.source, .bundled)
        XCTAssertEqual(resolvedToolkit.path, bundledToolkit.path)

        let resolvedQA = runtime.resolve(.videoQA)
        XCTAssertTrue(resolvedQA.isAvailable)
        XCTAssertEqual(resolvedQA.source, .bundled)
    }
}

// MARK: - QA Audit 2026-12-11 Regressions (P1-4 pipe drain)

extension VideoEditingRuntimeTests {
    func testProberDrainsOutputBeyondPipeCapacityOnBothStreams() {
        // ~3 MiB to each stream, far beyond the 64 KiB pipe buffer, then end markers.
        let script = """
        head -c 3145728 /dev/zero | tr '\\0' 'o'; echo; echo END_OUT
        head -c 3145728 /dev/zero | tr '\\0' 'e' 1>&2; echo 1>&2; echo END_ERR 1>&2
        exit 0
        """
        let prober = SystemRuntimeCommandProber(timeoutSeconds: 30)
        let started = Date()
        let out = prober.run(executable: "/bin/sh", arguments: ["-c", script], workingDirectory: nil, environment: ["PATH": "/usr/bin:/bin"])
        let result = try? XCTUnwrap(out, "a verbose child that exits 0 must not be reported as a timeout")
        XCTAssertEqual(result?.exitCode, 0)
        XCTAssertTrue(result?.stdout.hasSuffix("END_OUT") ?? false)
        XCTAssertTrue(result?.stderr.hasSuffix("END_ERR") ?? false)
        XCTAssertGreaterThan(result?.stdout.count ?? 0, 3_000_000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 25)
    }

    func testProberStillTimesOutAGenuinelySlowChild() {
        let prober = SystemRuntimeCommandProber(timeoutSeconds: 0.5)
        let started = Date()
        let out = prober.run(executable: "/bin/sh", arguments: ["-c", "echo started; sleep 30"], workingDirectory: nil, environment: ["PATH": "/usr/bin:/bin"])
        XCTAssertNil(out)
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "timeout must reap the child and join readers promptly")
    }
}
