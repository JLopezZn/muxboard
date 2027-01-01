import AppKit
import Foundation
import IOKit.hid

/// El Vibe Key de Ulanzi (dongle «AU05») sin Ulanzi Studio es un teclado de 3 botones y una perilla
/// que mandan siempre las mismas teclas de fábrica. Con el switch prendido Muxboard lo toma en
/// exclusiva: sus teclas ya no llegan a ninguna app y cada control hace lo que se configuró, en el
/// grid de la última ventana activa de Muxboard. El teclado de la Mac nunca se toca.
/// Con el switch apagado Muxboard lo suelta y el aparato vuelve a escribir sus teclas normales.
enum VibeKeyControl: String, CaseIterable, Codable, Identifiable {
    case voice, confirm, cancel, knobLeft, knobRight, knobPress

    var id: String { rawValue }

    var title: String {
        switch self {
        case .voice: return "Botón 1 (micrófono)"
        case .confirm: return "Botón 2 (palomita)"
        case .cancel: return "Botón 3 (tache)"
        case .knobLeft: return "Perilla a la izquierda"
        case .knobRight: return "Perilla a la derecha"
        case .knobPress: return "Presionar la perilla"
        }
    }

    var symbol: String {
        switch self {
        case .voice: return "mic"
        case .confirm: return "checkmark.circle"
        case .cancel: return "xmark.circle"
        case .knobLeft: return "arrow.counterclockwise"
        case .knobRight: return "arrow.clockwise"
        case .knobPress: return "smallcircle.filled.circle"
        }
    }
}

/// Dos botones presionados juntos.
enum VibeKeyCombo: String, CaseIterable, Codable, Identifiable {
    case voiceConfirm, voiceCancel, confirmCancel

    var id: String { rawValue }

    var parts: Set<VibeKeyControl> {
        switch self {
        case .voiceConfirm: return [.voice, .confirm]
        case .voiceCancel: return [.voice, .cancel]
        case .confirmCancel: return [.confirm, .cancel]
        }
    }

    var title: String {
        switch self {
        case .voiceConfirm: return "Botones 1 + 2 (micrófono + palomita)"
        case .voiceCancel: return "Botones 1 + 3 (micrófono + tache)"
        case .confirmCancel: return "Botones 2 + 3 (palomita + tache)"
        }
    }

    static func of(_ a: VibeKeyControl, _ b: VibeKeyControl) -> VibeKeyCombo? {
        allCases.first { $0.parts == [a, b] }
    }
}

/// Qué hace la perilla mientras se sostiene un botón.
enum VibeKeyHold: String, CaseIterable, Codable, Identifiable {
    case nothing, spaces, apps, windows

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nothing: return "Nada"
        case .spaces: return "Cambiar de escritorio (⌃← / ⌃→)"
        case .apps: return "Cambiar de app de la Mac (⌘Tab)"
        case .windows: return "Cambiar de ventana de la app (⌘`)"
        }
    }

    static let buttons: [VibeKeyControl] = [.voice, .confirm, .cancel]
}

/// Decide si un botón va solo, junto con otro o sostenido mientras se gira la perilla.
/// - Un botón que forma parte de una combinación configurada espera un instante
///   (`VibeKey.chordWindow`): si en ese tiempo se presiona su pareja, se hace la combinación y
///   ninguno de los dos hace lo suyo.
/// - Un botón con algo configurado al sostenerlo (`holders`) no hace lo suyo hasta soltarlo: si
///   mientras está abajo se gira la perilla, la perilla hace lo de sostenerlo y el botón ya no hace
///   nada al soltarse.
/// Los demás botones y la perilla responden al instante.
struct VibeKeyChords {
    enum Event: Equatable {
        /// Esperar la ventana de combinación para este botón.
        case wait(VibeKeyControl)
        /// Hacer la acción del control; `held` indica que sigue presionado (puede repetir).
        case fire(VibeKeyControl, held: Bool)
        case combo(VibeKeyCombo)
        /// Se soltó: deja de repetir.
        case stop(VibeKeyControl)
        /// Se giró la perilla con este botón sostenido.
        case turn(VibeKeyControl, forward: Bool)
        /// Se soltó el botón después de girar la perilla.
        case endHold(VibeKeyControl)
    }

