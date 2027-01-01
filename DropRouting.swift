import AppKit

enum GridClickRouting {
    static func targetsTerminal(_ event: NSEvent, terminal: NSView) -> Bool {
        guard let window = terminal.window, event.window === window,
              let content = window.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = content.hitTest(point), !(hit is NSScroller) else { return false }
        return hit === terminal || hit.isDescendant(of: terminal)
    }
}

struct GridPane: Equatable {
    let id: String
    let left: Int
    let top: Int
    let width: Int
    let height: Int
    let inMode: Bool
}

struct LivePaneSelection: Equatable {
    let sessionName: String
    let sessionID: String
    let clientPID: Int32
    let clientTTY: String
    let windowID: String
    let paneID: String
    let processID: Int32
    let savedPaneOption: String
    let name: String
    let command: String

    var savedPaneID: UUID? { UUID(uuidString: savedPaneOption) }
    var displayName: String { name.isEmpty ? "Panel \(paneID)" : name }
}

struct LiveSelectionState {
    private(set) var selected: LivePaneSelection?
    private(set) var resolving = false
    private var confirmationPending = false

    mutating func begin() {
        resolving = true
    }

    mutating func requestConfirmation() -> LivePaneSelection? {
        if resolving {
            confirmationPending = true
            return nil
        }
        return selected
    }

    mutating func finish(_ selection: LivePaneSelection?) -> (confirmation: LivePaneSelection?, failed: Bool) {
        selected = selection
        resolving = false
        let requested = confirmationPending
        confirmationPending = false
        return (requested ? selection : nil, requested && selection == nil)
    }

    mutating func clear() {
        self = LiveSelectionState()
    }
}

enum GridDrop {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func pane(atColumn column: Int, row: Int, clientWidth: Int, clientHeight: Int,
                     offsetX: Int, offsetY: Int, statusLines: Int, statusAtTop: Bool,
                     borderStatus: String, panes: [GridPane]) -> GridPane? {
        guard column >= 0, column < clientWidth, row >= 0, row < clientHeight,
              statusLines >= 0, statusLines < clientHeight else { return nil }
        if statusAtTop && row < statusLines { return nil }
        if !statusAtTop && row >= clientHeight - statusLines { return nil }
        let x = column + offsetX
        let y = row - (statusAtTop ? statusLines : 0) + offsetY
        let inside = panes.filter { x >= $0.left && x < $0.left + $0.width &&
                                    y >= $0.top && y < $0.top + $0.height }
        if inside.count == 1 { return inside[0] }
        let title = panes.filter {
            x >= $0.left && x < $0.left + $0.width &&
            ((borderStatus == "top" && y == $0.top - 1) ||
             (borderStatus == "bottom" && y == $0.top + $0.height))
        }
        return title.count == 1 ? title[0] : nil
    }

    static func paths(_ urls: [URL]) throws -> String {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else {
            throw Failure(errorDescription: "Arrastra archivos o carpetas locales.")
        }
        let paths = urls.map(\.path)
        guard paths.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } }) else {
            throw Failure(errorDescription: "La ruta contiene caracteres de control y no se puede pegar de forma segura.")
        }
        return paths.joined(separator: " ")
    }
}

struct TmuxDropRouter {
    let tmux: [String]

    @discardableResult
    private func run(_ arguments: [String], input: String? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = tmux + arguments
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "TMUX")
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let stdin = Pipe()
        if input != nil { process.standardInput = stdin }
        try process.run()
        if let input {
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try stdin.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GridDrop.Failure(errorDescription: "No se pudo completar la operación en tmux. Comprueba que el grid siga conectado.")
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func clientTTY(pid: Int32, session: String) throws -> String {
        let records = try run(["list-clients", "-F", "#{client_pid}\t#{client_tty}\t#{session_name}"])
        for line in records.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 3, Int32(parts[0]) == pid, parts[2] == session { return parts[1] }
        }
        throw GridDrop.Failure(errorDescription: "El grid ya no está conectado.")
    }

