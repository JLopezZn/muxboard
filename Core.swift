import AppKit

struct Pane: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = "Agente"
    var command = "copilot --allow-all"
    /// Vacío = usa la carpeta de la sesión.
    var folder = ""
    /// Rol que Muxboard le dio al agente (por ahora solo «director»); nil si no tiene.
    var role: String? = nil

    static let director = "director"
}

struct Split: Codable, Equatable {
    var id = UUID()
    /// true = hijos lado a lado; false = uno arriba del otro.
    var sideBySide: Bool
    /// Fracción del espacio que ocupa el primer hijo.
    var ratio = 0.5
    var first: Node
    var second: Node
}

indirect enum Node: Codable, Equatable {
    case pane(Pane)
    case split(Split)

    var panes: [Pane] {
        switch self {
        case .pane(let p): return [p]
        case .split(let s): return s.first.panes + s.second.panes
        }
    }

    func mapPanes(_ transform: (Pane) -> Pane) -> Node {
        switch self {
        case .pane(let p): return .pane(transform(p))
        case .split(var s):
            s.first = s.first.mapPanes(transform)
            s.second = s.second.mapPanes(transform)
            return .split(s)
        }
    }

    func configuringAgent(_ paneID: UUID, name: String, command: String, folder: String) -> Node {
        mapPanes { pane in
            var result = pane
            if result.id == paneID {
                result.name = name
                result.command = command
                result.folder = folder
            }
            return result
        }
    }

    func splitting(_ paneID: UUID, sideBySide: Bool, adding new: Pane) -> Node {
        switch self {
        case .pane(let p):
            guard p.id == paneID else { return self }
            return .split(Split(sideBySide: sideBySide, first: self, second: .pane(new)))
        case .split(var s):
            s.first = s.first.splitting(paneID, sideBySide: sideBySide, adding: new)
            s.second = s.second.splitting(paneID, sideBySide: sideBySide, adding: new)
            return .split(s)
        }
    }

    /// nil si el nodo completo era el panel eliminado.
    func removing(_ paneID: UUID) -> Node? {
        switch self {
        case .pane(let p): return p.id == paneID ? nil : self
        case .split(var s):
            guard let first = s.first.removing(paneID) else { return s.second }
            guard let second = s.second.removing(paneID) else { return first }
            s.first = first
            s.second = second
            return .split(s)
        }
    }

    func settingRatio(_ splitID: UUID, _ ratio: Double) -> Node {
        guard case .split(var s) = self else { return self }
        if s.id == splitID {
            s.ratio = min(0.85, max(0.15, ratio))
        } else {
            s.first = s.first.settingRatio(splitID, ratio)
            s.second = s.second.settingRatio(splitID, ratio)
        }
        return .split(s)
    }

    /// Intercambia la posición de dos paneles; el tamaño de cada celda no cambia.
    func swapping(_ a: UUID, _ b: UUID) -> Node {
        let all = panes
        guard let first = all.first(where: { $0.id == a }), let second = all.first(where: { $0.id == b }) else { return self }
        return mapPanes { $0.id == a ? second : $0.id == b ? first : $0 }
    }

    /// Mueve un panel junto a otro (o lo intercambia si se suelta al centro).
    func moving(_ source: UUID, onto target: UUID, at edge: PaneDropEdge) -> Node {
        guard source != target, let moved = panes.first(where: { $0.id == source }),
              panes.contains(where: { $0.id == target }) else { return self }
        if edge == .center { return swapping(source, target) }
        guard let rest = removing(source) else { return self }
        return rest.placing(moved, beside: target, at: edge)
    }

    /// Lleva un panel a una orilla del grid completo: ocupa toda la fila o columna de ese lado.
    func movingToEdge(_ source: UUID, _ edge: PaneDropEdge) -> Node {
        guard edge != .center, let moved = panes.first(where: { $0.id == source }),
              let rest = removing(source) else { return self }
        let sideBySide = edge == .left || edge == .right
        let before = edge == .left || edge == .top
        // El panel nuevo ocupa lo que le tocaría a una fila (o columna) más.
        let groups = Double(max(1, rest.groups(sideBySide: sideBySide)))
        let share = 1 / (groups + 1)
        return .split(Split(sideBySide: sideBySide, ratio: before ? share : 1 - share,
                            first: before ? .pane(moved) : rest,
                            second: before ? rest : .pane(moved)))
    }

    /// Cuántas filas (o columnas) seguidas tiene el nivel de arriba del diseño.
    private func groups(sideBySide: Bool) -> Int {
        guard case .split(let s) = self, s.sideBySide == sideBySide else { return 1 }
        return s.first.groups(sideBySide: sideBySide) + s.second.groups(sideBySide: sideBySide)
    }

    private func placing(_ moved: Pane, beside target: UUID, at edge: PaneDropEdge) -> Node {
        switch self {
        case .pane(let p):
            guard p.id == target else { return self }
            let sideBySide = edge == .left || edge == .right
            let before = edge == .left || edge == .top
            return .split(Split(sideBySide: sideBySide,
                                first: before ? .pane(moved) : self,
                                second: before ? self : .pane(moved)))
        case .split(var s):
            s.first = s.first.placing(moved, beside: target, at: edge)
            s.second = s.second.placing(moved, beside: target, at: edge)
            return .split(s)
        }
    }

    /// `counts` = paneles por columna (o por fila). Reutiliza los paneles existentes en orden.
    static func grid(_ counts: [Int], columns: Bool = true, reusing old: [Pane]) -> Node {
        var queue = old
        var index = 0
        func nextPane() -> Node {
            index += 1
            if !queue.isEmpty { return .pane(queue.removeFirst()) }
            var p = Pane(name: "Agente \(index)")
            if let last = old.last {
                p.command = last.command
                p.folder = last.folder
            }
            return .pane(p)
        }
        func chain(_ nodes: [Node], sideBySide: Bool) -> Node {
            guard nodes.count > 1 else { return nodes[0] }
            return .split(Split(sideBySide: sideBySide, ratio: 1 / Double(nodes.count),
                                first: nodes[0],
                                second: chain(Array(nodes.dropFirst()), sideBySide: sideBySide)))
        }
        let groups = counts.map { count in
            chain((0..<count).map { _ in nextPane() }, sideBySide: !columns)
        }
        return chain(groups, sideBySide: columns)
    }
}

