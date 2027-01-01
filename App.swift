import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Estado

struct PendingProjectDrop: Identifiable {
    let id = UUID()
    let sessionID: UUID
    let paneID: UUID
    let folder: String
    let initialName: String
}

enum LiveAgentSaveResult {
    case saved, untracked, failed
}

final class Store: ObservableObject {
    static let shared: Store = {
        LegacyData.migrate()
        return Store()
    }()

    @Published var drafts: [Session] = []
    @Published private(set) var saved: [UUID: Session] = [:]
    /// Sesión elegida en la pestaña Sesiones, por banco (cada ventana ve la de su banco).
    @Published var selections: [UUID: UUID] = [:]
    @Published var paneSelection: UUID?
    @Published var pendingProjectDrop: PendingProjectDrop?
    @Published var running: Set<String> = []
    /// Sesiones creadas por Muxboard que siguen en tmux pero ya no están en la lista.
    @Published var unsavedRunning: [TmuxSessionInfo] = []
    @Published var message: String?
    @Published var notice: String?
    @Published var recentFolders = UserDefaults.standard.stringArray(forKey: "recentFolders") ?? [] {
        didSet { UserDefaults.standard.set(recentFolders, forKey: "recentFolders") }
    }

    @Published var commands = UserDefaults.standard.data(forKey: "commands")
        .flatMap { try? JSONDecoder().decode([AgentCommand].self, from: $0) } ?? AgentCommand.defaults {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(commands), forKey: "commands") }
    }

    func remember(_ folders: [String]) { recentFolders = Folders.adding(folders, to: recentFolders) }
    private func folders(of s: Session) -> [String] { [s.folder] + s.layout.panes.map(\.folder) }

    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Muxboard")
    private var file: URL { directory.appendingPathComponent("sessions.json") }

    let tmuxPath = (["MUXBOARD_TMUX_PATH", "AGENT_GRID_TMUX_PATH"].compactMap { ProcessInfo.processInfo.environment[$0] }
        + ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"])
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    private init() {
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                drafts = try JSONDecoder().decode([Session].self, from: Data(contentsOf: file))
                saved = Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0) })
            } catch {
                let backup = directory.appendingPathComponent("sessions.\(Int(Date().timeIntervalSince1970)).bak")
                try? FileManager.default.moveItem(at: file, to: backup)
                message = "No pude leer tus sesiones guardadas. Se respaldaron en \(backup.path)."
            }
        }
        if drafts.isEmpty { drafts = [Session.new(name: "agentes")] }
        // La primera vez, parte de las carpetas de las sesiones ya guardadas.
        if UserDefaults.standard.object(forKey: "recentFolders") == nil {
            remember(drafts.flatMap { folders(of: $0) })
        }
        refreshRunning()
        // Los agentes que ya usan `mux` reciben la versión nueva del comando sin rehacer al director.
        if let tmuxPath { DispatchQueue.global(qos: .utility).async { _ = try? Mux.install(tmux: tmuxPath) } }
    }

    /// Banco de la última ventana activa (para ⌘N y ⌘S, que no saben de qué ventana vienen).
    var currentBank: UUID {
        BankStore.shared.bank(UUID(uuidString: UserDefaults.standard.string(forKey: "lastBank") ?? "")).id
    }
    func bank(of session: Session) -> UUID { Banks.owner(of: session, in: BankStore.shared.banks) ?? currentBank }
    func select(_ id: UUID) {
        if let session = drafts.first(where: { $0.id == id }) { selections[bank(of: session)] = id }
    }
    /// Convierte una sesión que corre sin guardar en una sesión de la lista (todavía sin guardar),
    /// con sus paneles tal como están, para poder guardarla y aplicarle cambios en vivo.
    func adopt(_ name: String, bank: UUID) {
        if let existing = drafts.first(where: { $0.tmuxName == name }) {
            selections[self.bank(of: existing)] = existing.id
            return
        }
        guard let tmuxPath else { return }
        do {
            var session = Session(name: name, layout: try LiveSession(tmux: [tmuxPath]).capture(sessionName: name))
            guard session.tmuxName == name else {
                message = "El nombre «\(name)» tiene caracteres que Muxboard no usa en sesiones; renómbrala en tmux para guardarla."
                return
            }
            session.folder = session.layout.panes.first?.folder ?? "~"
            session.bank = bank
            drafts.append(session)
            selections[bank] = session.id
            unsavedRunning.removeAll { $0.name == name }
            running.insert(name)
            refreshRunning()
        } catch {
            message = "No pude leer la sesión «\(name)»: \(error.localizedDescription)"
        }
    }

    func index(in bank: UUID) -> Int? { drafts.firstIndex { $0.id == selections[bank] && self.bank(of: $0) == bank } }
    var hasUnsaved: Bool { drafts.contains { isDirty($0) } }
    func isDirty(_ s: Session) -> Bool { saved[s.id] != s }

    func recordLiveAgent(_ pane: Pane, sessionName: String) -> LiveAgentSaveResult {
        guard let original = saved.values.first(where: { $0.tmuxName == sessionName }),
              let index = drafts.firstIndex(where: { $0.id == original.id }) else { return .untracked }
        var updated = original
        updated.appendLivePane(pane)
        drafts[index].appendLivePane(pane)
        saved[original.id] = updated
        do {
            try persist()
            remember([pane.folder])
            return .saved
        } catch {
            saved[original.id] = original
            return .failed
        }
    }

    func recordRemovedAgent(_ paneID: UUID?, sessionName: String) -> LiveAgentSaveResult {
        guard let original = saved.values.first(where: { $0.tmuxName == sessionName }) else { return .untracked }
        guard let index = drafts.firstIndex(where: { $0.id == original.id }),
              let (updated, draft) = LiveRemoval.updating(saved: original, draft: drafts[index], paneID: paneID)
        else { return .failed }
        drafts[index] = draft
        saved[original.id] = updated
        do {
            try persist()
            return .saved
        } catch {
            saved[original.id] = original
            return .failed
        }
    }

    /// Guarda en la sesión guardada quién es el director (`paneID` es el `@pane_id`; nil = nadie),
    /// para que al volver a crear el grid ese agente siga siéndolo. No cuenta como cambio sin guardar.
    func recordDirector(_ paneID: UUID?, sessionName: String) -> LiveAgentSaveResult {
        guard let original = saved.values.first(where: { $0.tmuxName == sessionName }),
              let index = drafts.firstIndex(where: { $0.id == original.id }) else { return .untracked }
        func marking(_ node: Node) -> Node {
            node.mapPanes { pane in
                var pane = pane
                pane.role = pane.id == paneID ? Pane.director : nil
                return pane
            }
        }
        var updated = original
        updated.layout = marking(original.layout)
        drafts[index].layout = marking(drafts[index].layout)
        saved[original.id] = updated
        do {
            try persist()
            return .saved
        } catch {
            saved[original.id] = original
            return .failed
        }
    }

    /// Guarda en la sesión el acomodo hecho en vivo. Solo si el grid tiene exactamente los agentes guardados.
    func recordLiveLayout(sessionName: String, _ transform: (Node) -> Node?) -> LiveAgentSaveResult {
        guard let original = saved.values.first(where: { $0.tmuxName == sessionName }),
              let index = drafts.firstIndex(where: { $0.id == original.id }) else { return .untracked }
        guard let layout = transform(original.layout) else { return .failed }
        var updated = original
        updated.layout = layout
        let draftWasSaved = drafts[index] == original
        if draftWasSaved {
            drafts[index] = updated
        } else if let draftLayout = transform(drafts[index].layout) {
            drafts[index].layout = draftLayout
        }
        saved[original.id] = updated
        do {
            try persist()
            return .saved
        } catch {
            saved[original.id] = original
            return .failed
        }
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let list = drafts.compactMap { saved[$0.id] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        try encoder.encode(list).write(to: file, options: .atomic)
    }

    @discardableResult
    func save(_ id: UUID? = nil) -> Bool {
        guard let session = drafts.first(where: { $0.id == (id ?? selections[currentBank]) }) else { return false }
        if session.name.trimmingCharacters(in: .whitespaces).isEmpty {
            message = "Ponle un nombre a la sesión."
            return false
        }
        if saved.values.contains(where: { $0.id != session.id && $0.tmuxName == session.tmuxName }) {
            message = "Ya existe otra sesión guardada llamada \"\(session.tmuxName)\"."
            return false
        }
        let previous = saved[session.id]
        saved[session.id] = session
        do {
            try persist()
            remember(folders(of: session))
            return true
        } catch {
            saved[session.id] = previous
            message = "No se pudo guardar: \(error.localizedDescription)"
            return false
        }
    }

    private func freeName(_ base: String) -> String {
        var name = base
        var n = 2
        while drafts.contains(where: { $0.name == name }) {
            name = "\(base)-\(n)"
            n += 1
        }
        return name
    }

    @discardableResult
    /// Sin banco usa el de la última ventana activa.
    func add(quick: Bool = false, bank: UUID? = nil) -> UUID {
        let name = freeName("sesion")
        var session = quick ? Session.quick(name: name) : Session.new(name: name)
        session.bank = bank ?? BankStore.shared.bank(UUID(uuidString: UserDefaults.standard.string(forKey: "lastBank") ?? "")).id
        drafts.append(session)
        select(session.id)
        paneSelection = nil
        return session.id
    }

    func prepareProjectDrop(_ folder: String, sessionID: UUID, paneID: UUID) {
        guard let draft = drafts.first(where: { $0.id == sessionID }),
              let pane = draft.layout.panes.first(where: { $0.id == paneID }) else { return }
        pendingProjectDrop = PendingProjectDrop(sessionID: sessionID, paneID: paneID,
                                                folder: folder, initialName: pane.name)
    }

    @discardableResult
    func configureDroppedProject(_ drop: PendingProjectDrop, name: String, command: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, WorkspaceFiles.projectPath(URL(fileURLWithPath: drop.folder)) != nil,
              let index = drafts.firstIndex(where: { $0.id == drop.sessionID }),
              drafts[index].layout.panes.contains(where: { $0.id == drop.paneID }) else { return false }
        drafts[index].layout = drafts[index].layout.configuringAgent(drop.paneID, name: name,
                                                                      command: command, folder: drop.folder)
        select(drop.sessionID)
        paneSelection = drop.paneID
        return true
    }

    func duplicate(_ id: UUID) {
        guard var copy = drafts.first(where: { $0.id == id }) else { return }
        copy.id = UUID()
        copy.name = freeName(copy.name + "-copia")
        drafts.append(copy)
        select(copy.id)
    }

    func delete(_ id: UUID) {
        let owner = drafts.first { $0.id == id }.map(bank(of:))
        drafts.removeAll { $0.id == id }
        saved[id] = nil
        do { try persist() } catch { message = "No se pudo guardar: \(error.localizedDescription)" }
        if let owner, !drafts.contains(where: { bank(of: $0) == owner }) { _ = add(bank: owner) }
        for (bank, selected) in selections where selected == id {
            selections[bank] = drafts.first { self.bank(of: $0) == bank }?.id
        }
    }

    func revert(_ id: UUID) {
        guard let i = drafts.firstIndex(where: { $0.id == id }), let original = saved[id] else { return }
        drafts[i] = original
    }

    // MARK: tmux

    private func tmux(_ args: [String]) -> Int32 {
        guard let tmuxPath else { return -1 }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmuxPath)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    func isRunning(_ name: String) -> Bool { tmux(["has-session", "-t", "=\(name)"]) == 0 }

    func refreshRunning() {
        let names = Set(drafts.map(\.tmuxName))
        let tmuxPath = self.tmuxPath
        DispatchQueue.global(qos: .utility).async {
            let live = tmuxPath.map { TmuxSessions.list(tmux: [$0]) } ?? []
            let found = names.intersection(live.map(\.name))
            let unsaved = TmuxSessions.group(live, saved: names).unsaved
            DispatchQueue.main.async {
                if self.running != found { self.running = found }
                if self.unsavedRunning != unsaved { self.unsavedRunning = unsaved }
            }
        }
    }

    func kill(_ name: String) {
        _ = tmux(["kill-session", "-t", "=\(name)"])
        refreshRunning()
    }

    /// Guarda y suma los paneles nuevos a la sesión corriendo, sin cerrar los agentes.
    @discardableResult
    func applyLive(_ id: UUID) -> Bool {
        guard let i = drafts.firstIndex(where: { $0.id == id }), let tmuxPath, save(id) else { return false }
        do {
            let added = try LiveSession(tmux: [tmuxPath]).apply(drafts[i])
            notice = added == 0 ? "Grid actualizado." : "Paneles agregados: \(added)."
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    /// Guarda, genera el script y lo ejecuta en Terminal. Si la sesión ya existe, se conecta a ella.
    func launch(_ id: UUID, recreate: Bool) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        let session = drafts[i]
        guard let tmuxPath else {
            message = "No encontré tmux. Instálalo con: brew install tmux"
            return
        }
        let attaching = !recreate && isRunning(session.tmuxName)
        if !attaching, !session.missingFolders.isEmpty {
            message = "Estas carpetas no existen:\n" + session.missingFolders.joined(separator: "\n")
            return
        }
        guard save(session.id) else { return }
        if recreate { kill(session.tmuxName) }
        do {
            let run = directory.appendingPathComponent("run")
            try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
            let script = run.appendingPathComponent("\(session.id.uuidString).command")
            let profile = run.appendingPathComponent("\(TmuxScript.profileName(session)).terminal")
            try TmuxScript.profile(session).write(to: profile, options: .atomic)
            try TmuxScript.build(session, tmux: [tmuxPath], profile: profile.path).write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: .init()) { _, error in
                if let error {
                    DispatchQueue.main.async { self.message = "No se pudo abrir Terminal: \(error.localizedDescription)" }
                }
            }
        } catch {
            message = "No se pudo abrir la sesión: \(error.localizedDescription)"
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { VibeKey.shared.start() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let store = Store.shared
        guard store.hasUnsaved else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Hay sesiones sin guardar"
        alert.addButton(withTitle: "Guardar")
        alert.addButton(withTitle: "Cancelar")
        alert.addButton(withTitle: "Salir sin guardar")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let pending = store.drafts.filter { store.isDirty($0) }
            return pending.allSatisfy { store.save($0.id) } ? .terminateNow : .terminateCancel
        case .alertThirdButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }
}

/// La app se llamaba «Agent Grid». La primera vez que abre Muxboard copia sus datos
/// (sesiones guardadas y preferencias); los originales se quedan intactos como respaldo.
enum LegacyData {
    static let oldBundleID = "local.agentgrid"
    static let keys = ["recentFolders", "commands", "workspaceFolders", "NSWindow Frame main"]

    static func migrate() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = support.appendingPathComponent("AgentGrid")
        let new = support.appendingPathComponent("Muxboard")
        if !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path) {
            try? fm.copyItem(at: old, to: new)
        }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedFromAgentGrid") else { return }
        if let legacy = UserDefaults(suiteName: oldBundleID) {
            for key in keys where defaults.object(forKey: key) == nil {
                if let value = legacy.object(forKey: key) { defaults.set(value, forKey: key) }
            }
        }
        defaults.set(true, forKey: "migratedFromAgentGrid")
    }
}

