import AppKit
import SwiftUI

/// Pedido para la hoja de «Nuevo worktree» o «Nueva tarea».
struct WorktreeSheetRequest: Identifiable {
    let id = UUID()
    let project: String
    /// Repos que se pueden elegir. Con uno solo y `taskMode == false` es un worktree simple.
    let repos: [RepoInfo]
    /// true: tarea de varios repos (se eligen con casillas).
    let taskMode: Bool
    /// Proyecto que es una carpeta con varios repos (los worktrees van en tareas).
    let multiRepo: Bool
}

/// Confirmación antes de borrar un worktree o una tarea.
struct WorktreeRemoval: Identifiable {
    enum Target { case worktree(String), task(WorktreeTask) }
    let id = UUID()
    let title: String
    let message: String
    let target: Target
}

extension WorkspaceModel {
    /// Todas las carpetas de worktrees y tareas visibles (para elegir carpeta de un agente).
    var worktreeFolders: [String] {
        trees.values.flatMap { tree in
            tree.repos.flatMap { $0.extra.map(\.path) } + tree.tasks.map(\.path)
        }.sorted()
    }

    func toggleExpanded(_ folder: String, tmux: String?) {
        if expandedProjects.contains(folder) {
            expandedProjects.remove(folder)
        } else {
            expandedProjects.insert(folder)
        }
        UserDefaults.standard.set(Array(expandedProjects).sorted(), forKey: "expandedProjects")
        refreshTrees(tmux: tmux, force: true)
    }

    func setRepoExpanded(_ repo: String, _ expanded: Bool) {
        if expanded { expandedRepos.insert(repo) } else { expandedRepos.remove(repo) }
        UserDefaults.standard.set(Array(expandedRepos).sorted(), forKey: "expandedRepos")
    }

    func hasAgent(in path: String) -> Bool {
        let path = Worktrees.real(path)
        return agentPaths.contains { $0 == path || $0.hasPrefix(path + "/") }
    }

    /// Lee los worktrees de los proyectos desplegados en segundo plano.
    func refreshTrees(tmux: String?, force: Bool = false) {
        let folders = self.folders.filter { expandedProjects.contains($0) }
        guard !folders.isEmpty, force || !treeRefreshing else { return }
        treeRefreshing = true
        Task.detached(priority: .utility) {
            var trees: [String: ProjectTree] = [:]
            var pending: [String: Int] = [:]
            var syncs: [String: SyncState] = [:]
            var cleared: Set<String> = []
            for folder in folders {
                let tree = Worktrees.tree(of: folder)
                trees[folder] = tree
                for repo in tree.repos {
                    for worktree in repo.worktrees {
                        if !worktree.isMain { pending[worktree.path] = Worktrees.pendingChanges(worktree.path) }
                        if let state = Worktrees.sync(worktree.path) { syncs[worktree.path] = state } else { cleared.insert(worktree.path) }
                    }
                }
                for task in tree.tasks {
                    pending[task.path] = task.members.map(Worktrees.pendingChanges).reduce(0, +)
                    let states = task.members.compactMap { syncs[$0] }
                    if states.isEmpty {
                        cleared.insert(task.path)
                    } else {
                        let upstreams = Set(states.map(\.upstream))
                        syncs[task.path] = SyncState(upstream: upstreams.count == 1 ? upstreams.first! : "sus ramas remotas",
                                                     ahead: states.map(\.ahead).reduce(0, +),
                                                     behind: states.map(\.behind).reduce(0, +))
                    }
                }
            }
            let panes = tmux.flatMap { try? WorkspaceFiles.run($0, ["list-panes", "-a", "-F", "#{pane_current_path}"]) } ?? ""
            let agents = panes.split(separator: "\n").map { Worktrees.real(String($0)) }
            let foundTrees = trees, foundPending = pending, foundSyncs = syncs, foundCleared = cleared
            await MainActor.run {
                for (folder, tree) in foundTrees { self.trees[folder] = tree }
                self.pendingByPath.merge(foundPending) { _, new in new }
                self.syncByPath.merge(foundSyncs) { _, new in new }
                for path in foundCleared { self.syncByPath[path] = nil }
                if Date().timeIntervalSince(self.lastRemoteFetch) > 180 { self.fetchRemotes(tmux: tmux) }
                self.agentPaths = agents
                self.treeRefreshing = false
            }
        }
    }

