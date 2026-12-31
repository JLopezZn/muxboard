import Foundation

/// Cambios sobre una sesión que ya está corriendo, sin cerrar ningún panel.
struct LiveSession {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private struct RunningPane {
        let id: String
        let window: String
        var paneID: String
        let agent: String
    }

    let tmux: [String]

    @discardableResult
    private func run(_ args: [String], input: String? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = tmux + args
        // Sin un locale UTF-8 (apps abiertas desde Finder) tmux altera los acentos y tabuladores.
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { _, new in new }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let stdin = input.map { _ in Pipe() }
        if let stdin { process.standardInput = stdin }
        try process.run()
        if let stdin, let input {
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let error = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(errorDescription: "tmux \(args.first ?? ""): " + String(decoding: error, as: UTF8.self))
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func panes(_ target: String) throws -> [RunningPane] {
        try run(["list-panes", "-s", "-t", target, "-F", "#{pane_id}\t#{window_id}\t#{@pane_id}\t#{@agent}"])
            .split(separator: "\n").map {
                let f = $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                return RunningPane(id: f[0], window: f[1], paneID: f[2], agent: f[3])
            }
    }

    @discardableResult
    func addAgent(_ pane: Pane, sessionName: String) throws -> String {
        let folder = (pane.folder as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard !pane.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !folder.isEmpty, FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw Failure(errorDescription: "Elige un nombre y una carpeta existente para el agente.")
        }
        let target = "=\(sessionName):"
        let newPane = try run(["split-window", "-d", "-f", "-v", "-l", "35%",
                               "-t", target, "-c", folder.replacingOccurrences(of: "#", with: "##"),
                               "-P", "-F", "#{pane_id}"])
        do {
            try run(["set-option", "-p", "-t", newPane, "@pane_id", pane.id.uuidString])
            try run(["set-option", "-p", "-t", newPane, "@agent", pane.name])
            let command = pane.command.trimmingCharacters(in: .whitespacesAndNewlines)
            if !command.isEmpty {
                let literal = command.hasSuffix(";") ? String(command.dropLast()) + "\\;" : command
                try run(["send-keys", "-t", newPane, "-l", "--", literal])
                try run(["send-keys", "-t", newPane, "Enter"])
            }
        } catch {
            throw Failure(errorDescription: "Se creó el panel \(newPane), pero no se pudo terminar de configurarlo: \(error.localizedDescription)")
        }
        return newPane
    }

    /// Crea los paneles del diseño que no existen en la sesión y acomoda el grid.
    /// Devuelve cuántos paneles se agregaron.
    func apply(_ session: Session) throws -> Int {
        let target = "=\(session.tmuxName):"
        var running = try panes(target)
        let wanted = session.layout.panes

        // Los paneles sin identificador (creados a mano o por otro script) se adoptan: primero por nombre, luego en orden.
        var found: [UUID: String] = [:]
        for pane in wanted {
            if let match = running.first(where: { $0.paneID == pane.id.uuidString }) { found[pane.id] = match.id }
        }
        for byName in [true, false] {
            for pane in wanted where found[pane.id] == nil {
                if let i = running.firstIndex(where: { $0.paneID.isEmpty && (!byName || $0.agent == pane.name) }) {
                    running[i].paneID = pane.id.uuidString
                    found[pane.id] = running[i].id
                }
            }
        }

        let missing = wanted.filter { found[$0.id] == nil }
        let badFolders = missing.map { session.path(for: $0) }.filter {
            var isDir: ObjCBool = false
            return !FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) || !isDir.boolValue
        }
        if !badFolders.isEmpty {
            throw Failure(errorDescription: "Estas carpetas no existen:\n" + badFolders.joined(separator: "\n"))
        }

        let window = running.first { found.values.contains($0.id) }?.window ?? running[0].window
        for pane in missing {
            let folder = session.path(for: pane).replacingOccurrences(of: "#", with: "##")
            let new = try run(["split-window", "-d", "-t", window, "-c", folder, "-P", "-F", "#{pane_id}"])
            found[pane.id] = new
            // Reparte el espacio para que el siguiente split siempre quepa.
            try run(["select-layout", "-t", window, "tiled"])
            let command = pane.command.trimmingCharacters(in: .whitespacesAndNewlines)
            if !command.isEmpty {
                let literal = command.hasSuffix(";") ? String(command.dropLast()) + "\\;" : command
                try run(["send-keys", "-t", new, "-l", "--", literal])
                try run(["send-keys", "-t", new, "Enter"])
            }
        }

        for pane in wanted {
            try run(["set-option", "-p", "-t", found[pane.id]!, "@pane_id", pane.id.uuidString])
            try run(["set-option", "-p", "-t", found[pane.id]!, "@agent", pane.name])
        }
        for (option, value) in TmuxScript.windowOptions(session) {
            if let value {
                try run(["set-option", "-w", "-t", window, option, value])
            } else {
                try run(["set-option", "-w", "-u", "-t", window, option])
            }
        }
        try run(["set-option", "-t", target, "status-interval", "1"])
        try arrange(session.layout, ids: found, window: window)
        return missing.count
    }

    private func arrange(_ layout: Node, ids: [UUID: String], window: String) throws {
        var current = try run(["list-panes", "-t", window, "-F", "#{pane_id}"]).split(separator: "\n").map(String.init)
        let desired = layout.panes.compactMap { ids[$0.id] }.filter(current.contains)
        // tmux asigna las celdas del layout según el orden de los paneles.
        for (i, id) in desired.enumerated() where current[i] != id {
            let j = current.firstIndex(of: id)!
            try run(["swap-pane", "-d", "-s", id, "-t", current[i]])
            current.swapAt(i, j)
        }
        // Paneles abiertos a mano o quitados del diseño: se conservan en una franja inferior.
        var full = layout
        for id in ids.filter({ !current.contains($0.value) }).keys { full = full.removing(id) ?? full }
        let extras = current.count - desired.count
        if extras > 0 {
            let strip = Node.grid(Array(repeating: 1, count: extras), reusing: [])
            full = .split(Split(sideBySide: false, ratio: 0.75, first: full, second: strip))
        }
        try select(full, window: window)
    }

    /// Acomoda todos los paneles de la ventana activa del grid sin cerrar ninguno.
    /// Devuelve el `@pane_id` de cada panel en el orden en que quedaron.
    @discardableResult
    func rearrange(sessionName: String, as arrangement: GridArrangement) throws -> [String] {
        let running = try panes("=\(sessionName):")
        let window = try run(["display-message", "-p", "-t", "=\(sessionName):", "#{window_id}"])
        let ordered = try run(["list-panes", "-t", window, "-F", "#{pane_id}"]).split(separator: "\n").map(String.init)
        let placeholders = ordered.map { _ in Pane() }
        try select(arrangement.layout(placeholders), window: window)
        return ordered.map { id in running.first { $0.id == id }?.paneID ?? "" }
    }

    /// Mueve un panel un lugar antes (-1) o después (+1) en el orden del grid; los tamaños se conservan.
    /// Un panel del grid al que se le puede mandar un mensaje.
    struct Agent: Equatable, Identifiable {
        /// Id de tmux (`%3`).
        let id: String
        let name: String
        /// Lo que corre en el panel (por ejemplo `claude` o `zsh`).
        let command: String
    }

    /// Paneles de la ventana actual del grid, en orden. Sin nombre de agente se llaman «Panel N».
    func agents(sessionName: String) throws -> [Agent] {
        try run(["list-panes", "-t", "=\(sessionName):", "-F", "#{pane_id}\t#{@agent}\t#{pane_current_command}"])
            .split(separator: "\n").enumerated().map { index, line in
                let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                let name = f.count > 1 ? f[1].trimmingCharacters(in: .whitespaces) : ""
                return Agent(id: f[0], name: name.isEmpty ? "Panel \(index + 1)" : name, command: f.count > 2 ? f[2] : "")
            }
    }

    /// Manda el mismo texto a varios paneles del grid. Se pega como un solo bloque (si el programa
    /// lo pide, con pegado entre corchetes), así un mensaje de varias líneas no se envía por partes.
    /// Con `enter` pulsa Enter después. Devuelve los paneles a los que llegó; falla si alguno ya no es del grid.
    @discardableResult
    func send(_ text: String, to panes: [String], sessionName: String, enter: Bool) throws -> [String] {
        let current = Set(try agents(sessionName: sessionName).map(\.id))
        let gone = panes.filter { !current.contains($0) }
        guard gone.isEmpty else {
            throw Failure(errorDescription: "Algunos agentes ya no están en el grid. Vuelve a abrir el mensaje.")
        }
        let buffer = "muxboard-mensaje-\(UUID().uuidString)"
        try run(["load-buffer", "-b", buffer, "-"], input: text)
        defer { _ = try? run(["delete-buffer", "-b", buffer]) }
        for pane in panes where !text.isEmpty { try run(["paste-buffer", "-p", "-b", buffer, "-t", pane]) }
        if enter {
            // Algunos agentes ignoran un Enter que llega pegado al final del pegado.
            if !text.isEmpty { usleep(150_000) }
            for pane in panes { try run(["send-keys", "-t", pane, "Enter"]) }
        }
        return panes
    }

    /// Devuelve el `@pane_id` de ambos paneles, o nil si ya estaba en la orilla.
    @discardableResult
    func move(pane: String, by offset: Int) throws -> (moved: String, other: String)? {
        let window = try run(["display-message", "-p", "-t", pane, "#{window_id}"])
        let rows = try run(["list-panes", "-t", window, "-F", "#{pane_id}\t#{@pane_id}"]).split(separator: "\n").map {
            $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        }
        guard let i = rows.firstIndex(where: { $0[0] == pane }), rows.indices.contains(i + offset) else { return nil }
        let other = rows[i + offset]
        try run(["swap-pane", "-d", "-s", pane, "-t", other[0]])
        try run(["select-pane", "-t", pane])
        return (rows[i].count > 1 ? rows[i][1] : "", other.count > 1 ? other[1] : "")
    }

    private func select(_ full: Node, window: String) throws {
        let size = try run(["display-message", "-p", "-t", window, "#{window_width} #{window_height}"])
            .split(separator: " ").compactMap { Int($0) }
        let body = Self.cells(full, x: 0, y: 0, width: size[0], height: size[1])
        let checksum = body.utf8.reduce(UInt16(0)) { sum, byte in
            ((sum >> 1) | (sum << 15)) &+ UInt16(byte)
        }
        do {
            try run(["select-layout", "-t", window, String(format: "%04x,", checksum) + body])
        } catch {
            // La ventana es demasiado chica para el diseño exacto.
            try run(["select-layout", "-t", window, "tiled"])
        }
    }

    /// Formato de `#{window_layout}`: {} = lado a lado, [] = apilados.
    private static func cells(_ node: Node, x: Int, y: Int, width: Int, height: Int) -> String {
        let cell = "\(width)x\(height),\(x),\(y)"
        switch node {
        case .pane:
            return cell + ",0"
        case .split(let s):
            let total = (s.sideBySide ? width : height) - 1
            let first = max(1, min(total - 1, Int((Double(total) * s.ratio).rounded())))
            let a = s.sideBySide
                ? cells(s.first, x: x, y: y, width: first, height: height)
                : cells(s.first, x: x, y: y, width: width, height: first)
            let b = s.sideBySide
                ? cells(s.second, x: x + first + 1, y: y, width: total - first, height: height)
                : cells(s.second, x: x, y: y + first + 1, width: width, height: total - first)
            return cell + (s.sideBySide ? "{\(a),\(b)}" : "[\(a),\(b)]")
        }
    }
}

/// Sesiones vivas en el servidor tmux, separadas por origen.
struct TmuxSessionInfo: Equatable, Hashable {
    let name: String
    let panes: Int
    /// La creó Muxboard (sus paneles tienen la marca `@pane_id`).
    let fromMuxboard: Bool
}

enum TmuxSessions {
    /// Sesión de la terminal flotante (⌘J). No es un grid, así que no aparece en el selector.
    static let shell = "muxboard-shell"

