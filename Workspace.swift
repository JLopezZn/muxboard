import AppKit
import Combine
import SwiftUI
import SwiftTerm

@MainActor
final class WorkspaceModel: ObservableObject {
    static var vsCodeURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")
    }

    /// Banco que muestra esta ventana; sus proyectos son los de la barra lateral.
    @Published var bankID: UUID?
    var bank: Bank { BankStore.shared.bank(bankID) }
    var folders: [String] { bank.folders }
    @Published var selectedFolder: String?
    @Published var selectedFile: URL?
    @Published var title = "Selecciona un archivo"
    @Published var content = ""
    @Published var changes: [GitChange] = []
    @Published var gitRoot: String?
    @Published var sessions: [String] = []
    @Published var sessionInfos: [TmuxSessionInfo] = []
    @Published var selectedSession = "" { didSet { if selectedSession != oldValue { saveBankState() } } }
    @Published var error: String?
    @Published var searchQuery = ""
    @Published var searchResults: [URL] = []
    @Published var searching = false
    @Published var addingAgent = false
    @Published var removingAgent = false
    @Published var arranging = false
    @Published var removalNotice: String?
    @Published var agentSelection = LiveSelectionState()
    @Published var browseChanges = false
    @Published var viewerCollapsed = false { didSet { if viewerCollapsed != oldValue { saveBankState() } } }
    @Published var builderID: UUID?
    // Worktrees por proyecto (lista desplegable)
    @Published var expandedProjects: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "expandedProjects") ?? [])
    @Published var trees: [String: ProjectTree] = [:]
    @Published var expandedRepos: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "expandedRepos") ?? [])
    @Published var pendingByPath: [String: Int] = [:]
    @Published var agentPaths: [String] = []
    @Published var worktreeSheet: WorktreeSheetRequest?
    @Published var worktreeRemoval: WorktreeRemoval?
    @Published var worktreeNotice: String?
    @Published var syncByPath: [String: SyncState] = [:]
    @Published var pulling: Set<String> = []
    @Published var pullConfirmation: String?
    var lastRemoteFetch = Date.distantPast
    @Published var remoteFetching = false
    var treeRefreshing = false
    private var revision = 0
    private var contentRevision = 0
    private var searchTask: Task<Void, Never>?
    private var searchWorker: Task<[URL], Never>?
    private var bankObserver: AnyCancellable?

    init() {
        // Otra ventana puede cambiar los bancos; esta se redibuja.
        bankObserver = BankStore.shared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    /// Cambia el banco de la ventana y selecciona su primer proyecto.
    /// Cambia el banco de la ventana y vuelve a dejarlo como estaba la última vez:
    /// su grid abierto (si sigue corriendo) y el visor de archivos oculto o visible.
    func switchBank(_ id: UUID, tmux: String?) {
        guard id != bank.id || bankID == nil else { return }
        restoringBank = true
        defer { restoringBank = false }
        bankID = id
        builderID = nil
        let state = BankWindowState.load(id)
        viewerCollapsed = state.viewerCollapsed
        selectedSession = state.session
        refreshSessions(tmux: tmux)
        if let folder = folders.first { selectFolder(folder) } else { clearFolder() }
        refreshTrees(tmux: tmux, force: true)
    }

    /// Mientras se restaura un banco (o tmux deja de listar un grid) no se sobrescribe lo guardado.
    private var restoringBank = false

    private func saveBankState() {
        guard !restoringBank, let bankID else { return }
        BankWindowState(session: selectedSession, viewerCollapsed: viewerCollapsed).save(bankID)
    }

    func addFolder(_ path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        BankStore.shared.addFolder(expanded, to: bankID)
        selectFolder(expanded)
    }

    func removeFolder(_ folder: String) {
        BankStore.shared.removeFolder(folder, from: bankID)
        if selectedFolder == folder { clearFolder() }
    }

    private func clearFolder() {
        contentRevision += 1
        selectedFolder = nil
        selectedFile = nil
        changes = []
        gitRoot = nil
        content = ""
        title = "Selecciona un archivo"
        searchTask?.cancel()
        searchWorker?.cancel()
        searchResults = []
        searching = false
    }

    func selectFolder(_ folder: String) {
        contentRevision += 1
        selectedFolder = folder
        selectedFile = nil
        title = URL(fileURLWithPath: folder).lastPathComponent
        content = "Selecciona un archivo o un cambio."
        refreshChanges()
        search()
    }

    func openInVSCode(_ folder: String) {
        guard let app = Self.vsCodeURL else {
            error = "No se encontró Visual Studio Code. Instálalo para abrir el proyecto."
            return
        }
        do {
            try WorkspaceFiles.launchVSCode(folder: folder, application: app) { status in
                guard status != 0 else { return }
                DispatchQueue.main.async {
                    self.error = "No se pudo abrir el proyecto en Visual Studio Code."
                }
            }
        } catch {
            self.error = "No se pudo abrir Visual Studio Code: \(error.localizedDescription)"
        }
    }

    func search() {
        searchTask?.cancel()
        searchWorker?.cancel()
        searchResults = []
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let folder = selectedFolder, !query.isEmpty else { searching = false; return }
        searching = true
        searchTask = Task {
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                WorkspaceFiles.findFiles(in: URL(fileURLWithPath: folder), matching: query,
                                         isCancelled: { Task.isCancelled })
            }
            searchWorker = worker
            let results = await worker.value
            guard !Task.isCancelled, selectedFolder == folder,
                  searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
            searchResults = results
            searching = false
        }
    }

    func refreshChanges() {
        guard let folder = selectedFolder else { return }
        revision += 1
        let request = revision
        DispatchQueue.global(qos: .userInitiated).async {
            let result = try? WorkspaceFiles.changes(in: folder)
            DispatchQueue.main.async {
                guard self.revision == request, self.selectedFolder == folder else { return }
                self.gitRoot = result?.0
                self.changes = result?.1 ?? []
            }
        }
    }

    func openFile(_ file: URL) {
        viewerCollapsed = false
        contentRevision += 1
        selectedFile = file
        title = file.lastPathComponent
        do { content = try WorkspaceFiles.text(file) }
        catch { content = error.localizedDescription }
    }

    func openChange(_ change: GitChange) {
        guard let root = gitRoot else { return }
        viewerCollapsed = false
        contentRevision += 1
        let request = contentRevision
        selectedFile = nil
        title = change.path
        content = "Cargando diferencias…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try WorkspaceFiles.diff(root: root, change: change) }
            DispatchQueue.main.async {
                guard self.contentRevision == request else { return }
                switch result {
                case .success(let diff): self.content = diff
                case .failure(let error): self.content = error.localizedDescription
                }
            }
        }
    }

    func refreshSessions(tmux: String?) {
        guard let tmux else { sessions = []; return }
        let infos = TmuxSessions.list(tmux: [tmux])
        if sessionInfos != infos { sessionInfos = infos }
        let names = infos.map(\.name)
        if sessions != names { sessions = names }
        if !sessions.contains(selectedSession) {
            // El grid ya no corre: se suelta en pantalla, pero el banco lo sigue recordando.
            let restoring = restoringBank
            restoringBank = true
            selectedSession = ""
            restoringBank = restoring
        }
    }
}