@main
struct MuxboardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var store = Store.shared
    @ObservedObject private var vibeKey = VibeKey.shared

    init() {
        let sessions = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Muxboard/sessions.json")
        if let result = CLI.run(Array(CommandLine.arguments.dropFirst()), sessions: sessions, tmux: Store.shared.tmuxPath) {
            print(result.output)
            exit(result.status)
        }
    }

    var body: some Scene {
        // Cada ventana muestra un banco de proyectos (el valor de la ventana es el id del banco).
        WindowGroup("Muxboard", id: "main", for: UUID.self) { $bankID in
            MainView(store: store, bankID: $bankID)
                .frame(minWidth: 1040, minHeight: 620)
        }
        .defaultSize(width: 1240, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nueva sesión") { _ = store.add() }.keyboardShortcut("n")
                NewWindowButton()
            }
            CommandGroup(replacing: .saveItem) {
                Button("Guardar sesión") { store.save() }.keyboardShortcut("s")
            }
            CommandGroup(before: .windowArrangement) {
                Button("Terminal flotante") { ShellPanel.shared.toggle() }.keyboardShortcut("j")
                    .disabled(store.tmuxPath == nil)
                Toggle("Usar el Vibe Key en Muxboard", isOn: $vibeKey.enabled)
                Divider()
            }
            CommandGroup(after: .appInfo) {
                Button("Buscar actualizaciones…") { UpdateModel.shared.buttonPressed() }
                    .disabled(UpdateModel.shared.source == nil)
            }
        }
    }
}