/// Dónde se suelta un panel arrastrado sobre otro.
enum PaneDropEdge: Equatable {
    case center, left, right, top, bottom

    /// `x`, `y` van de 0 a 1 dentro del panel destino (y = 0 arriba).
    static func at(x: Double, y: Double) -> PaneDropEdge {
        if (0.3...0.7).contains(x) && (0.3...0.7).contains(y) { return .center }
        let distances: [(PaneDropEdge, Double)] = [(.left, x), (.right, 1 - x), (.top, y), (.bottom, 1 - y)]
        return distances.min { $0.1 < $1.1 }!.0
    }
}

/// Adónde va un panel que se arrastra en el editor del grid.
enum PaneDropTarget: Equatable {
    /// Junto a otro panel (o intercambiado si es el centro).
    case pane(UUID, PaneDropEdge)
    /// A lo largo de toda una orilla del grid.
    case grid(PaneDropEdge)

    /// `frames` y `grid` en el mismo sistema de coordenadas que `point`.
    static func resolve(_ point: CGPoint, frames: [UUID: CGRect], grid: CGRect, dragging: UUID) -> PaneDropTarget? {
        guard grid.width > 0, grid.height > 0 else { return nil }
        if !grid.contains(point) {
            let outside: [(PaneDropEdge, CGFloat)] = [(.left, grid.minX - point.x), (.right, point.x - grid.maxX),
                                                      (.top, grid.minY - point.y), (.bottom, point.y - grid.maxY)]
            return .grid(outside.max { $0.1 < $1.1 }!.0)
        }
        guard let (id, rect) = frames.first(where: { $0.value.contains(point) }), id != dragging,
              rect.width > 0, rect.height > 0 else { return nil }
        return .pane(id, PaneDropEdge.at(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height))
    }

    func applied(to layout: Node, moving source: UUID) -> Node {
        switch self {
        case .pane(let target, let edge): return layout.moving(source, onto: target, at: edge)
        case .grid(let edge): return layout.movingToEdge(source, edge)
        }
    }
}

