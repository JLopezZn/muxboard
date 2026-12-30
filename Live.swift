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
    private func run(_ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = tmux + args
        // Sin un locale UTF-8 (apps abiertas desde Finder) tmux altera los acentos y tabuladores.
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { _, new in new }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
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
            guard let name = fields.first, !name.isEmpty else { continue }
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