struct WorkspaceView: View {
    @ObservedObject var store: Store
    @ObservedObject var model: WorkspaceModel
    @State private var starting = false
    @State private var reconnect = 0
    @State private var liveAgentTarget: LiveAgentTarget?
    @State private var broadcastTarget: BroadcastTarget?
    /// Panel tmux del director, si el agente seleccionado lo es.
    @State private var directorPane: String?
    @State private var queuedLiveAgent: QueuedLiveAgent?
    @State private var removalCandidate: LivePaneSelection?
    @Environment(\.controlActiveState) private var controlActiveState
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    /// Sesiones guardadas del banco de esta ventana.
    private var savedDrafts: [Session] {
        let banks = BankStore.shared.banks
        return store.drafts.filter { store.saved[$0.id] != nil && Banks.owner(of: $0, in: banks) == model.bank.id }
    }

    /// La terminal flotante abre en la carpeta del grid de la ventana activa.
    private func useForShell() {
        ShellPanel.shared.folder = { [weak model, tmux = store.tmuxPath] in
            guard let model else { return nil }
            if let tmux, !model.selectedSession.isEmpty,
               let path = ShellPanel.currentPath(tmux: tmux, session: model.selectedSession) { return path }
            return model.selectedFolder
        }
        // El Vibe Key maneja el grid de la ventana activa.
        VibeKey.shared.target = { [weak model, tmux = store.tmuxPath] in
            guard let model, let tmux, !model.selectedSession.isEmpty else { return nil }
            return (tmux, model.selectedSession)
        }
    }

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 200, idealWidth: 230, maxWidth: 340)
            WorkspaceFilePanel(collapsed: $model.viewerCollapsed, title: model.title,
                               browsingChanges: model.browseChanges) {
                if model.browseChanges && model.selectedFile == nil && model.content.hasPrefix("──") {
                    HStack(spacing: 16) {
                        Text("+ Añadido").foregroundStyle(Color(nsColor: .systemBlue))
                        Text("− Eliminado").foregroundStyle(Color(nsColor: .systemOrange))
                        Spacer()
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    Divider()
                }
                CodeViewer(text: model.content.isEmpty ? "Selecciona un proyecto y un archivo." : model.content,
                           isDiff: model.browseChanges && model.selectedFile == nil, fileURL: model.selectedFile)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor))
            }
            terminal.frame(minWidth: 330, idealWidth: 550)
        }
        .onAppear {
            useForShell()
            model.refreshSessions(tmux: store.tmuxPath)
            model.refreshTrees(tmux: store.tmuxPath)
            if BankStore.shared.allFolders.isEmpty, let first = store.recentFolders.first {
                model.addFolder(first)
            } else if model.selectedFolder == nil, let first = model.folders.first {
                model.selectFolder(first)
            }
        }
        .onChange(of: controlActiveState) { if controlActiveState == .key { useForShell() } }
        .onReceive(timer) { _ in
            model.refreshSessions(tmux: store.tmuxPath)
            model.refreshTrees(tmux: store.tmuxPath)
            model.refreshChanges()
        }
        .alert("Muxboard", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .sheet(item: $model.worktreeSheet) { request in
            NewWorktreeSheet(request: request,
                             cancel: { model.worktreeSheet = nil },
                             create: { branch, repos, base, finish in
                                 model.create(request, branch: branch, repos: repos, base: base, tmux: store.tmuxPath) { error in
                                     finish(error)
                                     if error == nil { model.worktreeSheet = nil }
                                 }
                             })
        }
        .alert(model.worktreeRemoval?.title ?? "", isPresented: Binding(get: { model.worktreeRemoval != nil },
                                                                         set: { if !$0 { model.worktreeRemoval = nil } }),
               presenting: model.worktreeRemoval) { removal in
            Button("Cancelar", role: .cancel) { model.worktreeRemoval = nil }
            Button("Borrar", role: .destructive) { model.confirm(removal, tmux: store.tmuxPath) }
        } message: { removal in Text(removal.message) }
        .alert("Creado con la copia local", isPresented: Binding(get: { model.worktreeNotice != nil },
                                                                 set: { if !$0 { model.worktreeNotice = nil } })) {
            Button("OK") { model.worktreeNotice = nil }
        } message: { Text(model.worktreeNotice ?? "") }
        .alert("Hay un agente trabajando ahí", isPresented: Binding(get: { model.pullConfirmation != nil },
                                                                    set: { if !$0 { model.pullConfirmation = nil } }),
               presenting: model.pullConfirmation) { path in
            Button("Cancelar", role: .cancel) { model.pullConfirmation = nil }
            Button("Hacer pull") { model.pull(path, tmux: store.tmuxPath, confirmed: true) }
        } message: { path in
            Text("El pull cambiará archivos en \(path) mientras el agente trabaja. ¿Hacer pull de todos modos?")
        }
        .sheet(item: $broadcastTarget) { target in
            BroadcastSheet(sessionName: target.sessionName, tmux: store.tmuxPath ?? "tmux",
                           close: { broadcastTarget = nil },
                           sent: { count in
                               broadcastTarget = nil
                               model.removalNotice = "Mensaje enviado a \(count) agente\(count == 1 ? "" : "s")."
                           })
        }
        .sheet(item: $liveAgentTarget, onDismiss: {
            if let queued = queuedLiveAgent {
                queuedLiveAgent = nil
                addLiveAgent(queued.pane, sessionName: queued.sessionName)
            }
        }) { target in
            LiveAgentSheet(sessionName: target.sessionName, projects: model.folders, trees: model.trees,
                           initialFolder: model.selectedFolder, commands: store.commands,
                           cancel: { liveAgentTarget = nil },
                           add: { pane in
                               queuedLiveAgent = QueuedLiveAgent(pane: pane, sessionName: target.sessionName)
                               liveAgentTarget = nil
                           })
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                BankMenu(model: model, tmux: store.tmuxPath)
                Spacer()
                Button {
                    if let folder = chooseFolder(start: model.selectedFolder ?? "") { model.addFolder(folder) }
                } label: { Image(systemName: "plus") }
                .help("Agregar proyecto")
            }.padding(10)
            List {
                ForEach(model.folders, id: \.self) { folder in
                  VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Button { model.toggleExpanded(folder, tmux: store.tmuxPath) } label: {
                            Image(systemName: model.expandedProjects.contains(folder) ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .frame(width: 12, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(model.expandedProjects.contains(folder) ? "Ocultar worktrees" : "Mostrar worktrees")
                        .accessibilityLabel("Worktrees de \(URL(fileURLWithPath: folder).lastPathComponent)")
                        Label(URL(fileURLWithPath: folder).lastPathComponent, systemImage: "folder")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay {
                                ProjectDragSource(url: URL(fileURLWithPath: folder),
                                                  select: { model.selectFolder(folder) },
                                                  remove: { model.removeFolder(folder) })
                            }
                        Button { model.openInVSCode(folder) } label: {
                            if let app = WorkspaceModel.vsCodeURL {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                                    .resizable().frame(width: 20, height: 20)
                            } else {
                                Image(systemName: "chevron.left.forwardslash.chevron.right")
                                    .frame(width: 20, height: 20)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Abrir proyecto en VS Code")
                        .accessibilityLabel("Abrir \(URL(fileURLWithPath: folder).lastPathComponent) en VS Code")
                    }
                    .padding(4)
                    .background(model.selectedFolder == folder ? Color.accentColor.opacity(0.2) : .clear)
                    .cornerRadius(4)
                    .contextMenu { Button("Quitar de la lista") { model.removeFolder(folder) } }
                    if model.expandedProjects.contains(folder) {
                        ProjectWorktrees(model: model, folder: folder, tmux: store.tmuxPath)
                    }
                  }
                }
            }
            .frame(minHeight: 75, idealHeight: model.expandedProjects.isEmpty ? 130 : 320,
                   maxHeight: model.expandedProjects.isEmpty ? 200 : 520)
            Divider()
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Buscar archivos por nombre", text: $model.searchQuery)
                    .textFieldStyle(.plain)
                    .onChange(of: model.searchQuery) { model.search() }
                if !model.searchQuery.isEmpty {
                    Button { model.searchQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .help("Limpiar búsqueda")
                }
            }
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor))
            .cornerRadius(6)
            .padding(8)
            if !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if model.searching {
                    ProgressView("Buscando…").padding(10)
                } else if model.searchResults.isEmpty {
                    Text("No se encontraron archivos.").foregroundStyle(.secondary).padding(10)
                } else {
                    List {
                        ForEach(model.searchResults, id: \.self) { url in
                            VStack(alignment: .leading) {
                                Text(url.lastPathComponent).lineLimit(1)
                                Text(url.deletingLastPathComponent().path).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            .fileDrag(url) { model.browseChanges = false; model.openFile(url) }
                        }
                        if model.searchResults.count == 100 {
                            Text("Primeros 100 resultados; precisa la búsqueda.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Picker("Contenido", selection: $model.browseChanges) {
                    Text("Archivos").tag(false)
                    Text("Cambios \(model.changes.count)").tag(true)
                }.pickerStyle(.segmented).padding(8)
                projectContent
            }
            Spacer(minLength: 0)
            Button { model.refreshChanges() } label: { Label("Actualizar cambios", systemImage: "arrow.clockwise") }
                .padding(10)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder private var projectContent: some View {
        if model.browseChanges {
            if model.gitRoot == nil {
                Text("Esta carpeta no es un repositorio Git.")
                    .foregroundStyle(.secondary).padding(10)
            } else if model.changes.isEmpty {
                Text("Sin cambios pendientes.").foregroundStyle(.secondary).padding(10)
            } else {
                List(model.changes) { change in
                    HStack {
                        Text(change.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(change.status.trimmingCharacters(in: .whitespaces))
                            .font(.caption.monospaced()).foregroundStyle(.orange)
                    }
                    .fileDrag(URL(fileURLWithPath: model.gitRoot ?? "/").appendingPathComponent(change.path)) {
                        model.openChange(change)
                    }
                }
            }
        } else if let folder = model.selectedFolder {
            ScrollView {
                FolderContents(url: URL(fileURLWithPath: folder), open: model.openFile)
                    .padding(8)
            }
        } else {
            Text("Agrega una carpeta para empezar.").foregroundStyle(.secondary).padding(10)
        }
    }

    private var terminal: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    gridSelector
                    gridActions
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 12) {
                    gridSelector
                    gridActions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            Divider()
            if store.tmuxPath != nil, !model.selectedSession.isEmpty, model.builderID == nil {
                LiveAgentControls(selected: model.agentSelection.selected?.sessionName == model.selectedSession
                                  ? model.agentSelection.selected : nil,
                                  confirmation: $removalCandidate,
                                  disabled: model.removingAgent || model.addingAgent || model.arranging,
                                  removing: model.removingAgent, notice: model.removalNotice,
                                  requestRemoval: {
                    if let candidate = model.agentSelection.requestConfirmation() {
                        removalCandidate = candidate
                    }
                }, remove: removeLiveAgent, move: moveLiveAgent,
                                  isDirector: directorPane != nil && directorPane == model.agentSelection.selected?.paneID,
                                  director: toggleDirector)
                    .task(id: model.agentSelection.selected?.paneID) { readDirector() }
                Divider()
            }
            if let id = model.builderID, let index = store.drafts.firstIndex(where: { $0.id == id }) {
                quickBuilder($store.drafts[index])
            } else if let tmux = store.tmuxPath, !model.selectedSession.isEmpty {
                EmbeddedTerminal(tmux: tmux, session: model.selectedSession,
                                 onError: { model.error = $0 },
                                 onSelectionStarted: { model.agentSelection.begin() },
                                 onSelection: { selection in
                                     let result = model.agentSelection.finish(selection)
                                     if let candidate = result.confirmation {
                                         removalCandidate = candidate
                                     } else if result.failed {
                                         model.error = "No se pudo identificar el panel. Selecciona de nuevo el agente."
                                     }
                                 })
                    .id("\(model.selectedSession):\(reconnect)")
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "terminal").font(.largeTitle).foregroundStyle(.secondary)
                    Text(store.tmuxPath == nil ? "Instala tmux para abrir agentes." : "Crea una sesión o abre un grid guardado.")
                        .foregroundStyle(.secondary)
                    Button("Nueva sesión") { model.builderID = store.add(quick: true, bank: model.bank.id) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: model.selectedSession) {
            model.agentSelection.clear()
            model.removalNotice = nil
            removalCandidate = nil
            if !model.selectedSession.isEmpty { model.builderID = nil }
        }
        .onChange(of: model.builderID) {
            model.agentSelection.clear()
            model.removalNotice = nil
            removalCandidate = nil
        }
        .onDisappear {
            model.agentSelection.clear()
            model.removalNotice = nil
            removalCandidate = nil
        }
    }

    private var gridSelector: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal")
                .foregroundStyle(.secondary)
            if model.sessions.isEmpty {
                Text("Sin sesiones activas").foregroundStyle(.secondary)
            } else {
                let visible = Banks.visible(model.sessionInfos, drafts: store.drafts, bank: model.bank.id,
                                            banks: BankStore.shared.banks)
                let groups = TmuxSessions.group(visible, saved: Set(store.drafts.map(\.tmuxName)))
                let elsewhere = model.sessionInfos.filter {
                    $0.name == model.selectedSession && !visible.contains($0)
                }
                Picker("Grid", selection: $model.selectedSession) {
                    Text("Selecciona un grid").tag("")
                    if !groups.saved.isEmpty {
                        Section("Guardadas") {
                            ForEach(groups.saved, id: \.name) { Text($0.name).tag($0.name) }
                        }
                    }
                    if !groups.unsaved.isEmpty {
                        Section("Corriendo sin guardar") {
                            ForEach(groups.unsaved, id: \.name) { Text($0.name).tag($0.name) }
                        }
                    }
                    if !groups.others.isEmpty {
                        Section("Otras sesiones de tmux") {
                            ForEach(groups.others, id: \.name) { Text($0.name).tag($0.name) }
                        }
                    }
                    if !elsewhere.isEmpty {
                        Section("De otro banco") {
                            ForEach(elsewhere, id: \.name) { Text($0.name).tag($0.name) }
                        }
                    }
                }
                .labelsHidden()
                .frame(width: 170)
                .disabled(starting)
            }
            if !model.selectedSession.isEmpty {
                Button {
                    model.agentSelection.clear()
                    model.removalNotice = nil
                    removalCandidate = nil
                    reconnect += 1
                } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reconectar el grid")
            }
        }
    }

    private var gridActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                newSessionButton
                addAgentButton
                broadcastButton
                arrangeMenu
                savedSessionsMenu
                shellButton
                VibeKeyToolbar()
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    newSessionButton
                    addAgentButton
                    broadcastButton
                }
                HStack(spacing: 12) {
                    arrangeMenu
                    savedSessionsMenu
                    shellButton
                    VibeKeyToolbar()
                }
            }
        }
    }

    private var shellButton: some View {
        Button { ShellPanel.shared.toggle() } label: { Label("Terminal", systemImage: "terminal") }
            .disabled(store.tmuxPath == nil)
            .help("Terminal flotante para pegar comandos (⌘J)")
    }

    private var newSessionButton: some View {
        Button {
            model.builderID = store.add(quick: true, bank: model.bank.id)
        } label: { Label("Nueva sesión", systemImage: "plus") }
        .buttonStyle(.borderedProminent)
        .disabled(starting)
    }

    @ViewBuilder private var broadcastButton: some View {
        if !model.selectedSession.isEmpty && model.builderID == nil && store.tmuxPath != nil {
            Button {
                broadcastTarget = BroadcastTarget(sessionName: model.selectedSession)
            } label: { Label("Mensaje", systemImage: "paperplane") }
            .help("Escribir un mensaje una vez y mandarlo a varios agentes")
        }
    }

    @ViewBuilder private var addAgentButton: some View {
        if !model.selectedSession.isEmpty && model.builderID == nil {
            Button {
                liveAgentTarget = LiveAgentTarget(sessionName: model.selectedSession)
            } label: { Label("Añadir agente", systemImage: "plus.rectangle.on.rectangle") }
            .disabled(model.addingAgent || model.removingAgent)
            .help("Añadir un panel sin reiniciar los agentes actuales")
        }
    }

    @ViewBuilder private var arrangeMenu: some View {
        if !model.selectedSession.isEmpty && model.builderID == nil {
            Menu {
                ForEach(GridArrangement.allCases) { arrangement in
                    Button {
                        rearrangeLive(arrangement)
                    } label: { Label(arrangement.title, systemImage: arrangement.symbol) }
                }
            } label: {
                Label("Reorganizar", systemImage: "square.grid.3x2")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.arranging || model.addingAgent || model.removingAgent)
            .help("Acomodar los paneles del grid sin cerrar los agentes")
        }
    }

    private var savedSessionsMenu: some View {
        Menu {
            ForEach(savedDrafts) { session in
                Button(session.name) { start(session) }
            }
        } label: {
            Label("Guardadas", systemImage: "folder")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(starting || store.tmuxPath == nil)
        .help("Abrir una sesión guardada")
    }

    private func quickBuilder(_ session: Binding<Session>) -> some View {
        let value = session.wrappedValue
        let selected = value.layout.panes.first { $0.id == store.paneSelection }?.id ?? value.layout.panes[0].id
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nueva sesión").font(.headline)
                    Text("Configura el grid antes de abrirlo").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.builderID = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Cerrar constructor; conserva el borrador en Sesiones")
            }
            TextField("Nombre de la sesión", text: session.name)
                .textFieldStyle(.roundedBorder)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    Text("Plantilla").font(.caption.bold()).foregroundStyle(.secondary)
                    quickPreset(session, "1", [1])
                    quickPreset(session, "2 columnas", [1, 1])
                    quickPreset(session, "2 filas", [1, 1], columns: false)
                    quickPreset(session, "1 + 2", [1, 2])
                    quickPreset(session, "2 × 2", [2, 2])
                    quickPreset(session, "3 × 2", [2, 2, 2])
                }
            }
            Text("Arrastra un proyecto a un cuadro o haz clic para elegir carpeta y agente.")
                .font(.caption).foregroundStyle(.secondary)
            GridEditor(session: session, store: store, selected: selected)
                .frame(minHeight: 220, maxHeight: .infinity)
            HStack {
                Button("Guardar") { saveDraft(value.id) }
                    .disabled(starting)
                Text(store.isDirty(value) ? "Sin guardar" : "Guardada")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Guardar y abrir") {
                    guard store.tmuxPath != nil else {
                        model.error = "No encontré tmux. Instálalo con: brew install tmux"
                        return
                    }
                    guard !store.isRunning(value.tmuxName) else {
                        model.error = "Ya existe una sesión tmux llamada «\(value.tmuxName)». Elige otro nombre o conéctate al grid existente."
                        return
                    }
                    guard saveDraft(value.id) else { return }
                    start(value, creatingNew: true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(starting)
            }
        }
        .padding(12)
    }

    private func quickPreset(_ session: Binding<Session>, _ title: String, _ counts: [Int], columns: Bool = true) -> some View {
        Button(title) {
            session.wrappedValue.layout = Node.grid(counts, columns: columns, reusing: session.wrappedValue.layout.panes)
        }
        .controlSize(.small)
    }

    @discardableResult
    private func saveDraft(_ id: UUID) -> Bool {
        guard store.save(id) else {
            model.error = store.message ?? "No se pudo guardar la sesión."
            store.message = nil
            return false
        }
        return true
    }

    private func addLiveAgent(_ pane: Pane, sessionName: String) {
        guard let tmux = store.tmuxPath, !model.addingAgent else { return }
        model.addingAgent = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try LiveSession(tmux: [tmux]).addAgent(pane, sessionName: sessionName) }
            DispatchQueue.main.async {
                model.addingAgent = false
                switch result {
                case .success:
                    switch store.recordLiveAgent(pane, sessionName: sessionName) {
                    case .saved: break
                    case .untracked:
                        model.error = "El agente se agregó a «\(sessionName)». Esta sesión no tiene una configuración guardada en Muxboard."
                    case .failed:
                        model.error = "El agente está corriendo, pero no se pudo guardar la configuración. Abre Sesiones y guarda el borrador."
                    }
                case .failure(let error):
                    model.error = error.localizedDescription
                }
            }
        }
    }

    private func rearrangeLive(_ arrangement: GridArrangement) {
        guard let tmux = store.tmuxPath, !model.arranging else { return }
        let sessionName = model.selectedSession
        model.arranging = true
        model.removalNotice = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try LiveSession(tmux: [tmux]).rearrange(sessionName: sessionName, as: arrangement) }
            DispatchQueue.main.async {
                model.arranging = false
                switch result {
                case .success(let order):
                    if store.recordLiveLayout(sessionName: sessionName, { arrangement.saved($0, liveOrder: order) }) == .failed {
                        model.removalNotice = "El grid se reorganizó, pero no coincide con la sesión guardada; el acomodo no se guardó."
                    }
                case .failure(let error):
                    model.error = error.localizedDescription
                }
            }
        }
    }

    /// Lee si el agente seleccionado es el director (el rol vive en tmux, en la opción `@role` del panel).
    private func readDirector() {
        guard let tmux = store.tmuxPath, let pane = model.agentSelection.selected?.paneID else {
            directorPane = nil
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let role = try? LiveSession(tmux: [tmux]).role(pane: pane)
            DispatchQueue.main.async {
                guard let selected = model.agentSelection.selected, selected.paneID == pane else { return }
                directorPane = role == Pane.director ? pane : nil
                // Directores marcados antes de que se guardara el rol: se guarda al verlos.
                if role == Pane.director, let id = UUID(uuidString: selected.savedPaneOption),
                   let saved = store.saved.values.first(where: { $0.tmuxName == selected.sessionName }),
                   saved.layout.panes.first(where: { $0.id == id })?.role != Pane.director {
                    _ = store.recordDirector(id, sessionName: selected.sessionName)
                }
            }
        }
    }

    private func toggleDirector(_ selection: LivePaneSelection) {
        guard let tmux = store.tmuxPath else { return }
        model.removalNotice = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                let mux = try Mux.install(tmux: tmux)
                return try LiveSession(tmux: [tmux]).toggleDirector(pane: selection.paneID, sessionName: selection.sessionName,
                                                                    mux: mux.path)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let isDirector):
                    directorPane = isDirector ? selection.paneID : nil
                    _ = store.recordDirector(isDirector ? UUID(uuidString: selection.savedPaneOption) : nil,
                                             sessionName: selection.sessionName)
                    model.removalNotice = isDirector
                        ? "«\(selection.displayName)» ahora es el director: ya sabe que vive en tmux y cómo hablar con los demás."
                        : "«\(selection.displayName)» ya no es el director."
                case .failure(let error):
                    model.error = error.localizedDescription
                }
            }
        }
    }

    private func moveLiveAgent(_ selection: LivePaneSelection, by offset: Int) {
        guard let tmux = store.tmuxPath, !model.arranging else { return }
        model.arranging = true
        model.removalNotice = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try LiveSession(tmux: [tmux]).move(pane: selection.paneID, by: offset) }
            DispatchQueue.main.async {
                model.arranging = false
                switch result {
                case .success(let swap?):
                    if store.recordLiveLayout(sessionName: selection.sessionName, { GridArrangement.swapped($0, swap.moved, swap.other) }) == .failed {
                        model.removalNotice = "El agente se movió, pero no está en la sesión guardada; el acomodo no se guardó."
                    }
                case .success(nil):
                    break
                case .failure(let error):
                    model.error = error.localizedDescription
                }
            }
        }
    }

    private func removeLiveAgent(_ candidate: LivePaneSelection) {
        guard let tmux = store.tmuxPath, !model.removingAgent, !model.addingAgent else { return }
        model.removingAgent = true
        model.removalNotice = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try TmuxDropRouter(tmux: [tmux]).remove(candidate) }
            DispatchQueue.main.async {
                model.removingAgent = false
                switch result {
                case .success:
                    if let selected = model.agentSelection.selected,
                       selected.sessionID == candidate.sessionID,
                       selected.paneID == candidate.paneID, selected.processID == candidate.processID {
                        model.agentSelection.clear()
                    }
                    switch store.recordRemovedAgent(candidate.savedPaneID, sessionName: candidate.sessionName) {
                    case .saved, .untracked: break
                    case .failed:
                        model.removalNotice = "El agente se cerró, pero no se pudo actualizar su configuración guardada. Revísala en Sesiones para evitar que vuelva a abrirse."
                    }
                case .failure(let error):
                    model.removalNotice = "No se pudo completar el borrado de «\(candidate.displayName)»: \(error.localizedDescription)"
                }
            }
        }
    }

    private func start(_ session: Session, creatingNew: Bool = false) {
        guard let tmux = store.tmuxPath else { return }
        if store.isRunning(session.tmuxName) {
            if creatingNew {
                model.error = "Ya existe una sesión tmux llamada «\(session.tmuxName)». Elige otro nombre."
                return
            }
            model.refreshSessions(tmux: tmux)
            model.selectedSession = session.tmuxName
            model.builderID = nil
            return
        }
        guard session.missingFolders.isEmpty else {
            model.error = "No existen estas carpetas:\n" + session.missingFolders.joined(separator: "\n")
            return
        }
        starting = true
        let script = TmuxScript.build(session, tmux: [tmux], attach: false)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try WorkspaceFiles.run("/bin/bash", ["-c", script]) }
            DispatchQueue.main.async {
                starting = false
                model.refreshSessions(tmux: tmux)
                switch result {
                case .success:
                    model.selectedSession = session.tmuxName
                    model.builderID = nil
                    store.refreshRunning()
                case .failure(let error): model.error = error.localizedDescription
                }
            }
        }
    }
}