    /// Trae lo último de origin en todos los repos visibles (como el auto-fetch de VS Code),
    /// para que ↓N muestre lo que hay por bajar. Corre como mucho cada 3 minutos o a pedido.
    func fetchRemotes(tmux: String?, force: Bool = false) {
        guard !remoteFetching, force || Date().timeIntervalSince(lastRemoteFetch) > 180 else { return }
        let repos = Array(Set(folders.filter { expandedProjects.contains($0) }
            .flatMap { trees[$0]?.repos.map(\.path) ?? [] }))
        guard !repos.isEmpty else { return }
        remoteFetching = true
        lastRemoteFetch = Date()
        Task.detached(priority: .utility) {
            _ = Worktrees.fetch(repos)
            await MainActor.run {
                self.remoteFetching = false
                self.refreshTrees(tmux: tmux, force: true)
            }
        }
    }

    /// Checkouts a los que se les hace pull: el propio, o los repos de una tarea que tengan algo por bajar.
    private func pullTargets(_ path: String) -> [String] {
        for tree in trees.values {
            if let task = tree.tasks.first(where: { $0.path == path }) {
                let behind = task.members.filter { (syncByPath[$0]?.behind ?? 0) > 0 }
                return behind.isEmpty ? task.members.filter { syncByPath[$0] != nil } : behind
            }
        }
        return [path]
    }

    /// La ruedita: si hay algo por bajar hace pull; si no, busca cambios en origin para esa carpeta.
    func sync(_ path: String, tmux: String?) {
        if (syncByPath[path]?.behind ?? 0) > 0 {
            pull(path, tmux: tmux)
            return
        }
        guard !pulling.contains(path) else { return }
        let targets = pullTargets(path)
        pulling.insert(path)
        Task.detached(priority: .userInitiated) {
            let problems = targets.flatMap { target -> [String] in
                guard let repo = try? Worktrees.owningRepo(of: target) else { return [] }
                return Worktrees.fetch([repo])
            }
            await MainActor.run {
                self.pulling.remove(path)
                if !problems.isEmpty {
                    self.error = "No se pudo buscar cambios en origin:\n" + problems.joined(separator: "\n")
                }
                self.refreshTrees(tmux: tmux, force: true)
            }
        }
    }

    /// Pull seguro (solo fast-forward). Pide confirmación si hay un agente trabajando en esa carpeta.
    func pull(_ path: String, tmux: String?, confirmed: Bool = false) {
        pullConfirmation = nil
        guard !pulling.contains(path) else { return }
        if !confirmed && hasAgent(in: path) {
            pullConfirmation = path
            return
        }
        let targets = pullTargets(path)
        pulling.insert(path)
        Task.detached(priority: .userInitiated) {
            var problems: [String] = []
            for target in targets {
                do { try Worktrees.pull(target) } catch { problems.append(error.localizedDescription) }
            }
            let message = problems.isEmpty ? nil : problems.joined(separator: "\n\n")
            await MainActor.run {
                self.pulling.remove(path)
                if let message { self.error = message }
                self.refreshTrees(tmux: tmux, force: true)
                if self.selectedFolder == path { self.refreshChanges() }
            }
        }
    }

    func create(_ request: WorktreeSheetRequest, branch: String, repos: [String], base: Worktrees.Base,
                tmux: String?, finish: @escaping (String?) -> Void) {
        let project = request.project
        let single = !request.multiRepo
        Task.detached(priority: .userInitiated) {
            do {
                // Primero trae lo último de origin para que la rama salga de develop actualizado.
                let fetchProblems = Worktrees.fetch(repos)
                let path = single
                    ? try Worktrees.create(repo: repos[0], branch: branch, base: base)
                    : try Worktrees.createTask(project: project, branch: branch, repos: repos, base: base)
                await MainActor.run {
                    finish(nil)
                    self.refreshTrees(tmux: tmux, force: true)
                    self.selectFolder(path)
                    if !fetchProblems.isEmpty {
                        self.worktreeNotice = "No se pudo actualizar desde origin, así que la rama salió de la copia local:\n"
                            + fetchProblems.joined(separator: "\n")
                    }
                }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { finish(message) }
            }
        }
    }