    /// Lista las sesiones del servidor. Devuelve [] si tmux no corre o no hay servidor.
    static func list(tmux: [String]) -> [TmuxSessionInfo] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = tmux + ["list-panes", "-a", "-F", "#{session_name}\t#{@pane_id}"]
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { _, new in new }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        var panes: [String: Int] = [:]
        var marked: Set<String> = []
        var order: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let name = fields.first, !name.isEmpty, name != shell else { continue }
            if panes[name] == nil { order.append(name) }
            panes[name, default: 0] += 1
            if fields.count > 1, !fields[1].isEmpty { marked.insert(name) }
        }
        return order.sorted().map { TmuxSessionInfo(name: $0, panes: panes[$0]!, fromMuxboard: marked.contains($0)) }
    }

    /// Reparte las sesiones vivas en: guardadas en Muxboard, de Muxboard sin guardar, y otras de tmux.
    static func group(_ sessions: [TmuxSessionInfo], saved: Set<String>)
        -> (saved: [TmuxSessionInfo], unsaved: [TmuxSessionInfo], others: [TmuxSessionInfo]) {
        (sessions.filter { saved.contains($0.name) },
         sessions.filter { !saved.contains($0.name) && $0.fromMuxboard },
         sessions.filter { !saved.contains($0.name) && !$0.fromMuxboard })
    }
}