/// Formas de acomodar un grid que ya está corriendo, según cuántos paneles tiene.
enum GridArrangement: String, CaseIterable, Identifiable {
    case columns, rows, mosaic, twoColumns, twoRows, mainLeft, mainTop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .columns: return "Columnas"
        case .rows: return "Filas"
        case .mosaic: return "Mosaico"
        case .twoColumns: return "2 columnas"
        case .twoRows: return "2 filas"
        case .mainLeft: return "Principal a la izquierda"
        case .mainTop: return "Principal arriba"
        }
    }

    var symbol: String {
        switch self {
        case .columns: return "rectangle.split.3x1"
        case .rows: return "rectangle.split.1x2"
        case .mosaic: return "square.grid.2x2"
        case .twoColumns: return "rectangle.split.2x1"
        case .twoRows: return "rectangle.split.1x2"
        case .mainLeft: return "rectangle.leadinghalf.inset.filled"
        case .mainTop: return "rectangle.tophalf.inset.filled"
        }
    }

    /// Paneles por grupo y si los grupos van lado a lado (columnas) o apilados (filas).
    func counts(_ n: Int) -> (counts: [Int], columns: Bool) {
        let n = max(1, n)
        func split(_ total: Int, into groups: Int) -> [Int] {
            let groups = max(1, min(groups, total))
            return (0..<groups).map { total / groups + ($0 < total % groups ? 1 : 0) }
        }
        switch self {
        case .columns: return (Array(repeating: 1, count: n), true)
        case .rows: return (Array(repeating: 1, count: n), false)
        case .mosaic: return (split(n, into: Int(Double(n).squareRoot().rounded(.up))), true)
        case .twoColumns: return (split(n, into: 2), true)
        case .twoRows: return (split(n, into: 2), false)
        case .mainLeft: return (n == 1 ? [1] : [1, n - 1], true)
        case .mainTop: return (n == 1 ? [1] : [1, n - 1], false)
        }
    }

    func layout(_ panes: [Pane]) -> Node {
        let (counts, columns) = counts(panes.count)
        return Node.grid(counts, columns: columns, reusing: panes)
    }

    /// El diseño guardado con este acomodo, siguiendo el orden en vivo (`@pane_id` de cada panel).
    /// nil si el grid en vivo no tiene exactamente los mismos agentes que el guardado.
    func saved(_ layout: Node, liveOrder: [String]) -> Node? {
        let byID = Dictionary(layout.panes.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = liveOrder.compactMap { byID[$0] }
        guard ordered.count == liveOrder.count, ordered.count == layout.panes.count,
              Set(ordered.map(\.id)).count == ordered.count else { return nil }
        return self.layout(ordered)
    }

    /// El diseño guardado tras intercambiar dos paneles en vivo; nil si alguno no está guardado.
    static func swapped(_ layout: Node, _ a: String, _ b: String) -> Node? {
        let ids = Set(layout.panes.map(\.id.uuidString))
        guard ids.contains(a), ids.contains(b), let first = UUID(uuidString: a), let second = UUID(uuidString: b) else { return nil }
        return layout.swapping(first, second)
    }
}

struct Session: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var folder = "~"
    var mouse = true
    /// Opcional para poder leer sesiones guardadas sin este campo.
    var dark: Bool?
    /// Porcentaje de opacidad del fondo en modo oscuro.
    var opacity: Int?
    /// Banco de proyectos al que pertenece; nil en las sesiones de antes de los bancos (son del primero).
    var bank: UUID?
    var layout: Node

    var isDark: Bool { dark ?? true }
    var backgroundOpacity: Int { opacity ?? 100 }

    static func new(name: String) -> Session {
        Session(name: name, layout: Node.grid([2, 2], reusing: []))
    }

    static func quick(name: String) -> Session {
        var session = new(name: name)
        session.layout = session.layout.mapPanes { pane in
            var pane = pane
            pane.command = ""
            return pane
        }
        return session
    }

    mutating func appendLivePane(_ pane: Pane) {
        layout = .split(Split(sideBySide: false, ratio: 0.65, first: layout, second: .pane(pane)))
    }

    /// tmux no admite "." ni ":" en nombres de sesión.
    var tmuxName: String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .map { ".:".contains($0) || $0.isWhitespace ? "-" : String($0) }
            .joined()
        return clean.isEmpty ? "agentes" : clean
    }

    func path(for pane: Pane) -> String {
        let raw = pane.folder.trimmingCharacters(in: .whitespaces)
        let chosen = raw.isEmpty ? folder.trimmingCharacters(in: .whitespaces) : raw
        return ((chosen.isEmpty ? "~" : chosen) as NSString).expandingTildeInPath
    }

    var missingFolders: [String] {
        let missing = layout.panes.map { path(for: $0) }.filter {
            var isDir: ObjCBool = false
            return !FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) || !isDir.boolValue
        }
        return Array(Set(missing)).sorted()
    }
}