    func askRemoval(worktree: Worktree, task: String? = nil) {
        if let task {
            let repo = URL(fileURLWithPath: worktree.path).lastPathComponent
            worktreeRemoval = WorktreeRemoval(
                title: "¿Borrar «\(repo)» de la tarea «\(task)»?",
                message: "Se borrará solo el worktree de \(repo) (\(worktree.path)); el resto de la tarea se conserva. La rama «\(worktree.label)» y sus commits se conservan. Si tiene cambios sin commit, no se borrará.",
                target: .worktree(worktree.path))
            return
        }
        worktreeRemoval = WorktreeRemoval(
            title: "¿Borrar el worktree «\(worktree.label)»?",
            message: "Se borrará la carpeta \(worktree.path). La rama «\(worktree.label)» y sus commits se conservan. Si tiene cambios sin commit, no se borrará.",
            target: .worktree(worktree.path))
    }

    func askRemoval(task: WorktreeTask) {
        let repos = task.members.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
        worktreeRemoval = WorktreeRemoval(
            title: "¿Borrar la tarea «\(task.name)»?",
            message: "Se borrarán sus worktrees (\(repos)) y la carpeta \(task.path). Las ramas y sus commits se conservan. Si algún repo tiene cambios sin commit, no se borrará nada.",
            target: .task(task))
    }