    var active: Set<VibeKeyCombo> = []
    var holders: Set<VibeKeyControl> = []
    private var pending: VibeKeyControl?
    private var holding: VibeKeyControl?
    private var turned = false
    private var swallowed: Set<VibeKeyControl> = []

    private static let knob: Set<VibeKeyControl> = [.knobLeft, .knobRight, .knobPress]

    mutating func press(_ control: VibeKeyControl) -> [Event] {
        if Self.knob.contains(control) {
            if let held = holding {
                if pending == held { pending = nil }
                guard control != .knobPress else { return [] }
                turned = true
                return [.turn(held, forward: control == .knobRight)]
            }
            return flush() + [.fire(control, held: true)]
        }
        if let first = pending, let combo = VibeKeyCombo.of(first, control), active.contains(combo) {
            pending = nil
            if holding == first { holding = nil }
            swallowed.formUnion(combo.parts)
            return [.combo(combo)]
        }
        let earlier = flush()
        let combines = active.contains(where: { $0.parts.contains(control) })
        if holders.contains(control) && holding == nil {
            holding = control
            turned = false
            if combines { pending = control; return earlier + [.wait(control)] }
            return earlier
        }
        guard combines else { return earlier + [.fire(control, held: true)] }
        pending = control
        return earlier + [.wait(control)]
    }

    mutating func timeout(_ control: VibeKeyControl) -> [Event] {
        guard pending == control else { return [] }
        pending = nil
        // Un botón sostenido se decide al soltarlo.
        if holding == control { return [] }
        return [.fire(control, held: true)]
    }

    mutating func release(_ control: VibeKeyControl) -> [Event] {
        if swallowed.remove(control) != nil { return [] }
        if holding == control {
            holding = nil
            if pending == control { pending = nil }
            return turned ? [.endHold(control)] : [.fire(control, held: false)]
        }
        if pending == control {
            pending = nil
            return [.fire(control, held: false)]
        }
        return [.stop(control)]
    }

    /// Otro control llegó mientras uno esperaba pareja: el que esperaba va solo
    /// (o, si se está sosteniendo, se decide al soltarlo).
    private mutating func flush() -> [Event] {
        guard let first = pending else { return [] }
        pending = nil
        if holding == first { return [] }
        return [.fire(first, held: true)]
    }
}

/// Manda al sistema ⌃← / ⌃→ (cambiar de escritorio), ⌘Tab (cambiar de app) o ⌘` (cambiar de
/// ventana). Para ⌘Tab y ⌘`, ⌘ se queda presionado mientras se sostiene el botón (así el selector
/// de apps sigue abierto) y se suelta al soltarlo. Mandar teclas al sistema necesita el permiso de
/// Accesibilidad.
final class MacSwitcher {
    private var commandDown = false
    private var asked = false
    private static let command: CGKeyCode = 55
    private static let tab: CGKeyCode = 48
    private static let grave: CGKeyCode = 50
    private static let control: CGKeyCode = 59
    private static let left: CGKeyCode = 123
    private static let right: CGKeyCode = 124

    /// false si falta el permiso de Accesibilidad (se pide).
    @discardableResult
    func turn(_ mode: VibeKeyHold, forward: Bool) -> Bool {
        guard mode != .nothing else { return true }
        // Con la firma local la comprobación de macOS no es confiable: se mandan las teclas de todos
        // modos, y solo se pide el permiso (una vez) si ninguna de las dos comprobaciones lo ve.
        let trusted = AXIsProcessTrusted() || CGPreflightPostEventAccess()
        Self.note("girar \(mode.rawValue) \(forward ? "→" : "←") · AXIsProcessTrusted=\(AXIsProcessTrusted()) · CGPreflightPostEventAccess=\(CGPreflightPostEventAccess())")
        if !trusted && !asked {
            asked = true
            CGRequestPostEventAccess()
        }
        if mode == .spaces {
            // Como ⌃← / ⌃→ en el teclado: las flechas llevan también las marcas de teclado numérico y fn.
            let arrow = forward ? Self.right : Self.left
            let flags: CGEventFlags = [.maskControl, .maskNumericPad, .maskSecondaryFn]
            post(Self.control, down: true, flags: .maskControl)
            post(arrow, down: true, flags: flags)
            post(arrow, down: false, flags: flags)
            post(Self.control, down: false, flags: [])
            return trusted
        }
        if !commandDown {
            post(Self.command, down: true, flags: .maskCommand)
            commandDown = true
        }
        let key = mode == .apps ? Self.tab : Self.grave
        var flags: CGEventFlags = .maskCommand
        if !forward { flags.insert(.maskShift) }
        post(key, down: true, flags: flags)
        post(key, down: false, flags: flags)
        return trusted
    }