    func enableIdleIndicator(session: String) throws {
        let fields = try run(["display-message", "-p", "-t", "=\(session):", "-F",
                              "#{session_id}\t#{window_id}\t#{window_linked}\t#{pane_last_output_time}"])
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 4, fields[0].hasPrefix("$"), fields[1].hasPrefix("@"),
              fields[2] == "0", Int64(fields[3]) != nil else { return }
        let format = try run(["show-options", "-w", "-v", "-t", fields[1], "pane-border-format"])
        guard TmuxScript.previousPaneBorderFormats.contains(format) || format == TmuxScript.paneBorderFormat else { return }
        if format != TmuxScript.paneBorderFormat {
            try run(["set-option", "-w", "-t", fields[1], "pane-border-format", TmuxScript.paneBorderFormat])
        }
        try run(["set-option", "-t", fields[0], "status-interval", "1"])
        // Sesiones creadas con versiones anteriores: quita el fondo que sombreaba los paneles inactivos.
        if (try? run(["show-options", "-w", "-v", "-t", fields[1], "window-style"])) == TmuxScript.legacyWindowStyle {
            try run(["set-option", "-w", "-u", "-t", fields[1], "window-style"])
        }
    }

    private func layout(tty: String, column: Int, row: Int, cols: Int, rows: Int) throws -> (String, GridPane) {
        let format = "#{window_id}\t#{window_offset_x}\t#{window_offset_y}\t#{status}\t#{status-position}\t#{client_width}\t#{client_height}\t#{pane-border-status}\t#{window_zoomed_flag}"
        let fields = try run(["display-message", "-p", "-c", tty, "-F", format])
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 9, fields[0].hasPrefix("@"),
              let width = Int(fields[5]), let height = Int(fields[6]), width == cols, height == rows else {
            throw GridDrop.Failure(errorDescription: "El tamaño del grid cambió. Vuelve a soltar el archivo.")
        }
        let status: Int
        switch fields[3] {
        case "on": status = 1
        case "off": status = 0
        default:
            guard let count = Int(fields[3]) else { throw GridDrop.Failure(errorDescription: "No se pudo identificar la barra de tmux.") }
            status = count
        }
        let result = try run(["list-panes", "-t", fields[0], "-F",
                              "#{pane_id}\t#{pane_left}\t#{pane_top}\t#{pane_width}\t#{pane_height}\t#{pane_in_mode}\t#{pane_active}"])
        let panes = result.split(separator: "\n").compactMap { line -> GridPane? in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 7, (fields[8] != "1" || parts[6] == "1"),
                  parts[0].hasPrefix("%"), let x = Int(parts[1]), let y = Int(parts[2]),
                  let w = Int(parts[3]), let h = Int(parts[4]), let mode = Int(parts[5]) else { return nil }
            return GridPane(id: parts[0], left: x, top: y, width: w, height: h, inMode: mode != 0)
        }
        guard let pane = GridDrop.pane(atColumn: column, row: row, clientWidth: width, clientHeight: height,
                                       offsetX: Int(fields[1]) ?? 0, offsetY: Int(fields[2]) ?? 0,
                                       statusLines: status, statusAtTop: fields[4] == "top",
                                       borderStatus: fields[7], panes: panes), !pane.inMode else {
            throw GridDrop.Failure(errorDescription: "Suelta el archivo dentro de un agente activo, no en un borde o menú.")
        }
        return (fields[0], pane)
    }