    func confirm(_ removal: WorktreeRemoval, tmux: String?) {
        worktreeRemoval = nil
        let busy: [String]
        switch removal.target {
        case .worktree(let path): busy = hasAgent(in: path) ? [path] : []
        case .task(let task): busy = hasAgent(in: task.path) ? [task.path] : []
        }
        guard busy.isEmpty else {
            error = "Hay un agente trabajando en esa carpeta. Ciérralo (Borrar agente) antes de borrar el worktree."
            return
        }
        Task.detached(priority: .userInitiated) {
            do {
                switch removal.target {
                case .worktree(let path): try Worktrees.remove(worktree: path)
                case .task(let task): try Worktrees.removeTask(task)
                }
                await MainActor.run { self.refreshTrees(tmux: tmux, force: true) }
            } catch {
                let message = error.localizedDescription
                await MainActor.run {
                    self.error = message
                    self.refreshTrees(tmux: tmux, force: true)
                }
            }
        }
    }

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

/// Worktrees y tareas de un proyecto, desplegados bajo su fila en la lista de proyectos.
struct ProjectWorktrees: View {
    @ObservedObject var model: WorkspaceModel
    let folder: String
    let tmux: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let tree = model.trees[folder] {
                switch tree.kind {
                case .repo:
                    let repo = tree.repos[0]
                    if let main = repo.main {
                        HStack {
                            caption("Rama principal: \(main.label)")
                            Spacer()
                            status(main.path)
                        }
                    }
                    ForEach(repo.extra) { worktree in worktreeRow(worktree, indent: 0) }
                    actionRow("Nuevo worktree…", systemImage: "plus") {
                        model.worktreeSheet = WorktreeSheetRequest(project: folder, repos: [repo], taskMode: false, multiRepo: false)
                    }
                case .multiRepo:
                    section("TAREAS")
                    if tree.tasks.isEmpty {
                        caption("Sin tareas. Una tarea crea la misma rama en los repos que elijas.")
                    }
                    ForEach(tree.tasks) { task in taskRow(task) }
                    actionRow("Nueva tarea…", systemImage: "plus") {
                        model.worktreeSheet = WorktreeSheetRequest(project: folder, repos: tree.repos, taskMode: true, multiRepo: true)
                    }
                    section("REPOS")
                    ForEach(tree.repos) { repo in repoRow(repo, tree: tree) }
                case .plain:
                    caption("Esta carpeta no tiene repositorios Git.")
                }
            } else {
                caption("Buscando repositorios…")
            }
        }
        .padding(.leading, 18)
        .padding(.bottom, 4)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.caption2.bold()).foregroundStyle(.secondary).padding(.top, 6).padding(.bottom, 1)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 2)
    }

    private func actionRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage).font(.caption)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .padding(.vertical, 3)
    }

    private func status(_ path: String) -> some View {
        HStack(spacing: 4) {
            if let state = model.syncByPath[path] {
                SyncButton(state: state,
                           spinning: model.pulling.contains(path) || model.remoteFetching,
                           action: { model.sync(path, tmux: tmux) })
            }
            if let pending = model.pendingByPath[path], pending > 0 {
                Text("● \(pending)").font(.caption2.monospacedDigit()).foregroundStyle(.orange)
                    .help("\(pending) archivo(s) con cambios sin commit")
            }
            if model.hasAgent(in: path) {
                Image(systemName: "terminal.fill").font(.caption2).foregroundStyle(.green)
                    .help("Hay un agente trabajando aquí")
            }
        }
    }

    /// Fila que se selecciona con un clic y se arrastra a un cuadro del grid.
    private func draggableRow(path: String, title: String, subtitle: String?, systemImage: String,
                              menu: [(title: String, action: () -> Void)],
                              delete: (help: String, action: () -> Void)? = nil,
                              onSelect: (() -> Void)? = nil) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage).font(.caption).foregroundStyle(.secondary).frame(width: 14)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.callout).lineLimit(1).truncationMode(.middle)
                if let subtitle {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                ProjectDragSource(url: URL(fileURLWithPath: path),
                                  select: onSelect ?? { model.selectFolder(path) },
                                  remove: {}, menu: menu)
            }
            status(path)
            if let delete {
                Button(action: delete.action) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(delete.help)
                .accessibilityLabel(delete.help)
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 3)
        .background(model.selectedFolder == path ? Color.accentColor.opacity(0.2) : .clear)
        .cornerRadius(4)
        .help("\(path)\nArrástralo a un cuadro del grid para asignarle un agente.")
    }

    private func commonMenu(_ path: String) -> [(title: String, action: () -> Void)] {
        var items: [(title: String, action: () -> Void)] = [
            ("Abrir en VS Code", { model.openInVSCode(path) }),
            ("Mostrar en Finder", { model.revealInFinder(path) })]
        if model.syncByPath[path] != nil {
            items.append(("Hacer pull", { model.pull(path, tmux: tmux) }))
        }
        items.append(("Buscar cambios en origin", { model.fetchRemotes(tmux: tmux, force: true) }))
        return items
    }

    private func worktreeRow(_ worktree: Worktree, indent: CGFloat, task: String? = nil) -> some View {
        draggableRow(path: worktree.path, title: worktree.label,
                     subtitle: task.map { "tarea \($0)" } ?? URL(fileURLWithPath: worktree.path).lastPathComponent,
                     systemImage: task == nil ? "arrow.triangle.branch" : "square.stack.3d.up",
                     menu: commonMenu(worktree.path) + [("Borrar worktree…", { model.askRemoval(worktree: worktree, task: task) })],
                     delete: ("Borrar worktree «\(worktree.label)»", { model.askRemoval(worktree: worktree, task: task) }))
            .padding(.leading, indent)
    }

    private func taskRow(_ task: WorktreeTask) -> some View {
        draggableRow(path: task.path, title: task.name,
                     subtitle: task.members.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: " · "),
                     systemImage: "square.stack.3d.up",
                     menu: commonMenu(task.path) + [("Borrar tarea…", { model.askRemoval(task: task) })],
                     delete: ("Borrar tarea «\(task.name)»", { model.askRemoval(task: task) }))
    }

    /// Un repo del workspace. Un clic lo selecciona y despliega todos sus worktrees,
    /// incluidos los que forman parte de una tarea (con la tarea indicada).
    private func repoRow(_ repo: RepoInfo, tree: ProjectTree) -> some View {
        let root = Worktrees.root(of: folder) + "/"
        let expanded = model.expandedRepos.contains(repo.path)
        func task(of worktree: Worktree) -> String? {
            guard worktree.path.hasPrefix(root) else { return nil }
            return worktree.path.dropFirst(root.count).split(separator: "/").first.map(String.init)
        }
        let count = repo.extra.count
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                Button { model.setRepoExpanded(repo.path, !expanded) } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .frame(width: 10, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(expanded ? "Ocultar worktrees de \(repo.name)" : "Mostrar worktrees de \(repo.name)")
                .accessibilityLabel("Worktrees de \(repo.name)")
                draggableRow(path: repo.path, title: repo.name,
                             subtitle: (repo.main?.label ?? "") + (count > 0 ? " · \(count) worktree\(count == 1 ? "" : "s")" : ""),
                             systemImage: "folder",
                             menu: [("Nuevo worktree…", { newWorktree(repo) })] + commonMenu(repo.path),
                             onSelect: {
                                 model.selectFolder(repo.path)
                                 if !expanded { model.setRepoExpanded(repo.path, true) }
                             })
                Button { newWorktree(repo) } label: { Image(systemName: "plus").font(.caption) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Nuevo worktree de \(repo.name)")
                    .accessibilityLabel("Nuevo worktree de \(repo.name)")
            }
            if expanded {
                if repo.extra.isEmpty {
                    Text("Sin worktrees. Usa + para crear uno.")
                        .font(.caption).foregroundStyle(.secondary).padding(.leading, 30).padding(.vertical, 2)
                }
                ForEach(repo.extra) { worktree in worktreeRow(worktree, indent: 26, task: task(of: worktree)) }
            }
        }
    }

    private func newWorktree(_ repo: RepoInfo) {
        model.worktreeSheet = WorktreeSheetRequest(project: folder, repos: [repo], taskMode: false, multiRepo: true)
    }
}