    /// Registro corto para saber qué responde macOS (Application Support/Muxboard/vibekey.log).
    static func note(_ line: String) {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Muxboard/vibekey.log")
        let text = "\(Date()) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func end() {
        guard commandDown else { return }
        post(Self.command, down: false, flags: [])
        commandDown = false
    }

    private func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: key, keyDown: down) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
}

/// Una tecla (con sus modificadores) en el formato de `tmux send-keys` y como se le muestra al usuario.
struct VibeKeyStroke: Codable, Equatable {
    var tmux: String
    var label: String
}

enum VibeKeyAction: Codable, Equatable {
    case nothing, nextAgent, previousAgent, zoom, scrollUp, scrollDown, scrollBottom, showMuxboard
    case keys(VibeKeyStroke)

    enum Kind: String, CaseIterable, Identifiable {
        case nothing, nextAgent, previousAgent, zoom, scrollUp, scrollDown, scrollBottom, showMuxboard, keys
        var id: String { rawValue }
        var title: String {
            switch self {
            case .nothing: return "Nada"
            case .nextAgent: return "Siguiente agente"
            case .previousAgent: return "Agente anterior"
            case .zoom: return "Agrandar / regresar al grid"
            case .scrollUp: return "Scroll hacia arriba"
            case .scrollDown: return "Scroll hacia abajo"
            case .scrollBottom: return "Ir al final de la terminal"
            case .showMuxboard: return "Traer Muxboard al frente"
            case .keys: return "Mandar teclas al agente"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .nothing: return .nothing
        case .nextAgent: return .nextAgent
        case .previousAgent: return .previousAgent
        case .zoom: return .zoom
        case .scrollUp: return .scrollUp
        case .scrollDown: return .scrollDown
        case .scrollBottom: return .scrollBottom
        case .showMuxboard: return .showMuxboard
        case .keys: return .keys
        }
    }

    init(kind: Kind) {
        switch kind {
        case .nothing: self = .nothing
        case .nextAgent: self = .nextAgent
        case .previousAgent: self = .previousAgent
        case .zoom: self = .zoom
        case .scrollUp: self = .scrollUp
        case .scrollDown: self = .scrollDown
        case .scrollBottom: self = .scrollBottom
        case .showMuxboard: self = .showMuxboard
        case .keys: self = .keys(VibeKeyStroke(tmux: "Enter", label: "Enter"))
        }
    }
}

/// Estado del panel que decide cómo hacer scroll.
struct VibeKeyPaneState: Equatable {
    var inCopyMode = false
    /// El programa del panel pide eventos de mouse (entonces la rueda es para él).
    var mouse = false
    var sgr = false

    static let format = "#{pane_in_mode} #{mouse_any_flag} #{mouse_sgr_flag}"

    init(inCopyMode: Bool = false, mouse: Bool = false, sgr: Bool = false) {
        self.inCopyMode = inCopyMode
        self.mouse = mouse
        self.sgr = sgr
    }

    init(output: String) {
        let flags = output.split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "1" }
        inCopyMode = flags.count > 0 && flags[0]
        mouse = flags.count > 1 && flags[1]
        sgr = flags.count > 2 && flags[2]
    }
}

enum VibeKeyMap {
    static let vendorID = 0xFFF1
    static let productID = 0xDD

    /// Teclas (uso HID de la página de teclado) que manda el aparato de fábrica.
    static func control(usage: UInt32) -> VibeKeyControl? {
        switch usage {
        case 0x2C: return .voice      // Espacio
        case 0x28: return .confirm    // Enter
        case 0x29: return .cancel     // Esc
        case 0x04: return .knobLeft   // «a»
        case 0x05: return .knobRight  // «b»
        case 0x2A: return .knobPress  // Borrar
        default: return nil
        }
    }