struct LiveAgentTarget: Identifiable {
    let id = UUID()
    let sessionName: String
}

private struct QueuedLiveAgent {
    let pane: Pane
    let sessionName: String
}

struct LiveAgentSheet: View {
    let sessionName: String
    let projects: [String]
    let commands: [AgentCommand]
    let cancel: () -> Void
    let add: (Pane) -> Void
    @State private var name = "Nuevo agente"
    @State private var folder: String
    @State private var selectedAgent = ""
    /// Worktrees y tareas de cada proyecto; se recargan al abrir para incluir los proyectos sin desplegar.
    @State private var trees: [String: ProjectTree]

    init(sessionName: String, projects: [String], trees: [String: ProjectTree] = [:], initialFolder: String?,
         commands: [AgentCommand], cancel: @escaping () -> Void, add: @escaping (Pane) -> Void) {
        self.sessionName = sessionName
        self.projects = projects
        _trees = State(initialValue: trees)
        self.commands = commands
        self.cancel = cancel
        self.add = add
        _folder = State(initialValue: initialFolder ?? NSHomeDirectory())
    }

    private var command: String? {
        if selectedAgent == "terminal" { return "" }
        return commands.first { $0.id.uuidString == selectedAgent && !$0.command.isEmpty }?.command
    }

    private func options(of project: String) -> [(path: String, label: String)] {
        Worktrees.agentFolders(project: project, tree: trees[project])
    }