// MARK: - Vistas

struct NewWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Nueva ventana") { openWindow(id: "main") }
            .keyboardShortcut("n", modifiers: [.command, .shift])
    }
}

struct MainView: View {
    @ObservedObject var store: Store
    @Binding var bankID: UUID?
    @ObservedObject private var banks = BankStore.shared
    @StateObject private var workspaceModel = WorkspaceModel()
    @State private var workspace = true
    @State private var window: NSWindow?
    @Environment(\.controlActiveState) private var controlActiveState
    @AppStorage("darkAppearance") private var darkAppearance = true
    /// Último banco usado: una ventana nueva empieza con él.
    @AppStorage("lastBank") private var lastBank = ""

    private var title: String {
        "Muxboard - \(workspaceModel.bank.name)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Picker("Vista", selection: $workspace) {
                    Text("Espacio de trabajo").tag(true)
                    Text("Sesiones").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 290)
                UpdateButton(model: UpdateModel.shared)
                Button { darkAppearance.toggle() } label: {
                    Image(systemName: darkAppearance ? "sun.max" : "moon.stars")
                }
                .help(darkAppearance ? "Usar tema claro" : "Usar tema oscuro")
            }
            .padding(10)
            Divider()
            if workspace {
                WorkspaceView(store: store, model: workspaceModel)
            } else {
                ContentView(store: store, bank: workspaceModel.bank.id)
            }
        }
        .modifier(AppAppearance(dark: darkAppearance))
        .tint(.blue)
        .navigationTitle(title)
        .background(WindowReader(window: $window))
        .onAppear {
            let id = BankStore.shared.bank(bankID ?? UUID(uuidString: lastBank)).id
            workspaceModel.switchBank(id, tmux: store.tmuxPath)
            if bankID != id { bankID = id }
        }
        .onChange(of: controlActiveState) {
            if controlActiveState == .key { lastBank = workspaceModel.bank.id.uuidString }
        }
        .onChange(of: workspaceModel.bankID) {
            guard let id = workspaceModel.bankID else { return }
            if bankID != id { bankID = id }
            lastBank = id.uuidString
        }
        .onChange(of: bankID) {
            if let bankID, workspaceModel.bankID != bankID { workspaceModel.switchBank(bankID, tmux: store.tmuxPath) }
        }
        .sheet(item: Binding(get: { FrontWindow.contains(window) ? store.pendingProjectDrop : nil },
                             set: { store.pendingProjectDrop = $0 })) { drop in
            ProjectAgentSheet(drop: drop, store: store)
        }
    }
}