enum LiveRemoval {
    static func updating(saved: Session, draft: Session, paneID: UUID?) -> (Session, Session)? {
        guard let paneID, saved.layout.panes.filter({ $0.id == paneID }).count == 1,
              let savedLayout = saved.layout.removing(paneID) else { return nil }
        let matches = draft.layout.panes.filter { $0.id == paneID }.count
        guard matches <= 1, matches == 0 || draft.layout.removing(paneID) != nil else { return nil }
        var saved = saved
        var draft = draft
        saved.layout = savedLayout
        if matches == 1, let layout = draft.layout.removing(paneID) { draft.layout = layout }
        return (saved, draft)
    }
}

/// Modo de línea de comandos que usa la extensión de VS Code.
enum CLI {
    /// nil si los argumentos no piden este modo.
    /// `--list-sessions` o `--script <sesión>`.
    static func run(_ args: [String], sessions file: URL, tmux: String?) -> (status: Int32, output: String)? {
        guard let mode = args.first, mode == "--list-sessions" || mode == "--script" else { return nil }
        guard let data = try? Data(contentsOf: file),
              let sessions = try? JSONDecoder().decode([Session].self, from: data) else {
            return (1, "No hay sesiones guardadas en Muxboard.")
        }
        if mode == "--list-sessions" { return (0, sessions.map(\.name).joined(separator: "\n")) }
        guard args.count == 2, let session = sessions.first(where: { $0.name == args[1] }) else {
            return (1, "No encontré esa sesión en Muxboard.")
        }
        guard let tmux else { return (1, "No encontré tmux. Instálalo con: brew install tmux") }
        if !session.missingFolders.isEmpty {
            return (1, "Estas carpetas no existen:\n" + session.missingFolders.joined(separator: "\n"))
        }
        return (0, TmuxScript.build(session, tmux: [tmux]))
    }
}

/// Comando guardado del menú de agentes. Vacío = terminal libre.
struct AgentCommand: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    var command: String

    static let defaults = [
        AgentCommand(title: "Copilot (permitir todo)", command: "copilot --allow-all"),
        AgentCommand(title: "Copilot", command: "copilot"),
        AgentCommand(title: "Claude Code", command: "claude"),
        AgentCommand(title: "Codex", command: "codex"),
        AgentCommand(title: "Terminal libre", command: ""),
    ]

    /// Agrega los predeterminados que falten sin tocar los demás.
    static func restoringDefaults(_ list: [AgentCommand]) -> [AgentCommand] {
        list + defaults.filter { item in !list.contains { $0.command == item.command } }
    }
}