    func inspect(clientPID: Int32, session: String, column: Int, row: Int,
                 cols: Int, rows: Int) throws -> LivePaneSelection {
        let tty = try clientTTY(pid: clientPID, session: session)
        let initial = try layout(tty: tty, column: column, row: row, cols: cols, rows: rows)
        let client = try run(["display-message", "-p", "-c", tty, "-F", "#{session_id}\t#{window_id}"])
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        let info = try run(["display-message", "-p", "-t", initial.1.id, "-F",
                            "#{pane_id}\t#{window_id}\t#{pane_pid}\t#{@pane_id}\t#{@agent}\t#{pane_current_command}"])
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard client.count == 2, client[0].hasPrefix("$"), client[1] == initial.0,
              info.count == 6, info[0] == initial.1.id, info[1] == initial.0,
              let pid = Int32(info[2]), pid > 0 else {
            throw GridDrop.Failure(errorDescription: "No se pudo identificar el panel seleccionado.")
        }
        let currentTTY = try clientTTY(pid: clientPID, session: session)
        let current = try layout(tty: currentTTY, column: column, row: row, cols: cols, rows: rows)
        guard currentTTY == tty, current.0 == initial.0, current.1 == initial.1 else {
            throw GridDrop.Failure(errorDescription: "El grid cambió. Vuelve a seleccionar el agente.")
        }
        return LivePaneSelection(sessionName: session, sessionID: client[0], clientPID: clientPID,
                                 clientTTY: tty, windowID: initial.0, paneID: info[0], processID: pid,
                                 savedPaneOption: info[3], name: info[4], command: info[5])
    }

    func remove(_ selection: LivePaneSelection) throws {
        func identifier(_ value: String, prefix: Character) -> Bool {
            value.first == prefix && value.count > 1 && value.dropFirst().allSatisfy(\.isNumber)
        }
        guard identifier(selection.paneID, prefix: "%"), identifier(selection.windowID, prefix: "@"),
              identifier(selection.sessionID, prefix: "$"), selection.processID > 0 else {
            throw GridDrop.Failure(errorDescription: "El panel seleccionado no es válido.")
        }
        let tty = try clientTTY(pid: selection.clientPID, session: selection.sessionName)
        let client = try run(["display-message", "-p", "-c", tty, "-F", "#{session_id}\t#{window_id}"])
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        let info = try run(["display-message", "-p", "-t", selection.paneID, "-F",
                            "#{pane_id}\t#{window_id}\t#{pane_pid}\t#{@pane_id}\t#{@agent}\t#{pane_current_command}"])
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard tty == selection.clientTTY, client == [selection.sessionID, selection.windowID],
              info.count == 6, info[0] == selection.paneID, info[1] == selection.windowID,
              Int32(info[2]) == selection.processID, info[3] == selection.savedPaneOption,
              info[4] == selection.name else {
            throw GridDrop.Failure(errorDescription: "El panel o la sesión cambiaron. Selecciona de nuevo el agente.")
        }
        let links = try run(["list-windows", "-a", "-F", "#{session_id}\t#{window_id}"])
            .split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
        guard !links.contains(where: { $0.count == 2 && $0[1] == selection.windowID && $0[0] != selection.sessionID }) else {
            throw GridDrop.Failure(errorDescription: "Este grid está compartido con otra sesión tmux; no se puede cerrar el panel desde aquí.")
        }
        let linked = try run(["display-message", "-p", "-t", selection.paneID, "#{window_linked}"])
        guard linked == "0" else {
            throw GridDrop.Failure(errorDescription: "No se puede comprobar que el grid no esté compartido. Actualiza tmux o revisa sus sesiones enlazadas.")
        }
        let check = "#{&&:#{==:#{pane_id},\(selection.paneID)},#{&&:#{==:#{pane_pid},\(selection.processID)},#{&&:#{==:#{window_id},\(selection.windowID)},#{&&:#{==:#{session_id},\(selection.sessionID)},#{&&:#{==:#{window_linked},0},#{>:#{window_panes},1}}}}}}"
        let output = try run(["if-shell", "-t", selection.paneID, "-F", check,
                              "kill-pane -t \(selection.paneID)", "display-message -p MUXBOARD_STALE"])
        guard output != "MUXBOARD_STALE" else {
            throw GridDrop.Failure(errorDescription: "El panel cambió o es el último del grid. No se cerró ningún agente.")
        }
        let remaining: [Substring]
        do {
            remaining = try run(["list-panes", "-a", "-F", "#{pane_id}"]).split(separator: "\n")
        } catch {
            throw GridDrop.Failure(errorDescription: "No se pudo comprobar si tmux cerró el panel. Revisa el grid y la configuración guardada.")
        }
        guard !remaining.contains(Substring(selection.paneID)) else {
            throw GridDrop.Failure(errorDescription: "tmux no cerró el panel seleccionado. El agente sigue abierto.")
        }
    }

