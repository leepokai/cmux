import Foundation
import Combine
import WebKit
import AppKit

/// Message handler for WKWebView ↔ Swift bridge, separated to avoid retain cycles.
private class EditorMessageHandler: NSObject, WKScriptMessageHandler {
    weak var panel: EditorPanel?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let op = body["op"] as? String,
              let id = body["id"] as? String else { return }

        Task { @MainActor [weak panel] in
            guard let panel else { return }
            switch op {
            case "readFile":
                panel.handleReadFile(id: id, body: body)
            case "writeFile":
                panel.handleWriteFile(id: id, body: body)
            case "dirtyChanged":
                let dirty = body["dirty"] as? Bool ?? false
                panel.hasUnsavedChanges = dirty
            case "editorReady":
                panel.handleEditorReady()
                panel.reply(id: id, result: "ok")
            default:
                panel.reply(id: id, error: "Unknown op: \(op)")
            }
        }
    }
}

@MainActor
final class EditorPanel: Panel, ObservableObject {
    let id: UUID
    let panelType: PanelType = .editor

    /// The workspace ID this panel belongs to
    private(set) var workspaceId: UUID

    /// The underlying web view
    let webView: WKWebView

    /// URL of the file being edited
    @Published private(set) var fileURL: URL?

    /// Display filename
    @Published private(set) var fileName: String = "Untitled"

    /// Whether the editor has unsaved changes
    @Published var hasUnsavedChanges: Bool = false

    /// Increment to request a UI-only flash highlight
    @Published private(set) var focusFlashToken: Int = 0

    private var messageHandler: EditorMessageHandler?
    private var editorReady = false
    private var pendingFileURL: URL?

    var displayTitle: String {
        let base = fileName
        return hasUnsavedChanges ? "\(base) •" : base
    }

    var displayIcon: String? {
        "curlybraces"
    }

    var isDirty: Bool {
        hasUnsavedChanges
    }

    init(workspaceId: UUID, fileURL: URL? = nil) {
        self.id = UUID()
        self.workspaceId = workspaceId

        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        self.webView = webView

        let handler = EditorMessageHandler()
        handler.panel = self
        self.messageHandler = handler
        config.userContentController.add(handler, name: "cmuxEditor")

        if let fileURL {
            self.pendingFileURL = fileURL
            self.fileURL = fileURL
            self.fileName = fileURL.lastPathComponent
        }
    }

    // MARK: - Panel Protocol

    func triggerFlash() {
        focusFlashToken &+= 1
    }

    func focus() {
        guard let window = webView.window, !webView.isHiddenOrHasHiddenAncestor else { return }
        if !Self.responderChainContains(window.firstResponder, target: webView) {
            window.makeFirstResponder(webView)
        }
    }

    func unfocus() {
        guard let window = webView.window else { return }
        if Self.responderChainContains(window.firstResponder, target: webView) {
            window.makeFirstResponder(nil)
        }
    }

    func close() {
        unfocus()
        webView.stopLoading()
        if let handler = messageHandler {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "cmuxEditor")
            handler.panel = nil
            messageHandler = nil
        }
    }

    // MARK: - Editor Loading

    func loadEditorHTML() {
        guard let htmlURL = Bundle.main.url(forResource: "editor/index", withExtension: "html") else {
            return
        }
        let resourceDir = htmlURL.deletingLastPathComponent()
        webView.loadFileURL(htmlURL, allowingReadAccessTo: resourceDir)
    }

    func openFile(_ url: URL) {
        fileURL = url
        fileName = url.lastPathComponent
        if editorReady {
            let escapedPath = url.path.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            webView.evaluateJavaScript("window.__cmuxOpenFile('\(escapedPath)')")
        } else {
            pendingFileURL = url
        }
    }

    // MARK: - Bridge Handlers

    func handleEditorReady() {
        editorReady = true
        if let url = pendingFileURL {
            pendingFileURL = nil
            openFile(url)
        }
    }

    func handleReadFile(id: String, body: [String: Any]) {
        guard let path = body["path"] as? String else {
            reply(id: id, error: "Missing path")
            return
        }
        // Off-main file I/O per CLAUDE.md threading policy
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let content = try String(contentsOfFile: path, encoding: .utf8)
                DispatchQueue.main.async {
                    self?.reply(id: id, result: content)
                }
            } catch {
                DispatchQueue.main.async {
                    self?.reply(id: id, error: error.localizedDescription)
                }
            }
        }
    }

    func handleWriteFile(id: String, body: [String: Any]) {
        guard let path = body["path"] as? String,
              let content = body["content"] as? String else {
            reply(id: id, error: "Missing path or content")
            return
        }
        // Off-main file I/O per CLAUDE.md threading policy
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try content.write(toFile: path, atomically: true, encoding: .utf8)
                DispatchQueue.main.async {
                    self?.reply(id: id, result: "ok")
                }
            } catch {
                DispatchQueue.main.async {
                    self?.reply(id: id, error: error.localizedDescription)
                }
            }
        }
    }

    func reply(id: String, result: String) {
        let escapedResult = result
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        webView.evaluateJavaScript("window.__cmuxReply({id:'\(id)',result:'\(escapedResult)'})")
    }

    func reply(id: String, error: String) {
        let escapedError = error
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
        webView.evaluateJavaScript("window.__cmuxReply({id:'\(id)',error:'\(escapedError)'})")
    }

    // MARK: - Utility

    private static func responderChainContains(_ responder: NSResponder?, target: NSView) -> Bool {
        var current = responder
        while let r = current {
            if r === target { return true }
            current = r.nextResponder
        }
        return false
    }
}