/// Lista de carpetas usadas, la más reciente primero.
enum Folders {
    static func adding(_ paths: [String], to list: [String]) -> [String] {
        var result = list
        for path in paths.reversed() {
            var isDir: ObjCBool = false
            let full = (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            guard full.hasPrefix("/"), FileManager.default.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else { continue }
            let short = ((full as NSString).standardizingPath as NSString).abbreviatingWithTildeInPath
            guard short != "~" else { continue }
            result.removeAll { $0 == short }
            result.insert(short, at: 0)
        }
        return Array(result.prefix(30))
    }
}

enum TmuxScript {
    static let legacyPaneBorderFormat = "#[fg=colour16,bg=colour226,bold] #{@agent} #[default]"
    /// Fondo que versiones anteriores ponían a la ventana; se quita al reconectar.
    static let legacyWindowStyle = "bg=colour234,fg=colour252"
    /// Formatos de versiones anteriores que se cambian por el actual al reconectar.
    static let previousPaneBorderFormats = [
        legacyPaneBorderFormat,
        "#[fg=colour16,bg=colour226,bold] #{@agent}#{?#{pane_last_output_time},#{?#{e|>=:#{t/d:pane_last_output_time},30}, ◦,},} #[default]",
    ]
    /// Nombre del agente, ♛ si es el director y ◦ si lleva 30 segundos sin escribir.
    static let paneBorderFormat = "#[fg=colour16,bg=colour226,bold] #{@agent}#{?#{==:#{@role},director}, ♛,}#{?#{pane_last_output_time},#{?#{e|>=:#{t/d:pane_last_output_time},30}, ◦,},} #[default]"

    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Un ";" final en un argumento es un separador de comandos para tmux.
    private static func arg(_ s: String) -> String {
        quote(s.hasSuffix(";") ? String(s.dropLast()) + "\\;" : s)
    }

    /// tmux expande "#" como formato en rutas de inicio.
    private static func dir(_ s: String) -> String {
        arg(s.replacingOccurrences(of: "#", with: "##"))
    }

    /// Opciones de ventana tmux para el nombre de cada panel y el modo oscuro.
    /// Un valor nil quita la opción.
    static func windowOptions(_ session: Session) -> [(String, String?)] {
        // Sin window-style: tmux no lo aplica al panel activo (usa window-active-style), así que al
        // hacer clic el panel cambiaba de fondo y los demás se veían sombreados.
        var options: [(String, String?)] = [
            ("pane-border-status", "top"),
            ("pane-border-format", paneBorderFormat),
            ("window-style", nil),
        ]
        if session.isDark {
            // Con transparencia tmux no debe pintar el fondo: lo pone el perfil de Terminal.
            let solid = session.backgroundOpacity == 100
            let background = solid ? "bg=colour234," : ""
            options += [
                ("pane-border-style", background + "fg=colour240"),
                ("pane-active-border-style", background + "fg=colour39"),
            ]
        }
        return options
    }

    static func profileName(_ session: Session) -> String {
        "Muxboard \(session.backgroundOpacity)"
    }

    /// Perfil de Terminal (.terminal) oscuro con la opacidad de la sesión.
    static func profile(_ session: Session) throws -> Data {
        func color(_ white: CGFloat, alpha: CGFloat = 1) throws -> Data {
            try NSKeyedArchiver.archivedData(withRootObject: NSColor(srgbRed: white, green: white, blue: white, alpha: alpha),
                                             requiringSecureCoding: false)
        }
        let settings: [String: Any] = [
            "name": profileName(session),
            "type": "Window Settings",
            "ProfileCurrentVersion": 2.07,
            "BackgroundColor": try color(28 / 255, alpha: CGFloat(session.backgroundOpacity) / 100),
            "BackgroundBlur": 0.0,
            "TextColor": try color(0.85),
            "TextBoldColor": try color(1),
            "CursorColor": try color(0.7),
            "SelectionColor": try color(0.3),
            // Al importar el perfil Terminal abre una ventana; así se cierra sola.
            "CommandString": "exit",
            "RunCommandAsShell": false,
            "shellExitAction": 0,
        ]
        return try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
    }

    /// Aplica el perfil a la pestaña de Terminal que ejecuta el script, importándolo si falta.
    private static func darkTerminal(_ session: Session, file: String) -> String {
        """
        if [ "$TERM_PROGRAM" = Apple_Terminal ]; then
        osascript - "$(tty)" \(quote(profileName(session))) \(quote(file)) >/dev/null 2>&1 <<'APPLESCRIPT'
        on run argv
          set profileName to item 2 of argv
          tell application "Terminal" to set found to exists settings set profileName
          if not found then
            do shell script "open -g -a Terminal " & quoted form of item 3 of argv
            repeat 50 times
              delay 0.1
              tell application "Terminal" to set found to exists settings set profileName
              if found then exit repeat
            end repeat
          end if
          tell application "Terminal"
            repeat with w in windows
              repeat with t in tabs of w
                if tty of t is (item 1 of argv) then set current settings of t to settings set profileName
              end repeat
            end repeat
          end tell
        end run
        APPLESCRIPT
        fi
        """
    }