    static let comboDefaults: [VibeKeyCombo: VibeKeyAction] = [
        .voiceConfirm: .scrollBottom, .voiceCancel: .nothing, .confirmCancel: .showMuxboard,
    ]

    static let defaults: [VibeKeyControl: VibeKeyAction] = [
        .voice: .keys(VibeKeyStroke(tmux: "Space", label: "Espacio")),
        .confirm: .keys(VibeKeyStroke(tmux: "Enter", label: "Enter")),
        .cancel: .keys(VibeKeyStroke(tmux: "Escape", label: "Esc")),
        .knobLeft: .scrollUp,
        .knobRight: .scrollDown,
        .knobPress: .nextAgent,
    ]

    /// Comandos de tmux para una acción en el grid `session`. El scroll depende del panel:
    /// ver `scroll(up:session:state:)`; traer Muxboard al frente no usa tmux.
    static func commands(_ action: VibeKeyAction, session: String) -> [[String]] {
        switch action {
        case .nothing, .scrollUp, .scrollDown, .scrollBottom, .showMuxboard: return []
        case .nextAgent: return [["select-pane", "-t", session + ":.+"]]
        case .previousAgent: return [["select-pane", "-t", session + ":.-"]]
        case .zoom: return [["resize-pane", "-Z", "-t", session + ":."]]
        case .keys(let stroke): return [["send-keys", "-t", session + ":.", stroke.tmux]]
        }
    }

    /// Una vuelta de la perilla hace lo mismo que la rueda del mouse en el agente seleccionado:
    /// si su programa pide el mouse se le manda la rueda; si no, tmux recorre el historial del
    /// panel y regresa solo al llegar al final. `steps` junta varias vueltas en un solo comando,
    /// para que una vuelta rápida no se forme en fila detrás de las anteriores.
    static func scroll(up: Bool, steps: Int = 1, session: String, state: VibeKeyPaneState) -> [[String]] {
        guard steps > 0 else { return [] }
        let target = session + ":."
        if state.mouse && !state.inCopyMode {
            let button = up ? 64 : 65
            let wheel = state.sgr ? "\u{1b}[<\(button);1;1M"
                                  : "\u{1b}[M" + String(UnicodeScalar(UInt8(32 + button))) + "!!"
            return [["send-keys", "-t", target, "-l", String(repeating: wheel, count: steps)]]
        }
        let lines = String(3 * steps)
        if up { return [["copy-mode", "-e", "-t", target, ";", "send-keys", "-X", "-t", target, "-N", lines, "scroll-up"]] }
        return state.inCopyMode ? [["send-keys", "-X", "-t", target, "-N", lines, "scroll-down"]] : []
    }

    /// Regresa al final de la terminal del agente seleccionado: sale del historial de tmux, o si el
    /// programa maneja su propio scroll con el mouse, le manda la rueda hacia abajo de sobra.
    static func scrollToBottom(session: String, state: VibeKeyPaneState) -> [[String]] {
        let target = session + ":."
        if state.inCopyMode { return [["send-keys", "-X", "-t", target, "cancel"]] }
        if state.mouse { return scroll(up: false, steps: 200, session: session, state: state) }
        return []
    }

    /// Mantener presionado un botón que manda teclas las repite, como un teclado
    /// (los agentes que dictan mientras Espacio está presionado lo necesitan).
    static func repeats(_ action: VibeKeyAction) -> Bool {
        if case .keys = action { return true }
        return false
    }

    private static let special: [UInt16: (tmux: String, label: String)] = [
        36: ("Enter", "Enter"), 76: ("Enter", "Enter"), 48: ("Tab", "Tab"), 49: ("Space", "Espacio"),
        51: ("BSpace", "Borrar"), 117: ("DC", "Suprimir"), 53: ("Escape", "Esc"),
        123: ("Left", "←"), 124: ("Right", "→"), 125: ("Down", "↓"), 126: ("Up", "↑"),
        115: ("Home", "Inicio"), 119: ("End", "Fin"), 116: ("PPage", "Re Pág"), 121: ("NPage", "Av Pág"),
        122: ("F1", "F1"), 120: ("F2", "F2"), 99: ("F3", "F3"), 118: ("F4", "F4"), 96: ("F5", "F5"), 97: ("F6", "F6"),
        98: ("F7", "F7"), 100: ("F8", "F8"), 101: ("F9", "F9"), 109: ("F10", "F10"), 103: ("F11", "F11"), 111: ("F12", "F12"),
    ]