/// Hoja para crear un worktree o una tarea de varios repos.
struct NewWorktreeSheet: View {
    let request: WorktreeSheetRequest
    let cancel: () -> Void
    let create: (_ branch: String, _ repos: [String], _ base: Worktrees.Base, _ finish: @escaping (String?) -> Void) -> Void

    enum BaseMode: Hashable { case standard, current, other }

    @State private var branch = ""
    @State private var selected: Set<String>
    @State private var problem: String?
    @State private var working = false
    @State private var baseMode = BaseMode.standard
    @State private var otherBase = ""
    /// Ramas locales y de origin de cada repo (para la vista previa; aún sin fetch).
    @State private var known: [String: Set<String>] = [:]

    init(request: WorktreeSheetRequest, cancel: @escaping () -> Void,
         create: @escaping (String, [String], Worktrees.Base, @escaping (String?) -> Void) -> Void) {
        self.request = request
        self.cancel = cancel
        self.create = create
        _selected = State(initialValue: request.taskMode ? [] : Set(request.repos.map(\.path)))
    }

    private var chosen: [String] { request.repos.map(\.path).filter(selected.contains) }

    private var base: Worktrees.Base {
        switch baseMode {
        case .standard: return .standard
        case .current: return .current
        case .other: return .named(otherBase.trimmingCharacters(in: .whitespaces))
        }
    }

    /// Ramas que existen en todos los repos elegidos, para sugerir en «Otra rama».
    private var commonBranches: [String] {
        let sets = chosen.compactMap { known[$0] }
        guard var common = sets.first else { return [] }
        for set in sets.dropFirst() { common.formIntersection(set) }
        return common.sorted()
    }

    private var startLines: [(repo: String, text: String)] {
        let name = branch.trimmingCharacters(in: .whitespaces)
        return request.repos.filter { selected.contains($0.path) }.map { repo in
            (repo.name, Worktrees.describeStart(branch: name, base: base, known: known[repo.path] ?? [],
                                                current: repo.main?.branch))
        }
    }

    private var baseProblem: Bool {
        baseMode == .other && (otherBase.trimmingCharacters(in: .whitespaces).isEmpty
                               || startLines.contains { $0.text.hasPrefix("⚠︎") })
    }

