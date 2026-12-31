import AppKit

/// Ventanita flotante con su propia terminal (sesión tmux `muxboard-shell`) para pegar comandos
/// sin quitarle espacio al grid. ⌘J la muestra u oculta y recuerda su tamaño y posición.
/// La sesión sigue viva al cerrar la ventanita o la app; al volver se reconecta a ella.
final class ShellPanel: NSObject, NSWindowDelegate {
    static let shared = ShellPanel()
    private static let frameName = "MuxboardShell"

    /// Carpeta donde se crea la sesión si todavía no existe (la del grid abierto).
    var folder: () -> String? = { nil }
    private var panel: NSPanel?
    private var terminal: GridTerminal?

    func toggle() {
        if let panel, panel.isVisible, panel.isKeyWindow {
            panel.orderOut(nil)
        } else {
            show()
        }
    }

    func show() {
        guard let tmux = Store.shared.tmuxPath else { NSSound.beep(); return }
        let panel = self.panel ?? makePanel()
        if terminal?.isRunning != true { attach(tmux: tmux, in: panel) }
        terminal?.setLightAppearance(NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
        panel.makeKeyAndOrderFront(nil)
        if let terminal { panel.makeFirstResponder(terminal) }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Terminal"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.minSize = NSSize(width: 360, height: 160)
        panel.delegate = self
        if !panel.setFrameUsingName(Self.frameName) { panel.center() }
        panel.setFrameAutosaveName(Self.frameName)
        self.panel = panel
        return panel
    }

    private func attach(tmux: String, in panel: NSPanel) {
        terminal?.disconnect()
        let view = GridTerminal(frame: panel.contentView?.bounds ?? .zero)
        view.autoresizingMask = [.width, .height]
        var isDirectory: ObjCBool = false
        let dir = folder().flatMap {
            FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && isDirectory.boolValue ? $0 : nil
        } ?? NSHomeDirectory()
        view.onExit = { [weak self, weak view] in
            guard let self, let view, self.terminal === view else { return }
            self.panel?.orderOut(nil)
        }
        view.connect(tmux: tmux, session: TmuxSessions.shell,
                     onError: { [weak panel] message in
                         guard let panel else { return }
                         let alert = NSAlert()
                         alert.messageText = message
                         alert.beginSheetModal(for: panel)
                     },
                     onSelectionStarted: {}, onSelection: { _ in },
                     attach: ["-u", "new-session", "-A", "-s", TmuxSessions.shell, "-c", dir],
                     selectsAgents: false)
        panel.contentView = view
        terminal = view
    }

    /// Carpeta del panel activo de una sesión de tmux.
    static func currentPath(tmux: String, session: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmux)
        process.arguments = ["display-message", "-p", "-t", "=\(session):", "#{pane_current_path}"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return process.terminationStatus == 0 && !path.isEmpty ? path : nil
    }
}