func chooseFolder(start: String) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = "Elegir"
    if !start.isEmpty {
        panel.directoryURL = URL(fileURLWithPath: (start as NSString).expandingTildeInPath)
    }
    guard panel.runModal() == .OK, let chosen = panel.url?.path else { return nil }
    let path = (chosen as NSString).abbreviatingWithTildeInPath
    Store.shared.remember([path])
    return path
}

struct RecentFolders: View {
    @ObservedObject var store = Store.shared
    let pick: (String) -> Void
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { Label("Recientes", systemImage: "clock") }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                RecentFolderList(store: store) { folder in
                    pick(folder)
                    open = false
                }
            }
    }
}

struct RecentFolderList: View {
    @ObservedObject var store: Store
    let pick: (String) -> Void

    var body: some View {
        if store.recentFolders.isEmpty {
            Text("Aquí aparecerán las carpetas que uses.").foregroundStyle(.secondary).padding(14)
        } else {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.recentFolders, id: \.self) { folder in
                        HStack {
                            Button { pick(folder) } label: {
                                Label(folder, systemImage: "folder")
                                    .lineLimit(1).truncationMode(.head)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .help(folder)
                            Button { store.recentFolders.removeAll { $0 == folder } } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .help("Quitar de la lista (no borra la carpeta)")
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 4)
                    }
                }
                .padding(10)
            }
            .frame(width: 420, height: min(320, CGFloat(store.recentFolders.count) * 28 + 20))
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: Store
    /// Banco de la ventana: solo se listan sus sesiones.
    let bank: UUID
    @State private var toDelete: Session?
    @State private var toTerminate: TmuxSessionInfo?
    @State private var askRunning = false
    @State private var window: NSWindow?
    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    private func mine(_ session: Session) -> Bool { Banks.owner(of: session, in: BankStore.shared.banks) == bank }

    /// Si la sesión elegida es de otro banco, elige la primera de este.
    private func selectMine() {
        if store.index(in: bank) != nil { return }
        store.selections[bank] = store.drafts.first(where: mine)?.id
    }

