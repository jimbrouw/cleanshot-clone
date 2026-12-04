import AppKit
import SwiftUI
import WebKit

/// Native macOS window embedding the full local HyperFrames Studio (`hyperframes preview`)
/// inside Catch via `WKWebView` (multi-track filmstrip timeline, Compositions/Assets/Code/Catalog,
/// interactive canvas preview, Design/Layers/Renders/Variables inspector, and Export),
/// with one-click handoff to browser and direct Render & Import back into Catch.
@MainActor
public final class HyperFramesStudioWindowController: NSObject, NSWindowDelegate {
    public static let shared = HyperFramesStudioWindowController()

    private struct WindowEntry {
        let window: NSWindow
        let session: CatchEditEngine.HyperFramesStudioSession
        let engine: CatchEditEngine
        var keepAliveOnClose: Bool = false
    }

    private var entriesByCompDir: [String: WindowEntry] = [:]

    public func show(
        title: String,
        session: CatchEditEngine.HyperFramesStudioSession,
        engine: CatchEditEngine,
        onRenderAndImport: (() -> Void)? = nil
    ) {
        if let existing = entriesByCompDir[session.compositionDirPath], existing.window.isVisible {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let model = HyperFramesStudioWindowModel(
            title: title,
            session: session,
            onOpenInBrowser: { [weak self] in
                if let url = URL(string: session.studioURL) {
                    self?.markKeepAlive(for: session.compositionDirPath)
                    NSWorkspace.shared.open(url)
                }
            },
            onRenderAndImport: onRenderAndImport
        )

        let window = NSWindow(
            contentRect: NSRect(x: 90, y: 70, width: 1420, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 1020, height: 680)
        window.title = "HyperFrames Studio — \(title)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: HyperFramesStudioContainerView(model: model))

        entriesByCompDir[session.compositionDirPath] = WindowEntry(
            window: window,
            session: session,
            engine: engine
        )

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func markKeepAlive(for compDir: String) {
        entriesByCompDir[compDir]?.keepAliveOnClose = true
    }

    public func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        guard let (key, entry) = entriesByCompDir.first(where: { $0.value.window === closing }) else { return }
        entriesByCompDir.removeValue(forKey: key)
        if !entry.keepAliveOnClose {
            let engine = entry.engine
            let compDir = URL(fileURLWithPath: entry.session.compositionDirPath, isDirectory: true)
            Task.detached(priority: .utility) {
                engine.stopHyperFramesStudio(compositionDir: compDir)
            }
        }
    }
}

@MainActor
private final class HyperFramesStudioWindowModel: ObservableObject {
    let title: String
    let session: CatchEditEngine.HyperFramesStudioSession
    let onOpenInBrowser: () -> Void
    let onRenderAndImport: (() -> Void)?

    @Published var isLoading = true
    @Published var reloadNonce = UUID()
    @Published var statusNote: String?

    init(
        title: String,
        session: CatchEditEngine.HyperFramesStudioSession,
        onOpenInBrowser: @escaping () -> Void,
        onRenderAndImport: (() -> Void)?
    ) {
        self.title = title
        self.session = session
        self.onOpenInBrowser = onOpenInBrowser
        self.onRenderAndImport = onRenderAndImport
    }

    func reload() {
        isLoading = true
        reloadNonce = UUID()
    }

    func revealProjectInFinder() {
        let compURL = URL(fileURLWithPath: session.compositionDirPath, isDirectory: true)
        NSWorkspace.shared.activateFileViewerSelecting([compURL])
    }
}

private struct HyperFramesStudioContainerView: View {
    @ObservedObject var model: HyperFramesStudioWindowModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ZStack {
                if let url = URL(string: model.session.studioURL) {
                    HyperFramesStudioWebView(
                        url: url,
                        reloadNonce: model.reloadNonce,
                        isLoading: $model.isLoading
                    )
                } else {
                    Text("Invalid Studio URL: \(model.session.studioURL)")
                        .foregroundStyle(.secondary)
                }
                if model.isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading HyperFrames Studio…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.green)
                .frame(width: 8, height: 8)
            Text("HyperFrames Studio")
                .font(.headline)
            Text(model.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("127.0.0.1:\(model.session.port)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.secondary.opacity(0.14)))

            Spacer()

            if let note = model.statusNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                model.reload()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .controlSize(.small)

            Button {
                model.revealProjectInFinder()
            } label: {
                Label("Project Folder", systemImage: "folder")
            }
            .controlSize(.small)

            Button {
                model.onOpenInBrowser()
            } label: {
                Label("Open in Browser", systemImage: "safari")
            }
            .controlSize(.small)

            if let renderAction = model.onRenderAndImport {
                Button {
                    model.statusNote = "Rendering in Catch…"
                    renderAction()
                } label: {
                    Label("Render & Import to Catch", systemImage: "arrow.down.circle.fill")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct HyperFramesStudioWebView: NSViewRepresentable {
    let url: URL
    let reloadNonce: UUID
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.lastReloadNonce = reloadNonce
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastReloadNonce != reloadNonce {
            context.coordinator.lastReloadNonce = reloadNonce
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var isLoading: Bool
        var lastReloadNonce: UUID?

        init(isLoading: Binding<Bool>) {
            _isLoading = isLoading
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async { self.isLoading = false }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async { self.isLoading = false }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if let targetURL = navigationAction.request.url,
               let host = targetURL.host?.lowercased(),
               host != "127.0.0.1" && host != "localhost" && targetURL.scheme?.hasPrefix("http") == true {
                NSWorkspace.shared.open(targetURL)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let targetURL = navigationAction.request.url {
                NSWorkspace.shared.open(targetURL)
            }
            return nil
        }
    }
}