    func paste(_ urls: [URL], clientPID: Int32, session: String, column: Int, row: Int,
               cols: Int, rows: Int) throws {
        let content = try GridDrop.paths(urls)
        let tty = try clientTTY(pid: clientPID, session: session)
        let initial = try layout(tty: tty, column: column, row: row, cols: cols, rows: rows)
        let buffer = "muxboard-drop-\(UUID().uuidString)"
        try run(["load-buffer", "-b", buffer, "-"], input: content)
        defer { _ = try? run(["delete-buffer", "-b", buffer]) }
        let currentTTY = try clientTTY(pid: clientPID, session: session)
        let current = try layout(tty: currentTTY, column: column, row: row, cols: cols, rows: rows)
        guard currentTTY == tty, current.0 == initial.0, current.1 == initial.1 else {
            throw GridDrop.Failure(errorDescription: "El grid cambió. Vuelve a soltar el archivo.")
        }
        _ = try run(["select-pane", "-t", current.1.id])
        _ = try run(["paste-buffer", "-p", "-d", "-b", buffer, "-t", current.1.id])
    }
}

/// Convierte la rueda o el trackpad en clics de rueda para tmux (botones 4 y 5),
/// que entra en modo scroll en el panel bajo el cursor, como en Terminal.app.
struct WheelAccumulator {
    /// Puntos de trackpad que equivalen a un clic de rueda.
    static let pointsPerStep: CGFloat = 12
    private var pending: CGFloat = 0

    /// Devuelve el botón (4 = arriba, 5 = abajo) y cuántas veces enviarlo; 0 si aún no llega a un paso.
    mutating func steps(deltaY: CGFloat, precise: Bool) -> (button: Int, count: Int) {
        guard deltaY != 0 else { return (4, 0) }
        if !precise {
            pending = 0
            return (deltaY > 0 ? 4 : 5, max(1, min(Int(abs(deltaY).rounded()), 10)))
        }
        if (pending > 0) != (deltaY > 0) { pending = 0 }
        pending += deltaY
        let count = Int(abs(pending) / Self.pointsPerStep)
        guard count > 0 else { return (pending > 0 ? 4 : 5, 0) }
        let button = pending > 0 ? 4 : 5
        pending -= CGFloat(count) * Self.pointsPerStep * (pending > 0 ? 1 : -1)
        return (button, min(count, 10))
    }

    mutating func reset() { pending = 0 }
}

/// Respuestas de la terminal del grid hacia tmux.
enum TerminalReplies {
    /// SwiftTerm se presenta como VT525 con edición rectangular y márgenes laterales; tmux entonces
    /// redibuja paneles con DECSLRM/DECFRA, que SwiftTerm no ejecuta bien (renglones en blanco o negros
    /// con apps como Copilot). Se presenta como VT220 con color para que tmux use lo básico.
    static let basicDeviceAttributes: [UInt8] = Array("\u{1b}[?62;22c".utf8)

    static func filter(_ data: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        // Respuesta primaria de atributos (DA1): ESC [ ? 6 5 ... c
        let prefix: [UInt8] = Array("\u{1b}[?65".utf8)
        guard data.count >= prefix.count + 1, data.starts(with: prefix), data.last == UInt8(ascii: "c"),
              data.dropFirst(3).dropLast().allSatisfy({ $0 == UInt8(ascii: ";") || (48...57).contains($0) }) else {
            return data
        }
        return basicDeviceAttributes[...]
    }
}
