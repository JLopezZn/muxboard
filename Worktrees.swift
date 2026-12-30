import Foundation

/// Un checkout de un repositorio: el principal o un worktree adicional.
struct Worktree: Equatable, Identifiable, Hashable {
    let path: String
    /// Rama sin `refs/heads/`; nil si está en HEAD separado.
    let branch: String?
    let isMain: Bool
    var id: String { path }
    var label: String { branch ?? "HEAD separado" }
}

/// Un repositorio con todos sus worktrees (el primero siempre es el principal).
struct RepoInfo: Equatable, Identifiable, Hashable {
    let path: String
    let worktrees: [Worktree]
    var id: String { path }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    var main: Worktree? { worktrees.first }
    var extra: [Worktree] { Array(worktrees.dropFirst()) }
}

/// Una tarea de varios repos: una carpeta con un worktree de cada repo, todos en la misma rama.
struct WorktreeTask: Equatable, Identifiable, Hashable {
    let path: String
    /// Worktrees dentro de la carpeta de la tarea (uno por repo).
    let members: [String]
    var id: String { path }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

/// Cómo va una rama contra la rama remota que sigue (como el ↓↑ de VS Code).
struct SyncState: Equatable, Hashable {
    /// Por ejemplo `origin/develop`.
    let upstream: String
    /// Commits locales que no se han subido.
    let ahead: Int
    /// Commits del remoto que no se han bajado.
    let behind: Int
}

/// Lo que hay dentro de una carpeta de proyecto.
struct ProjectTree: Equatable {
    enum Kind: Equatable { case repo, multiRepo, plain }
    let kind: Kind
    let repos: [RepoInfo]
    let tasks: [WorktreeTask]
    static let empty = ProjectTree(kind: .plain, repos: [], tasks: [])
}

/// Worktrees de Git para cualquier proyecto: un repo o una carpeta con varios repos.
///
/// Todos los worktrees que crea la app van en `<proyecto>.worktrees`, junto al proyecto:
/// - proyecto que es un repo: `<proyecto>.worktrees/<rama>`
/// - carpeta con varios repos: `<proyecto>.worktrees/<rama>/<repo>` (una «tarea»)
/// Así la carpeta del proyecto queda limpia y un solo agente puede trabajar en varios repos.
enum Worktrees {
    enum Failure: LocalizedError, Equatable {
        case message(String)
        var errorDescription: String? {
            if case let .message(text) = self { return text }
            return nil
        }
    }

    static var gitPath = "/usr/bin/git"

    /// De qué rama sale una rama nueva.
    enum Base: Equatable, Hashable {
        /// La primera que exista de la lista (por ejemplo develop, luego main); si ninguna, la rama actual.
        case preferred([String])
        /// La rama en la que está cada repo ahora.
        case current
        /// Una rama concreta; debe existir en todos los repos elegidos.
        case named(String)
        static let standard = Base.preferred(["develop", "main", "master"])
    }

