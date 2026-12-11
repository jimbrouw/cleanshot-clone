import Foundation

// MARK: - Runtime Abstraction Types (Phase 1 Local Mac + Phase 2 Distributable Catch.app)

public enum VideoEditingRuntimeKind: String, Codable, Equatable, Sendable {
    case localMac = "local_mac"
    case bundledApp = "bundled_app"
    case managedDownload = "managed_download"
}

public enum VideoEditingToolID: String, Codable, CaseIterable, Hashable, Sendable {
    case toolkit
    case node
    case npx
    case hyperframes
    case ffmpeg
    case ffprobe
    case python3
    case whisper
    case videoQA = "video_qa"
    case claude
    case codex
    case gemini

    public var displayName: String {
        switch self {
        case .toolkit: return "Video Editor Toolkit"
        case .node: return "Node.js 20+"
        case .npx: return "npx"
        case .hyperframes: return "HyperFrames CLI"
        case .ffmpeg: return "FFmpeg"
        case .ffprobe: return "FFprobe"
        case .python3: return "Python 3.10+"
        case .whisper: return "Whisper Transcriber"
        case .videoQA: return "Video QA Engine"
        case .claude: return "Claude Code CLI"
        case .codex: return "Codex CLI"
        case .gemini: return "Gemini CLI"
        }
    }

    public var settingsOverrideKey: String {
        "videoEditingRuntimeOverrides.\(rawValue)"
    }
}

public enum RuntimeToolRequirement: String, Codable, Equatable, Sendable {
    case required
    case recommended
    case optional
}

public enum RuntimeToolStatus: String, Codable, Equatable, Sendable {
    case available
    case versionMismatch = "version_mismatch"
    case missing
    case misconfigured
}

public enum RuntimeResolutionSource: String, Codable, Equatable, Sendable {
    case settingsOverride = "settings_override"
    case environmentOverride = "environment_override"
    case bundled
    case managed
    case toolkitLocal = "toolkit_local"
    case homebrew
    case systemPath = "system_path"
    case npxFallback = "npx_fallback"
    case notFound = "not_found"
}

public enum RuntimeDoctorOverallStatus: String, Codable, Equatable, Sendable {
    case ready
    case degraded
    case missingRequired = "missing_required"
}

public struct RuntimeRemediationItem: Codable, Equatable, Sendable {
    public let toolID: VideoEditingToolID
    public let title: String
    public let severity: RuntimeToolRequirement
    public let reason: String
    public let suggestedCommand: String
    public let settingsOverrideKey: String
    public let canAutoProvision: Bool

    public init(
        toolID: VideoEditingToolID,
        title: String,
        severity: RuntimeToolRequirement,
        reason: String,
        suggestedCommand: String,
        settingsOverrideKey: String,
        canAutoProvision: Bool
    ) {
        self.toolID = toolID
        self.title = title
        self.severity = severity
        self.reason = reason
        self.suggestedCommand = suggestedCommand
        self.settingsOverrideKey = settingsOverrideKey
        self.canAutoProvision = canAutoProvision
    }
}

public struct RuntimeToolCheck: Codable, Equatable, Sendable {
    public let id: VideoEditingToolID
    public let displayName: String
    public let requirement: RuntimeToolRequirement
    public let status: RuntimeToolStatus
    public let resolvedPath: String?
    public let version: String?
    public let minimumVersion: String?
    public let source: RuntimeResolutionSource
    public let diagnostic: String
    public let remediation: RuntimeRemediationItem?

    public init(
        id: VideoEditingToolID,
        displayName: String,
        requirement: RuntimeToolRequirement,
        status: RuntimeToolStatus,
        resolvedPath: String?,
        version: String?,
        minimumVersion: String?,
        source: RuntimeResolutionSource,
        diagnostic: String,
        remediation: RuntimeRemediationItem?
    ) {
        self.id = id
        self.displayName = displayName
        self.requirement = requirement
        self.status = status
        self.resolvedPath = resolvedPath
        self.version = version
        self.minimumVersion = minimumVersion
        self.source = source
        self.diagnostic = diagnostic
        self.remediation = remediation
    }

    public var isAvailable: Bool { status == .available }
}

public struct VideoEditingCapabilities: Codable, Equatable, Sendable {
    public let canEditDeclaratively: Bool
    public let canTranscribeLocally: Bool
    public let canTightenPauses: Bool
    public let canRenderHyperFrames: Bool
    public let canRunVideoQA: Bool
    public let canServeLocalReview: Bool

    public init(
        canEditDeclaratively: Bool,
        canTranscribeLocally: Bool,
        canTightenPauses: Bool,
        canRenderHyperFrames: Bool,
        canRunVideoQA: Bool,
        canServeLocalReview: Bool
    ) {
        self.canEditDeclaratively = canEditDeclaratively
        self.canTranscribeLocally = canTranscribeLocally
        self.canTightenPauses = canTightenPauses
        self.canRenderHyperFrames = canRenderHyperFrames
        self.canRunVideoQA = canRunVideoQA
        self.canServeLocalReview = canServeLocalReview
    }
}

public struct VideoEditingDoctorReport: Codable, Equatable, Sendable {
    public let runtimeKind: VideoEditingRuntimeKind
    public let checkedAt: Date
    public let overallStatus: RuntimeDoctorOverallStatus
    public let toolkitRoot: String?
    public let checks: [RuntimeToolCheck]
    public let capabilities: VideoEditingCapabilities
    public let missingDependencies: [RuntimeRemediationItem]

    public init(
        runtimeKind: VideoEditingRuntimeKind,
        checkedAt: Date = Date(),
        overallStatus: RuntimeDoctorOverallStatus,
        toolkitRoot: String?,
        checks: [RuntimeToolCheck],
        capabilities: VideoEditingCapabilities,
        missingDependencies: [RuntimeRemediationItem]
    ) {
        self.runtimeKind = runtimeKind
        self.checkedAt = checkedAt
        self.overallStatus = overallStatus
        self.toolkitRoot = toolkitRoot
        self.checks = checks
        self.capabilities = capabilities
        self.missingDependencies = missingDependencies
    }

    public func check(for id: VideoEditingToolID) -> RuntimeToolCheck? {
        checks.first { $0.id == id }
    }

    public func jsonDictionary() -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }
}

public struct ResolvedRuntimeTool: Codable, Equatable, Sendable {
    public let toolID: VideoEditingToolID
    public let path: String?
    public let argumentsPrefix: [String]
    public let source: RuntimeResolutionSource
    public let version: String?
    public let isAvailable: Bool

    public init(
        toolID: VideoEditingToolID,
        path: String?,
        argumentsPrefix: [String] = [],
        source: RuntimeResolutionSource,
        version: String? = nil,
        isAvailable: Bool
    ) {
        self.toolID = toolID
        self.path = path
        self.argumentsPrefix = argumentsPrefix
        self.source = source
        self.version = version
        self.isAvailable = isAvailable
    }

    public func commandArguments(appending args: [String]) -> [String] {
        argumentsPrefix + args
    }
}

public struct VideoEditingRuntimeOverrides: Codable, Equatable, Sendable {
    public var toolkitRootPath: String?
    public var nodePath: String?
    public var npxPath: String?
    public var hyperframesPath: String?
    public var ffmpegPath: String?
    public var ffprobePath: String?
    public var python3Path: String?
    public var whisperPath: String?
    public var videoQAPath: String?
    public var claudePath: String?
    public var codexPath: String?
    public var geminiPath: String?