    var body: some View {
        // Sin NavigationSplitView: ese contenedor agrega su propia barra a la ventana
        // (botón de barra lateral y otro título) encima de la barra de Muxboard.
        HStack(spacing: 0) {
            sidebar
                .listStyle(.sidebar)
                .frame(width: 210)
            Divider()
            Group {
                if let i = store.index(in: bank) {
                    detail($store.drafts[i])
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onReceive(timer) { _ in store.refreshRunning() }
        .onAppear(perform: selectMine)
        .onChange(of: bank) { selectMine() }
        .background(WindowReader(window: $window))
        .alert("Muxboard", isPresented: Binding(get: { store.message != nil && FrontWindow.contains(window) },
                                                set: { if !$0 { store.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(store.message ?? "")
        }
        .confirmationDialog("¿Eliminar la sesión \"\(toDelete?.name ?? "")\"?",
                            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
                            presenting: toDelete) { s in
            if store.running.contains(s.tmuxName) {
                Button("Eliminar y terminar tmux", role: .destructive) {
                    store.kill(s.tmuxName)
                    store.delete(s.id)
                }
                Button("Eliminar y dejarla corriendo") { store.delete(s.id) }
            } else {
                Button("Eliminar", role: .destructive) { store.delete(s.id) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { s in
            if store.running.contains(s.tmuxName) {
                Text("Se borra la configuración guardada. La sesión está corriendo en tmux: puedes terminarla (se cierran sus paneles y lo que corre en ellos, agentes incluidos) o dejarla viva; seguirá apareciendo en «Corriendo sin guardar».")
            } else {
                Text("Se borra la configuración guardada.")
            }
        }
        .confirmationDialog("¿Terminar la sesión tmux \"\(toTerminate?.name ?? "")\"?",
                            isPresented: Binding(get: { toTerminate != nil }, set: { if !$0 { toTerminate = nil } }),
                            presenting: toTerminate) { info in
            Button("Terminar sesión", role: .destructive) { store.kill(info.name) }
            Button("Cancelar", role: .cancel) {}
        } message: { info in
            Text("Se cerrarán sus \(info.panes) panel(es) y todo lo que esté corriendo en ellos, agentes incluidos. No se puede deshacer.")
        }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { store.selections[bank] }, set: { store.selections[bank] = $0 })) {
            Section("Sesiones") {
                ForEach(store.drafts.filter(mine)) { s in
                    HStack {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(store.running.contains(s.tmuxName) ? Color.green : Color.secondary.opacity(0.35))
                        VStack(alignment: .leading) {
                            Text(s.name.isEmpty ? "(sin nombre)" : s.name)
                            Text("\(s.layout.panes.count) paneles" + (store.isDirty(s) ? " · sin guardar" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(s.id)
                    .contextMenu {
                        Button("Duplicar") { store.duplicate(s.id) }
                        Button("Eliminar…", role: .destructive) { toDelete = s }
                    }
                }
            }
            if !store.unsavedRunning.isEmpty {
                Section("Corriendo sin guardar") {
                    ForEach(store.unsavedRunning, id: \.name) { info in
                        HStack {
                            Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(Color.orange)
                            VStack(alignment: .leading) {
                                Text(info.name)
                                Text("\(info.panes) panel\(info.panes == 1 ? "" : "es")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            NativeButton(title: "Terminar…", small: true, help: "Terminar la sesión tmux \(info.name)",
                                         destructive: true) { toTerminate = info }
                                .fixedSize()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { store.adopt(info.name, bank: bank) }
                        .help("Sigue corriendo en tmux pero no está guardada. Haz clic para verla y guardarla.")
                        .contextMenu {
                            Button("Abrir para guardar") { store.adopt(info.name, bank: bank) }
                            Button("Terminar sesión…", role: .destructive) { toTerminate = info }
                        }
                    }
                }
            }
        }
        .onChange(of: store.selections[bank]) {
            store.paneSelection = nil
            store.notice = nil
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { _ = store.add(bank: bank) } label: { Label("Nueva", systemImage: "plus") }
                Spacer()
                Button { if let id = store.selections[bank] { store.duplicate(id) } } label: { Image(systemName: "plus.square.on.square") }
                    .help("Duplicar sesión")
                Button { toDelete = store.index(in: bank).map { store.drafts[$0] } } label: { Image(systemName: "trash") }
                    .help("Eliminar sesión")
            }
            .padding(10)
        }
    }

    private func detail(_ session: Binding<Session>) -> some View {
        let s = session.wrappedValue
        let isRunning = store.running.contains(s.tmuxName)
        let paneID = s.layout.panes.first { $0.id == store.paneSelection }?.id ?? s.layout.panes[0].id

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Nombre de la sesión", text: session.name)
                    .textFieldStyle(.roundedBorder).font(.title3).frame(maxWidth: 240)
                Image(systemName: "folder")
                TextField("Carpeta de la sesión", text: session.folder)
                    .textFieldStyle(.roundedBorder)
                RecentFolders { session.wrappedValue.folder = $0 }
                Button("Elegir…") { if let p = chooseFolder(start: s.folder) { session.wrappedValue.folder = p } }
            }
            .padding([.horizontal, .top], 14)

            HStack(spacing: 8) {
                Text("Plantillas:").foregroundStyle(.secondary)
                preset(session, "1", [1])
                preset(session, "2 columnas", [1, 1])
                preset(session, "2 filas", [1, 1], columns: false)
                preset(session, "1 + 2", [1, 2])
                preset(session, "2×2", [2, 2])
                preset(session, "3×2", [2, 2, 2])
                Spacer()
                Toggle("Modo oscuro", isOn: Binding(get: { s.isDark }, set: { session.wrappedValue.dark = $0 }))
                Picker("Fondo", selection: Binding(get: { s.backgroundOpacity }, set: { session.wrappedValue.opacity = $0 })) {
                    Text("Sólido").tag(100)
                    ForEach([95, 90, 80], id: \.self) { Text("\($0) % opaco").tag($0) }
                }
                .frame(width: 160)
                .disabled(!s.isDark)
                Toggle("Mouse en tmux", isOn: session.mouse)
            }
            .padding(14)

            HSplitView {
                GridEditor(session: session, store: store, selected: paneID)
                    .padding(4)
                    .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                PaneEditor(session: session, paneID: paneID)
                    .frame(minWidth: 260, idealWidth: 290, maxWidth: 380, maxHeight: .infinity)
            }

            Divider()
            HStack {
                if isRunning {
                    Label("Corriendo en tmux", systemImage: "circle.fill").foregroundStyle(.green)
                    Button("Terminar sesión", role: .destructive) { store.kill(s.tmuxName) }
                    Button("Aplicar cambios en vivo") { store.applyLive(s.id) }
                        .help("Agrega los paneles nuevos sin cerrar los agentes que ya corren")
                }
                if let notice = store.notice {
                    Text(notice).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Descartar cambios") { store.revert(s.id) }
                    .disabled(store.saved[s.id] == nil || !store.isDirty(s))
                Button("Guardar") { store.save(s.id) }.disabled(!store.isDirty(s))
                Button {
                    if store.isRunning(s.tmuxName) { askRunning = true } else { store.launch(s.id, recreate: false) }
                } label: {
                    Label("Abrir sesión", systemImage: "play.fill").padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(14)
        }
        .confirmationDialog("La sesión \"\(s.tmuxName)\" ya está corriendo", isPresented: $askRunning) {
            Button("Agregar paneles nuevos y conectarme") { if store.applyLive(s.id) { store.launch(s.id, recreate: false) } }
            Button("Conectarme sin cambios") { store.launch(s.id, recreate: false) }
            Button("Reiniciar (cierra los agentes actuales)", role: .destructive) { store.launch(s.id, recreate: true) }
        }
    }

    private func preset(_ session: Binding<Session>, _ title: String, _ counts: [Int], columns: Bool = true) -> some View {
        Button(title) {
            session.wrappedValue.layout = Node.grid(counts, columns: columns, reusing: session.wrappedValue.layout.panes)
        }
    }
}

/// Lo que se está arrastrando dentro del editor del grid.
final class PaneDragModel: ObservableObject {
    struct Drop: Equatable {
        let source: UUID
        let location: CGPoint
        let id = UUID()
    }
    @Published var source: UUID?
    @Published var location = CGPoint.zero
    @Published var dropped: Drop?

    func update(_ source: UUID, _ location: CGPoint) {
        if self.source != source { self.source = source }
        self.location = location
    }

    func finish(_ source: UUID, _ location: CGPoint) {
        self.source = nil
        dropped = Drop(source: source, location: location)
    }

    func cancel(_ source: UUID) {
        if self.source == source { self.source = nil }
    }
}

struct PaneFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// El grid editable. Arrastra un cuadro sobre otro para moverlo, o a una orilla del grid para que ocupe todo ese lado.
struct GridEditor: View {
    @Binding var session: Session
    let store: Store
    let selected: UUID
    @StateObject private var drag = PaneDragModel()
    @State private var frames: [UUID: CGRect] = [:]
    @State private var size = CGSize.zero
    static let margin: CGFloat = 18
    static let space = "muxboard-grid-editor"

    private var grid: CGRect {
        CGRect(x: Self.margin, y: Self.margin, width: max(0, size.width - 2 * Self.margin),
               height: max(0, size.height - 2 * Self.margin))
    }

    var body: some View {
        GridView(node: session.layout, session: $session, store: store, selected: selected)
            .padding(Self.margin)
            .environmentObject(drag)
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { size = geo.size }
                    .onChange(of: geo.size) { size = geo.size }
            })
            .overlay(alignment: .topLeading) { preview.allowsHitTesting(false) }
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(PaneFramesKey.self) { frames = $0 }
            .onChange(of: drag.dropped) {
                guard let drop = drag.dropped,
                      let target = PaneDropTarget.resolve(drop.location, frames: frames, grid: grid, dragging: drop.source)
                else { return }
                let layout = target.applied(to: session.layout, moving: drop.source)
                guard layout != session.layout else { return }
                session.layout = layout
                store.paneSelection = drop.source
                if store.isRunning(session.tmuxName) {
                    store.notice = "Pulsa «Aplicar cambios en vivo» para mover también el grid abierto."
                }
            }
    }

    @ViewBuilder private var preview: some View {
        if let source = drag.source {
            ZStack(alignment: .topLeading) {
                if let target = PaneDropTarget.resolve(drag.location, frames: frames, grid: grid, dragging: source) {
                    let (rect, title) = area(target)
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.35))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 2))
                        .overlay(Text(title).font(.caption.bold()))
                        .frame(width: max(0, rect.width), height: max(0, rect.height))
                        .offset(x: rect.minX, y: rect.minY)
                }
                if let pane = session.layout.panes.first(where: { $0.id == source }) {
                    Label(pane.name, systemImage: "rectangle.on.rectangle")
                        .font(.caption.bold())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                        .fixedSize()
                        .offset(x: drag.location.x + 10, y: drag.location.y + 10)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    private func area(_ target: PaneDropTarget) -> (CGRect, String) {
        switch target {
        case .pane(let id, let edge):
            let r = frames[id] ?? .zero
            switch edge {
            case .center: return (r, "Intercambiar")
            case .left: return (CGRect(x: r.minX, y: r.minY, width: r.width / 2, height: r.height), "Mover aquí")
            case .right: return (CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height), "Mover aquí")
            case .top: return (CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / 2), "Mover aquí")
            case .bottom: return (CGRect(x: r.minX, y: r.midY, width: r.width, height: r.height / 2), "Mover aquí")
            }
        case .grid(let edge):
            let g = grid
            switch edge {
            case .top: return (CGRect(x: g.minX, y: g.minY, width: g.width, height: g.height * 0.3), "Toda la fila de arriba")
            case .bottom: return (CGRect(x: g.minX, y: g.maxY - g.height * 0.3, width: g.width, height: g.height * 0.3), "Toda la fila de abajo")
            case .left: return (CGRect(x: g.minX, y: g.minY, width: g.width * 0.3, height: g.height), "Toda la columna izquierda")
            case .right, .center: return (CGRect(x: g.maxX - g.width * 0.3, y: g.minY, width: g.width * 0.3, height: g.height), "Toda la columna derecha")
            }
        }
    }
}

struct GridView: View {
    let node: Node
    @Binding var session: Session
    let store: Store
    let selected: UUID

    var body: some View {
        switch node {
        case .pane(let pane):
            GridCell(pane: pane, session: $session, store: store, selected: selected)
        case .split(let split):
            GeometryReader { geo in
                let total = split.sideBySide ? geo.size.width : geo.size.height
                let first = max(0, (total - 8) * split.ratio)
                let layout = split.sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    GridView(node: split.first, session: $session, store: store, selected: selected)
                        .frame(width: split.sideBySide ? first : nil, height: split.sideBySide ? nil : first)
                    divider(split, total: total)
                    GridView(node: split.second, session: $session, store: store, selected: selected)
                }
                .coordinateSpace(name: split.id)
            }
        }
    }

    private func divider(_ split: Split, total: CGFloat) -> some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.001))
            .frame(width: split.sideBySide ? 8 : nil, height: split.sideBySide ? nil : 8)
            .overlay(Capsule().fill(Color.secondary.opacity(0.4))
                .frame(width: split.sideBySide ? 3 : 28, height: split.sideBySide ? 28 : 3))
            .onHover { inside in
                if inside { (split.sideBySide ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(coordinateSpace: .named(split.id)).onChanged { value in
                let position = split.sideBySide ? value.location.x : value.location.y
                session.layout = session.layout.settingRatio(split.id, position / max(total, 1))
            })
    }

}

struct GridCell: View {
    let pane: Pane
    @Binding var session: Session
    @ObservedObject var store: Store
    let selected: UUID
    @State private var editing = false
    @State private var targeted = false
    @State private var dropError: String?
    @EnvironmentObject private var drag: PaneDragModel
    @GestureState private var dragging = false

    var body: some View {
        let isSelected = pane.id == selected
        return tile
        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(targeted || isSelected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: targeted || isSelected ? 2 : 1))
        .opacity(drag.source == pane.id ? 0.45 : 1)
        .background(GeometryReader { geo in
            Color.clear.preference(key: PaneFramesKey.self, value: [pane.id: geo.frame(in: .named(GridEditor.space))])
        })
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(pane.name), \(pane.command.isEmpty ? "terminal libre" : pane.command)")
        .accessibilityAddTraits(.isButton)
        .onTapGesture { store.paneSelection = pane.id; editing = true }
        .popover(isPresented: $editing) {
            QuickPaneEditor(session: $session, paneID: pane.id, store: store)
        }
        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .named(GridEditor.space))
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { drag.update(pane.id, $0.location) }
            .onEnded { drag.finish(pane.id, $0.location) })
        // Si el arrastre se cancela (sin soltar), la vista previa desaparece igual.
        .onChange(of: dragging) { if !dragging { drag.cancel(pane.id) } }
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted, perform: acceptDrop)
        .alert("No se pudo asignar el proyecto", isPresented: Binding(get: { dropError != nil }, set: { if !$0 { dropError = nil } })) {
            Button("OK") { dropError = nil }
        } message: { Text(dropError ?? "") }
    }

    private var tile: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(pane.name).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                button("rectangle.split.2x1", "Dividir a la derecha") { split(pane, sideBySide: true) }
                button("rectangle.split.1x2", "Dividir abajo") { split(pane, sideBySide: false) }
                button("xmark", "Quitar panel") {
                    if let layout = session.layout.removing(pane.id) { session.layout = layout }
                }
                .disabled(session.layout.panes.count == 1)
            }
            Spacer(minLength: 0)
            Text(pane.command.isEmpty ? "Terminal libre" : "$ " + pane.command)
                .font(.system(.body, design: .monospaced)).lineLimit(2)
            Label(pane.folder.isEmpty ? session.folder : pane.folder, systemImage: "folder")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            Text("Clic para configurar").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSURL.self) }) else { return false }
        let sessionID = session.id
        provider.loadObject(ofClass: NSURL.self) { value, _ in
            DispatchQueue.main.async {
                guard let url = value as? NSURL, let path = WorkspaceFiles.projectPath(url as URL) else {
                    dropError = "Suelta una carpeta local válida."
                    return
                }
                store.prepareProjectDrop(path, sessionID: sessionID, paneID: pane.id)
            }
        }
        return true
    }

    private func button(_ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon) }.buttonStyle(.borderless).help(help)
    }

    private func split(_ pane: Pane, sideBySide: Bool) {
        var new = pane
        new.id = UUID()
        new.name = "Agente \(session.layout.panes.count + 1)"
        session.layout = session.layout.splitting(pane.id, sideBySide: sideBySide, adding: new)
        store.paneSelection = new.id
    }
}

