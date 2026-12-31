import Combine
import Foundation

/// Grupo de proyectos (por ejemplo «Trabajo» o «Personal»). Cada ventana muestra un banco.
struct Bank: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var folders: [String] = []
}

enum Banks {
    static let key = "banks"
    /// Lista de proyectos de antes de los bancos; se sigue escribiendo (todos los proyectos) por compatibilidad.
    static let legacyKey = "workspaceFolders"

    /// La primera vez la lista de proyectos que ya había se vuelve el banco «Principal».
    static func load(_ defaults: UserDefaults) -> [Bank] {
        if let data = defaults.data(forKey: key),
           let banks = try? JSONDecoder().decode([Bank].self, from: data), !banks.isEmpty {
            return banks
        }
        // Con el id del último banco usado, el estado que ya se guardó para él (grid y visor) sigue valiendo.
        var bank = Bank(name: "Principal", folders: defaults.stringArray(forKey: legacyKey) ?? [])
        if let last = defaults.string(forKey: "lastBank").flatMap(UUID.init(uuidString:)) { bank.id = last }
        return [bank]
    }

    static func save(_ banks: [Bank], _ defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(banks), forKey: key)
        defaults.set(allFolders(banks), forKey: legacyKey)
    }

    static func allFolders(_ banks: [Bank]) -> [String] {
        var seen: Set<String> = []
        return banks.flatMap(\.folders).filter { seen.insert($0).inserted }
    }

    /// Banco de una sesión: el suyo o, si no tiene (sesiones de antes) o ya no existe, el primero.
    static func owner(of session: Session, in banks: [Bank]) -> UUID? {
        banks.first { $0.id == session.bank }?.id ?? banks.first?.id
    }

    /// Sesiones de tmux que se ven en un banco: las de sus sesiones y las que no son de ninguna
    /// (creadas fuera de Muxboard o sin configuración).
    static func visible(_ live: [TmuxSessionInfo], drafts: [Session], bank: UUID, banks: [Bank]) -> [TmuxSessionInfo] {
        let owners = Dictionary(drafts.map { ($0.tmuxName, owner(of: $0, in: banks)) }, uniquingKeysWith: { first, _ in first })
        return live.filter { info in owners[info.name].map { $0 == bank } ?? true }
    }
}

/// Cómo quedó un banco la última vez que se usó: el grid abierto y si el visor de archivos estaba oculto.
struct BankWindowState: Equatable {
    static let key = "bankState"
    var session = ""
    var viewerCollapsed = false

    static func load(_ bank: UUID, _ defaults: UserDefaults = .standard) -> BankWindowState {
        let all = defaults.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
        let values = all[bank.uuidString] ?? [:]
        return BankWindowState(session: values["session"] as? String ?? "",
                               viewerCollapsed: values["viewerCollapsed"] as? Bool ?? false)
    }

    func save(_ bank: UUID, _ defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: Self.key) ?? [:]
        all[bank.uuidString] = ["session": session, "viewerCollapsed": viewerCollapsed]
        defaults.set(all, forKey: Self.key)
    }
}

/// Bancos compartidos por todas las ventanas; se guardan en las preferencias.
final class BankStore: ObservableObject {
    static let shared = BankStore()
    @Published private(set) var banks: [Bank]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        banks = Banks.load(defaults)
        // El banco «Principal» de la primera vez se guarda ya: si no, cada arranque inventaría otro
        // id y el banco perdería su grid y su visor de archivos.
        if defaults.data(forKey: Banks.key) == nil { Banks.save(banks, defaults) }
    }

    var allFolders: [String] { Banks.allFolders(banks) }

    /// El banco con ese id o, si ya no existe, el primero.
    func bank(_ id: UUID?) -> Bank { banks.first { $0.id == id } ?? banks[0] }

    @discardableResult func add(name: String) -> UUID {
        let bank = Bank(name: Self.clean(name, fallback: "Banco \(banks.count + 1)"))
        update { $0.append(bank) }
        return bank.id
    }

    func rename(_ id: UUID, to name: String) {
        update { banks in
            if let i = banks.firstIndex(where: { $0.id == id }) { banks[i].name = Self.clean(name, fallback: banks[i].name) }
        }
    }

    /// Borra el banco (solo la agrupación: las carpetas no se tocan). Siempre queda al menos uno.
    func remove(_ id: UUID) {
        guard banks.count > 1 else { return }
        update { $0.removeAll { $0.id == id } }
    }

    func addFolder(_ folder: String, to id: UUID?) {
        let id = bank(id).id
        update { banks in
            if let i = banks.firstIndex(where: { $0.id == id }), !banks[i].folders.contains(folder) { banks[i].folders.append(folder) }
        }
    }

    func removeFolder(_ folder: String, from id: UUID?) {
        let id = bank(id).id
        update { banks in
            if let i = banks.firstIndex(where: { $0.id == id }) { banks[i].folders.removeAll { $0 == folder } }
        }
    }

    private func update(_ change: (inout [Bank]) -> Void) {
        var copy = banks
        change(&copy)
        guard copy != banks else { return }
        banks = copy
        Banks.save(copy, defaults)
    }

    private static func clean(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}