    /// Convierte una tecla presionada en la Mac a una tecla de tmux. ⌘ no llega a la terminal, así que no se acepta.
    static func stroke(keyCode: UInt16, characters: String?, control: Bool, option: Bool, shift: Bool, command: Bool) -> VibeKeyStroke? {
        guard !command else { return nil }
        let prefix = (control ? "C-" : "") + (option ? "M-" : "")
        let marks = (control ? "⌃" : "") + (option ? "⌥" : "")
        if let key = special[keyCode] {
            if key.tmux == "Tab" && shift && prefix.isEmpty { return VibeKeyStroke(tmux: "BTab", label: "⇧Tab") }
            return VibeKeyStroke(tmux: prefix + (shift ? "S-" : "") + key.tmux, label: marks + (shift ? "⇧" : "") + key.label)
        }
        guard let characters, characters.count == 1, let scalar = characters.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar) else { return nil }
        let char = control ? characters.lowercased() : characters
        // tmux toma un «;» suelto como separador de comandos.
        let name = char == ";" ? "\\;" : char
        return VibeKeyStroke(tmux: prefix + name, label: marks + (control || option ? characters.uppercased() : characters))
    }

    static func load(_ defaults: UserDefaults = .standard) -> [VibeKeyControl: VibeKeyAction] {
        load(Self.defaults, key: VibeKey.bindingsKey, defaults)
    }

    static func save(_ bindings: [VibeKeyControl: VibeKeyAction], _ defaults: UserDefaults = .standard) {
        save(bindings, key: VibeKey.bindingsKey, defaults)
    }

    static let holdDefaults: [VibeKeyControl: VibeKeyHold] = [.voice: .nothing, .confirm: .windows, .cancel: .nothing]

    static func loadHolds(_ defaults: UserDefaults = .standard) -> [VibeKeyControl: VibeKeyHold] {
        var result = holdDefaults
        if let saved = defaults.dictionary(forKey: VibeKey.holdsKey) as? [String: String] {
            for (name, value) in saved {
                if let control = VibeKeyControl(rawValue: name), VibeKeyHold.buttons.contains(control),
                   let hold = VibeKeyHold(rawValue: value) { result[control] = hold }
            }
        }
        return result
    }

    static func saveHolds(_ holds: [VibeKeyControl: VibeKeyHold], _ defaults: UserDefaults = .standard) {
        defaults.set(Dictionary(uniqueKeysWithValues: holds.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: VibeKey.holdsKey)
    }

    static func loadCombos(_ defaults: UserDefaults = .standard) -> [VibeKeyCombo: VibeKeyAction] {
        load(comboDefaults, key: VibeKey.combosKey, defaults)
    }

    static func saveCombos(_ combos: [VibeKeyCombo: VibeKeyAction], _ defaults: UserDefaults = .standard) {
        save(combos, key: VibeKey.combosKey, defaults)
    }

    /// Lo guardado se encima a lo de inicio, así un control nuevo o desconocido no se pierde.
    private static func load<Key: RawRepresentable & Hashable>(_ initial: [Key: VibeKeyAction], key: String,
                                                               _ defaults: UserDefaults) -> [Key: VibeKeyAction] where Key.RawValue == String {
        var result = initial
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([String: VibeKeyAction].self, from: data) {
            for (name, action) in saved { if let item = Key(rawValue: name) { result[item] = action } }
        }
        return result
    }

    private static func save<Key: RawRepresentable & Hashable>(_ values: [Key: VibeKeyAction], key: String,
                                                               _ defaults: UserDefaults) where Key.RawValue == String {
        let raw = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) { defaults.set(data, forKey: key) }
    }
}

final class VibeKey: ObservableObject {
    static let shared = VibeKey()
    static let enabledKey = "vibeKeyOn"
    static let bindingsKey = "vibeKeyBindings"
    static let combosKey = "vibeKeyCombos"
    static let holdsKey = "vibeKeyHolds"
    /// Tiempo para presionar la pareja de un botón y hacer su combinación.
    static let chordWindow: TimeInterval = 0.15
    static let studioBundleID = "ulanzi.UlanziStudio"