struct ProjectAgentSheet: View {
    let drop: PendingProjectDrop
    @ObservedObject var store: Store
    @State private var name: String
    @State private var selectedAgent = ""
    @State private var error: String?

    init(drop: PendingProjectDrop, store: Store) {
        self.drop = drop
        self.store = store
        _name = State(initialValue: drop.initialName)
    }

    private var command: String? {
        if selectedAgent == "terminal" { return "" }
        return store.commands.first { $0.id.uuidString == selectedAgent && !$0.command.isEmpty }?.command
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Configurar agente").font(.title3.bold())
                Label(URL(fileURLWithPath: drop.folder).lastPathComponent, systemImage: "folder.fill")
                    .foregroundStyle(.secondary)
                    .help(drop.folder)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Nombre").font(.caption.bold()).foregroundStyle(.secondary)
                TextField("Nombre del agente", text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Agente").font(.caption.bold()).foregroundStyle(.secondary)
                Picker("Agente", selection: $selectedAgent) {
                    Text("Selecciona un agente").tag("")
                    ForEach(store.commands.filter { !$0.command.isEmpty }) { agent in
                        Text(agent.title.isEmpty ? agent.command : agent.title).tag(agent.id.uuidString)
                    }
                    Text("Terminal libre").tag("terminal")
                }
                .labelsHidden()
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancelar") { close() }.keyboardShortcut(.cancelAction)
                Button("Asignar") {
                    guard let command else { return }
                    if store.configureDroppedProject(drop, name: name, command: command) {
                        close()
                    } else {
                        error = "El proyecto o el panel ya no están disponibles."
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || command == nil)
            }
        }
        .padding(20)
        .frame(width: 350)
        .onDisappear { close() }
    }