    public init(
        toolkitRootPath: String? = nil,
        nodePath: String? = nil,
        npxPath: String? = nil,
        hyperframesPath: String? = nil,
        ffmpegPath: String? = nil,
        ffprobePath: String? = nil,
        python3Path: String? = nil,
        whisperPath: String? = nil,
        videoQAPath: String? = nil,
        claudePath: String? = nil,
        codexPath: String? = nil,
        geminiPath: String? = nil
    ) {
        self.toolkitRootPath = toolkitRootPath
        self.nodePath = nodePath
        self.npxPath = npxPath
        self.hyperframesPath = hyperframesPath
        self.ffmpegPath = ffmpegPath
        self.ffprobePath = ffprobePath
        self.python3Path = python3Path
        self.whisperPath = whisperPath
        self.videoQAPath = videoQAPath
        self.claudePath = claudePath
        self.codexPath = codexPath
        self.geminiPath = geminiPath
    }

    public subscript(_ id: VideoEditingToolID) -> String? {
        get {
            let raw: String?
            switch id {
            case .toolkit: raw = toolkitRootPath
            case .node: raw = nodePath
            case .npx: raw = npxPath
            case .hyperframes: raw = hyperframesPath
            case .ffmpeg: raw = ffmpegPath
            case .ffprobe: raw = ffprobePath
            case .python3: raw = python3Path
            case .whisper: raw = whisperPath
            case .videoQA: raw = videoQAPath
            case .claude: raw = claudePath
            case .codex: raw = codexPath
            case .gemini: raw = geminiPath
            }
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = (trimmed?.isEmpty == false) ? trimmed : nil
            switch id {
            case .toolkit: toolkitRootPath = cleaned
            case .node: nodePath = cleaned
            case .npx: npxPath = cleaned
            case .hyperframes: hyperframesPath = cleaned
            case .ffmpeg: ffmpegPath = cleaned
            case .ffprobe: ffprobePath = cleaned
            case .python3: python3Path = cleaned
            case .whisper: whisperPath = cleaned
            case .videoQA: videoQAPath = cleaned
            case .claude: claudePath = cleaned
            case .codex: codexPath = cleaned
            case .gemini: geminiPath = cleaned
            }
        }
    }

    public var isEmpty: Bool {
        VideoEditingToolID.allCases.allSatisfy { self[$0] == nil }
    }
}

// MARK: - Protocol

public protocol VideoEditingRuntime: Sendable {
    var runtimeKind: VideoEditingRuntimeKind { get }
    func diagnose() -> VideoEditingDoctorReport
    func resolve(_ tool: VideoEditingToolID) -> ResolvedRuntimeTool
    func subprocessEnvironment() -> [String: String]
}

public extension VideoEditingRuntime {
    func availableAgentCLIs() -> [ResolvedRuntimeTool] {
        VideoEditingToolID.agentCLIs
            .map { resolve($0) }
            .filter(\.isAvailable)
    }

    func preferredAgentCLI(preferred: VideoEditingToolID? = nil) -> ResolvedRuntimeTool? {
        if let preferred, VideoEditingToolID.agentCLIs.contains(preferred) {
            let resolved = resolve(preferred)
            if resolved.isAvailable { return resolved }
        }
        return availableAgentCLIs().first
    }
}

// MARK: - Process Probing Abstraction (Offline-Only, Testable)

public struct RuntimeProbeOutput: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var combinedOutput: String {
        [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

public protocol RuntimeCommandProber: Sendable {
    func run(
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String]
    ) -> RuntimeProbeOutput?
}

public struct SystemRuntimeCommandProber: RuntimeCommandProber {
    public let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 5.0) {
        self.timeoutSeconds = timeoutSeconds
    }

    public func run(
        executable: String,
        arguments: [String],
        workingDirectory: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RuntimeProbeOutput? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        do {
            try process.run()
        } catch {
            return nil
        }

        // Drain both pipes concurrently from launch: a child that fills a 64 KiB pipe buffer
        // would otherwise block forever and be reported as a timeout.
        let stdoutReader = PipeDrain(handle: stdoutPipe.fileHandleForReading, limit: Self.retainedOutputLimit)
        let stderrReader = PipeDrain(handle: stderrPipe.fileHandleForReading, limit: Self.retainedOutputLimit)
        stdoutReader.start()
        stderrReader.start()

        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 2.0) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 2.0)
            }
            // Join the readers so no thread outlives the reaped child.
            _ = stdoutReader.join(timeout: 2.0)
            _ = stderrReader.join(timeout: 2.0)
            return nil
        }

        let outData = stdoutReader.join(timeout: 5.0)
        let errData = stderrReader.join(timeout: 5.0)
        return RuntimeProbeOutput(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
            stderr: String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Diagnostics retained per stream. Head and tail are kept so end-of-run markers survive.
    static let retainedOutputLimit = 8 * 1024 * 1024
}

/// Reads a pipe to EOF on a background thread, retaining at most `limit` bytes
/// (the first half and the most recent half) so verbose tools can't exhaust memory.
final class PipeDrain: @unchecked Sendable {
    private let handle: FileHandle
    private let limit: Int
    private let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var head = Data()
    private var tail = Data()
    private var droppedBytes = 0

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = max(1024, limit)
    }

    func start() {
        let thread = Thread { [self] in
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                append(chunk)
            }
            finished.signal()
        }
        thread.stackSize = 256 * 1024
        thread.start()
    }

    private func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        let half = limit / 2
        if head.count < half {
            let take = min(half - head.count, chunk.count)
            head.append(chunk.prefix(take))
            if take == chunk.count { return }
            tail.append(chunk.dropFirst(take))
        } else {
            tail.append(chunk)
        }
        if tail.count > half {
            let excess = tail.count - half
            droppedBytes += excess
            tail = Data(tail.suffix(half))
        }
    }

    /// Waits for EOF (up to `timeout`) and returns the retained bytes.
    func join(timeout: TimeInterval) -> Data {
        _ = finished.wait(timeout: .now() + timeout)
        lock.lock(); defer { lock.unlock() }
        if droppedBytes > 0 {
            return head + Data("\n…[\(droppedBytes) bytes of output omitted]…\n".utf8) + tail
        }
        return head + tail
    }
}

// MARK: - Version Parsing Helpers

public enum RuntimeVersionParser {
    public struct SemVer: Equatable, Comparable, Sendable {
        public let major: Int
        public let minor: Int
        public let patch: Int

        public init(major: Int, minor: Int, patch: Int = 0) {
            self.major = major
            self.minor = minor
            self.patch = patch
        }

        public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            return lhs.patch < rhs.patch
        }

        public var string: String { "\(major).\(minor).\(patch)" }
    }

    public static func parseSemVer(from text: String) -> SemVer? {
        let pattern = #"v?(\d+)\.(\d+)(?:\.(\d+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        func group(_ idx: Int) -> Int? {
            guard match.numberOfRanges > idx,
                  let range = Range(match.range(at: idx), in: text) else { return nil }
            return Int(text[range])
        }
        guard let major = group(1), let minor = group(2) else { return nil }
        return SemVer(major: major, minor: minor, patch: group(3) ?? 0)
    }
}

// MARK: - Phase 1: Local Mac Video Editing Runtime

public final class LocalMacVideoEditingRuntime: VideoEditingRuntime, @unchecked Sendable {
    public static let shared = LocalMacVideoEditingRuntime()

    public let runtimeKind: VideoEditingRuntimeKind = .localMac

    private let overridesProvider: @Sendable () -> VideoEditingRuntimeOverrides
    private let environment: [String: String]
    private let extraSearchDirectories: [String]
    private let includeSystemSearchDirectories: Bool
    private let toolkitSearchRoots: [URL]
    private let prober: RuntimeCommandProber

    public init(
        overridesProvider: @escaping @Sendable () -> VideoEditingRuntimeOverrides = {
            SettingsStore.shared.videoEditingRuntimeOverrides
        },
        environment: [String: String] = ProcessInfo.processInfo.environment,
        extraSearchDirectories: [String] = [],
        includeSystemSearchDirectories: Bool = true,
        toolkitSearchRoots: [URL] = LocalMacVideoEditingRuntime.defaultToolkitSearchRoots(),
        prober: RuntimeCommandProber = SystemRuntimeCommandProber()
    ) {
        self.overridesProvider = overridesProvider
        self.environment = environment
        self.extraSearchDirectories = extraSearchDirectories
        self.includeSystemSearchDirectories = includeSystemSearchDirectories
        self.toolkitSearchRoots = toolkitSearchRoots
        self.prober = prober
    }