    private var known: Set<String> {
        Set([NSHomeDirectory()] + projects.flatMap { options(of: $0).map(\.path) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Añadir agente").font(.title3.bold())
                Text("Sesión: \(sessionName)").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Nombre").font(.caption.bold()).foregroundStyle(.secondary)
                TextField("Nombre del agente", text: $name).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Proyecto").font(.caption.bold()).foregroundStyle(.secondary)
                HStack {
                    Picker("Proyecto", selection: $folder) {
                        Text("Carpeta personal (~)").tag(NSHomeDirectory())
                        if !known.contains(folder) {
                            Text(URL(fileURLWithPath: folder).lastPathComponent).tag(folder)
                        }
                        ForEach(projects, id: \.self) { project in
                            Section(URL(fileURLWithPath: project).lastPathComponent) {
                                ForEach(options(of: project), id: \.path) { option in
                                    Text(option.label).tag(option.path)
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .task {
                        let roots = projects
                        let found = await Task.detached(priority: .userInitiated) {
                            Dictionary(uniqueKeysWithValues: roots.map { ($0, Worktrees.tree(of: $0)) })
                        }.value
                        trees = found
                    }
                    Button("Elegir…") {
                        if let selected = chooseFolder(start: folder) {
                            folder = (selected as NSString).expandingTildeInPath
                        }
                    }
                }
                Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Agente").font(.caption.bold()).foregroundStyle(.secondary)
                Picker("Agente", selection: $selectedAgent) {
                    Text("Selecciona un agente").tag("")
                    ForEach(commands.filter { !$0.command.isEmpty }) { agent in
                        Text(agent.title.isEmpty ? agent.command : agent.title).tag(agent.id.uuidString)
                    }
                    Text("Terminal libre").tag("terminal")
                }
                .labelsHidden()
            }
            HStack {
                Spacer()
                Button("Cancelar", action: cancel).keyboardShortcut(.cancelAction)
                Button("Añadir") {
                    guard let command else { return }
                    add(Pane(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                             command: command, folder: folder))
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || command == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

struct CodeViewer: NSViewRepresentable {
    let text: String
    let isDiff: Bool
    let fileURL: URL?

    final class Coordinator {
        var text: String?
        var language: SyntaxHighlight.Language = .plain
        var isDiff = false
        var revision = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let editor = NSTextView()
        editor.isEditable = false
        editor.isSelectable = true
        editor.usesFindBar = true
        editor.isHorizontallyResizable = true
        editor.isVerticallyResizable = true
        editor.textContainerInset = NSSize(width: 12, height: 12)
        editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = false
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        let language = isDiff ? .plain : SyntaxHighlight.Language.detect(fileURL)
        let coordinator = context.coordinator
        guard coordinator.text != text || coordinator.language != language || coordinator.isDiff != isDiff else { return }
        coordinator.text = text
        coordinator.language = language
        coordinator.isDiff = isDiff
        coordinator.revision += 1
        let revision = coordinator.revision
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.textColor
        ])
        if isDiff {
            let string = text as NSString
            string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byLines) { line, range, _, _ in
                guard let line else { return }
                let color: NSColor?
                if line.hasPrefix("+") && !line.hasPrefix("+++") { color = .systemBlue }
                else if line.hasPrefix("-") && !line.hasPrefix("---") { color = .systemOrange }
                else { color = nil }
                if let color { attributed.addAttribute(.foregroundColor, value: color, range: range) }
            }
        }
        editor.textStorage?.setAttributedString(attributed)
        editor.scrollToBeginningOfDocument(nil)
        guard language != .plain else { return }
        let source = text
        DispatchQueue.global(qos: .userInitiated).async {
            let tokens = SyntaxHighlight.tokens(in: source, language: language)
            DispatchQueue.main.async { [weak editor, weak coordinator] in
                guard let editor, let coordinator, coordinator.revision == revision,
                      editor.string == source, let storage = editor.textStorage else { return }
                storage.beginEditing()
                for token in tokens {
                    storage.addAttribute(.foregroundColor, value: SyntaxHighlight.SyntaxPalette.color(for: token.kind), range: token.range)
                }
                storage.endEditing()
            }
        }
    }
}

struct FolderContents: View {
    let url: URL
    let open: (URL) -> Void
    @State private var children: [URL] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(children, id: \.self) { child in
                FileRow(url: child, open: open)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { load() }
        .id(url)
        .onChange(of: url) { load() }
    }

    private func load() {
        children = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? [])
            .filter { $0.lastPathComponent != ".git" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

struct FileRow: View {
    let url: URL
    let open: (URL) -> Void
    @State private var expanded = false
    private var isDirectory: Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    var body: some View {
        if isDirectory {
            DisclosureGroup(isExpanded: $expanded) {
                if expanded { FolderContents(url: url, open: open).padding(.leading, 8) }
            } label: {
                Label(url.lastPathComponent, systemImage: "folder")
                    .onDrag { NSItemProvider(object: url as NSURL) }
            }
        } else {
            Label(url.lastPathComponent, systemImage: "doc")
                .fileDrag(url) { open(url) }
        }
    }
}

struct EmbeddedTerminal: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let tmux: String
    let session: String
    let onError: (String) -> Void
    let onSelectionStarted: () -> Void
    let onSelection: (LivePaneSelection?) -> Void

    func makeNSView(context: Context) -> GridTerminal {
        let view = GridTerminal(frame: .zero)
        view.connect(tmux: tmux, session: session, onError: onError,
                     onSelectionStarted: onSelectionStarted, onSelection: onSelection)
        view.setLightAppearance(colorScheme == .light)
        return view
    }

    func updateNSView(_ view: GridTerminal, context: Context) {
        view.setLightAppearance(colorScheme == .light)
    }

    static func dismantleNSView(_ view: GridTerminal, coordinator: ()) {
        view.disconnect()
    }
}

final class GridTerminal: TerminalView, TerminalViewDelegate, LocalProcessDelegate {
    private var client: LocalProcess?
    private let dropQueue = DispatchQueue(label: "local.muxboard.file-drops", qos: .userInitiated)
    private var tmuxPath = ""
    private var sessionName = ""
    private var onDropError: ((String) -> Void)?
    private var onSelectionStarted: (() -> Void)?
    private var onSelection: ((LivePaneSelection?) -> Void)?
    private var selectionRevision = 0
    private var mouseMonitor: Any?
    private var wheelMonitor: Any?
    private var lightAppearance: Bool?
    /// Se llama en el hilo principal cuando termina el cliente de tmux (por ejemplo, con `exit`).
    var onExit: (() -> Void)?
    var isRunning: Bool { client?.running == true }

    func setLightAppearance(_ light: Bool) {
        guard lightAppearance != light else { return }
        lightAppearance = light
        TerminalTheme.setLight(light, on: self)
    }

    func connect(tmux: String, session: String, onError: @escaping (String) -> Void,
                 onSelectionStarted: @escaping () -> Void,
                 onSelection: @escaping (LivePaneSelection?) -> Void,
                 attach: [String]? = nil, selectsAgents: Bool = true) {
        tmuxPath = tmux
        sessionName = session
        onDropError = onError
        self.onSelectionStarted = onSelectionStarted
        self.onSelection = onSelection
        if selectsAgents {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, GridClickRouting.targetsTerminal(event, terminal: self) else { return event }
                self.selectAgent(at: event.locationInWindow)
                return event
            }
        }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, GridClickRouting.targetsTerminal(event, terminal: self) else { return event }
            return self.sendWheelToTmux(event) ? nil : event
        }
        registerForDraggedTypes([.fileURL])
        TerminalTheme.apply(to: self)
        terminalDelegate = self
        let process = LocalProcess(delegate: self)
        client = process
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "TMUX")
        env["TERM"] = "xterm-256color"
        env["LC_ALL"] = "en_US.UTF-8"
        process.startProcess(executable: tmux, args: attach ?? ["-u", "attach-session", "-t", "=\(session):"],
                             environment: env.map { "\($0.key)=\($0.value)" })
        guard selectsAgents else { return }
        let router = TmuxDropRouter(tmux: [tmux])
        dropQueue.async { try? router.enableIdleIndicator(session: session) }
    }

    func disconnect() {
        selectionRevision += 1
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        wheelMonitor = nil
        onSelectionStarted = nil
        onSelection = nil
        if let client, client.running { client.terminate() }
        client = nil
    }

    private func cell(at point: NSPoint) -> (Int, Int)? {
        guard terminal.cols > 0, terminal.rows > 0 else { return nil }
        let scrollerWidth = subviews.compactMap { $0 as? NSScroller }.first?.frame.width ?? 0
        let ideal = getOptimalFrameSize()
        let cellWidth = (ideal.width - scrollerWidth) / CGFloat(terminal.cols)
        let cellHeight = ideal.height / CGFloat(terminal.rows)
        guard cellWidth > 0, cellHeight > 0, point.x >= 0, point.y >= 0,
              point.x < cellWidth * CGFloat(terminal.cols), point.y <= bounds.height else { return nil }
        let column = Int(point.x / cellWidth)
        let row = Int((bounds.height - point.y) / cellHeight)
        return row >= 0 && row < terminal.rows ? (column, row) : nil
    }

    private func selectAgent(at location: NSPoint) {
        selectionRevision += 1
        let revision = selectionRevision
        if let client, client.running, (!canScroll || scrollPosition >= 1),
           let (column, row) = cell(at: convert(location, from: nil)) {
            onSelectionStarted?()
            let pid = client.shellPid
            let cols = terminal.cols
            let rows = terminal.rows
            let router = TmuxDropRouter(tmux: [tmuxPath])
            let session = sessionName
            dropQueue.async { [weak self] in
                let selection = try? router.inspect(clientPID: pid, session: session, column: column,
                                                    row: row, cols: cols, rows: rows)
                DispatchQueue.main.async {
                    guard let self, self.selectionRevision == revision, self.client?.shellPid == pid else { return }
                    self.onSelection?(selection)
                }
            }
        } else {
            onSelection?(nil)
        }
    }

    private var wheel = WheelAccumulator()

    /// SwiftTerm usaría la rueda para su historial local, que está vacío porque tmux dibuja todo.
    /// Si tmux pide eventos de mouse, se los mandamos en la celda bajo el cursor para que haga scroll
    /// en ese panel; si no, se queda el comportamiento normal.
    /// Devuelve true si la rueda se mandó a tmux (y el evento ya no debe seguir).
    private func sendWheelToTmux(_ event: NSEvent) -> Bool {
        guard client?.running == true, allowMouseReporting, terminal.mouseMode != .off,
              !canScroll || scrollPosition >= 1,
              let (column, row) = cell(at: convert(event.locationInWindow, from: nil)) else { return false }
        if event.phase == .began { wheel.reset() }
        let steps = wheel.steps(deltaY: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
        guard steps.count > 0 else { return true }
        let flags = terminal.encodeButton(button: steps.button, release: false,
                                          shift: event.modifierFlags.contains(.shift),
                                          meta: event.modifierFlags.contains(.option),
                                          control: event.modifierFlags.contains(.control))
        for _ in 0..<steps.count { terminal.sendEvent(buttonFlags: flags, x: column, y: row) }
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard client?.running == true,
              sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return [] }
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let client, client.running, terminal.cols > 0, terminal.rows > 0,
              let paths = sender.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !paths.isEmpty else { return false }
        guard !canScroll || scrollPosition >= 1 else {
            onDropError?("Vuelve al final de la terminal antes de soltar un archivo.")
            return false
        }
        guard let (column, row) = cell(at: convert(sender.draggingLocation, from: nil)) else { return false }
        let pid = client.shellPid
        let cols = terminal.cols
        let rows = terminal.rows
        let router = TmuxDropRouter(tmux: [tmuxPath])
        let session = sessionName
        dropQueue.async { [weak self] in
            do {
                try router.paste(paths, clientPID: pid, session: session, column: column, row: row, cols: cols, rows: rows)
                DispatchQueue.main.async {
                    if let self, self.window?.isKeyWindow == true { self.window?.makeFirstResponder(self) }
                }
            } catch {
                DispatchQueue.main.async { self?.onDropError?(error.localizedDescription) }
            }
        }
        return true
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { client?.send(data: TerminalReplies.filter(data)) }
    func dataReceived(slice: ArraySlice<UInt8>) { feed(byteArray: slice) }
    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        DispatchQueue.main.async { [weak self] in self?.onExit?() }
    }
    func getWindowSize() -> winsize {
        winsize(ws_row: UInt16(clamping: terminal.rows), ws_col: UInt16(clamping: terminal.cols),
                ws_xpixel: UInt16(clamping: Int(frame.width)), ws_ypixel: UInt16(clamping: Int(frame.height)))
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard let client, client.running else { return }
        var size = getWindowSize()
        _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: client.childfd, windowSize: &size)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension View {
    /// Fila de archivo: un clic la abre y se puede arrastrar a la terminal (pega la ruta sin Enter)
    /// o a otra app. Usa una vista AppKit porque un botón de SwiftUI se traga el arrastre.
    func fileDrag(_ url: URL, open: @escaping () -> Void) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay {
                ProjectDragSource(url: url, select: open, remove: {}, menu: [
                    ("Abrir", open),
                    ("Mostrar en Finder", { NSWorkspace.shared.activateFileViewerSelecting([url]) }),
                    ("Copiar ruta", {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.path, forType: .string)
                    }),
                ])
            }
    }
}