    private func close() {
        if store.pendingProjectDrop?.id == drop.id {
            store.pendingProjectDrop = nil
        }
    }
}

struct QuickPaneEditor: View {
    @Binding var session: Session
    let paneID: UUID
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss

    private func field(_ key: WritableKeyPath<Pane, String>) -> Binding<String> {
        Binding(get: { session.layout.panes.first { $0.id == paneID }?[keyPath: key] ?? "" },
                set: { value in
                    session.layout = session.layout.mapPanes { pane in
                        var pane = pane
                        if pane.id == paneID { pane[keyPath: key] = value }
                        return pane
                    }
                })
    }

    var body: some View {
        let folders = BankStore.shared.allFolders
        VStack(alignment: .leading, spacing: 12) {
            Text("Configurar panel").font(.headline)
            TextField("Nombre", text: field(\.name))
            VStack(alignment: .leading, spacing: 5) {
                Text("PROYECTO").font(.caption.bold()).foregroundStyle(.secondary)
                Text(field(\.folder).wrappedValue.isEmpty ? "Carpeta de la sesión: \(session.folder)" : field(\.folder).wrappedValue)
                    .font(.caption).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                HStack {
                    Menu("Elegir proyecto") {
                        if folders.isEmpty { Text("Agrega proyectos en Espacio de trabajo") }
                        ForEach(folders, id: \.self) { folder in
                            Button(URL(fileURLWithPath: folder).lastPathComponent) { field(\.folder).wrappedValue = folder }
                                .help(folder)
                        }
                        Divider()
                        Button("Usar carpeta de la sesión") { field(\.folder).wrappedValue = "" }
                    }
                    Button("Otra carpeta…") {
                        if let folder = chooseFolder(start: field(\.folder).wrappedValue) {
                            field(\.folder).wrappedValue = folder
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("AGENTE O TERMINAL").font(.caption.bold()).foregroundStyle(.secondary)
                Menu("Elegir agente") {
                    Button("Terminal libre") { field(\.command).wrappedValue = "" }
                    ForEach(store.commands.filter { !$0.command.isEmpty }) { item in
                        Button(item.title.isEmpty ? item.command : item.title) { field(\.command).wrappedValue = item.command }
                    }
                }
                TextField("Comando (vacío = terminal libre)", text: field(\.command))
                    .font(.system(.body, design: .monospaced))
            }
            HStack { Spacer(); Button("Listo") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16).frame(width: 330)
    }
}

struct PaneEditor: View {
    @Binding var session: Session
    let paneID: UUID

    @ObservedObject private var store = Store.shared
    @State private var editingCommands = false

    private func field(_ key: WritableKeyPath<Pane, String>) -> Binding<String> {
        Binding(
            get: { session.layout.panes.first { $0.id == paneID }?[keyPath: key] ?? "" },
            set: { value in
                session.layout = session.layout.mapPanes { pane in
                    var pane = pane
                    if pane.id == paneID { pane[keyPath: key] = value }
                    return pane
                }
            })
    }

    var body: some View {
        Form {
            Section("Panel seleccionado") {
                TextField("Nombre", text: field(\.name))
            }
            Section("Comando") {
                TextField("Comando", text: field(\.command), axis: .vertical)
                    .labelsHidden().font(.system(.body, design: .monospaced))
                ThemeAwareMenu(title: "Usar un agente…") {
                    ForEach(store.commands) { item in
                        Button(item.title.isEmpty ? item.command : item.title) { field(\.command).wrappedValue = item.command }
                    }
                    Divider()
                    Button("Editar comandos…") { editingCommands = true }
                }
                Button("Guardar este comando…") {
                    let command = field(\.command).wrappedValue
                    store.commands.append(AgentCommand(title: command, command: command))
                    editingCommands = true
                }
                .disabled(store.commands.contains { $0.command == field(\.command).wrappedValue })
                Button("Aplicar este comando a todos") {
                    let command = field(\.command).wrappedValue
                    session.layout = session.layout.mapPanes { var p = $0; p.command = command; return p }
                }
            }
            Section("Carpeta") {
                TextField("Carpeta", text: field(\.folder), prompt: Text("La de la sesión"))
                    .labelsHidden()
                HStack {
                    RecentFolders { field(\.folder).wrappedValue = $0 }
                    Button("Elegir…") {
                        let current = field(\.folder).wrappedValue
                        if let p = chooseFolder(start: current.isEmpty ? session.folder : current) {
                            field(\.folder).wrappedValue = p
                        }
                    }
                    Button("Usar la de la sesión") { field(\.folder).wrappedValue = "" }
                }
            }
        }
        .formStyle(.grouped)
        .id(paneID)
        .sheet(isPresented: $editingCommands) { CommandEditor(store: store) }
    }
}

struct CommandEditor: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Comandos guardados").font(.title3.bold())
            HStack {
                Text("Nombre").frame(width: 200, alignment: .leading)
                Text("Comando (vacío = terminal libre)")
            }
            .font(.caption).foregroundStyle(.secondary)

            ScrollView {
                VStack(spacing: 8) {
                    ForEach($store.commands) { $item in
                        HStack {
                            TextField("Nombre", text: $item.title).frame(width: 200)
                            TextField("Comando", text: $item.command).font(.system(.body, design: .monospaced))
                            Button { move(item.id, by: -1) } label: { Image(systemName: "arrow.up") }
                                .disabled(item.id == store.commands.first?.id)
                                .help("Subir")
                            Button { move(item.id, by: 1) } label: { Image(systemName: "arrow.down") }
                                .disabled(item.id == store.commands.last?.id)
                                .help("Bajar")
                            Button { store.commands.removeAll { $0.id == item.id } } label: { Image(systemName: "trash") }
                                .help("Eliminar")
                        }
                        .textFieldStyle(.roundedBorder)
                    }
                }
            }

            HStack {
                Button { store.commands.append(AgentCommand(title: "Nuevo comando", command: "")) } label: {
                    Label("Agregar", systemImage: "plus")
                }
                Button("Restaurar predeterminados") { store.commands = AgentCommand.restoringDefaults(store.commands) }
                Spacer()
                Button("Listo") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 720, height: 380)
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let i = store.commands.firstIndex(where: { $0.id == id }), store.commands.indices.contains(i + offset) else { return }
        store.commands.swapAt(i, i + offset)
    }
}