    public static func defaultToolkitSearchRoots() -> [URL] {
        var roots: [URL] = []
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        roots.append(cwd.appendingPathComponent("Tools/video-editor-agent", isDirectory: true))
        // Walk up from current source tree / executable bundle in development builds
        if let bundleRes = Bundle.main.resourceURL {
            roots.append(bundleRes.appendingPathComponent("Tools/video-editor-agent", isDirectory: true))
            roots.append(bundleRes.appendingPathComponent("video-editor-agent", isDirectory: true))
        }
        let execDir = Bundle.main.bundleURL.deletingLastPathComponent()
        roots.append(execDir.appendingPathComponent("Tools/video-editor-agent", isDirectory: true))
        // Repo root fallback for SwiftPM test / CLI invocations from nested build paths
        let sourceTreeRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Editing
            .deletingLastPathComponent() // CatchCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // repo root
        roots.append(sourceTreeRoot.appendingPathComponent("Tools/video-editor-agent", isDirectory: true))
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            roots.append(
                appSupport
                    .appendingPathComponent("Catch", isDirectory: true)
                    .appendingPathComponent("Tools", isDirectory: true)
                    .appendingPathComponent("video-editor-agent", isDirectory: true)
            )
        }
        var unique: [URL] = []
        var seen = Set<String>()
        for url in roots {
            let std = url.standardizedFileURL.path
            if seen.insert(std).inserted {
                unique.append(url.standardizedFileURL)
            }
        }
        return unique
    }

    public func resolve(_ tool: VideoEditingToolID) -> ResolvedRuntimeTool {
        let overrides = overridesProvider()
        switch tool {
        case .toolkit:
            return resolveToolkit(overrides: overrides)
        case .node:
            return resolveNode(overrides: overrides)
        case .npx:
            return resolveNpx(overrides: overrides, resolvedNode: resolveNode(overrides: overrides))
        case .hyperframes:
            let toolkit = resolveToolkit(overrides: overrides)
            let node = resolveNode(overrides: overrides)
            let npx = resolveNpx(overrides: overrides, resolvedNode: node)
            return resolveHyperFrames(overrides: overrides, toolkit: toolkit, node: node, npx: npx)
        case .ffmpeg:
            return resolveBinaryTool(id: .ffmpeg, names: ["ffmpeg"], envKeys: ["FFMPEG_PATH", "FFMPEG"], overrides: overrides)
        case .ffprobe:
            return resolveBinaryTool(id: .ffprobe, names: ["ffprobe"], envKeys: ["FFPROBE_PATH", "FFPROBE"], overrides: overrides)
        case .python3:
            return resolvePython3(overrides: overrides)
        case .whisper:
            let toolkit = resolveToolkit(overrides: overrides)
            let node = resolveNode(overrides: overrides)
            let npx = resolveNpx(overrides: overrides, resolvedNode: node)
            let hf = resolveHyperFrames(overrides: overrides, toolkit: toolkit, node: node, npx: npx)
            return resolveWhisper(overrides: overrides, hyperframes: hf)
        case .videoQA:
            let toolkit = resolveToolkit(overrides: overrides)
            let node = resolveNode(overrides: overrides)
            return resolveVideoQA(overrides: overrides, toolkit: toolkit, node: node)
        case .claude:
            return resolveBinaryTool(id: .claude, names: ["claude"], envKeys: ["CLAUDE_BIN", "CLAUDE_PATH"], overrides: overrides)
        case .codex:
            return resolveBinaryTool(id: .codex, names: ["codex"], envKeys: ["CODEX_BIN", "CODEX_PATH"], overrides: overrides)
        case .gemini:
            return resolveBinaryTool(id: .gemini, names: ["gemini"], envKeys: ["GEMINI_CLI_BIN", "GEMINI_CLI_PATH"], overrides: overrides)
        }
    }

    public func diagnose() -> VideoEditingDoctorReport {
        let overrides = overridesProvider()
        let toolkit = resolveToolkit(overrides: overrides)
        let node = resolveNode(overrides: overrides)
        let npx = resolveNpx(overrides: overrides, resolvedNode: node)
        let hyperframes = resolveHyperFrames(overrides: overrides, toolkit: toolkit, node: node, npx: npx)
        let ffmpeg = resolveBinaryTool(id: .ffmpeg, names: ["ffmpeg"], envKeys: ["FFMPEG_PATH", "FFMPEG"], overrides: overrides)
        let ffprobe = resolveBinaryTool(id: .ffprobe, names: ["ffprobe"], envKeys: ["FFPROBE_PATH", "FFPROBE"], overrides: overrides)
        let python3 = resolvePython3(overrides: overrides)
        let whisper = resolveWhisper(overrides: overrides, hyperframes: hyperframes)
        let videoQA = resolveVideoQA(overrides: overrides, toolkit: toolkit, node: node)
        let claude = resolveBinaryTool(id: .claude, names: ["claude"], envKeys: ["CLAUDE_BIN", "CLAUDE_PATH"], overrides: overrides)
        let codex = resolveBinaryTool(id: .codex, names: ["codex"], envKeys: ["CODEX_BIN", "CODEX_PATH"], overrides: overrides)
        let gemini = resolveBinaryTool(id: .gemini, names: ["gemini"], envKeys: ["GEMINI_CLI_BIN", "GEMINI_CLI_PATH"], overrides: overrides)

        var checks: [RuntimeToolCheck] = []
        checks.append(makeToolkitCheck(toolkit, overrides: overrides))
        checks.append(makeNodeCheck(node, overrides: overrides))
        checks.append(makeNpxCheck(npx, overrides: overrides))
        checks.append(makeHyperFramesCheck(hyperframes, toolkit: toolkit, overrides: overrides))
        checks.append(makeFFmpegCheck(ffmpeg, overrides: overrides))
        checks.append(makeFFprobeCheck(ffprobe, overrides: overrides))
        checks.append(makePythonCheck(python3, overrides: overrides))
        checks.append(makeWhisperCheck(whisper, overrides: overrides))
        checks.append(makeVideoQACheck(videoQA, toolkit: toolkit, node: node, overrides: overrides))
        checks.append(makeAgentCLICheck(claude, id: .claude, overrides: overrides))
        checks.append(makeAgentCLICheck(codex, id: .codex, overrides: overrides))
        checks.append(makeAgentCLICheck(gemini, id: .gemini, overrides: overrides))

        let missing = checks.compactMap(\.remediation)
        let hasMissingRequired = checks.contains { $0.requirement == .required && !$0.isAvailable }
        let hasAnyProblem = checks.contains { $0.requirement != .optional && !$0.isAvailable }
        let overall: RuntimeDoctorOverallStatus = hasMissingRequired ? .missingRequired : (hasAnyProblem ? .degraded : .ready)

        let toolkitOK = checks.first { $0.id == .toolkit }?.isAvailable ?? false
        let nodeOK = checks.first { $0.id == .node }?.isAvailable ?? false
        let hfOK = checks.first { $0.id == .hyperframes }?.isAvailable ?? false
        let ffmpegOK = checks.first { $0.id == .ffmpeg }?.isAvailable ?? false
        let ffprobeOK = checks.first { $0.id == .ffprobe }?.isAvailable ?? false
        let pythonOK = checks.first { $0.id == .python3 }?.isAvailable ?? false
        let whisperOK = checks.first { $0.id == .whisper }?.isAvailable ?? false
        let qaOK = checks.first { $0.id == .videoQA }?.isAvailable ?? false

        let capabilities = VideoEditingCapabilities(
            canEditDeclaratively: toolkitOK && pythonOK,
            canTranscribeLocally: whisperOK,
            canTightenPauses: toolkitOK && pythonOK && ffmpegOK && ffprobeOK,
            canRenderHyperFrames: nodeOK && hfOK && ffmpegOK,
            canRunVideoQA: nodeOK && qaOK && ffmpegOK && ffprobeOK,
            canServeLocalReview: toolkitOK && pythonOK
        )

        return VideoEditingDoctorReport(
            runtimeKind: runtimeKind,
            checkedAt: Date(),
            overallStatus: overall,
            toolkitRoot: toolkit.path,
            checks: checks,
            capabilities: capabilities,
            missingDependencies: missing
        )
    }

    public func subprocessEnvironment() -> [String: String] {
        var env = environment
        let resolvedNode = resolve(.node)
        let resolvedFFmpeg = resolve(.ffmpeg)
        let resolvedFFprobe = resolve(.ffprobe)
        let resolvedWhisper = resolve(.whisper)
        let resolvedToolkit = resolve(.toolkit)
        let resolvedPython = resolve(.python3)

        var pathEntries: [String] = []
        for tool in [resolvedNode, resolvedFFmpeg, resolvedFFprobe, resolvedPython, resolvedWhisper] {
            if let path = tool.path {
                let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
                if !pathEntries.contains(dir) {
                    pathEntries.append(dir)
                }
            }
        }
        for standardDir in ["/opt/homebrew/bin", "/usr/local/bin"] where !pathEntries.contains(standardDir) {
            pathEntries.append(standardDir)
        }
        if let existing = env["PATH"], !existing.isEmpty {
            for part in existing.split(separator: ":").map(String.init) where !pathEntries.contains(part) {
                pathEntries.append(part)
            }
        }
        env["PATH"] = pathEntries.joined(separator: ":")
        if let p = resolvedFFmpeg.path {
            env["FFMPEG"] = p
            env["FFMPEG_PATH"] = p
        }
        if let p = resolvedFFprobe.path {
            env["FFPROBE"] = p
            env["FFPROBE_PATH"] = p
        }
        if let p = resolvedWhisper.path, resolvedWhisper.source != .npxFallback {
            env["WHISPER_CLI"] = p
        }
        if let p = resolvedToolkit.path {
            env["CATCH_VIDEO_TOOLKIT_ROOT"] = p
        }
        return env
    }

    // MARK: - Resolution Helpers

    private func searchDirectories() -> [(path: String, source: RuntimeResolutionSource)] {
        var dirs: [(String, RuntimeResolutionSource)] = []
        var seen = Set<String>()
        func add(_ path: String, _ source: RuntimeResolutionSource) {
            let expanded = (path as NSString).expandingTildeInPath
            guard !expanded.isEmpty, seen.insert(expanded).inserted else { return }
            dirs.append((expanded, source))
        }
        for d in extraSearchDirectories { add(d, .systemPath) }
        guard includeSystemSearchDirectories else { return dirs }
        add("/opt/homebrew/bin", .homebrew)
        add("/usr/local/bin", .homebrew)
        if let pathEnv = environment["PATH"] {
            for entry in pathEnv.split(separator: ":").map(String.init) {
                let src: RuntimeResolutionSource = (entry.hasPrefix("/opt/homebrew") || entry.hasPrefix("/usr/local")) ? .homebrew : .systemPath
                add(entry, src)
            }
        }
        add("~/.volta/bin", .systemPath)
        add("~/.fnm/current/bin", .systemPath)
        add("~/.local/bin", .systemPath)
        add("~/.claude/local", .systemPath)
        add("~/.npm-global/bin", .systemPath)
        // Check NVM installed versions (newest first) if present
        let nvmRoot = ("~/.nvm/versions/node" as NSString).expandingTildeInPath
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: nvmRoot) {
            for entry in entries.sorted().reversed() {
                add("\(nvmRoot)/\(entry)/bin", .systemPath)
            }
        }
        return dirs
    }

    private func isExecutableFile(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func validToolkitRoot(_ path: String) -> Bool {
        guard isDirectory(path) else { return false }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let editorPy = root.appendingPathComponent("tools/editor/editor.py").path
        let qaDir = root.appendingPathComponent("tools/video-qa/package.json").path
        return FileManager.default.fileExists(atPath: editorPy) && FileManager.default.fileExists(atPath: qaDir)
    }

    private func resolveToolkit(overrides: VideoEditingRuntimeOverrides) -> ResolvedRuntimeTool {
        if let override = overrides[.toolkit] {
            let expanded = (override as NSString).expandingTildeInPath
            let valid = validToolkitRoot(expanded)
            return ResolvedRuntimeTool(toolID: .toolkit, path: expanded, source: .settingsOverride, isAvailable: valid)
        }
        if let envRoot = environment["CATCH_VIDEO_TOOLKIT_ROOT"], !envRoot.isEmpty {
            let expanded = (envRoot as NSString).expandingTildeInPath
            if validToolkitRoot(expanded) {
                return ResolvedRuntimeTool(toolID: .toolkit, path: expanded, source: .environmentOverride, isAvailable: true)
            }
        }
        for candidate in toolkitSearchRoots {
            if validToolkitRoot(candidate.path) {
                return ResolvedRuntimeTool(toolID: .toolkit, path: candidate.path, source: .toolkitLocal, isAvailable: true)
            }
        }
        return ResolvedRuntimeTool(toolID: .toolkit, path: nil, source: .notFound, isAvailable: false)
    }

    private func probeNodeVersion(at path: String) -> String? {
        guard let output = prober.run(executable: path, arguments: ["-v"], workingDirectory: nil, environment: environment),
              output.exitCode == 0 else { return nil }
        return RuntimeVersionParser.parseSemVer(from: output.stdout)?.string
    }

    private func resolveNode(overrides: VideoEditingRuntimeOverrides) -> ResolvedRuntimeTool {
        let minNode = RuntimeVersionParser.SemVer(major: 20, minor: 0, patch: 0)
        if let override = overrides[.node] {
            let expanded = (override as NSString).expandingTildeInPath
            guard isExecutableFile(expanded) else {
                return ResolvedRuntimeTool(toolID: .node, path: expanded, source: .settingsOverride, isAvailable: false)
            }
            let version = probeNodeVersion(at: expanded)
            let ok = version.flatMap(RuntimeVersionParser.parseSemVer).map { $0 >= minNode } ?? false
            return ResolvedRuntimeTool(toolID: .node, path: expanded, source: .settingsOverride, version: version, isAvailable: ok)
        }
        var outdatedCandidate: ResolvedRuntimeTool?
        for envKey in ["NODE_BIN", "CATCH_NODE_BIN"] {
            if let envPath = environment[envKey], isExecutableFile(envPath) {
                let version = probeNodeVersion(at: envPath)
                let ok = version.flatMap(RuntimeVersionParser.parseSemVer).map { $0 >= minNode } ?? false
                let candidate = ResolvedRuntimeTool(toolID: .node, path: envPath, source: .environmentOverride, version: version, isAvailable: ok)
                if ok { return candidate }
                if outdatedCandidate == nil { outdatedCandidate = candidate }
            }
        }
        for (dir, source) in searchDirectories() {
            let candidatePath = (dir as NSString).appendingPathComponent("node")
            guard isExecutableFile(candidatePath) else { continue }
            let version = probeNodeVersion(at: candidatePath)
            let ok = version.flatMap(RuntimeVersionParser.parseSemVer).map { $0 >= minNode } ?? false
            let candidate = ResolvedRuntimeTool(toolID: .node, path: candidatePath, source: source, version: version, isAvailable: ok)
            if ok { return candidate }
            if outdatedCandidate == nil { outdatedCandidate = candidate }
        }
        return outdatedCandidate ?? ResolvedRuntimeTool(toolID: .node, path: nil, source: .notFound, isAvailable: false)
    }

    private func resolveNpx(overrides: VideoEditingRuntimeOverrides, resolvedNode: ResolvedRuntimeTool) -> ResolvedRuntimeTool {
        if let override = overrides[.npx] {
            let expanded = (override as NSString).expandingTildeInPath
            let ok = isExecutableFile(expanded)
            return ResolvedRuntimeTool(toolID: .npx, path: expanded, source: .settingsOverride, isAvailable: ok)
        }
        if let nodePath = resolvedNode.path {
            let sibling = URL(fileURLWithPath: nodePath).deletingLastPathComponent().appendingPathComponent("npx").path
            if isExecutableFile(sibling) {
                return ResolvedRuntimeTool(toolID: .npx, path: sibling, source: resolvedNode.source, isAvailable: true)
            }
        }
        for (dir, source) in searchDirectories() {
            let candidate = (dir as NSString).appendingPathComponent("npx")
            if isExecutableFile(candidate) {
                return ResolvedRuntimeTool(toolID: .npx, path: candidate, source: source, isAvailable: true)
            }
        }
        return ResolvedRuntimeTool(toolID: .npx, path: nil, source: .notFound, isAvailable: false)
    }

    private func resolveHyperFrames(
        overrides: VideoEditingRuntimeOverrides,
        toolkit: ResolvedRuntimeTool,
        node: ResolvedRuntimeTool,
        npx: ResolvedRuntimeTool
    ) -> ResolvedRuntimeTool {
        if let override = overrides[.hyperframes] {
            let expanded = (override as NSString).expandingTildeInPath
            let ok = isExecutableFile(expanded)
            return ResolvedRuntimeTool(toolID: .hyperframes, path: expanded, source: .settingsOverride, isAvailable: ok)
        }
        if let envBin = environment["HYPERFRAMES_BIN"], !envBin.isEmpty, isExecutableFile(envBin) {
            return ResolvedRuntimeTool(toolID: .hyperframes, path: envBin, source: .environmentOverride, isAvailable: true)
        }
        if let root = toolkit.path {
            let localCandidates = [
                URL(fileURLWithPath: root).appendingPathComponent("tools/hyperframes/node_modules/.bin/hyperframes").path,
                URL(fileURLWithPath: root).appendingPathComponent("node_modules/.bin/hyperframes").path
            ]
            for candidate in localCandidates where isExecutableFile(candidate) {
                return ResolvedRuntimeTool(toolID: .hyperframes, path: candidate, source: .toolkitLocal, isAvailable: true)
            }
        }
        for (dir, source) in searchDirectories() {
            let candidate = (dir as NSString).appendingPathComponent("hyperframes")
            if isExecutableFile(candidate) {
                return ResolvedRuntimeTool(toolID: .hyperframes, path: candidate, source: source, isAvailable: true)
            }
        }
        if node.isAvailable, npx.isAvailable, let npxPath = npx.path {
            return ResolvedRuntimeTool(
                toolID: .hyperframes,
                path: npxPath,
                argumentsPrefix: ["hyperframes"],
                source: .npxFallback,
                isAvailable: true
            )
        }
        return ResolvedRuntimeTool(toolID: .hyperframes, path: nil, source: .notFound, isAvailable: false)
    }

    private func resolveBinaryTool(
        id: VideoEditingToolID,
        names: [String],
        envKeys: [String],
        overrides: VideoEditingRuntimeOverrides
    ) -> ResolvedRuntimeTool {
        if let override = overrides[id] {
            let expanded = (override as NSString).expandingTildeInPath
            let ok = isExecutableFile(expanded)
            let ver = ok ? probeBinaryVersion(id: id, path: expanded) : nil
            return ResolvedRuntimeTool(toolID: id, path: expanded, source: .settingsOverride, version: ver, isAvailable: ok)
        }
        for key in envKeys {
            if let envPath = environment[key], !envPath.isEmpty {
                let expanded = (envPath as NSString).expandingTildeInPath
                if isExecutableFile(expanded) {
                    return ResolvedRuntimeTool(
                        toolID: id,
                        path: expanded,
                        source: .environmentOverride,
                        version: probeBinaryVersion(id: id, path: expanded),
                        isAvailable: true
                    )
                }
            }
        }
        for (dir, source) in searchDirectories() {
            for name in names {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if isExecutableFile(candidate) {
                    return ResolvedRuntimeTool(
                        toolID: id,
                        path: candidate,
                        source: source,
                        version: probeBinaryVersion(id: id, path: candidate),
                        isAvailable: true
                    )
                }
            }
        }
        return ResolvedRuntimeTool(toolID: id, path: nil, source: .notFound, isAvailable: false)
    }

    private func probeBinaryVersion(id: VideoEditingToolID, path: String) -> String? {
        switch id {
        case .ffmpeg, .ffprobe:
            guard let output = prober.run(executable: path, arguments: ["-version"], workingDirectory: nil, environment: environment),
                  output.exitCode == 0 else { return nil }
            let firstLine = output.stdout.split(separator: "\n").first.map(String.init) ?? output.stdout
            return RuntimeVersionParser.parseSemVer(from: firstLine)?.string ?? firstLine
        case .claude, .codex, .gemini:
            guard let output = prober.run(executable: path, arguments: ["--version"], workingDirectory: nil, environment: environment),
                  output.exitCode == 0 else { return nil }
            let firstLine = output.combinedOutput.split(separator: "\n").first.map(String.init) ?? output.combinedOutput
            return RuntimeVersionParser.parseSemVer(from: firstLine)?.string ?? firstLine
        default:
            return nil
        }
    }

    private func probePythonVersion(at path: String) -> String? {
        guard let output = prober.run(executable: path, arguments: ["--version"], workingDirectory: nil, environment: environment),
              output.exitCode == 0 else { return nil }
        return RuntimeVersionParser.parseSemVer(from: output.combinedOutput)?.string
    }

    private func resolvePython3(overrides: VideoEditingRuntimeOverrides) -> ResolvedRuntimeTool {
        let minPython = RuntimeVersionParser.SemVer(major: 3, minor: 10, patch: 0)
        if let override = overrides[.python3] {
            let expanded = (override as NSString).expandingTildeInPath
            guard isExecutableFile(expanded) else {
                return ResolvedRuntimeTool(toolID: .python3, path: expanded, source: .settingsOverride, isAvailable: false)
            }
            let version = probePythonVersion(at: expanded)
            let ok = version.flatMap(RuntimeVersionParser.parseSemVer).map { $0 >= minPython } ?? false
            return ResolvedRuntimeTool(toolID: .python3, path: expanded, source: .settingsOverride, version: version, isAvailable: ok)
        }
        var outdatedCandidate: ResolvedRuntimeTool?
        for key in ["PYTHON3", "PYTHON3_PATH"] {
            if let envPath = environment[key], isExecutableFile(envPath) {
                let version = probePythonVersion(at: envPath)
                let ok = version.flatMap(RuntimeVersionParser.parseSemVer).map { $0 >= minPython } ?? false
                let candidate = ResolvedRuntimeTool(toolID: .python3, path: envPath, source: .environmentOverride, version: version, isAvailable: ok)
                if ok { return candidate }
                if outdatedCandidate == nil { outdatedCandidate = candidate }
            }
        }
        for (dir, source) in searchDirectories() {
            let candidatePath = (dir as NSString).appendingPathComponent("python3")
            guard isExecutableFile(candidatePath) else { continue }
            let version = probePythonVersion(at: candidatePath)
            let ok = version.flatMap(RuntimeVersionParser.parseSemVer).map { $0 >= minPython } ?? false
            let candidate = ResolvedRuntimeTool(toolID: .python3, path: candidatePath, source: source, version: version, isAvailable: ok)
            if ok { return candidate }
            if outdatedCandidate == nil { outdatedCandidate = candidate }
        }
        return outdatedCandidate ?? ResolvedRuntimeTool(toolID: .python3, path: nil, source: .notFound, isAvailable: false)
    }

    private func resolveWhisper(
        overrides: VideoEditingRuntimeOverrides,
        hyperframes: ResolvedRuntimeTool
    ) -> ResolvedRuntimeTool {
        if let override = overrides[.whisper] {
            let expanded = (override as NSString).expandingTildeInPath
            let ok = isExecutableFile(expanded)
            return ResolvedRuntimeTool(toolID: .whisper, path: expanded, source: .settingsOverride, isAvailable: ok)
        }
        for key in ["WHISPER_CLI", "WHISPER_BIN"] {
            if let envPath = environment[key], !envPath.isEmpty {
                let expanded = (envPath as NSString).expandingTildeInPath
                if isExecutableFile(expanded) {
                    return ResolvedRuntimeTool(toolID: .whisper, path: expanded, source: .environmentOverride, isAvailable: true)
                }
            }
        }
        for (dir, source) in searchDirectories() {
            for name in ["whisper-cli", "whisper"] {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if isExecutableFile(candidate) {
                    return ResolvedRuntimeTool(toolID: .whisper, path: candidate, source: source, isAvailable: true)
                }
            }
        }
        if hyperframes.isAvailable, let hfPath = hyperframes.path {
            return ResolvedRuntimeTool(
                toolID: .whisper,
                path: hfPath,
                argumentsPrefix: hyperframes.argumentsPrefix + ["transcribe"],
                source: .npxFallback,
                isAvailable: true
            )
        }
        return ResolvedRuntimeTool(toolID: .whisper, path: nil, source: .notFound, isAvailable: false)
    }

    private func resolveVideoQA(
        overrides: VideoEditingRuntimeOverrides,
        toolkit: ResolvedRuntimeTool,
        node: ResolvedRuntimeTool
    ) -> ResolvedRuntimeTool {
        let qaDir: String?
        let source: RuntimeResolutionSource
        if let override = overrides[.videoQA] {
            qaDir = (override as NSString).expandingTildeInPath
            source = .settingsOverride
        } else if let root = toolkit.path {
            qaDir = URL(fileURLWithPath: root).appendingPathComponent("tools/video-qa").path
            source = .toolkitLocal
        } else {
            return ResolvedRuntimeTool(toolID: .videoQA, path: nil, source: .notFound, isAvailable: false)
        }
        guard let qaDir else {
            return ResolvedRuntimeTool(toolID: .videoQA, path: nil, source: .notFound, isAvailable: false)
        }
        let pkgJSON = URL(fileURLWithPath: qaDir).appendingPathComponent("package.json").path
        let cliEntry = URL(fileURLWithPath: qaDir).appendingPathComponent("cli/qa-video.ts").path
        let nodeModules = URL(fileURLWithPath: qaDir).appendingPathComponent("node_modules").path
        guard FileManager.default.fileExists(atPath: pkgJSON),
              FileManager.default.fileExists(atPath: cliEntry) else {
            return ResolvedRuntimeTool(toolID: .videoQA, path: qaDir, source: source, isAvailable: false)
        }
        var depsReady = isDirectory(nodeModules)
        if depsReady, node.isAvailable, let nodePath = node.path {
            let probe = prober.run(
                executable: nodePath,
                arguments: ["-e", "for (const p of ['tsx','typescript','dotenv','zod']) require.resolve(p)"],
                workingDirectory: URL(fileURLWithPath: qaDir, isDirectory: true),
                environment: environment
            )
            depsReady = (probe?.exitCode == 0)
        }
        return ResolvedRuntimeTool(toolID: .videoQA, path: qaDir, source: source, isAvailable: depsReady)
    }

    // MARK: - Diagnostic Check Builders

    private func makeToolkitCheck(_ tool: ResolvedRuntimeTool, overrides: VideoEditingRuntimeOverrides) -> RuntimeToolCheck {
        let status: RuntimeToolStatus = tool.isAvailable ? .available : (overrides[.toolkit] != nil ? .misconfigured : .missing)
        let diag = tool.isAvailable
            ? "Found vendored editing toolkit at \(tool.path ?? "")"
            : "Tools/video-editor-agent not found (expected tools/editor/editor.py and tools/video-qa/package.json)."
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .toolkit,
            title: "Locate Video Editor Toolkit",
            severity: .required,
            reason: diag,
            suggestedCommand: "Set toolkitRootPath in Catch Settings or CATCH_VIDEO_TOOLKIT_ROOT.",
            settingsOverrideKey: VideoEditingToolID.toolkit.settingsOverrideKey,
            canAutoProvision: false
        )
        return RuntimeToolCheck(
            id: .toolkit,
            displayName: VideoEditingToolID.toolkit.displayName,
            requirement: .required,
            status: status,
            resolvedPath: tool.path,
            version: nil,
            minimumVersion: nil,
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makeNodeCheck(_ tool: ResolvedRuntimeTool, overrides: VideoEditingRuntimeOverrides) -> RuntimeToolCheck {
        let status: RuntimeToolStatus
        let diag: String
        if tool.isAvailable {
            status = .available
            diag = "Node.js \(tool.version ?? "20+") ready at \(tool.path ?? "")."
        } else if let ver = tool.version, let path = tool.path {
            status = .versionMismatch
            diag = "Found Node.js \(ver) at \(path), but Node.js 20.0.0 or newer is required."
        } else if overrides[.node] != nil {
            status = .misconfigured
            diag = "Configured Node.js override path is not executable: \(overrides[.node] ?? "")."
        } else {
            status = .missing
            diag = "Node.js 20+ not found on PATH or Homebrew."
        }
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .node,
            title: "Install Node.js 20+",
            severity: .required,
            reason: diag,
            suggestedCommand: "brew install node",
            settingsOverrideKey: VideoEditingToolID.node.settingsOverrideKey,
            canAutoProvision: true
        )
        return RuntimeToolCheck(
            id: .node,
            displayName: VideoEditingToolID.node.displayName,
            requirement: .required,
            status: status,
            resolvedPath: tool.path,
            version: tool.version,
            minimumVersion: "20.0.0",
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makeNpxCheck(_ tool: ResolvedRuntimeTool, overrides: VideoEditingRuntimeOverrides) -> RuntimeToolCheck {
        let status: RuntimeToolStatus = tool.isAvailable ? .available : (overrides[.npx] != nil ? .misconfigured : .missing)
        let diag = tool.isAvailable ? "npx available at \(tool.path ?? "")." : "npx not found alongside Node.js or on PATH."
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .npx,
            title: "Install npm / npx",
            severity: .required,
            reason: diag,
            suggestedCommand: "brew install node",
            settingsOverrideKey: VideoEditingToolID.npx.settingsOverrideKey,
            canAutoProvision: true
        )
        return RuntimeToolCheck(
            id: .npx,
            displayName: VideoEditingToolID.npx.displayName,
            requirement: .required,
            status: status,
            resolvedPath: tool.path,
            version: nil,
            minimumVersion: nil,
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makeHyperFramesCheck(
        _ tool: ResolvedRuntimeTool,
        toolkit: ResolvedRuntimeTool,
        overrides: VideoEditingRuntimeOverrides
    ) -> RuntimeToolCheck {
        let status: RuntimeToolStatus = tool.isAvailable ? .available : (overrides[.hyperframes] != nil ? .misconfigured : .missing)
        let diag: String
        if tool.isAvailable {
            if tool.source == .npxFallback {
                diag = "HyperFrames will run via `npx hyperframes` (\(tool.path ?? "")). Install locally for faster offline renders."
            } else {
                diag = "Local HyperFrames CLI found at \(tool.path ?? "")."
            }
        } else {
            diag = "HyperFrames CLI and `npx` fallback are unavailable."
        }
        let installCmd = toolkit.path != nil
            ? "bash Tools/video-editor-agent/scripts/setup.sh --lane hyperframes"
            : "npm install -g hyperframes"
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .hyperframes,
            title: "Install HyperFrames CLI",
            severity: .required,
            reason: diag,
            suggestedCommand: installCmd,
            settingsOverrideKey: VideoEditingToolID.hyperframes.settingsOverrideKey,
            canAutoProvision: true
        )
        return RuntimeToolCheck(
            id: .hyperframes,
            displayName: VideoEditingToolID.hyperframes.displayName,
            requirement: .required,
            status: status,
            resolvedPath: tool.path,
            version: tool.version,
            minimumVersion: nil,
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makeFFmpegCheck(_ tool: ResolvedRuntimeTool, overrides: VideoEditingRuntimeOverrides) -> RuntimeToolCheck {
        let status: RuntimeToolStatus = tool.isAvailable ? .available : (overrides[.ffmpeg] != nil ? .misconfigured : .missing)
        let diag = tool.isAvailable ? "FFmpeg \(tool.version ?? "") ready at \(tool.path ?? "")." : "FFmpeg not found."
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .ffmpeg,
            title: "Install FFmpeg",
            severity: .required,
            reason: diag,
            suggestedCommand: "brew install ffmpeg",
            settingsOverrideKey: VideoEditingToolID.ffmpeg.settingsOverrideKey,
            canAutoProvision: true
        )
        return RuntimeToolCheck(
            id: .ffmpeg,
            displayName: VideoEditingToolID.ffmpeg.displayName,
            requirement: .required,
            status: status,
            resolvedPath: tool.path,
            version: tool.version,
            minimumVersion: nil,
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makeFFprobeCheck(_ tool: ResolvedRuntimeTool, overrides: VideoEditingRuntimeOverrides) -> RuntimeToolCheck {
        let status: RuntimeToolStatus = tool.isAvailable ? .available : (overrides[.ffprobe] != nil ? .misconfigured : .missing)
        let diag = tool.isAvailable ? "FFprobe \(tool.version ?? "") ready at \(tool.path ?? "")." : "FFprobe not found."
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .ffprobe,
            title: "Install FFprobe (bundled with FFmpeg)",
            severity: .required,
            reason: diag,
            suggestedCommand: "brew install ffmpeg",
            settingsOverrideKey: VideoEditingToolID.ffprobe.settingsOverrideKey,
            canAutoProvision: true
        )
        return RuntimeToolCheck(
            id: .ffprobe,
            displayName: VideoEditingToolID.ffprobe.displayName,
            requirement: .required,
            status: status,
            resolvedPath: tool.path,
            version: tool.version,
            minimumVersion: nil,
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makePythonCheck(_ tool: ResolvedRuntimeTool, overrides: VideoEditingRuntimeOverrides) -> RuntimeToolCheck {
        let status: RuntimeToolStatus
        let diag: String
        if tool.isAvailable {
            status = .available
            diag = "Python \(tool.version ?? "3.10+") ready at \(tool.path ?? "")."
        } else if let ver = tool.version, let path = tool.path {
            status = .versionMismatch
            diag = "Found Python \(ver) at \(path), but Python 3.10+ is required for editor.py and remap-transcript.py."
        } else if overrides[.python3] != nil {
            status = .misconfigured
            diag = "Configured Python 3 override path is not executable: \(overrides[.python3] ?? "")."
        } else {
            status = .missing
            diag = "Python 3.10+ not found on PATH or Homebrew."
        }
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .python3,
            title: "Install Python 3.10+",
            severity: .required,
            reason: diag,
            suggestedCommand: "brew install python",
            settingsOverrideKey: VideoEditingToolID.python3.settingsOverrideKey,
            canAutoProvision: true
        )
        return RuntimeToolCheck(
            id: .python3,
            displayName: VideoEditingToolID.python3.displayName,
            requirement: .required,
            status: status,
            resolvedPath: tool.path,
            version: tool.version,
            minimumVersion: "3.10.0",
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makeWhisperCheck(_ tool: ResolvedRuntimeTool, overrides: VideoEditingRuntimeOverrides) -> RuntimeToolCheck {
        let status: RuntimeToolStatus = tool.isAvailable ? .available : (overrides[.whisper] != nil ? .misconfigured : .missing)
        let diag: String
        if tool.isAvailable {
            diag = tool.source == .npxFallback
                ? "Local transcription will use `npx hyperframes transcribe`."
                : "Local Whisper binary ready at \(tool.path ?? "")."
        } else {
            diag = "Neither whisper-cli nor `npx hyperframes transcribe` is available."
        }
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .whisper,
            title: "Install Whisper CLI",
            severity: .recommended,
            reason: diag,
            suggestedCommand: "brew install whisper-cpp",
            settingsOverrideKey: VideoEditingToolID.whisper.settingsOverrideKey,
            canAutoProvision: true
        )
        return RuntimeToolCheck(
            id: .whisper,
            displayName: VideoEditingToolID.whisper.displayName,
            requirement: .recommended,
            status: status,
            resolvedPath: tool.path,
            version: tool.version,
            minimumVersion: nil,
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makeVideoQACheck(
        _ tool: ResolvedRuntimeTool,
        toolkit: ResolvedRuntimeTool,
        node: ResolvedRuntimeTool,
        overrides: VideoEditingRuntimeOverrides
    ) -> RuntimeToolCheck {
        let packageExists = tool.path.map {
            FileManager.default.fileExists(atPath: URL(fileURLWithPath: $0).appendingPathComponent("package.json").path)
        } ?? false
        let status: RuntimeToolStatus
        let diag: String
        if tool.isAvailable {
            status = .available
            diag = "4-layer video-qa engine ready at \(tool.path ?? "")."
        } else if packageExists {
            status = .misconfigured
            diag = node.isAvailable
                ? "video-qa package found at \(tool.path ?? ""), but its npm dependencies (tsx/zod) are not installed."
                : "video-qa package found at \(tool.path ?? ""), but Node.js 20+ and npm dependencies are required."
        } else if overrides[.videoQA] != nil {
            status = .misconfigured
            diag = "Configured video-qa override does not contain package.json and cli/qa-video.ts."
        } else {
            status = .missing
            diag = "Tools/video-editor-agent/tools/video-qa not found."
        }
        let suggested = tool.path.map { "npm --prefix \"\($0)\" ci" } ?? "bash Tools/video-editor-agent/scripts/setup.sh --lane qa"
        let rem = tool.isAvailable ? nil : RuntimeRemediationItem(
            toolID: .videoQA,
            title: "Install Video QA dependencies",
            severity: .recommended,
            reason: diag,
            suggestedCommand: suggested,
            settingsOverrideKey: VideoEditingToolID.videoQA.settingsOverrideKey,
            canAutoProvision: true
        )
        return RuntimeToolCheck(
            id: .videoQA,
            displayName: VideoEditingToolID.videoQA.displayName,
            requirement: .recommended,
            status: status,
            resolvedPath: tool.path,
            version: nil,
            minimumVersion: nil,
            source: tool.source,
            diagnostic: diag,
            remediation: rem
        )
    }

    private func makeAgentCLICheck(
        _ tool: ResolvedRuntimeTool,
        id: VideoEditingToolID,
        overrides: VideoEditingRuntimeOverrides
    ) -> RuntimeToolCheck {
        let status: RuntimeToolStatus = tool.isAvailable ? .available : (overrides[id] != nil ? .misconfigured : .missing)
        let diag: String
        if tool.isAvailable {
            diag = "\(id.displayName) ready at \(tool.path ?? "")."
        } else if overrides[id] != nil {
            diag = "Configured \(id.displayName) override path is not executable: \(overrides[id] ?? "")."
        } else {
            diag = "\(id.displayName) not installed (optional — enables 1-click in-app Skill Edit execution)."
        }
        return RuntimeToolCheck(
            id: id,
            displayName: id.displayName,
            requirement: .optional,
            status: status,
            resolvedPath: tool.path,
            version: tool.version,
            minimumVersion: nil,
            source: tool.source,
            diagnostic: diag,
            remediation: nil
        )
    }
}

// MARK: - Phase 2 Readiness: Bundled / Managed Catch.app Runtime Adapter

/// Resolves bundled binaries from `Catch.app/Contents/Helpers` or managed downloads from
/// `~/Library/Application Support/Catch/Runtime` before optionally delegating to a fallback
/// local Mac runtime. Allows distributable `Catch.app` builds to swap runtimes without
/// changing callers.
public final class BundledAppVideoEditingRuntime: VideoEditingRuntime, @unchecked Sendable {
    public let runtimeKind: VideoEditingRuntimeKind
    public let helpersDirectory: URL
    public let managedRuntimeDirectory: URL
    private let fallbackRuntime: LocalMacVideoEditingRuntime?

    public init(
        runtimeKind: VideoEditingRuntimeKind = .bundledApp,
        helpersDirectory: URL,
        managedRuntimeDirectory: URL,
        fallbackRuntime: LocalMacVideoEditingRuntime? = nil
    ) {
        self.runtimeKind = runtimeKind
        self.helpersDirectory = helpersDirectory
        self.managedRuntimeDirectory = managedRuntimeDirectory
        self.fallbackRuntime = fallbackRuntime
    }

    public func resolve(_ tool: VideoEditingToolID) -> ResolvedRuntimeTool {
        if let bundled = resolveInBundleOrManaged(tool) {
            return bundled
        }
        if let fallback = fallbackRuntime {
            return fallback.resolve(tool)
        }
        return ResolvedRuntimeTool(toolID: tool, path: nil, source: .notFound, isAvailable: false)
    }

    public func diagnose() -> VideoEditingDoctorReport {
        if let fallback = fallbackRuntime {
            let localReport = fallback.diagnose()
            let updatedChecks = localReport.checks.map { check -> RuntimeToolCheck in
                if let bundled = resolveInBundleOrManaged(check.id), bundled.isAvailable {
                    return RuntimeToolCheck(
                        id: check.id,
                        displayName: check.displayName,
                        requirement: check.requirement,
                        status: .available,
                        resolvedPath: bundled.path,
                        version: bundled.version ?? check.version,
                        minimumVersion: check.minimumVersion,
                        source: bundled.source,
                        diagnostic: "\(check.displayName) provided by Catch app runtime at \(bundled.path ?? "").",
                        remediation: nil
                    )
                }
                return check
            }
            let missing = updatedChecks.compactMap(\.remediation)
            let hasMissingReq = updatedChecks.contains { $0.requirement == .required && !$0.isAvailable }
            let hasAny = updatedChecks.contains { $0.requirement != .optional && !$0.isAvailable }
            let overall: RuntimeDoctorOverallStatus = hasMissingReq ? .missingRequired : (hasAny ? .degraded : .ready)
            return VideoEditingDoctorReport(
                runtimeKind: runtimeKind,
                checkedAt: Date(),
                overallStatus: overall,
                toolkitRoot: updatedChecks.first { $0.id == .toolkit }?.resolvedPath,
                checks: updatedChecks,
                capabilities: localReport.capabilities,
                missingDependencies: missing
            )
        }

        // Pure bundled/managed mode (no fallback to host PATH)
        let pure = LocalMacVideoEditingRuntime(
            overridesProvider: { VideoEditingRuntimeOverrides() },
            environment: [:],
            extraSearchDirectories: [
                helpersDirectory.appendingPathComponent("bin").path,
                helpersDirectory.path,
                managedRuntimeDirectory.appendingPathComponent("bin").path,
                managedRuntimeDirectory.path
            ],
            includeSystemSearchDirectories: false,
            toolkitSearchRoots: [
                helpersDirectory.appendingPathComponent("video-editor-agent"),
                managedRuntimeDirectory.appendingPathComponent("video-editor-agent")
            ]
        )
        let report = pure.diagnose()
        return VideoEditingDoctorReport(
            runtimeKind: runtimeKind,
            checkedAt: report.checkedAt,
            overallStatus: report.overallStatus,
            toolkitRoot: report.toolkitRoot,
            checks: report.checks,
            capabilities: report.capabilities,
            missingDependencies: report.missingDependencies
        )
    }

    public func subprocessEnvironment() -> [String: String] {
        var env = fallbackRuntime?.subprocessEnvironment() ?? ProcessInfo.processInfo.environment
        let extra = [
            helpersDirectory.appendingPathComponent("bin").path,
            managedRuntimeDirectory.appendingPathComponent("bin").path
        ]
        let existing = env["PATH"] ?? ""
        env["PATH"] = (extra + (existing.isEmpty ? [] : [existing])).joined(separator: ":")
        return env
    }

    private func resolveInBundleOrManaged(_ tool: VideoEditingToolID) -> ResolvedRuntimeTool? {
        let fm = FileManager.default
        let candidates: [(URL, RuntimeResolutionSource)]
        switch tool {
        case .toolkit:
            candidates = [
                (helpersDirectory.appendingPathComponent("video-editor-agent"), .bundled),
                (managedRuntimeDirectory.appendingPathComponent("video-editor-agent"), .managed)
            ]
            for (url, source) in candidates {
                let editorPy = url.appendingPathComponent("tools/editor/editor.py").path
                if fm.fileExists(atPath: editorPy) {
                    return ResolvedRuntimeTool(toolID: tool, path: url.path, source: source, isAvailable: true)
                }
            }
            return nil
        case .videoQA:
            candidates = [
                (helpersDirectory.appendingPathComponent("video-editor-agent/tools/video-qa"), .bundled),
                (managedRuntimeDirectory.appendingPathComponent("video-editor-agent/tools/video-qa"), .managed)
            ]
            for (url, source) in candidates {
                let pkg = url.appendingPathComponent("package.json").path
                let mods = url.appendingPathComponent("node_modules").path
                if fm.fileExists(atPath: pkg), fm.fileExists(atPath: mods) {
                    return ResolvedRuntimeTool(toolID: tool, path: url.path, source: source, isAvailable: true)
                }
            }
            return nil
        default:
            let name: String = (tool == .whisper) ? "whisper-cli" : tool.rawValue
            candidates = [
                (helpersDirectory.appendingPathComponent("bin/\(name)"), .bundled),
                (helpersDirectory.appendingPathComponent(name), .bundled),
                (managedRuntimeDirectory.appendingPathComponent("bin/\(name)"), .managed),
                (managedRuntimeDirectory.appendingPathComponent(name), .managed)
            ]
            for (url, source) in candidates where fm.isExecutableFile(atPath: url.path) {
                return ResolvedRuntimeTool(toolID: tool, path: url.path, source: source, isAvailable: true)
            }
            return nil
        }
    }
}


// MARK: - Agent CLIs (Skill Edit runners)

public extension VideoEditingToolID {
    /// Local AI agent CLIs that can run a Skill Edit. Each signs in with the user's own
    /// subscription (Claude, ChatGPT, Google account), so no API key is needed.
    static let agentCLIs: [VideoEditingToolID] = [.claude, .codex, .gemini]

    /// Non-interactive (headless) arguments that run `prompt` once and exit, or nil for non-agent tools.
    func agentInvocationArguments(prompt: String) -> [String]? {
        switch self {
        case .claude:
            return ["-p", prompt, "--output-format", "text"]
        case .codex:
            return ["exec", prompt]
        case .gemini:
            // `-p` runs one prompt headlessly; auto_edit lets it write files in the project
            // without approving shell commands (same trust level as the Claude invocation).
            return ["-p", prompt, "--approval-mode", "auto_edit"]
        default:
            return nil
        }
    }
}