    private var destination: String {
        let name = Worktrees.slug(branch.trimmingCharacters(in: .whitespaces))
        let root = Worktrees.root(of: request.project)
        guard !name.isEmpty else { return root + "/…" }
        if !request.multiRepo { return root + "/" + name }
        let repos = chosen.map { URL(fileURLWithPath: $0).lastPathComponent }
        return root + "/" + name + "/" + (repos.count == 1 ? repos[0] : "{" + repos.joined(separator: ", ") + "}")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.taskMode ? "Nueva tarea" : "Nuevo worktree de «\(request.repos.first?.name ?? "")»")
                .font(.title3.bold())
            Text(request.taskMode
                 ? "Crea la misma rama en cada repo elegido, todos juntos en una carpeta. Un agente en esa carpeta trabaja en todos sin tocar main."
                 : "Crea una copia de trabajo en su propia rama. Si la rama ya existe, se usa; si no, se crea desde la rama base.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Rama, por ejemplo feat/login", text: $branch)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
            if request.taskMode {
                Text("Repositorios").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(request.repos) { repo in
                            Toggle(isOn: Binding(get: { selected.contains(repo.path) },
                                                 set: { if $0 { selected.insert(repo.path) } else { selected.remove(repo.path) } })) {
                                HStack {
                                    Text(repo.name)
                                    Text(repo.main?.label ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker("Crear desde:", selection: $baseMode) {
                    Text("develop (o main si no existe)").tag(BaseMode.standard)
                    Text("Rama actual de cada repo").tag(BaseMode.current)
                    Text("Otra rama…").tag(BaseMode.other)
                }
                .pickerStyle(.menu)
                if baseMode == .other {
                    HStack {
                        TextField("Rama base, por ejemplo release/2.0", text: $otherBase)
                            .textFieldStyle(.roundedBorder)
                        if !commonBranches.isEmpty {
                            Menu("Elegir") {
                                ForEach(commonBranches, id: \.self) { name in Button(name) { otherBase = name } }
                            }
                            .fixedSize()
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(startLines, id: \.repo) { line in
                        Text(chosen.count == 1 && !request.taskMode ? line.text : "\(line.repo): \(line.text)")
                            .foregroundStyle(line.text.hasPrefix("⚠︎") ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    }
                }
                .font(.caption)
                Text("Antes de crear se hace git fetch de origin y se usa origin/<rama> si existe.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Text("Se creará en: \(destination)")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancelar", action: cancel).keyboardShortcut(.cancelAction)
                Button(request.taskMode ? "Crear tarea" : "Crear worktree", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || branch.trimmingCharacters(in: .whitespaces).isEmpty || chosen.isEmpty || baseProblem)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            let repos = request.repos.map(\.path)
            let found = await Task.detached { Dictionary(uniqueKeysWithValues: repos.map { ($0, Worktrees.branches(of: $0)) }) }.value
            known = found
        }
    }

    private func submit() {
        guard !working, !branch.trimmingCharacters(in: .whitespaces).isEmpty, !chosen.isEmpty, !baseProblem else { return }
        working = true
        problem = nil
        create(branch, chosen, base) { error in
            working = false
            problem = error
        }
    }
}

/// La ruedita de sincronizar, como la de VS Code: ↓ por bajar, ↑ por subir; gira mientras trabaja.
struct SyncButton: View {
    let state: SyncState
    let spinning: Bool
    let action: () -> Void
    @State private var angle = 0.0

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(angle))
                if state.behind > 0 { Text("\(state.behind)↓") }
                if state.ahead > 0 { Text("\(state.ahead)↑") }
            }
            .font(.caption2.monospacedDigit())
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(state.behind > 0 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        .disabled(spinning)
        .help(help)
        .accessibilityLabel(state.behind > 0 ? "Hacer pull: \(state.behind) commits por bajar" : "Buscar cambios en origin")
        .onAppear { if spinning { spin() } }
        .onChange(of: spinning) { _, now in
            if now { spin() } else { withAnimation(.linear(duration: 0.2)) { angle = 0 } }
        }
    }

    private var help: String {
        var parts: [String] = []
        if state.behind > 0 { parts.append("\(state.behind) commit(s) por bajar") }
        if state.ahead > 0 { parts.append("\(state.ahead) sin subir") }
        let summary = parts.isEmpty ? "Al día con \(state.upstream)" : parts.joined(separator: " y ") + " respecto a \(state.upstream)"
        return summary + (state.behind > 0 ? ". Clic para hacer pull." : ". Clic para buscar cambios en origin.")
    }

    private func spin() {
        angle = 0
        withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { angle = 360 }
    }
}