    enum Status: Equatable { case off, noPermission, notConnected, studioOpen, ready }

    /// tmux y grid de la última ventana activa.
    var target: () -> (tmux: String, session: String)? = { nil }

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            update()
        }
    }
    @Published var bindings: [VibeKeyControl: VibeKeyAction] {
        didSet { VibeKeyMap.save(bindings) }
    }
    @Published var combos: [VibeKeyCombo: VibeKeyAction] {
        didSet { VibeKeyMap.saveCombos(combos) }
    }
    @Published var holds: [VibeKeyControl: VibeKeyHold] {
        didSet { VibeKeyMap.saveHolds(holds) }
    }
    /// Se quiso cambiar de ventana de la Mac pero falta el permiso de Accesibilidad.
    @Published private(set) var needsAccessibility = false
    private let switcher = MacSwitcher()
    @Published private(set) var status: Status = .off
    /// Último control presionado, para resaltarlo en la configuración.
    @Published private(set) var lastPressed: VibeKeyControl?
    @Published private(set) var lastCombo: VibeKeyCombo?

    private var manager: IOHIDManager?
    private var devices = 0
    private var observers: [NSObjectProtocol] = []
    private var repeatTimer: Timer?
    private var repeating: VibeKeyControl?
    private var chords = VibeKeyChords()
    private var waitTimer: Timer?
    private let queue = DispatchQueue(label: "local.muxboard.vibekey")
    /// Vueltas de la perilla que aún no llegan a tmux (positivo hacia arriba). Solo en el hilo principal.
    private var scrollBacklog = 0
    private var scrollQueued = false

    private init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        bindings = VibeKeyMap.load()
        combos = VibeKeyMap.loadCombos()
        holds = VibeKeyMap.loadHolds()
    }

    func start() {
        guard observers.isEmpty else { return }
        // Al volver a Muxboard se reintenta (por si se dio el permiso o se cerró Ulanzi Studio).
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.update() })
        // Nunca dejar ⌘ presionado en el sistema al salir.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.switcher.end() })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshStatus() })
        }
        update()
    }

    private func update() {
        if enabled { open() } else { close() }
        refreshStatus()
    }

    private func refreshStatus() {
        if needsAccessibility && CGPreflightPostEventAccess() { needsAccessibility = false }
        let studio = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.studioBundleID).isEmpty
        let next: Status
        if !enabled { next = .off }
        else if manager == nil { next = .noPermission }
        else if devices == 0 { next = .notConnected }
        else if studio { next = .studioOpen }
        else { next = .ready }
        if status != next { status = next }
    }

    private func open() {
        guard manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // Solo la interfaz de teclado del dongle: el canal propio de Ulanzi queda libre para Ulanzi Studio.
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: VibeKeyMap.vendorID, kIOHIDProductIDKey: VibeKeyMap.productID,
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
        ] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, _ in
            guard let context else { return }
            let me = Unmanaged<VibeKey>.fromOpaque(context).takeUnretainedValue()
            me.devices += 1
            me.refreshStatus()
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, _ in
            guard let context else { return }
            let me = Unmanaged<VibeKey>.fromOpaque(context).takeUnretainedValue()
            me.devices = max(0, me.devices - 1)
            me.stopRepeat()
            me.switcher.end()
            me.refreshStatus()
        }, context)
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            let element = IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(element) == kHIDPage_KeyboardOrKeypad,
                  let control = VibeKeyMap.control(usage: IOHIDElementGetUsage(element)),
                  let context else { return }
            let me = Unmanaged<VibeKey>.fromOpaque(context).takeUnretainedValue()
            me.handle(control, pressed: IOHIDValueGetIntegerValue(value) != 0)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        // No se pregunta antes si hay permiso: con la firma local esa respuesta no es confiable.
        // Se intenta abrir el aparato y el resultado dice si macOS lo deja.
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        NSLog("Vibe Key: abrir en exclusiva = 0x%08x, permiso = %d", result, IOHIDCheckAccess(kIOHIDRequestTypeListenEvent).rawValue)
        MacSwitcher.note(String(format: "abrir en exclusiva = 0x%08x · IOHIDCheckAccess = %d", result, IOHIDCheckAccess(kIOHIDRequestTypeListenEvent).rawValue))
        guard result == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            devices = 0
            // Sin permiso de «Monitoreo de entrada» macOS lo pide; mientras tanto no se toma el aparato.
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            return
        }
        self.manager = manager
    }

    private func close() {
        stopRepeat()
        switcher.end()
        guard let manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
        devices = 0
    }

    private func handle(_ control: VibeKeyControl, pressed: Bool) {
        chords.active = Set(combos.filter { $0.value != .nothing }.keys)
        chords.holders = Set(holds.filter { $0.value != .nothing }.keys)
        if pressed { lastPressed = control }
        run(pressed ? chords.press(control) : chords.release(control))
    }

    private func run(_ events: [VibeKeyChords.Event]) {
        for event in events {
            switch event {
            case .wait(let control):
                waitTimer?.invalidate()
                waitTimer = Timer.scheduledTimer(withTimeInterval: Self.chordWindow, repeats: false) { [weak self] _ in
                    guard let self else { return }
                    self.run(self.chords.timeout(control))
                }
            case .fire(let control, let held):
                waitTimer?.invalidate()
                perform(bindings[control] ?? .nothing, held: held ? control : nil)
            case .combo(let combo):
                waitTimer?.invalidate()
                lastCombo = combo
                perform(combos[combo] ?? .nothing, held: nil)
            case .stop(let control):
                if repeating == control { stopRepeat() }
            case .turn(let control, let forward):
                waitTimer?.invalidate()
                let allowed = switcher.turn(holds[control] ?? .nothing, forward: forward)
                if needsAccessibility == allowed { needsAccessibility = !allowed }
            case .endHold:
                switcher.end()
            }
        }
    }

    /// `held`: el control sigue presionado, así que una acción que repite empieza a repetir.
    private func perform(_ action: VibeKeyAction, held: VibeKeyControl?) {
        if action == .showMuxboard { bringMuxboardToFront(); return }
        fire(action)
        guard let held, VibeKeyMap.repeats(action) else { return }
        stopRepeat()
        repeating = held
        // Como un teclado: espera un momento y luego repite mientras siga presionado.
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                self?.fire(action)
            }
        }
    }

    private func bringMuxboardToFront() {
        NSApp.unhide(nil)
        let windows = NSApp.windows.filter { $0.isVisible || $0.isMiniaturized }
        if !windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) {
            windows.first { $0.isMiniaturized }?.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeating = nil
    }

    private func fire(_ action: VibeKeyAction) {
        guard let target = target(), !target.session.isEmpty else { return }
        if action == .scrollUp || action == .scrollDown {
            scrollBacklog += action == .scrollUp ? 1 : -1
            guard !scrollQueued else { return }
            scrollQueued = true
        }
        queue.async {
            let commands: [[String]]
            switch action {
            case .scrollUp, .scrollDown:
                // Toma todas las vueltas juntadas mientras se terminaba la anterior.
                let delta = DispatchQueue.main.sync { () -> Int in
                    let delta = self.scrollBacklog
                    self.scrollBacklog = 0
                    self.scrollQueued = false
                    return delta
                }
                guard delta != 0 else { return }
                let state = VibeKeyPaneState(output: Self.tmux(target.tmux, ["display-message", "-p", "-t", target.session + ":.",
                                                                             VibeKeyPaneState.format]))
                commands = VibeKeyMap.scroll(up: delta > 0, steps: abs(delta), session: target.session, state: state)
            case .scrollBottom:
                DispatchQueue.main.sync { self.scrollBacklog = 0 }
                let state = VibeKeyPaneState(output: Self.tmux(target.tmux, ["display-message", "-p", "-t", target.session + ":.",
                                                                             VibeKeyPaneState.format]))
                commands = VibeKeyMap.scrollToBottom(session: target.session, state: state)
            default:
                commands = VibeKeyMap.commands(action, session: target.session)
            }
            for args in commands { _ = Self.tmux(target.tmux, args) }
        }
    }

    @discardableResult
    private static func tmux(_ path: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { _, new in new }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