    /// Terminal.app anterior a la versión 460 no entiende color de 24 bits, pero tmux cree que sí.
    /// Se conecta como "nsterm" y solo a ese tipo se le quita, para que tmux convierta a 256 colores.
    private static let trueColorFix = """
    fix_colors() { :; }
    if [ "$TERM_PROGRAM" = Apple_Terminal ] && [ "${TERM_PROGRAM_VERSION%%.*}" -lt 460 ]; then
    export TERM=nsterm-256color
    fix_colors() { tm set-option -s 'terminal-overrides[90]' 'nsterm*:setrgbf@:setrgbb@'; }
    fi
    """

    static func build(_ session: Session, tmux: [String], attach: Bool = true, profile: String? = nil) -> String {
        let name = session.tmuxName
        let target = quote("=\(name):")
        var out = [
            "#!/bin/bash",
            "tm() { \(tmux.map(quote).joined(separator: " ")) \"$@\"; }",
        ]
        let style = ["tm set-option -t \(target) status-interval 1"] + windowOptions(session).map { option, value in
            value.map { "tm set-option -w -t \(target) \(option) \(quote($0))" } ?? "tm set-option -w -u -t \(target) \(option)"
        }
        if attach {
            if session.isDark, let profile { out.append(darkTerminal(session, file: profile)) }
            out += [
                trueColorFix,
                // Agranda la ventana de Terminal antes de medirla.
                "printf '\\e[8;55;210t'",
                "sleep 0.4",
                "if tm has-session -t \(target) 2>/dev/null; then",
            ]
            out += style
            out += ["fix_colors", "tm attach-session -t \(target); exit", "fi"]
        }
        out += [
            "read -r ROWS COLS < <(stty size 2>/dev/null)",
            "created=0",
            "fail() { echo \"No se pudo crear la sesión tmux.\"; if [ \"$created\" = 1 ]; then tm kill-session -t \(target) 2>/dev/null; fi; exit 1; }",
        ]

        var variables: [UUID: String] = [:]
        var splits: [String] = []
        var counter = 0

        func place(_ node: Node, in variable: String) {
            switch node {
            case .pane(let p):
                variables[p.id] = variable
            case .split(let s):
                counter += 1
                let next = "P\(counter)"
                let percent = Int(((1 - s.ratio) * 100).rounded())
                let folder = dir(session.path(for: s.second.panes[0]))
                splits.append("\(next)=$(tm split-window \(s.sideBySide ? "-h" : "-v") -t \"$\(variable)\" -l \(percent)% -c \(folder) -P -F '#{pane_id}') || fail")
                place(s.first, in: variable)
                place(s.second, in: next)
            }
        }
        place(session.layout, in: "P0")

        let firstFolder = dir(session.path(for: session.layout.panes[0]))
        out.append("P0=$(tm new-session -d -s \(arg(name)) -x \"${COLS:-200}\" -y \"${ROWS:-50}\" -c \(firstFolder) -P -F '#{pane_id}') || fail")
        out.append("created=1")
        out += splits
        out += [
            "tm set-option -t \(target) mouse \(session.mouse ? "on" : "off")",
        ]
        if session.isDark { out.append("tm set-option -t \(target) status-style 'bg=colour236,fg=colour252'") }
        out += style
        for pane in session.layout.panes {
            let v = "\"$\(variables[pane.id]!)\""
            out.append("tm set-option -p -t \(v) @agent \(arg(pane.name))")
            out.append("tm set-option -p -t \(v) @pane_id \(pane.id.uuidString)")
            if pane.role == Pane.director { out.append("tm set-option -p -t \(v) @role director") }
            let command = pane.command.trimmingCharacters(in: .whitespacesAndNewlines)
            if !command.isEmpty {
                out.append("tm send-keys -t \(v) -l -- \(arg(command))")
                out.append("tm send-keys -t \(v) Enter")
            }
        }
        out.append("tm select-pane -t \"$P0\"")
        if attach { out += ["fix_colors", "tm attach-session -t \(target)"] }
        return out.joined(separator: "\n") + "\n"
    }
}