    @discardableResult
    static func git(_ folder: String, _ args: [String], timeout: TimeInterval? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitPath)
        process.arguments = ["-C", folder] + args
        process.environment = ProcessInfo.processInfo.environment.merging([
            "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "en_US.UTF-8"
        ]) { _, new in new }
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        var timedOut = false
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { timedOut = true; process.terminate() }
            }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if timedOut { throw Failure.message("git tardó demasiado y se canceló.") }
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: errorData, as: UTF8.self)
                .split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { String($0).replacingOccurrences(of: "fatal: ", with: "") } ?? "git falló"
            throw Failure.message(detail)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Ruta real (sin enlaces simbólicos), como la reporta git. `/var` → `/private/var`.
    static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else {
            // Aún no existe: resuelve la carpeta padre y vuelve a pegar el nombre.
            let url = URL(fileURLWithPath: path)
            let parent = url.deletingLastPathComponent().path
            guard parent != path, parent != "/" else { return path }
            return (real(parent) as NSString).appendingPathComponent(url.lastPathComponent)
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    /// true si la carpeta es la raíz de un repositorio principal (no un worktree adicional).
    static func isMainRepo(_ path: String) -> Bool {
        isDirectory((path as NSString).appendingPathComponent(".git"))
    }

    /// Carpeta donde la app guarda los worktrees del proyecto.
    static func root(of project: String) -> String {
        let url = URL(fileURLWithPath: real(project))
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".worktrees").path
    }

    /// Nombre de carpeta para una rama: `feat/login` → `feat-login`.
    static func slug(_ branch: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let mapped = branch.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
        let collapsed = mapped.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
    }

    /// Valida el nombre de rama como lo haría git.
    static func validate(branch: String, in repo: String) throws -> String {
        let name = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.message("Escribe el nombre de la rama.") }
        guard (try? git(repo, ["check-ref-format", "--branch", name])) != nil, !slug(name).isEmpty else {
            throw Failure.message("«\(name)» no es un nombre de rama válido.")
        }
        return name
    }

    // MARK: - Lectura

    /// `git worktree list --porcelain`, con el principal primero.
    static func list(_ repo: String) -> [Worktree] {
        guard let output = try? git(repo, ["worktree", "list", "--porcelain"]) else { return [] }
        var result: [Worktree] = []
        for block in output.components(separatedBy: "\n\n") {
            var path: String?, branch: String?, bare = false
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
                if line.hasPrefix("branch ") {
                    let ref = String(line.dropFirst("branch ".count))
                    branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
                }
                if line == "bare" { bare = true }
            }
            guard let path, !bare else { continue }
            result.append(Worktree(path: path, branch: branch, isMain: result.isEmpty))
        }
        return result
    }

    /// Repos de un proyecto: el propio proyecto, o sus subcarpetas directas que son repos.
    static func repos(in project: String) -> [String] {
        let project = real(project)
        if isMainRepo(project) { return [project] }
        let children = (try? FileManager.default.contentsOfDirectory(atPath: project)) ?? []
        return children.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .filter { !$0.hasPrefix(".") && !$0.hasSuffix(".worktrees") }
            .map { (project as NSString).appendingPathComponent($0) }
            .filter(isMainRepo)
    }

    /// Tareas de varios repos guardadas en `<proyecto>.worktrees`.
    static func tasks(of project: String) -> [WorktreeTask] {
        let root = root(of: project)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { name in
            let folder = (root as NSString).appendingPathComponent(name)
            guard !name.hasPrefix("."), isDirectory(folder) else { return nil }
            let members = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                .sorted()
                .map { (folder as NSString).appendingPathComponent($0) }
                .filter { FileManager.default.fileExists(atPath: ($0 as NSString).appendingPathComponent(".git")) && !isMainRepo($0) }
            return members.isEmpty ? nil : WorktreeTask(path: folder, members: members)
        }
    }

    static func tree(of project: String) -> ProjectTree {
        let project = real(project)
        let repos = repos(in: project)
        if repos.count == 1 && repos[0] == project {
            return ProjectTree(kind: .repo, repos: [RepoInfo(path: project, worktrees: list(project))], tasks: [])
        }
        guard !repos.isEmpty else { return .empty }
        return ProjectTree(kind: .multiRepo, repos: repos.map { RepoInfo(path: $0, worktrees: list($0)) },
                           tasks: tasks(of: project))
    }

    /// Commits por bajar y por subir contra la rama remota que sigue. nil si no sigue a ninguna.
    /// Solo mira lo que ya se trajo con fetch; no usa la red.
    static func sync(_ checkout: String) -> SyncState? {
        guard let upstream = try? git(checkout, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])
            .trimmingCharacters(in: .whitespacesAndNewlines), !upstream.isEmpty,
              let counts = try? git(checkout, ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"])
        else { return nil }
        let numbers = counts.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" }).compactMap { Int($0) }
        guard numbers.count == 2 else { return nil }
        return SyncState(upstream: upstream, ahead: numbers[0], behind: numbers[1])
    }

    /// Baja los commits del remoto solo si se puede avanzar sin merge (fast-forward).
    /// Nunca crea merges ni toca cambios sin commit que choquen: en esos casos se niega y explica por qué.
    static func pull(_ checkout: String) throws {
        let name = URL(fileURLWithPath: checkout).lastPathComponent
        guard sync(checkout) != nil else {
            throw Failure.message("La rama de «\(name)» no sigue a ninguna rama remota, así que no hay de dónde hacer pull.")
        }
        do {
            try git(checkout, ["fetch", "--quiet"], timeout: 60)
        } catch {
            throw Failure.message("No se pudo traer lo último del remoto para «\(name)»: \(error.localizedDescription)")
        }
        guard let state = sync(checkout) else { return }
        guard state.behind > 0 else { return }
        if state.ahead > 0 {
            throw Failure.message("En «\(name)» la rama local y \(state.upstream) se separaron (\(state.ahead) commit(s) tuyos sin subir y \(state.behind) nuevos en el remoto). Muxboard solo hace pull cuando no hace falta merge: resuélvelo con merge o rebase, a mano o con un agente.")
        }
        do {
            try git(checkout, ["merge", "--ff-only", "--quiet", "@{upstream}"], timeout: 120)
        } catch {
            throw Failure.message("No se pudo hacer pull en «\(name)»: \(error.localizedDescription) Probablemente hay cambios sin commit en archivos que el pull modificaría; haz commit o guárdalos (stash) y vuelve a intentarlo.")
        }
    }

    /// Archivos con cambios sin commit (incluye los nuevos sin seguimiento).
    static func pendingChanges(_ worktree: String) -> Int {
        guard let output = try? git(worktree, ["status", "--porcelain=v1", "--untracked-files=normal"]) else { return 0 }
        return output.split(separator: "\n").count
    }

    private static func refExists(_ ref: String, in repo: String) -> Bool {
        (try? git(repo, ["show-ref", "--verify", "--quiet", ref])) != nil
    }

    private static func branchExists(_ branch: String, in repo: String) -> Bool {
        refExists("refs/heads/\(branch)", in: repo)
    }

    private static func hasOrigin(_ repo: String) -> Bool {
        ((try? git(repo, ["remote"])) ?? "").split(separator: "\n").contains("origin")
    }

    /// Trae lo último de `origin` en cada repo. Devuelve un aviso por cada repo que no se pudo
    /// actualizar (sin red, sin permisos…); en ese caso se usa la copia local.
    static func fetch(_ repos: [String]) -> [String] {
        repos.compactMap { repo in
            guard hasOrigin(repo) else { return nil }
            do {
                try git(repo, ["fetch", "--quiet", "origin"], timeout: 60)
                return nil
            } catch {
                return "\(URL(fileURLWithPath: repo).lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    /// Ramas locales y de origin (sin el prefijo `origin/`) de un repo.
    static func branches(of repo: String) -> Set<String> {
        let output = (try? git(repo, ["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin"])) ?? ""
        return Set(output.split(separator: "\n").compactMap { line in
            let ref = String(line)
            if ref.hasPrefix("refs/heads/") { return String(ref.dropFirst("refs/heads/".count)) }
            if ref.hasPrefix("refs/remotes/origin/"), ref != "refs/remotes/origin/HEAD" {
                return String(ref.dropFirst("refs/remotes/origin/".count))
            }
            return nil
        })
    }

    /// Punto de partida de una rama nueva: `origin/<rama>` si existe (lo más actualizado), si no la local.
    /// nil = la rama actual del repo (HEAD).
    static func startPoint(repo: String, base: Base) throws -> String? {
        func resolve(_ name: String) -> String? {
            if refExists("refs/remotes/origin/\(name)", in: repo) { return "origin/\(name)" }
            if branchExists(name, in: repo) { return name }
            return nil
        }
        switch base {
        case .current: return nil
        case let .preferred(names): return names.lazy.compactMap(resolve).first
        case let .named(name):
            guard let ref = resolve(name) else {
                throw Failure.message("La rama «\(name)» no existe en «\(URL(fileURLWithPath: repo).lastPathComponent)».")
            }
            return ref
        }
    }

    /// Texto para la vista previa: de dónde saldría la rama en un repo, con las ramas ya conocidas.
    static func describeStart(branch: String, base: Base, known: Set<String>, current: String?) -> String {
        if !branch.isEmpty && known.contains(branch) { return "usa la rama «\(branch)» que ya existe" }
        switch base {
        case .current: return "desde \(current ?? "la rama actual") (rama actual)"
        case let .preferred(names):
            return names.first(where: known.contains).map { "desde \($0)" } ?? "desde \(current ?? "la rama actual") (rama actual)"
        case let .named(name):
            return known.contains(name) ? "desde \(name)" : "⚠︎ no tiene la rama «\(name)»"
        }
    }

    /// Carpetas donde se puede poner un agente dentro de un proyecto: el proyecto, sus tareas
    /// y todos sus worktrees (los de una tarea indican a cuál pertenecen). Para «Añadir agente».
    static func agentFolders(project: String, tree: ProjectTree?) -> [(path: String, label: String)] {
        var result: [(path: String, label: String)] = [(project, URL(fileURLWithPath: project).lastPathComponent)]
        guard let tree else { return result }
        let root = root(of: project) + "/"
        for task in tree.tasks {
            let repos = task.members.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
            result.append((task.path, "   Tarea \(task.name)  (\(repos))"))
        }
        for repo in tree.repos {
            for worktree in repo.extra {
                let task = worktree.path.hasPrefix(root)
                    ? worktree.path.dropFirst(root.count).split(separator: "/").first.map(String.init) : nil
                if tree.kind == .repo {
                    result.append((worktree.path, "   \(worktree.label)"))
                } else {
                    result.append((worktree.path, "   \(repo.name) · \(worktree.label)" + (task.map { "  (tarea \($0))" } ?? "")))
                }
            }
        }
        return result
    }

    // MARK: - Crear y borrar

    /// Crea un worktree en `folder`. Usa la rama si ya existe (local o en origin); si no,
    /// la crea desde `base`, sin seguimiento para que `git pull` no traiga develop por accidente.
    /// Devuelve true si creó la rama (para poder deshacerlo).
    @discardableResult
    private static func add(repo: String, branch: String, folder: String, base: Base) throws -> Bool {
        guard !FileManager.default.fileExists(atPath: folder) else {
            throw Failure.message("Ya existe la carpeta \(folder).")
        }
        if branchExists(branch, in: repo) {
            try git(repo, ["worktree", "add", folder, branch])
            return false
        }
        if refExists("refs/remotes/origin/\(branch)", in: repo) {
            try git(repo, ["worktree", "add", "--track", "-b", branch, folder, "origin/\(branch)"])
            return true
        }
        let start = try startPoint(repo: repo, base: base)
        try git(repo, ["worktree", "add", "--no-track", "-b", branch, folder] + (start.map { [$0] } ?? []))
        return true
    }

    /// Worktree nuevo para un proyecto que es un repo: `<proyecto>.worktrees/<rama>`.
    static func create(repo: String, branch: String, base: Base = .current) throws -> String {
        let repo = real(repo)
        let name = try validate(branch: branch, in: repo)
        if !branchExists(name, in: repo) && !refExists("refs/remotes/origin/\(name)", in: repo) {
            _ = try startPoint(repo: repo, base: base)
        }
        let root = root(of: repo)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let folder = (root as NSString).appendingPathComponent(slug(name))
        do {
            try add(repo: repo, branch: name, folder: folder, base: base)
        } catch {
            removeIfEmpty(root)
            throw error
        }
        return folder
    }

    /// Tarea de varios repos: `<proyecto>.worktrees/<rama>/<repo>` para cada repo elegido,
    /// todos en la misma rama. Si alguno falla, deshace lo que ya había creado.
    static func createTask(project: String, branch: String, repos: [String], base: Base = .current) throws -> String {
        guard !repos.isEmpty else { throw Failure.message("Elige al menos un repositorio.") }
        let repos = repos.map(real)
        let name = try validate(branch: branch, in: repos[0])
        // Comprueba la rama base en todos los repos antes de crear nada.
        if case let .named(baseName) = base {
            let missing = repos.filter {
                !branchExists(name, in: $0) && !refExists("refs/remotes/origin/\(name)", in: $0)
                    && (try? startPoint(repo: $0, base: base)) == nil
            }.map { URL(fileURLWithPath: $0).lastPathComponent }
            if !missing.isEmpty {
                throw Failure.message("La rama «\(baseName)» no existe en: \(missing.joined(separator: ", ")). No se creó nada.")
            }
        }
        let folder = (root(of: project) as NSString).appendingPathComponent(slug(name))
        guard !FileManager.default.fileExists(atPath: folder) else {
            throw Failure.message("Ya hay una tarea «\(slug(name))».")
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var created: [(repo: String, folder: String, newBranch: Bool)] = []
        do {
            for repo in repos {
                let target = (folder as NSString).appendingPathComponent(URL(fileURLWithPath: repo).lastPathComponent)
                let newBranch = try add(repo: repo, branch: name, folder: target, base: base)
                created.append((repo, target, newBranch))
            }
        } catch {
            for item in created.reversed() {
                _ = try? git(item.repo, ["worktree", "remove", item.folder])
                // Recién creada en esta misma operación y sin commits propios: se puede quitar sin perder nada.
                if item.newBranch { _ = try? git(item.repo, ["branch", "-D", name]) }
            }
            removeIfEmpty(folder)
            removeIfEmpty(root(of: project))
            let repoName = URL(fileURLWithPath: repos[created.count]).lastPathComponent
            throw Failure.message("No se pudo crear la tarea en «\(repoName)»: \(error.localizedDescription) No se dejó nada a medias.")
        }
        return folder
    }

    /// Repo principal al que pertenece un worktree.
    static func owningRepo(of worktree: String) throws -> String {
        let common = try git(worktree, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
            .trimmingCharacters(in: .newlines)
        return real(URL(fileURLWithPath: common).deletingLastPathComponent().path)
    }

    /// Borra un worktree adicional. Se niega si es el principal o tiene cambios sin commit.
    /// La rama se conserva.
    static func remove(worktree: String) throws {
        let worktree = real(worktree)
        let repo = try owningRepo(of: worktree)
        guard real(repo) != real(worktree) else {
            throw Failure.message("El checkout principal del repositorio no se puede borrar.")
        }
        let pending = pendingChanges(worktree)
        guard pending == 0 else {
            throw Failure.message("«\(URL(fileURLWithPath: worktree).lastPathComponent)» tiene \(pending) archivo(s) con cambios sin commit. Haz commit o descártalos antes de borrarlo.")
        }
        try git(repo, ["worktree", "remove", worktree])
        // Limpia carpetas vacías: <proyecto>.worktrees y, si era el último repo de una tarea, la tarea.
        let parent = URL(fileURLWithPath: worktree).deletingLastPathComponent()
        if parent.path.hasSuffix(".worktrees") {
            removeIfEmpty(parent.path)
        } else if parent.deletingLastPathComponent().path.hasSuffix(".worktrees") {
            removeIfEmpty(parent.path)
            removeIfEmpty(parent.deletingLastPathComponent().path)
        }
    }

    /// Borra todos los worktrees de una tarea, solo si ninguno tiene cambios sin commit.
    static func removeTask(_ task: WorktreeTask) throws {
        let dirty = task.members.filter { pendingChanges($0) > 0 }.map { URL(fileURLWithPath: $0).lastPathComponent }
        guard dirty.isEmpty else {
            throw Failure.message("La tarea «\(task.name)» tiene cambios sin commit en: \(dirty.joined(separator: ", ")). No se borró nada.")
        }
        for member in task.members {
            let repo = try owningRepo(of: member)
            try git(repo, ["worktree", "remove", member])
        }
        removeIfEmpty(task.path)
        removeIfEmpty(URL(fileURLWithPath: task.path).deletingLastPathComponent().path)
    }

    /// Borra una carpeta solo si está vacía (ignora .DS_Store).
    private static func removeIfEmpty(_ folder: String) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: folder) else { return }
        guard items.allSatisfy({ $0 == ".DS_Store" }) else { return }
        try? fm.removeItem(atPath: folder)
    }
}
