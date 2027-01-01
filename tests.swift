import Foundation
import AppKit
import SwiftUI

private final class ProjectDragProbe: ProjectDragView {
    var started = 0
    override func startProjectDrag(with event: NSEvent) { started += 1 }
}

private final class AgentControlsProbe: ObservableObject {
    let selected: LivePaneSelection
    let terminal = NSView()
    @Published var confirmation: LivePaneSelection?
    @Published var notice: String?
    var removed: LivePaneSelection?
    var removeError: Error?
    let router: TmuxDropRouter

    init(selected: LivePaneSelection, router: TmuxDropRouter) {
        self.selected = selected
        self.router = router
    }
}

private struct TestTerminalView: NSViewRepresentable {
    let terminal: NSView
    func makeNSView(context: Context) -> NSView { terminal }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct AgentControlsProbeView: View {
    @ObservedObject var probe: AgentControlsProbe
    var body: some View {
        VStack(spacing: 0) {
            LiveAgentControls(selected: probe.selected, confirmation: $probe.confirmation, disabled: false,
                              removing: false, notice: probe.notice,
                              requestRemoval: { probe.confirmation = probe.selected },
                              remove: { selection in
                do {
                    try probe.router.remove(selection)
                    probe.removed = selection
                } catch {
                    probe.removeError = error
                    probe.notice = error.localizedDescription
                }
            })
            TestTerminalView(terminal: probe.terminal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private final class FilePanelProbe: ObservableObject {
    @Published var collapsed = false
    let terminal = NSView()
    var connects = 0
    var disconnects = 0
}

private struct FilePanelTerminal: NSViewRepresentable {
    let probe: FilePanelProbe
    func makeCoordinator() -> FilePanelProbe { probe }
    func makeNSView(context: Context) -> NSView {
        probe.connects += 1
        return probe.terminal
    }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: FilePanelProbe) { coordinator.disconnects += 1 }
}

private struct FilePanelProbeView: View {
    @ObservedObject var probe: FilePanelProbe
    var body: some View {
        HSplitView {
            Color.clear.frame(minWidth: 200, idealWidth: 230, maxWidth: 340)
            WorkspaceFilePanel(collapsed: $probe.collapsed, title: "Proyecto", browsingChanges: false) {
                Text("Contenido").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            FilePanelTerminal(probe: probe).frame(minWidth: 330, idealWidth: 550)
        }
    }
}

private final class AppearanceProbe: ObservableObject {
    @Published var dark = true
    @Published var selection = "Demo"
    let terminal = FilePanelProbe()
    var terminalScheme: ColorScheme?
}

private struct AppearanceTerminal: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let probe: AppearanceProbe
    func makeCoordinator() -> AppearanceProbe { probe }
    func makeNSView(context: Context) -> NSView {
        probe.terminal.connects += 1
        return probe.terminal.terminal
    }
    func updateNSView(_ view: NSView, context: Context) { probe.terminalScheme = colorScheme }
    static func dismantleNSView(_ view: NSView, coordinator: AppearanceProbe) { coordinator.terminal.disconnects += 1 }
}

private struct AppearanceProbeView: View {
    @ObservedObject var probe: AppearanceProbe
    var body: some View {
        HStack {
            Picker("Grid", selection: $probe.selection) {
                Text("Selecciona un grid").tag("")
                Text("Demo").tag("Demo")
            }
            .labelsHidden()
            .frame(width: 170)
            Form {
                Section("Comando") {
                    ThemeAwareMenu(title: "Usar un agente…") {
                        Button("Copilot") {}
                    }
                }
            }
            .frame(width: 220)
            AppearanceTerminal(probe: probe)
        }
        .modifier(AppAppearance(dark: probe.dark))
        .tint(.blue)
    }
}

@main
struct Tests {
    static func shell(_ args: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        try! process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            print("FALLÓ: \(message)")
            exit(1)
        }
    }

    static func testAppearance() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 150),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let probe = AppearanceProbe()
        let host = NSHostingView(rootView: AppearanceProbeView(probe: probe))
        window.contentView = host
        func buttons(_ view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
        }
        func verify(_ expected: NSAppearance.Name) {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let controls = buttons(host)
            guard let button = controls.first(where: { $0.title == "Demo" }),
                  let agentMenu = controls.first(where: { $0.title == "Usar un agente…" }) else {
                check(false, "existen el selector de sesiones y el menú de agentes: \(controls.map(\.title))")
                return
            }
            for control in [button, agentMenu] {
                check(control.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected,
                      "la apariencia de \(control.title) corresponde al tema \(expected.rawValue): \(control.effectiveAppearance.name.rawValue)")
                let attributedTitle = (control.cell as? NSButtonCell)?.attributedTitle
                let titleColor = attributedTitle?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                var brightness: CGFloat?
                control.effectiveAppearance.performAsCurrentDrawingAppearance {
                    brightness = titleColor?.usingColorSpace(.sRGB)?.redComponent
                }
                check(brightness.map { expected == .aqua ? $0 < 0.5 : $0 > 0.5 } == true,
                      "el texto de \(control.title) tiene contraste en \(expected.rawValue): \(String(describing: brightness))")
            }
            check(button.title == "Demo" && probe.selection == "Demo" &&
                  probe.terminal.connects == 1 && probe.terminal.disconnects == 0 &&
                  probe.terminalScheme == (expected == .aqua ? .light : .dark),
                  "cambiar el tema conserva la sesión seleccionada y la terminal")
        }
        verify(.darkAqua)
        probe.dark = false
        verify(.aqua)
        probe.dark = true
        verify(.darkAqua)
        window.close()
    }

    static func testWorktrees() throws {
        // Repos de prueba en una carpeta temporal; nunca toca repos reales ni la config global de git.
        let base = URL(fileURLWithPath: Worktrees.real(FileManager.default.temporaryDirectory.path))
            .appendingPathComponent("muxboard-wt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        for (key, value) in ["GIT_AUTHOR_NAME": "Prueba", "GIT_AUTHOR_EMAIL": "prueba@example.com",
                             "GIT_COMMITTER_NAME": "Prueba", "GIT_COMMITTER_EMAIL": "prueba@example.com",
                             "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"] {
            setenv(key, value, 1)
        }
        func makeRepo(_ path: String) throws {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            try Worktrees.git(path, ["init", "-q", "-b", "main"])
            try "hola\n".write(toFile: (path as NSString).appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            try Worktrees.git(path, ["add", "."])
            try Worktrees.git(path, ["commit", "-q", "-m", "inicio"])
        }
        let fm = FileManager.default

        // Nombres de carpeta y validación de ramas
        check(Worktrees.slug("feat/login") == "feat-login" && Worktrees.slug("fix/ñandú  pagos") == "fix-ñandú-pagos"
              && Worktrees.slug("/x//y/") == "x-y", "convierte ramas en nombres de carpeta")

        // Proyecto que es un solo repo
        let single = base.appendingPathComponent("mi app").path
        try makeRepo(single)
        var tree = Worktrees.tree(of: single)
        check(tree.kind == .repo && tree.repos.count == 1 && tree.repos[0].worktrees.count == 1 &&
              tree.repos[0].main?.branch == "main" && tree.repos[0].main?.isMain == true,
              "detecta un proyecto que es un repo con su rama principal")
        check((try? Worktrees.create(repo: single, branch: "mala..rama")) == nil, "rechaza ramas inválidas")
        check((try? Worktrees.create(repo: single, branch: "  ")) == nil, "rechaza ramas vacías")
        let login = try Worktrees.create(repo: single, branch: "feat/login")
        check(login == base.appendingPathComponent("mi app.worktrees/feat-login").path && fm.fileExists(atPath: login + "/README.md"),
              "crea el worktree junto al proyecto, en <proyecto>.worktrees/<rama>")
        tree = Worktrees.tree(of: single)
        check(tree.repos[0].extra.map(\.branch) == ["feat/login"] && tree.repos[0].extra[0].path == login,
              "lista el worktree nuevo con su rama: \(tree.repos[0].worktrees) vs \(login)")
        check(!fm.fileExists(atPath: single + "/feat-login"), "no ensucia la carpeta del proyecto")
        check((try? Worktrees.create(repo: single, branch: "feat/login")) == nil, "no crea dos veces la misma carpeta")
        // Rama existente: se reutiliza
        try Worktrees.git(single, ["branch", "fix/viejo"])
        let old = try Worktrees.create(repo: single, branch: "fix/viejo")
        check(Worktrees.list(single).contains { $0.path == old && $0.branch == "fix/viejo" }, "reutiliza una rama que ya existe")

        // Borrar: se niega con cambios sin commit y conserva la rama
        try "trabajo\n".write(toFile: login + "/nuevo.txt", atomically: true, encoding: .utf8)
        check(Worktrees.pendingChanges(login) == 1, "cuenta archivos con cambios sin commit")
        check((try? Worktrees.remove(worktree: login)) == nil && fm.fileExists(atPath: login + "/nuevo.txt"),
              "no borra un worktree con cambios sin commit")
        check((try? Worktrees.remove(worktree: single)) == nil && fm.fileExists(atPath: single + "/README.md"),
              "nunca borra el checkout principal")
        try Worktrees.git(login, ["add", "."])
        try Worktrees.git(login, ["commit", "-q", "-m", "trabajo"])
        try Worktrees.remove(worktree: login)
        check(!fm.fileExists(atPath: login) && (try? Worktrees.git(single, ["rev-parse", "--verify", "feat/login"])) != nil,
              "borra el worktree limpio y conserva su rama")
        try Worktrees.remove(worktree: old)
        check(!fm.fileExists(atPath: base.appendingPathComponent("mi app.worktrees").path),
              "quita la carpeta .worktrees cuando queda vacía")

        // Carpeta con varios repos (como un workspace)
        let workspace = base.appendingPathComponent("espacio").path
        for name in ["api", "web", "docs"] { try makeRepo(workspace + "/" + name) }
        try fm.createDirectory(atPath: workspace + "/notas", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: workspace + "/.oculto/.git", withIntermediateDirectories: true)
        tree = Worktrees.tree(of: workspace)
        check(tree.kind == .multiRepo && tree.repos.map(\.name) == ["api", "docs", "web"] && tree.tasks.isEmpty,
              "detecta los repos de una carpeta con varios repos: \(tree.repos.map(\.name))")
        check(Worktrees.tree(of: workspace + "/notas") == .empty, "una carpeta sin repos no muestra worktrees")

        let task = try Worktrees.createTask(project: workspace, branch: "feat/pagos",
                                            repos: [workspace + "/api", workspace + "/web"])
        check(task == base.appendingPathComponent("espacio.worktrees/feat-pagos").path &&
              fm.fileExists(atPath: task + "/api/README.md") && fm.fileExists(atPath: task + "/web/README.md") &&
              !fm.fileExists(atPath: task + "/docs"),
              "la tarea tiene un worktree de cada repo elegido, en una sola carpeta")
        check(Worktrees.list(workspace + "/api").contains { $0.path == task + "/api" && $0.branch == "feat/pagos" } &&
              Worktrees.list(workspace + "/web").contains { $0.path == task + "/web" && $0.branch == "feat/pagos" },
              "todos los repos de la tarea quedan en la misma rama")
        tree = Worktrees.tree(of: workspace)
        check(tree.tasks.count == 1 && tree.tasks[0].name == "feat-pagos" && tree.tasks[0].members == [task + "/api", task + "/web"],
              "lista la tarea con sus repos")
        check(Worktrees.tree(of: workspace).repos.map(\.name) == ["api", "docs", "web"],
              "la carpeta de tareas no aparece como repo")
        // Una tarea con un solo repo también sirve para trabajar en uno de los repos del workspace.
        let solo = try Worktrees.createTask(project: workspace, branch: "docs/guia", repos: [workspace + "/docs"])
        check(fm.fileExists(atPath: solo + "/docs/README.md"), "una tarea puede tener un solo repo")
        check((try? Worktrees.createTask(project: workspace, branch: "feat/pagos", repos: [workspace + "/docs"])) == nil,
              "no repite una tarea con el mismo nombre")

        // Si un repo falla, no deja nada a medias
        try Worktrees.git(workspace + "/web", ["checkout", "-q", "-b", "ocupada"])
        try Worktrees.git(workspace + "/web", ["checkout", "-q", "main"])
        let busy = try Worktrees.create(repo: workspace + "/web", branch: "ocupada")
        do {
            _ = try Worktrees.createTask(project: workspace, branch: "ocupada", repos: [workspace + "/api", workspace + "/web"])
            check(false, "debería fallar cuando la rama ya está en uso")
        } catch {
            check(!fm.fileExists(atPath: base.appendingPathComponent("espacio.worktrees/ocupada").path) &&
                  !Worktrees.list(workspace + "/api").contains { $0.branch == "ocupada" } &&
                  (try? Worktrees.git(workspace + "/api", ["rev-parse", "--verify", "--quiet", "refs/heads/ocupada"])) == nil,
                  "si un repo falla, deshace los worktrees y ramas que creó")
            check(error.localizedDescription.contains("web"), "explica qué repo falló: \(error.localizedDescription)")
        }
        try Worktrees.remove(worktree: busy)

        // Borrar tarea: todo o nada
        try "pendiente\n".write(toFile: task + "/web/pendiente.txt", atomically: true, encoding: .utf8)
        check((try? Worktrees.removeTask(tree.tasks[0])) == nil && fm.fileExists(atPath: task + "/api/README.md"),
              "no borra nada de una tarea si un repo tiene cambios sin commit")
        try fm.removeItem(atPath: task + "/web/pendiente.txt")
        try Worktrees.removeTask(tree.tasks[0])
        check(!fm.fileExists(atPath: task) && Worktrees.list(workspace + "/api").count == 1 &&
              Worktrees.list(workspace + "/web").count == 1,
              "borra la tarea completa cuando está limpia")
        check((try? Worktrees.git(workspace + "/api", ["rev-parse", "--verify", "feat/pagos"])) != nil,
              "conserva las ramas de la tarea borrada")
        // Borrar un solo repo de una tarea: el resto sigue; al quitar el último, la tarea desaparece.
        let both = try Worktrees.createTask(project: workspace, branch: "feat/dos", repos: [workspace + "/api", workspace + "/web"])
        let options = Worktrees.agentFolders(project: workspace, tree: Worktrees.tree(of: workspace))
        check(options.first?.path == workspace &&
              options.contains { $0.path == both && $0.label.contains("Tarea feat-dos") && $0.label.contains("api, web") } &&
              options.contains { $0.path == both + "/web" && $0.label.contains("web · feat/dos") && $0.label.contains("tarea feat-dos") },
              "«Añadir agente» ofrece el proyecto, sus tareas y cada worktree: \(options.map(\.label))")
        let singleOptions = Worktrees.agentFolders(project: single, tree: Worktrees.tree(of: single))
        check(singleOptions.map(\.path) == [single] + Worktrees.tree(of: single).repos[0].extra.map(\.path),
              "en un proyecto de un repo ofrece el proyecto y sus worktrees")
        try Worktrees.remove(worktree: both + "/web")
        check(Worktrees.tasks(of: workspace).first { $0.path == both }?.members == [both + "/api"] &&
              fm.fileExists(atPath: both + "/api/README.md"),
              "borrar un repo de una tarea conserva el resto de la tarea")
        try Worktrees.remove(worktree: both + "/api")
        check(!fm.fileExists(atPath: both) && !Worktrees.tasks(of: workspace).contains { $0.path == both },
              "al borrar el último repo de una tarea se quita su carpeta")
        try Worktrees.removeTask(Worktrees.tasks(of: workspace)[0])
        check(!fm.fileExists(atPath: Worktrees.root(of: workspace)), "quita la carpeta de tareas cuando queda vacía")

        // Rama base («Crear desde») y git fetch, con un origin local (repo bare).
        func head(_ path: String, _ ref: String = "HEAD") throws -> String {
            try Worktrees.git(path, ["rev-parse", ref]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func commit(_ path: String, _ file: String) throws {
            try "x\n".write(toFile: (path as NSString).appendingPathComponent(file), atomically: true, encoding: .utf8)
            try Worktrees.git(path, ["add", "."])
            try Worktrees.git(path, ["commit", "-q", "-m", file])
        }
        let remotes = base.appendingPathComponent("remotos").path
        let multi = base.appendingPathComponent("multi").path
        let other = base.appendingPathComponent("otro-clon").path
        for name in ["back", "front"] {
            let seed = remotes + "/" + name + "-semilla"
            try makeRepo(seed)
            try Worktrees.git(seed, ["branch", "develop"])
            try Worktrees.git(remotes, ["clone", "-q", "--bare", seed, name + ".git"])
            try Worktrees.git(base.path, ["clone", "-q", remotes + "/" + name + ".git", multi + "/" + name])
        }
        // back tiene develop local en el clon; front solo en origin. Ninguno está parado en develop.
        try Worktrees.git(multi + "/back", ["branch", "develop", "origin/develop"])
        try Worktrees.git(multi + "/back", ["checkout", "-q", "-b", "feature/v3"])
        try commit(multi + "/back", "v3.txt")
        // Alguien sube un commit nuevo a develop de back después de clonar.
        try Worktrees.git(base.path, ["clone", "-q", remotes + "/back.git", other])
        try Worktrees.git(other, ["checkout", "-q", "develop"])
        try commit(other, "nuevo.txt")
        try Worktrees.git(other, ["push", "-q", "origin", "develop"])
        let newest = try head(other)
        check(try head(multi + "/back", "origin/develop") != newest, "antes del fetch el clon no tiene el commit nuevo")
        check(Worktrees.fetch([multi + "/back", multi + "/front"]).isEmpty, "git fetch de origin sin errores")
        check(try head(multi + "/back", "origin/develop") == newest, "git fetch trae lo último de origin")
        check(Worktrees.fetch([single]).isEmpty, "un repo sin origin no da aviso al hacer fetch")
        check(Worktrees.describeStart(branch: "x", base: .standard, known: ["develop", "main"], current: "feature/v3") == "desde develop" &&
              Worktrees.describeStart(branch: "x", base: .standard, known: ["main"], current: "feature/v3") == "desde main" &&
              Worktrees.describeStart(branch: "develop", base: .standard, known: ["develop"], current: nil).contains("ya existe") &&
              Worktrees.describeStart(branch: "x", base: .named("release"), known: ["main"], current: nil).hasPrefix("⚠︎"),
              "describe de qué rama saldría cada repo")
        let pay = try Worktrees.createTask(project: multi, branch: "feat/cobros", repos: [multi + "/back", multi + "/front"], base: .standard)
        check(try head(pay + "/back") == newest && head(pay + "/front") == head(multi + "/front", "origin/develop"),
              "por defecto la rama sale de origin/develop actualizado, no de la rama actual")
        check(((try? Worktrees.git(pay + "/back", ["rev-parse", "--abbrev-ref", "@{upstream}"])) ?? nil) == nil,
              "la rama nueva no sigue a develop (git pull no trae develop por accidente)")
        let current = try Worktrees.createTask(project: multi, branch: "feat/actual", repos: [multi + "/back"], base: .current)
        check(fm.fileExists(atPath: current + "/back/v3.txt"), "«Rama actual» sale de la rama en la que está el repo")
        check((try? Worktrees.createTask(project: multi, branch: "feat/nada", repos: [multi + "/back", multi + "/front"],
                                         base: .named("release/9"))) == nil &&
              !fm.fileExists(atPath: Worktrees.root(of: multi) + "/feat-nada") &&
              (try? Worktrees.git(multi + "/back", ["show-ref", "--verify", "--quiet", "refs/heads/feat/nada"])) == nil,
              "una rama base que no existe se rechaza sin crear nada")
        let named = try Worktrees.create(repo: multi + "/front", branch: "fix/main", base: .named("main"))
        check(try head(named) == head(multi + "/front", "origin/main"), "«Otra rama» sale de la rama elegida")
        // Una rama que ya existe en origin se usa tal cual, siguiendo a origin.
        try Worktrees.git(other, ["checkout", "-q", "-b", "feat/remota"])
        try commit(other, "remota.txt")
        try Worktrees.git(other, ["push", "-q", "origin", "feat/remota"])
        _ = Worktrees.fetch([multi + "/back"])
        let remote = try Worktrees.createTask(project: multi, branch: "feat/remota", repos: [multi + "/back"], base: .standard)
        check(fm.fileExists(atPath: remote + "/back/remota.txt"), "si la rama ya existe en origin, la usa en lugar de crear otra")

        // ↓N ↑M y pull seguro (solo fast-forward).
        let front = multi + "/front"
        check(Worktrees.sync(front) == SyncState(upstream: "origin/main", ahead: 0, behind: 0), "una rama al día muestra 0 por bajar y 0 por subir")
        check(Worktrees.sync(pay + "/back") == nil, "una rama sin remoto no muestra ↓↑")
        let pusher = base.appendingPathComponent("front-otro").path
        try Worktrees.git(base.path, ["clone", "-q", remotes + "/front.git", pusher])
        try commit(pusher, "uno.txt"); try commit(pusher, "dos.txt")
        try "remoto\n".write(toFile: pusher + "/README.md", atomically: true, encoding: .utf8)
        try Worktrees.git(pusher, ["commit", "-q", "-am", "readme"])
        try Worktrees.git(pusher, ["push", "-q", "origin", "main"])
        check(Worktrees.sync(front)?.behind == 0, "sin fetch todavía no sabe que hay commits nuevos")
        _ = Worktrees.fetch([front])
        check(Worktrees.sync(front) == SyncState(upstream: "origin/main", ahead: 0, behind: 3), "después del fetch muestra ↓3")
        try "local\n".write(toFile: front + "/README.md", atomically: true, encoding: .utf8)
        check((try? Worktrees.pull(front)) == nil && Worktrees.sync(front)?.behind == 3,
              "el pull no se hace si choca con un cambio sin commit, y no pierde nada")
        check((try? String(contentsOfFile: front + "/README.md", encoding: .utf8)) == "local\n", "conserva el cambio sin commit")
        try Worktrees.git(front, ["checkout", "--", "README.md"])
        try "nota\n".write(toFile: front + "/nota.txt", atomically: true, encoding: .utf8)
        try Worktrees.pull(front)
        check(Worktrees.sync(front) == SyncState(upstream: "origin/main", ahead: 0, behind: 0) &&
              fm.fileExists(atPath: front + "/dos.txt") && fm.fileExists(atPath: front + "/nota.txt"),
              "el pull baja los commits y respeta archivos sin commit que no chocan")
        try commit(front, "mio.txt")
        check(Worktrees.sync(front) == SyncState(upstream: "origin/main", ahead: 1, behind: 0), "un commit local sin subir muestra ↑1")
        try commit(pusher, "tres.txt")
        try Worktrees.git(pusher, ["push", "-q", "origin", "main"])
        let before = try head(front)
        var diverged = ""
        do { try Worktrees.pull(front) } catch { diverged = error.localizedDescription }
        let after = try head(front)
        check(diverged.contains("se separaron") && after == before && Worktrees.sync(front)?.behind == 1,
              "si la rama local y la remota se separaron no hace merge y lo explica")
        check((try? Worktrees.pull(pay + "/back")) == nil, "no hace pull en una rama sin remoto")
    }

    static func testFilePanel() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1240, height: 760),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let probe = FilePanelProbe()
        let host = NSHostingView(rootView: FilePanelProbeView(probe: probe))
        window.contentView = host
        func update() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            host.layoutSubtreeIfNeeded()
        }
        func buttons(_ view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
        }
        update()
        check(!window.isVisible && buttons(host).count == 1 && probe.connects == 1,
              "muestra el visor con un control en una ventana aislada: visible=\(window.isVisible), botones=\(buttons(host).count), conexiones=\(probe.connects)")
        let originalWidth = probe.terminal.bounds.width
        buttons(host)[0].performClick(nil)
        update()
        let collapsedWidth = probe.terminal.bounds.width
        check(probe.collapsed && collapsedWidth > originalWidth + 100 &&
              probe.connects == 1 && probe.disconnects == 0,
              "contraer el visor amplía el grid sin desconectar la terminal: \(originalWidth) → \(collapsedWidth)")
        check(buttons(host).count == 1, "deja accesible el botón para volver a abrir")
        let button = buttons(host)[0]
        let buttonFrame = button.convert(button.bounds, to: host)
        let terminalFrame = probe.terminal.convert(probe.terminal.bounds, to: host)
        check(buttonFrame.minX >= terminalFrame.minX - 52 && buttonFrame.maxX <= terminalFrame.minX,
              "el botón queda completo dentro de la barra plegada: botón=\(buttonFrame), terminal=\(terminalFrame)")
        buttons(host)[0].performClick(nil)
        update()
        check(!probe.collapsed && probe.terminal.bounds.width < collapsedWidth - 100 &&
              probe.connects == 1 && probe.disconnects == 0,
              "reabrir restaura el visor sin reiniciar la terminal")
        window.close()
    }

    static func testIdleIndicators(root: URL, socket: String) throws {
        let tmux = ["tmux", "-L", socket + "-idle", "-f", "/dev/null"]
        let outer = ["tmux", "-L", socket + "-idle-outer", "-f", "/dev/null"]
        defer {
            _ = shell(outer + ["kill-server"])
            _ = shell(tmux + ["kill-server"])
        }
        let quiet = Pane(name: "Quiet", command: "printf start; sleep 55")
        let returns = Pane(name: "Returns", command: "printf start; sleep 38; printf resumed; sleep 20")
        let session = Session(name: "idle-test", layout: Node.grid([1, 1], reusing: [quiet, returns]))
        let script = root.appendingPathComponent("idle.sh")
        try TmuxScript.build(session, tmux: tmux, attach: false).write(to: script, atomically: true, encoding: .utf8)
        check(shell(["bash", script.path]).0 == 0, "crea grid aislado para actividad")
        let target = "=idle-test:"
        let timestamp = shell(tmux + ["display-message", "-p", "-t", target, "#{pane_last_output_time}"])
            .1.trimmingCharacters(in: .newlines)
        guard Int64(timestamp) != nil else {
            print("SKIP: tmux no proporciona pane_last_output_time")
            return
        }
        for seconds in [3, 9, 10, 29, 30, 31, 100] {
            let format = TmuxScript.paneBorderFormat.replacingOccurrences(of: "#{t/d:pane_last_output_time}",
                                                                         with: String(seconds))
            let rendered = shell(tmux + ["display-message", "-p", "-t", target, "-F", format]).1
            check(rendered.contains("◦") == (seconds >= 30), "umbral numérico para \(seconds) segundos")
        }

        _ = shell(tmux + ["set-option", "-w", "-t", target, "pane-border-format", "custom title"])
        _ = shell(tmux + ["set-option", "-t", target, "status-interval", "7"])
        _ = shell(tmux + ["set-option", "-w", "-t", target, "window-style", TmuxScript.legacyWindowStyle])
        let router = TmuxDropRouter(tmux: tmux)
        try router.enableIdleIndicator(session: session.tmuxName)
        check(shell(tmux + ["show-options", "-w", "-v", "-t", target, "pane-border-format"]).1
            .trimmingCharacters(in: .newlines) == "custom title" &&
              shell(tmux + ["show-options", "-v", "-t", target, "status-interval"]).1
            .trimmingCharacters(in: .newlines) == "7",
              "no modifica un grid con un formato de usuario")
        check(shell(tmux + ["show-options", "-w", "-v", "-t", target, "window-style"]).1
            .trimmingCharacters(in: .newlines) == TmuxScript.legacyWindowStyle,
              "no le quita el fondo a un grid que no es de Muxboard")
        _ = shell(tmux + ["set-option", "-w", "-t", target, "pane-border-format", TmuxScript.legacyPaneBorderFormat])
        try router.enableIdleIndicator(session: session.tmuxName)
        check(shell(tmux + ["show-options", "-w", "-v", "-t", target, "pane-border-format"]).1
            .trimmingCharacters(in: .newlines) == TmuxScript.paneBorderFormat &&
              shell(tmux + ["show-options", "-v", "-t", target, "status-interval"]).1
            .trimmingCharacters(in: .newlines) == "1",
              "activa el indicador en una sesión existente de Muxboard")
        check(shell(tmux + ["show-options", "-w", "-v", "-t", target, "window-style"]).1
            .trimmingCharacters(in: .newlines).isEmpty,
              "quita el fondo que sombreaba los paneles en sesiones de versiones anteriores")

        let attach = "env -u TMUX " + (tmux + ["-u", "attach-session", "-t", target])
            .map(TmuxScript.quote).joined(separator: " ")
        check(shell(outer + ["new-session", "-d", "-x", "100", "-y", "24", attach]).0 == 0,
              "conecta el grid aislado para comprobar sus títulos")
        func screen() -> String { shell(outer + ["capture-pane", "-p", "-t", "0"]).1 }
        let attachDeadline = Date().addingTimeInterval(5)
        while Date() < attachDeadline && !screen().contains("Returns") { Thread.sleep(forTimeInterval: 0.1) }
        let initial = screen()
        check(initial.contains("Quiet") && initial.contains("Returns") &&
              !initial.contains("Quiet ◦") && !initial.contains("Returns ◦"),
              "los paneles nuevos no aparecen inactivos antes de 30 segundos")
        let idleDeadline = Date().addingTimeInterval(38)
        var silent = ""
        while Date() < idleDeadline {
            silent = screen()
            if silent.contains("Quiet ◦") && silent.contains("Returns ◦") { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        check(silent.contains("Quiet ◦") && silent.contains("Returns ◦"),
              "marca ambos paneles tras 30 segundos sin salida")
        let ages = shell(tmux + ["list-panes", "-t", target, "-F", "#{t/d:pane_last_output_time}"])
            .1.split(separator: "\n").compactMap { Int($0) }
        check(ages.count == 2 && ages.allSatisfy { $0 >= 30 },
              "nunca marca los paneles antes de 30 segundos: \(ages)")
        let resumeDeadline = Date().addingTimeInterval(12)
        var resumed = ""
        while Date() < resumeDeadline {
            resumed = screen()
            if resumed.contains("resumed") && !resumed.contains("Returns ◦") { break }
            Thread.sleep(forTimeInterval: 0.3)
        }
        check(resumed.contains("resumed") && !resumed.contains("Returns ◦") && resumed.contains("Quiet ◦"),
              "nueva salida quita solo el indicador del panel correspondiente:\n\(resumed)\n" +
              shell(tmux + ["list-panes", "-t", target, "-F", "#{@agent}|#{pane_current_command}|#{t/d:pane_last_output_time}"]).1)
    }

    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--appearance" {
            testAppearance()
            print("OK")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--worktrees" {
            try testWorktrees()
            print("OK")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--file-panel" {
            testFilePanel()
            print("OK")
            return
        }
        let typescript = "const mensaje = \"😀 // texto\"; // comentario\nlet total = 42"
        let tokens = SyntaxHighlight.tokens(in: typescript, language: .slash)
        func fragments(_ tokens: [SyntaxHighlight.Token], in text: String, kind: SyntaxHighlight.Kind) -> [String] {
            tokens.filter { $0.kind == kind }.map { (text as NSString).substring(with: $0.range) }
        }
        check(fragments(tokens, in: typescript, kind: .keyword) == ["const", "let"],
              "resalta palabras reservadas")
        check(fragments(tokens, in: typescript, kind: .string) == ["\"😀 // texto\""] &&
              fragments(tokens, in: typescript, kind: .comment) == ["// comentario"] &&
              fragments(tokens, in: typescript, kind: .number) == ["42"],
              "distingue cadenas, comentarios y números incluso con Unicode")
        let ignore = "# comentario\nnode_modules/\n!.env.example\n"
        let ignoreTokens = SyntaxHighlight.tokens(in: ignore, language: .ignore)
        check(fragments(ignoreTokens, in: ignore, kind: .comment) == ["# comentario"] &&
              fragments(ignoreTokens, in: ignore, kind: .path) == ["node_modules/"] &&
              fragments(ignoreTokens, in: ignore, kind: .directive) == ["!.env.example"],
              "resalta comentarios y reglas de gitignore")
        check(SyntaxHighlight.Language.detect(URL(fileURLWithPath: "/tmp/example.ts")) == .slash &&
              SyntaxHighlight.Language.detect(URL(fileURLWithPath: "/tmp/.gitignore")) == .ignore &&
              SyntaxHighlight.Language.detect(URL(fileURLWithPath: "/tmp/data.txt")) == .plain,
              "detecta el formato por el nombre del archivo")
        check(SyntaxHighlight.tokens(in: String(repeating: "a", count: 160_001), language: .slash).isEmpty,
              "omite el resaltado en archivos grandes")
        var darkKeyword: NSColor?
        var lightKeyword: NSColor?
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            darkKeyword = SyntaxHighlight.SyntaxPalette.color(for: .keyword).usingColorSpace(.deviceRGB)
        }
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            lightKeyword = SyntaxHighlight.SyntaxPalette.color(for: .keyword).usingColorSpace(.deviceRGB)
        }
        check(darkKeyword != nil && lightKeyword != nil && darkKeyword != lightKeyword,
              "los colores se adaptan a los temas oscuro y claro")

        let projectView = ProjectDragProbe(frame: NSRect(x: 0, y: 0, width: 150, height: 30))
        var selections = 0
        projectView.selectProject = { selections += 1 }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                               timestamp: 0, windowNumber: 0, context: nil,
                               eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        projectView.mouseDown(with: mouse(.leftMouseDown, 10, 10))
        projectView.mouseUp(with: mouse(.leftMouseUp, 10, 10))
        check(selections == 1 && projectView.started == 0, "hacer clic selecciona el proyecto sin arrastrarlo")
        projectView.mouseDown(with: mouse(.leftMouseDown, 10, 10))
        projectView.mouseDragged(with: mouse(.leftMouseDragged, 11, 10))
        check(projectView.started == 0, "un movimiento pequeño no inicia un arrastre")
        projectView.mouseDragged(with: mouse(.leftMouseDragged, 20, 10))
        projectView.mouseUp(with: mouse(.leftMouseUp, 20, 10))
        check(projectView.started == 1 && selections == 1, "arrastrar el proyecto inicia el drag sin seleccionar")
        projectView.mouseDown(with: mouse(.leftMouseDown, 10, 10))
        projectView.mouseDragged(with: mouse(.leftMouseDragged, 22, 10))
        projectView.mouseUp(with: mouse(.leftMouseUp, 22, 10))
        check(projectView.started == 2 && selections == 1, "el mismo proyecto permite arrastres consecutivos")

        // Operaciones del grid
        let grid = Node.grid([2, 2], reusing: [])
        check(grid.panes.count == 4, "2x2 tiene 4 paneles")
        let first = grid.panes[0]
        let quick = Session.quick(name: "Nueva")
        check(quick.layout.panes.count == 4 && quick.layout.panes.allSatisfy { $0.command.isEmpty },
              "el constructor nuevo inicia con terminales libres")
        let quickPanes = quick.layout.panes
        let assigned = quick.layout.configuringAgent(quickPanes[1].id, name: "Revisor", command: "copilot",
                                                       folder: "/tmp/proyecto con espacios")
        check(assigned.panes[1].folder == "/tmp/proyecto con espacios" &&
              assigned.panes[1].name == "Revisor" && assigned.panes[1].command == "copilot" &&
              assigned.panes[0] == quickPanes[0],
              "configurar el agente y proyecto afecta solo al panel elegido")
        check(quick.layout.configuringAgent(UUID(), name: "Otro", command: "", folder: "/tmp") == quick.layout,
              "no modifica paneles si el destino ya no existe")
        var savedQuick = quick
        savedQuick.layout = assigned
        let decodedQuick = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(savedQuick))
        check(decodedQuick == savedQuick, "la sesión visual conserva su configuración al guardarse")
        let split = grid.splitting(first.id, sideBySide: true, adding: Pane())
        check(split.panes.count == 5, "dividir agrega un panel")
        check(split.removing(split.panes[1].id) == grid, "quitar el panel nuevo restaura el grid")
        check(Node.grid([1], reusing: grid.panes).panes == [first], "las plantillas conservan paneles")
        var savedForRemoval = quick
        savedForRemoval.layout = split
        var unsavedDraft = savedForRemoval
        unsavedDraft.name = "Nombre sin guardar"
        let removedID = split.panes[1].id
        let updates = LiveRemoval.updating(saved: savedForRemoval, draft: unsavedDraft, paneID: removedID)
        check(updates?.0.layout == grid && updates?.1.layout == grid &&
              updates?.1.name == "Nombre sin guardar" && updates?.0.name == quick.name,
              "sincroniza el panel sin guardar cambios ajenos del borrador")
        unsavedDraft.layout = grid
        check(LiveRemoval.updating(saved: savedForRemoval, draft: unsavedDraft, paneID: removedID)?.1 == unsavedDraft,
              "conserva un borrador donde ya se quitó el panel")
        unsavedDraft.layout = .pane(split.panes[1])
        check(LiveRemoval.updating(saved: savedForRemoval, draft: unsavedDraft, paneID: removedID) == nil &&
              LiveRemoval.updating(saved: savedForRemoval, draft: savedForRemoval, paneID: nil) == nil &&
              LiveRemoval.updating(saved: savedForRemoval, draft: savedForRemoval, paneID: UUID()) == nil,
              "no adivina identidades ni destruye el último panel de un borrador")

        // Carpetas recientes
        let used = Folders.adding(["/usr", "/tmp", "/no/existe", "", "~"], to: ["/var", "/tmp"])
        check(used == ["/usr", "/tmp", "/var"], "recientes sin duplicados ni inválidas: \(used)")

        // Sesión real en un servidor tmux aislado
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("muxboard-\(UUID().uuidString)")
        let odd = root.appendingPathComponent("con espacio's #1")
        try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
        let socket = "muxboard-test-\(ProcessInfo.processInfo.processIdentifier)"
        let tmux = ["tmux", "-L", socket, "-f", "/dev/null"]
        defer {
            _ = shell(tmux + ["kill-server"])
            try? FileManager.default.removeItem(at: root)
        }

        let codeApp = root.appendingPathComponent("Visual Studio Code.app")
        let code = codeApp.appendingPathComponent("Contents/Resources/app/bin/code")
        try FileManager.default.createDirectory(at: code.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"${0}.args\"\n".write(to: code, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: code.path)
        let codeProcess = try WorkspaceFiles.launchVSCode(folder: odd.path, application: codeApp)
        codeProcess.waitUntilExit()
        let codeArgs = try String(contentsOfFile: code.path + ".args", encoding: .utf8)
        check(codeProcess.terminationStatus == 0 && codeArgs == "--new-window\n\(odd.path)\n",
              "abre la carpeta exacta en una ventana nueva de VS Code")
        check((try? WorkspaceFiles.launchVSCode(folder: odd.path, application: root)) == nil,
              "informa cuando falta el ejecutable de VS Code")

        let repo = root.appendingPathComponent("proyecto")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        check(WorkspaceFiles.projectPath(repo) == repo.path, "acepta carpetas locales para los paneles")
        check(WorkspaceFiles.projectPath(URL(string: "https://example.invalid/project")!) == nil,
              "rechaza proyectos remotos")
        projectView.projectURL = repo
        let draggedURL = projectView.makeDraggingItem().item as? NSURL
        check(draggedURL?.path == repo.path, "el arrastre nativo contiene la carpeta del proyecto")
        let provider = NSItemProvider(object: draggedURL!)
        check(provider.canLoadObject(ofClass: NSURL.self), "el proyecto puede arrastrarse como URL de archivo")
        let loaded = DispatchSemaphore(value: 0)
        var droppedURL: URL?
        provider.loadObject(ofClass: NSURL.self) { value, _ in
            droppedURL = (value as? NSURL).map { $0 as URL }
            loaded.signal()
        }
        check(loaded.wait(timeout: .now() + 5) == .success && droppedURL?.path == repo.path,
              "el drop conserva la carpeta del proyecto")
        var quickLaunch = Session.quick(name: "grid-visual")
        let projectPane = quickLaunch.layout.panes[1]
        let secondPane = quickLaunch.layout.panes[2]
        let agentOutput = root.appendingPathComponent("agent-cwd")
        let secondOutput = root.appendingPathComponent("second-agent-cwd")
        quickLaunch.layout = quickLaunch.layout.configuringAgent(projectPane.id, name: "Revisor",
            command: "pwd > \(TmuxScript.quote(agentOutput.path))", folder: repo.path)
        quickLaunch.layout = quickLaunch.layout.configuringAgent(secondPane.id, name: "Segundo",
            command: "pwd > \(TmuxScript.quote(secondOutput.path))", folder: odd.path)
        let quickScript = root.appendingPathComponent("quick.sh")
        try TmuxScript.build(quickLaunch, tmux: tmux, attach: false).write(to: quickScript, atomically: true, encoding: .utf8)
        check(shell(["bash", quickScript.path]).0 == 0, "abre la sesión creada en el constructor")
        let quickList = shell(tmux + ["list-panes", "-t", "=grid-visual:", "-F", "#{@pane_id}|#{pane_current_path}"]).1
        let quickRows = quickList.split(separator: "\n").map { $0.split(separator: "|").map(String.init) }
        let quickPath = quickRows.first { $0.first == projectPane.id.uuidString }?.last
        check(quickRows.count == 4 && quickPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == repo.resolvingSymlinksInPath().path,
              "inicia cuatro terminales y asigna la carpeta al panel correcto")
        let agentDeadline = Date().addingTimeInterval(10)
        while Date() < agentDeadline &&
              (!FileManager.default.fileExists(atPath: agentOutput.path) ||
               !FileManager.default.fileExists(atPath: secondOutput.path)) {
            Thread.sleep(forTimeInterval: 0.1)
        }
        let agentCWD = (try? String(contentsOf: agentOutput, encoding: .utf8))?.trimmingCharacters(in: .newlines)
        check(agentCWD.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == repo.resolvingSymlinksInPath().path,
              "ejecuta el comando elegido dentro del proyecto asignado")
        let secondCWD = (try? String(contentsOf: secondOutput, encoding: .utf8))?.trimmingCharacters(in: .newlines)
        check(secondCWD.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == odd.resolvingSymlinksInPath().path,
              "inicia un segundo agente en otro panel y en su propia carpeta")
        _ = shell(tmux + ["kill-session", "-t", "=grid-visual"])
        _ = try WorkspaceFiles.git(repo.path, ["init", "-q"])
        _ = try WorkspaceFiles.git(repo.path, ["config", "user.name", "Test"])
        _ = try WorkspaceFiles.git(repo.path, ["config", "user.email", "test@example.invalid"])
        let tracked = repo.appendingPathComponent("con espacio.txt")
        try "original\n".write(to: tracked, atomically: true, encoding: .utf8)
        check(WorkspaceFiles.projectPath(tracked) == nil, "rechaza archivos como carpeta de proyecto")
        _ = try WorkspaceFiles.git(repo.path, ["add", "--", tracked.lastPathComponent])
        _ = try WorkspaceFiles.git(repo.path, ["commit", "-qm", "inicial"])
        try "preparado\n".write(to: tracked, atomically: true, encoding: .utf8)
        _ = try WorkspaceFiles.git(repo.path, ["add", "--", tracked.lastPathComponent])
        try "preparado\nsin preparar\n".write(to: tracked, atomically: true, encoding: .utf8)
        let untracked = repo.appendingPathComponent("nuevo\narchivo.txt")
        try "nuevo contenido\n".write(to: untracked, atomically: true, encoding: .utf8)
        let (gitRoot, changes) = try WorkspaceFiles.changes(in: repo.path)
        let changed = changes.first { $0.path == tracked.lastPathComponent }
        check(changed?.status == "MM", "detecta cambios preparados y sin preparar")
        let diff = try WorkspaceFiles.diff(root: gitRoot, change: changed!)
        check(diff.contains("Preparados") && diff.contains("+preparado") &&
              diff.contains("Sin preparar") && diff.contains("+sin preparar"), "muestra ambos diffs")
        let newFile = changes.first { $0.path == untracked.lastPathComponent }
        check(newFile?.status == "??", "detecta archivos nuevos con saltos de línea")
        let newText = try WorkspaceFiles.diff(root: gitRoot, change: newFile!)
        check(newText.contains("nuevo contenido"), "muestra archivos nuevos")
        let oldFile = repo.appendingPathComponent("viejo.txt")
        try "renombrar\n".write(to: oldFile, atomically: true, encoding: .utf8)
        _ = try WorkspaceFiles.git(repo.path, ["add", "--", oldFile.lastPathComponent])
        _ = try WorkspaceFiles.git(repo.path, ["commit", "-qm", "archivo para renombrar", "--", oldFile.lastPathComponent])
        _ = try WorkspaceFiles.git(repo.path, ["mv", "viejo.txt", "nuevo nombre.txt"])
        let renamed = try WorkspaceFiles.changes(in: repo.path).1.first { $0.path == "nuevo nombre.txt" }
        check(renamed?.originalPath == "viejo.txt", "conserva el origen de un archivo renombrado")
        let renamedDiff = try WorkspaceFiles.diff(root: gitRoot, change: renamed!)
        check(renamedDiff.contains("rename from viejo.txt") && renamedDiff.contains("rename to nuevo nombre.txt"),
              "muestra el cambio de nombre")
        let binary = repo.appendingPathComponent("binary")
        try Data([0, 1, 2]).write(to: binary)
        check((try? WorkspaceFiles.text(binary)) == nil, "rechaza archivos binarios")
        try Data(repeating: 65, count: WorkspaceFiles.maxBytes + 1).write(to: binary)
        check((try? WorkspaceFiles.text(binary)) == nil, "limita archivos grandes")
        let nested = repo.appendingPathComponent("carpeta")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try "demo".write(to: nested.appendingPathComponent("Mi-Archivo.txt"), atomically: true, encoding: .utf8)
        let found = WorkspaceFiles.findFiles(in: repo, matching: "archivo")
        check(found.contains { $0.lastPathComponent == "Mi-Archivo.txt" } &&
              found.contains { $0.lastPathComponent == untracked.lastPathComponent }, "busca nombres en subcarpetas sin distinguir mayúsculas")
        check(WorkspaceFiles.findFiles(in: repo, matching: "config").isEmpty, "no busca dentro de .git")
        check(WorkspaceFiles.findFiles(in: repo, matching: "archivo", limit: 1).count == 1, "limita resultados")
        check(WorkspaceFiles.findFiles(in: repo, matching: "archivo", isCancelled: { true }).isEmpty, "cancela la búsqueda")

        let left = GridPane(id: "%1", left: 0, top: 1, width: 39, height: 20, inMode: false)
        let right = GridPane(id: "%2", left: 40, top: 1, width: 40, height: 20, inMode: false)
        func hit(_ x: Int, _ y: Int) -> GridPane? {
            GridDrop.pane(atColumn: x, row: y, clientWidth: 80, clientHeight: 23,
                          offsetX: 0, offsetY: 0, statusLines: 1, statusAtTop: false,
                          borderStatus: "top", panes: [left, right])
        }
        check(hit(10, 5) == left && hit(55, 5) == right, "ubica el agente bajo el puntero")
        check(hit(55, 0) == right && hit(39, 5) == nil && hit(20, 22) == nil,
              "detecta encabezados y rechaza separadores y barra de estado")
        check(GridDrop.pane(atColumn: 45, row: 1, clientWidth: 80, clientHeight: 23,
                            offsetX: 0, offsetY: 0, statusLines: 1, statusAtTop: true,
                            borderStatus: "top", panes: [left, right]) == right,
              "detecta encabezados con la barra de estado arriba")
        check(GridDrop.pane(atColumn: 5, row: 5, clientWidth: 80, clientHeight: 23,
                            offsetX: 40, offsetY: 0, statusLines: 1, statusAtTop: false,
                            borderStatus: "top", panes: [left, right]) == right,
              "respeta el desplazamiento del cliente tmux")
        check(try GridDrop.paths([odd]) == odd.path, "conserva espacios, apóstrofes y caracteres especiales")
        check((try? GridDrop.paths([untracked])) == nil, "rechaza rutas con saltos de línea")

        var session = Session(name: "mi sesion.v1", folder: root.path, layout: Node.grid([1, 2], reusing: []))
        var index = 0
        session.layout = session.layout.mapPanes { pane in
            var p = pane
            index += 1
            p.name = "agente \(index)"
            p.command = "pwd > '\(root.path)/out\(index)'; echo 'x';"
            if index == 3 { p.folder = odd.path }
            return p
        }
        if case .split(let s) = session.layout { session.layout = session.layout.settingRatio(s.id, 0.7) }
        check(session.tmuxName == "mi-sesion-v1", "nombre saneado")

        let script = root.appendingPathComponent("run.sh")
        try TmuxScript.build(session, tmux: tmux, attach: false).write(to: script, atomically: true, encoding: .utf8)
        check(shell(["bash", script.path]).0 == 0, "el script corre sin errores")
        check(shell(["bash", script.path]).0 != 0, "crear una sesión existente falla")
        check(shell(tmux + ["has-session", "-t", "=mi-sesion-v1"]).0 == 0,
              "un conflicto de nombre no destruye la sesión existente")

        let list = shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{@agent}|#{pane_left}|#{pane_top}|#{pane_width}"]).1
        let rows = Dictionary(uniqueKeysWithValues: list.split(separator: "\n").map { line -> (String, [Int]) in
            let parts = line.split(separator: "|")
            return (String(parts[0]), parts.dropFirst().map { Int($0)! })
        })
        check(rows.count == 3, "3 paneles: \(list)")
        check(rows["agente 1"]![0] == 0 && rows["agente 2"]![0] > 0, "agente 1 a la izquierda")
        check(rows["agente 2"]![1] < rows["agente 3"]![1], "agente 2 arriba de agente 3")
        check(rows["agente 1"]![2] > rows["agente 2"]![2] * 2, "respeta la proporción 70/30: \(list)")

        let outputs = (1...3).map { root.appendingPathComponent("out\($0)") }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !outputs.allSatisfy({ (try? String(contentsOf: $0, encoding: .utf8))?.isEmpty == false }) {
            Thread.sleep(forTimeInterval: 0.2)
        }
        let folders = outputs.map { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").trimmingCharacters(in: .newlines) }
        check(folders[0].hasSuffix(root.lastPathComponent) && folders[1] == folders[0], "carpeta de la sesión: \(folders)")
        check(folders[2].hasSuffix("con espacio's #1"), "carpeta propia del agente: \(folders)")

        // Camino del botón "Abrir": otro tmux hace de terminal real.
        _ = shell(tmux + ["kill-session", "-t", "=mi-sesion-v1"])
        try TmuxScript.build(session, tmux: tmux).write(to: script, atomically: true, encoding: .utf8)
        let outer = ["tmux", "-L", socket + "-outer", "-f", "/dev/null"]
        defer { _ = shell(outer + ["kill-server"]) }
        _ = shell(outer + ["new-session", "-d", "-x", "180", "-y", "48", "env -u TMUX bash \(TmuxScript.quote(script.path))"])
        var clients = ""
        let limit = Date().addingTimeInterval(10)
        while Date() < limit, clients.isEmpty {
            Thread.sleep(forTimeInterval: 0.2)
            clients = shell(tmux + ["list-clients", "-F", "#{client_width}x#{client_height}"]).1
        }
        check(clients.hasPrefix("180x48"), "se conecta con el tamaño de la terminal: \(clients)")
        check(shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:"]).1.split(separator: "\n").count == 3, "crea los 3 paneles")
        let clientPID = Int32(shell(tmux + ["list-clients", "-F", "#{client_pid}"]).1.trimmingCharacters(in: .whitespacesAndNewlines))!
        let paneRows = shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F",
                                     "#{pane_id}|#{@agent}|#{pane_left}|#{pane_top}"]).1.split(separator: "\n")
        let target = paneRows.map { $0.split(separator: "|").map(String.init) }.first { $0[1] == "agente 2" }!
        let untouched = paneRows.map { $0.split(separator: "|").map(String.init) }.first { $0[1] == "agente 1" }!
        try TmuxDropRouter(tmux: tmux).paste([odd], clientPID: clientPID, session: session.tmuxName,
                                             column: Int(target[2])! + 1, row: Int(target[3])! + 1, cols: 180, rows: 48)
        Thread.sleep(forTimeInterval: 0.3)
        let pasted = shell(tmux + ["capture-pane", "-p", "-t", target[0]]).1
        check(pasted.replacingOccurrences(of: "\n", with: "").contains(odd.path),
              "pega la ruta en el agente seleccionado sin Enter: \(pasted)")
        check(!shell(tmux + ["capture-pane", "-p", "-t", untouched[0]]).1.contains(odd.path),
              "no pega en otro agente")
        check(shell(tmux + ["display-message", "-p", "-t", "=mi-sesion-v1:", "#{pane_id}"]).1.trimmingCharacters(in: .newlines) == target[0],
              "enfoca el agente que recibió la ruta")
        // Un archivo (no carpeta) se pega igual: su ruta, sin Enter.
        _ = shell(tmux + ["send-keys", "-t", target[0], "C-u"])
        let file = odd.appendingPathComponent("notas del día.md")
        try "x\n".write(to: file, atomically: true, encoding: .utf8)
        try TmuxDropRouter(tmux: tmux).paste([file], clientPID: clientPID, session: session.tmuxName,
                                             column: Int(target[2])! + 1, row: Int(target[3])! + 1, cols: 180, rows: 48)
        Thread.sleep(forTimeInterval: 0.3)
        let filePasted = shell(tmux + ["capture-pane", "-p", "-J", "-t", target[0]]).1
        // Sin Enter: la ruta queda al final de la última línea, sin un prompt nuevo debajo.
        let lastLine = filePasted.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        check(lastLine.hasSuffix(file.path), "pega la ruta de un archivo sin Enter: \(filePasted)")
        _ = shell(tmux + ["send-keys", "-t", target[0], "C-u"])
        _ = shell(tmux + ["send-keys", "-t", target[0], "C-u"])
        _ = shell(tmux + ["resize-pane", "-Z", "-t", target[0]])
        try TmuxDropRouter(tmux: tmux).paste([odd], clientPID: clientPID, session: session.tmuxName,
                                             column: 10, row: 3, cols: 180, rows: 48)
        Thread.sleep(forTimeInterval: 0.3)
        check(shell(tmux + ["capture-pane", "-p", "-t", target[0]]).1.replacingOccurrences(of: "\n", with: "").contains(odd.path),
              "pega en el panel ampliado")
        _ = shell(tmux + ["send-keys", "-t", target[0], "C-u"])
        _ = shell(tmux + ["resize-pane", "-Z", "-t", target[0]])
        _ = shell(tmux + ["copy-mode", "-t", target[0]])
        check((try? TmuxDropRouter(tmux: tmux).paste([odd], clientPID: clientPID, session: session.tmuxName,
                                                      column: Int(target[2])! + 1, row: Int(target[3])! + 1,
                                                      cols: 180, rows: 48)) == nil,
              "no pega cuando el panel está en modo copia")
        _ = shell(tmux + ["send-keys", "-t", target[0], "-X", "cancel"])

        // Rueda del mouse: la terminal integrada la manda a tmux como evento de mouse (SGR, botón 64)
        // en la celda bajo el cursor; tmux entra en modo scroll solo en ese panel.
        let outerPane = shell(outer + ["list-panes", "-a", "-F", "#{pane_id}"]).1.trimmingCharacters(in: .whitespacesAndNewlines)
        let wheelUp = "\u{1b}[<64;\(Int(target[2])! + 3);\(Int(target[3])! + 3)M"
        _ = shell(outer + ["send-keys", "-t", outerPane, "-l", wheelUp])
        Thread.sleep(forTimeInterval: 0.4)
        let inMode = { (pane: String) in
            shell(tmux + ["display-message", "-p", "-t", pane, "#{pane_in_mode}"]).1.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        check(inMode(target[0]) == "1" && inMode(untouched[0]) == "0",
              "la rueda hace scroll en el panel bajo el cursor y no en otro")
        _ = shell(tmux + ["send-keys", "-t", target[0], "-X", "cancel"])
        var accumulator = WheelAccumulator()
        check(accumulator.steps(deltaY: 1, precise: false) == (4, 1) && accumulator.steps(deltaY: -3, precise: false) == (5, 3),
              "cada clic de la rueda es un paso hacia arriba o abajo")
        check(accumulator.steps(deltaY: 5, precise: true).count == 0 && accumulator.steps(deltaY: 8, precise: true) == (4, 1) &&
              accumulator.steps(deltaY: -30, precise: true) == (5, 2),
              "el trackpad acumula hasta completar un paso y cambia de sentido sin arrastrar lo anterior")

        // En un Terminal.app sin color de 24 bits, tmux debe convertir a 256.
        _ = shell(outer + ["kill-server"])
        _ = shell(outer + ["new-session", "-d", "-x", "180", "-y", "48",
                           "env -u TMUX TERM_PROGRAM=Apple_Terminal TERM_PROGRAM_VERSION=455.1 bash \(TmuxScript.quote(script.path))"])
        var term = ""
        let termLimit = Date().addingTimeInterval(10)
        while Date() < termLimit, !term.hasPrefix("nsterm") {
            Thread.sleep(forTimeInterval: 0.2)
            term = shell(tmux + ["list-clients", "-F", "#{client_termname}"]).1
        }
        check(term.hasPrefix("nsterm-256color"), "conecta como nsterm: \(term)")
        check(shell(tmux + ["show-options", "-s", "terminal-overrides"]).1.contains("setrgbf@"), "quita el color de 24 bits")

        // Agregar un panel en vivo conserva los procesos existentes, incluso sin @pane_id.
        func state() -> [String: (pid: String, left: Int, top: Int)] {
            let text = shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{@agent}|#{pane_pid}|#{pane_left}|#{pane_top}"]).1
            return Dictionary(uniqueKeysWithValues: text.split(separator: "\n").map {
                let f = $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                return (f[0], (f[1], Int(f[2])!, Int(f[3])!))
            })
        }
        let before = state()
        for id in shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}"]).1.split(separator: "\n") {
            _ = shell(tmux + ["set-option", "-p", "-u", "-t", String(id), "@pane_id"])
        }
        var bigger = session
        let added = Pane(name: "nuevo", command: "pwd > '\(root.path)/new'")
        bigger.layout = session.layout.splitting(session.layout.panes[0].id, sideBySide: false, adding: added)
        let live = LiveSession(tmux: tmux)
        check(try live.apply(bigger) == 1, "agrega solo el panel nuevo")
        var after = state()
        check(after.count == 4 && before.allSatisfy { after[$0.key]?.pid == $0.value.pid }, "no reinicia paneles: \(after)")
        check(after["nuevo"]!.left == 0 && after["nuevo"]!.top > after["agente 1"]!.top, "queda debajo del agente 1: \(after)")
        check(after["agente 2"]!.left > 0 && after["agente 3"]!.top > after["agente 2"]!.top, "conserva el resto: \(after)")
        check(try live.apply(bigger) == 0, "aplicar dos veces no duplica")

        _ = shell(tmux + ["split-window", "-d", "-t", "=mi-sesion-v1:"])
        check(try live.apply(bigger) == 0, "tolera paneles abiertos a mano")
        after = state()
        check(shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:"]).1.split(separator: "\n").count == 5, "no cierra el panel manual")
        check(before.allSatisfy { after[$0.key]?.pid == $0.value.pid }, "sigue sin reiniciar: \(after)")
        let style = shell(tmux + ["show-options", "-w", "-v", "-t", "=mi-sesion-v1:", "window-style"]).1
        check(style.isEmpty, "no sombrea los paneles inactivos: \(style)")

        let pidsBeforeAdd = shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}|#{pane_pid}"]).1
        let liveOutput = root.appendingPathComponent("live-button-cwd")
        let livePane = Pane(name: "Desde espacio", command: "pwd > \(TmuxScript.quote(liveOutput.path))", folder: odd.path)
        let newPaneID = try live.addAgent(livePane, sessionName: session.tmuxName)
        check(newPaneID.hasPrefix("%"), "añade un panel a la sesión activa")
        let pidsAfterAdd = shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}|#{pane_pid}"]).1
        check(pidsBeforeAdd.split(separator: "\n").allSatisfy { pidsAfterAdd.contains(String($0)) },
              "añadir desde el espacio de trabajo conserva los procesos existentes")
        let newMetadata = shell(tmux + ["display-message", "-p", "-t", newPaneID, "#{@agent}|#{@pane_id}"]).1
        check(newMetadata.trimmingCharacters(in: .newlines) == "Desde espacio|\(livePane.id.uuidString)",
              "el panel nuevo conserva nombre e identificador")
        let liveDeadline = Date().addingTimeInterval(10)
        while Date() < liveDeadline && !FileManager.default.fileExists(atPath: liveOutput.path) {
            Thread.sleep(forTimeInterval: 0.1)
        }
        let liveCWD = (try? String(contentsOf: liveOutput, encoding: .utf8))?.trimmingCharacters(in: .newlines)
        check(liveCWD.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == odd.resolvingSymlinksInPath().path,
              "el agente nuevo se ejecuta en el proyecto elegido")
        var savedLayout = bigger
        savedLayout.appendLivePane(livePane)
        check(savedLayout.layout.panes.count == bigger.layout.panes.count + 1 &&
              savedLayout.layout.panes.last == livePane &&
              Array(savedLayout.layout.panes.dropLast()) == bigger.layout.panes,
              "la configuración guardada conserva los agentes anteriores y el nuevo")
        let invalid = Pane(name: "inválido", command: "", folder: root.appendingPathComponent("no-existe").path)
        check((try? live.addAgent(invalid, sessionName: session.tmuxName)) == nil &&
              shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}|#{pane_pid}"]).1 == pidsAfterAdd,
              "una carpeta inválida no crea ni modifica paneles")

        // Reorganizar el grid en vivo no reinicia agentes y sigue el acomodo pedido.
        func geometry() -> [(id: String, pid: String, left: Int, top: Int, width: Int, height: Int)] {
            shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}|#{pane_pid}|#{pane_left}|#{pane_top}|#{pane_width}|#{pane_height}"]).1
                .split(separator: "\n").map {
                    let f = $0.split(separator: "|").map(String.init)
                    return (f[0], f[1], Int(f[2])!, Int(f[3])!, Int(f[4])!, Int(f[5])!)
                }
        }
        let pidsBeforeArrange = Set(geometry().map(\.pid))
        let order = try live.rearrange(sessionName: session.tmuxName, as: .columns)
        var cells = geometry()
        check(Set(cells.map(\.pid)) == pidsBeforeArrange, "reorganizar no reinicia agentes")
        check(order.count == cells.count && cells.allSatisfy { $0.top == cells[0].top } && Set(cells.map(\.left)).count == cells.count,
              "columnas: todos lado a lado: \(cells)")
        try live.rearrange(sessionName: session.tmuxName, as: .rows)
        cells = geometry()
        check(cells.allSatisfy { $0.left == 0 } && Set(cells.map(\.top)).count == cells.count, "filas: todos apilados: \(cells)")
        try live.rearrange(sessionName: session.tmuxName, as: .mainLeft)
        cells = geometry()
        check(cells[0].left == 0 && cells[0].top == cells.map(\.top).min() && cells.dropFirst().allSatisfy { $0.left > cells[0].width },
              "principal a la izquierda: \(cells)")
        let firstPID = cells[0].pid
        check(try live.move(pane: cells[0].id, by: -1) == nil, "no mueve antes del primero")
        let swap = try live.move(pane: cells[0].id, by: 1)
        let moved = geometry()
        check(swap != nil && moved[0].pid == cells[1].pid && moved[1].pid == firstPID && moved[0].width == cells[0].width,
              "mover después intercambia lugar y conserva tamaños: \(moved)")
        check(Set(moved.map(\.pid)) == pidsBeforeArrange, "mover no reinicia agentes")
        try live.move(pane: cells[0].id, by: -1)
        check(geometry().map(\.pid) == cells.map(\.pid), "mover antes lo regresa a su lugar")

        // Mensaje a varios: llega solo a los paneles elegidos, entero aunque tenga varias líneas.
        let inbox = (1...3).map { root.appendingPathComponent("mensaje-\($0)").path }
        var lastPane = shell(tmux + ["new-session", "-d", "-s", "mensajes", "-x", "120", "-y", "30", "-P", "-F", "#{pane_id}",
                                     "cat > \(TmuxScript.quote(inbox[0]))"]).1.trimmingCharacters(in: .newlines)
        for path in inbox.dropFirst() {
            lastPane = shell(tmux + ["split-window", "-d", "-t", lastPane, "-P", "-F", "#{pane_id}",
                                     "cat > \(TmuxScript.quote(path))"]).1.trimmingCharacters(in: .newlines)
        }
        let messagePanes = shell(tmux + ["list-panes", "-t", "=mensajes:", "-F", "#{pane_id}"]).1.split(separator: "\n").map(String.init)
        _ = shell(tmux + ["set-option", "-p", "-t", messagePanes[0], "@agent", "Claude"])
        _ = shell(tmux + ["set-option", "-p", "-t", messagePanes[1], "@agent", "Copilot"])
        let agents = try live.agents(sessionName: "mensajes")
        check(agents.map(\.id) == messagePanes && agents.map(\.name) == ["Claude", "Copilot", "Panel 3"] &&
              agents.allSatisfy { $0.command == "cat" },
              "lista los agentes del grid con su nombre: \(agents)")
        let message = "corre los tests;\ny dime qué falló ñ"
        check(try live.send(message, to: [messagePanes[0], messagePanes[1]], sessionName: "mensajes", enter: true) == [messagePanes[0], messagePanes[1]],
              "manda el mensaje a los agentes elegidos")
        func received(_ path: String) -> String {
            let deadline = Date().addingTimeInterval(5)
            var text = ""
            while Date() < deadline {
                text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
                if text.hasSuffix("\n"), text.contains("ñ") { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return text
        }
        check(received(inbox[0]) == message + "\n" && received(inbox[1]) == message + "\n",
              "llega entero, con varias líneas, acentos y punto y coma: \(received(inbox[0]).debugDescription) \(received(inbox[1]).debugDescription)")
        check(((try? String(contentsOfFile: inbox[2], encoding: .utf8)) ?? "").isEmpty, "no llega al agente que no se eligió")
        check((try? live.send("x", to: ["%9999"], sessionName: "mensajes", enter: false)) == nil,
              "no manda nada a un panel que ya no es del grid")
        check(!shell(tmux + ["list-buffers", "-F", "#{buffer_name}"]).1.contains("muxboard-mensaje"), "no deja buffers de tmux")
        _ = shell(tmux + ["kill-session", "-t", "=mensajes"])

        let currentPID = Int32(shell(tmux + ["list-clients", "-F", "#{client_pid}"]).1.trimmingCharacters(in: .whitespacesAndNewlines))!
        let router = TmuxDropRouter(tmux: tmux)
        func select(_ id: String) throws -> LivePaneSelection {
            let geometry = shell(tmux + ["display-message", "-p", "-t", id, "#{pane_left}|#{pane_top}"]).1
                .trimmingCharacters(in: .newlines).split(separator: "|").compactMap { Int($0) }
            return try router.inspect(clientPID: currentPID, session: session.tmuxName,
                                      column: geometry[0] + 1, row: geometry[1] + 1, cols: 180, rows: 48)
        }
        let candidate = try select(newPaneID)
        check(candidate.paneID == newPaneID && candidate.savedPaneID == livePane.id &&
              candidate.displayName == livePane.name, "el clic identifica el panel y sus metadatos")
        var selectionState = LiveSelectionState()
        selectionState.begin()
        _ = selectionState.finish(candidate)
        selectionState.begin()
        check(selectionState.selected == candidate, "un segundo clic conserva visible la selección anterior")
        _ = selectionState.finish(candidate)
        check(selectionState.selected == candidate, "un segundo clic en el mismo panel mantiene su selección")
        let otherPaneID = String(pidsBeforeAdd.split(separator: "\n")[0].split(separator: "|")[0])
        let otherCandidate = try select(otherPaneID)
        selectionState.begin()
        check(selectionState.requestConfirmation() == nil,
              "espera a identificar el panel antes de confirmar mientras se procesa un clic")
        let queued = selectionState.finish(otherCandidate)
        check(queued.confirmation == otherCandidate && !queued.failed,
              "la confirmación pendiente usa el último panel seleccionado, no el anterior")
        selectionState.begin()
        _ = selectionState.requestConfirmation()
        let failed = selectionState.finish(nil)
        check(failed.confirmation == nil && failed.failed && selectionState.selected == nil,
              "no confirma ningún panel si falla la identificación")
        _ = shell(tmux + ["set-option", "-p", "-t", newPaneID, "@agent", "cambiado"])
        check((try? router.remove(candidate)) == nil &&
              shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}|#{pane_pid}"]).1 == pidsAfterAdd,
              "rechaza una selección cuya identidad cambió")
        _ = shell(tmux + ["set-option", "-p", "-t", newPaneID, "@agent", livePane.name])
        _ = shell(tmux + ["new-session", "-d", "-s", "linked"])
        _ = shell(tmux + ["link-window", "-s", candidate.windowID, "-t", "=linked:"])
        check((try? router.remove(candidate)) == nil, "no elimina un panel compartido con otra sesión")
        _ = shell(tmux + ["unlink-window", "-t", "=linked:1"])
        _ = shell(tmux + ["kill-session", "-t", "=linked"])
        _ = shell(tmux + ["send-keys", "-t", newPaneID, "sleep 30", "Enter"])
        let processDeadline = Date().addingTimeInterval(5)
        var currentCommand = ""
        while Date() < processDeadline && currentCommand != "sleep" {
            Thread.sleep(forTimeInterval: 0.1)
            currentCommand = shell(tmux + ["display-message", "-p", "-t", newPaneID, "#{pane_current_command}"])
                .1.trimmingCharacters(in: .newlines)
        }
        check(currentCommand == "sleep" && candidate.command != currentCommand,
              "simula un agente cuyo comando activo cambió después de la selección")
        let otherID = pidsBeforeAdd.split(separator: "\n")[0].split(separator: "|")[0]
        _ = shell(tmux + ["select-pane", "-t", String(otherID)])
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let testWindow = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 330, height: 200),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        let probe = AgentControlsProbe(selected: candidate, router: router)
        let host = NSHostingView(rootView: AgentControlsProbeView(probe: probe))
        testWindow.contentView = host
        func updateControls() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            host.layoutSubtreeIfNeeded()
        }
        func controlButtons(_ view: NSView) -> [NSButton] {
            let own = (view as? NSButton).map { [$0] } ?? []
            return own + view.subviews.flatMap(controlButtons)
        }
        func buttonsInOrder() -> [NSButton] {
            controlButtons(host).sorted {
                $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX
            }
        }
        func clickEvent(_ view: NSView) -> NSEvent {
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            return NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                      timestamp: 0, windowNumber: testWindow.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        updateControls()
        check(!testWindow.isVisible && buttonsInOrder().count == 1, "el control de borrado se prueba sin mostrar ventanas")
        let buttonEvent = clickEvent(buttonsInOrder()[0])
        check(!GridClickRouting.targetsTerminal(buttonEvent, terminal: probe.terminal),
              "pulsar Borrar agente no se interpreta como clic en la terminal")
        check(GridClickRouting.targetsTerminal(clickEvent(probe.terminal), terminal: probe.terminal),
              "un clic real dentro de la terminal sí selecciona el panel")
        buttonsInOrder()[0].performClick(nil)
        updateControls()
        check(probe.confirmation == candidate && buttonsInOrder().count == 2 &&
              buttonsInOrder().allSatisfy({ !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled }) && probe.removed == nil,
              "pulsar Borrar agente muestra Cancelar y Sí, borrar sin cerrar el panel")
        check(buttonsInOrder().allSatisfy { !GridClickRouting.targetsTerminal(clickEvent($0), terminal: probe.terminal) },
              "los botones de confirmación no se interpretan como clics en la terminal")
        buttonsInOrder()[0].performClick(nil)
        updateControls()
        check(probe.confirmation == nil && buttonsInOrder().count == 1 && probe.removed == nil &&
              shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}|#{pane_pid}"]).1 == pidsAfterAdd,
              "Cancelar vuelve al control sin borrar el agente")
        buttonsInOrder()[0].performClick(nil)
        updateControls()
        check(buttonsInOrder().count == 2, "la confirmación se puede abrir de nuevo")
        _ = shell(tmux + ["set-option", "-p", "-t", newPaneID, "@agent", "cambiado otra vez"])
        buttonsInOrder()[1].performClick(nil)
        updateControls()
        check(probe.confirmation == nil && probe.removed == nil && probe.removeError != nil &&
              probe.notice != nil && buttonsInOrder().count == 1 &&
              shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}|#{pane_pid}"]).1 == pidsAfterAdd,
              "muestra el error sin perder el panel cuando la identidad cambió")
        _ = shell(tmux + ["set-option", "-p", "-t", newPaneID, "@agent", livePane.name])
        probe.notice = nil
        probe.removeError = nil
        buttonsInOrder()[0].performClick(nil)
        updateControls()
        check(buttonsInOrder().count == 2, "permite volver a confirmar después de un error")
        buttonsInOrder()[1].performClick(nil)
        updateControls()
        check(probe.confirmation == nil && probe.removed == candidate && probe.removeError == nil,
              "Sí, borrar cierra el panel confirmado aunque cambie su comando activo")
        testWindow.close()
        let afterRemoval = shell(tmux + ["list-panes", "-t", "=mi-sesion-v1:", "-F", "#{pane_id}|#{pane_pid}"]).1
        check(afterRemoval.split(separator: "\n").count == pidsBeforeAdd.split(separator: "\n").count &&
              pidsBeforeAdd.split(separator: "\n").allSatisfy { afterRemoval.contains(String($0)) },
              "cierra solo el panel confirmado aunque cambie el foco y conserva los demás procesos")
        check((try? router.remove(candidate)) == nil, "rechaza un panel que ya desapareció")
        check(savedLayout.layout.removing(livePane.id) == bigger.layout,
              "quitar el agente del diseño conserva la configuración anterior")
        for id in afterRemoval.split(separator: "\n").dropFirst().map({ String($0.split(separator: "|")[0]) }) {
            _ = shell(tmux + ["kill-pane", "-t", id])
        }
        let only = try select(String(otherID))
        check((try? router.remove(only)) == nil &&
              shell(tmux + ["has-session", "-t", "=mi-sesion-v1"]).0 == 0,
              "no cierra el último panel ni termina la sesión")

        testAppearance()
        testFilePanel()
        try testIdleIndicators(root: root, socket: socket)
        try testWorktrees()
        testTmuxSessions()
        testBanks()
        try testMux()
        testVibeKey()
        try testDirectorPersistence()
        testTerminalReplies()
        testArrangements()
        try testUpdater()
        print("OK")
    }

    /// El grid no le anuncia a tmux márgenes laterales ni edición rectangular (SwiftTerm los dibuja mal).
    static func testArrangements() {
        check(GridArrangement.mosaic.counts(5).counts == [2, 2, 1], "mosaico de 5")
        check(GridArrangement.mosaic.counts(4).counts == [2, 2], "mosaico de 4")
        check(GridArrangement.twoRows.counts(3) == ([2, 1], false), "2 filas de 3")
        check(GridArrangement.mainTop.counts(4) == ([1, 3], false), "principal arriba")
        check(GridArrangement.mainLeft.counts(1).counts == [1], "un solo panel")
        let panes = (1...4).map { Pane(name: "a\($0)") }
        let layout = GridArrangement.mosaic.layout(panes)
        check(layout.panes == panes, "conserva los agentes en orden")
        let reversed = panes.reversed().map(\.id.uuidString)
        let saved = GridArrangement.columns.saved(layout, liveOrder: reversed)
        check(saved?.panes.map(\.id.uuidString) == reversed, "guarda el orden en vivo")
        check(GridArrangement.columns.saved(layout, liveOrder: Array(reversed.dropLast())) == nil, "no guarda si falta un agente")
        check(GridArrangement.columns.saved(layout, liveOrder: reversed + [""]) == nil, "no guarda si hay paneles extra")
        let swapped = GridArrangement.swapped(layout, panes[0].id.uuidString, panes[2].id.uuidString)
        check(swapped?.panes.map(\.name) == ["a3", "a2", "a1", "a4"], "intercambia dos agentes guardados")
        check(GridArrangement.swapped(layout, panes[0].id.uuidString, "") == nil, "no intercambia paneles sin guardar")

        // Arrastrar un cuadro a cualquier lugar del grid.
        check(PaneDropEdge.at(x: 0.5, y: 0.5) == .center && PaneDropEdge.at(x: 0.1, y: 0.5) == .left &&
              PaneDropEdge.at(x: 0.9, y: 0.4) == .right && PaneDropEdge.at(x: 0.5, y: 0.05) == .top &&
              PaneDropEdge.at(x: 0.6, y: 0.95) == .bottom, "zona donde se suelta")
        let (a1, a2, a3, a4) = (panes[0].id, panes[1].id, panes[2].id, panes[3].id)
        check(layout.moving(a1, onto: a4, at: .center).panes.map(\.name) == ["a4", "a2", "a3", "a1"], "al centro intercambia")
        let right = layout.moving(a1, onto: a4, at: .right)
        check(right.panes.map(\.name) == ["a2", "a3", "a4", "a1"], "a la derecha queda después: \(right.panes.map(\.name))")
        if case .split(let top) = right, case .pane(let only) = top.first {
            check(only.id == a2, "el hueco que deja se cierra")
        } else { check(false, "el hueco que deja se cierra") }
        let above = layout.moving(a3, onto: a2, at: .top)
        check(above.panes.map(\.name) == ["a1", "a3", "a2", "a4"] && above.panes.count == 4, "arriba queda antes")
        check(layout.moving(a1, onto: a1, at: .left) == layout, "soltar sobre sí mismo no cambia nada")
        check(layout.moving(UUID(), onto: a1, at: .left) == layout, "un panel desconocido no cambia nada")
        // Adónde cae el cuadro según dónde se suelta.
        let grid = CGRect(x: 18, y: 18, width: 400, height: 300)
        let frames: [UUID: CGRect] = [a1: CGRect(x: 18, y: 18, width: 196, height: 300),
                                      a2: CGRect(x: 222, y: 18, width: 196, height: 300)]
        check(PaneDropTarget.resolve(CGPoint(x: 116, y: 168), frames: frames, grid: grid, dragging: a2) == .pane(a1, .center), "al centro de otro")
        check(PaneDropTarget.resolve(CGPoint(x: 30, y: 168), frames: frames, grid: grid, dragging: a2) == .pane(a1, .left), "a la orilla de otro")
        check(PaneDropTarget.resolve(CGPoint(x: 116, y: 168), frames: frames, grid: grid, dragging: a1) == nil, "sobre sí mismo no hace nada")
        check(PaneDropTarget.resolve(CGPoint(x: 218, y: 168), frames: frames, grid: grid, dragging: a1) == nil, "sobre el divisor no hace nada")
        check(PaneDropTarget.resolve(CGPoint(x: 200, y: 330), frames: frames, grid: grid, dragging: a1) == .grid(.bottom), "en el margen de abajo")
        check(PaneDropTarget.resolve(CGPoint(x: 200, y: 600), frames: frames, grid: grid, dragging: a1) == .grid(.bottom), "más abajo del grid")
        check(PaneDropTarget.resolve(CGPoint(x: -40, y: 10), frames: frames, grid: grid, dragging: a1) == .grid(.left), "fuera a la izquierda")
        check(PaneDropTarget.grid(.bottom).applied(to: layout, moving: a4).panes == layout.movingToEdge(a4, .bottom).panes &&
              PaneDropTarget.pane(a4, .center).applied(to: layout, moving: a1) == layout.moving(a1, onto: a4, at: .center),
              "aplica el destino")
        // Soltar en la orilla del grid: ocupa toda la fila de abajo.
        let bottomRow = layout.movingToEdge(a4, .bottom)
        if case .split(let row) = bottomRow, !row.sideBySide, case .pane(let p) = row.second {
            check(p.id == a4 && row.first.panes.map(\.name) == ["a1", "a2", "a3"] && abs(row.ratio - 0.5) < 0.01,
                  "toda la fila de abajo: \(row.ratio)")
        } else { check(false, "toda la fila de abajo") }
        let rows3 = GridArrangement.rows.layout(Array(panes.prefix(3)))
        if case .split(let row) = rows3.movingToEdge(a1, .top) {
            check(abs(row.ratio - 1.0 / 3) < 0.01, "una fila más ocupa lo mismo que las otras: \(row.ratio)")
        }
        if case .split(let column) = layout.movingToEdge(a1, .left) {
            check(column.sideBySide && column.first == .pane(panes[0]), "toda la columna izquierda")
        } else { check(false, "toda la columna izquierda") }
        check(layout.movingToEdge(a1, .center) == layout && Node.pane(panes[0]).movingToEdge(a1, .bottom) == .pane(panes[0]),
              "sin orilla o con un solo panel no cambia")
        let single = Node.pane(panes[0]).moving(a1, onto: a1, at: .right)
        check(single.panes.count == 1, "un solo panel")
    }

    static func testTerminalReplies() {
        let da1 = Array("\u{1b}[?65;4;1;2;6;21;22;17;28c".utf8)
        check(Array(TerminalReplies.filter(da1[...])) == Array("\u{1b}[?62;22c".utf8),
              "la respuesta DA1 se presenta como VT220 con color")
        for other in ["\u{1b}[>65;20;1c", "\u{1b}]11;rgb:1c1c/1c1c/1c1c\u{1b}\\", "hola", "\u{1b}[?65;4x"] {
            let bytes = Array(other.utf8)
            check(Array(TerminalReplies.filter(bytes[...])) == bytes, "no toca otras respuestas: \(other.debugDescription)")
        }
    }

    /// «Actualizar Muxboard» con un GitHub de mentira (repo bare) y un build.sh falso.
    static func testUpdater() throws {
        let base = URL(fileURLWithPath: Worktrees.real(FileManager.default.temporaryDirectory.path))
            .appendingPathComponent("muxboard-update-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        for (key, value) in ["GIT_AUTHOR_NAME": "Prueba", "GIT_AUTHOR_EMAIL": "prueba@example.com",
                             "GIT_COMMITTER_NAME": "Prueba", "GIT_COMMITTER_EMAIL": "prueba@example.com",
                             "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"] { setenv(key, value, 1) }
        let fm = FileManager.default
        let seed = base + "/semilla", remote = base + "/github.git", source = base + "/codigo", other = base + "/otro"
        let install = base + "/Escritorio"
        try fm.createDirectory(atPath: seed, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: install, withIntermediateDirectories: true)
        try Worktrees.git(seed, ["init", "-q", "-b", "main"])
        // build.sh falso: anota la carpeta destino y la versión del código, como si instalara.
        try "#!/bin/bash\necho \"$1\" > \"$1/instalado\"; cat version >> \"$1/instalado\"; echo 'Versión anterior conservada en '\"$1\"'/.muxboard-install.ABC/Muxboard anterior.app'\n"
            .write(toFile: seed + "/build.sh", atomically: true, encoding: .utf8)
        try "1\n".write(toFile: seed + "/version", atomically: true, encoding: .utf8)
        try Worktrees.git(seed, ["add", "."])
        try Worktrees.git(seed, ["commit", "-q", "-m", "inicio"])
        try Worktrees.git(base, ["clone", "-q", "--bare", seed, remote])
        try Worktrees.git(base, ["clone", "-q", remote, source])
        try Worktrees.git(base, ["clone", "-q", remote, other])

        check(Updater.source(info: ["MuxboardSource": source]) == source, "reconoce la carpeta del código")
        check(Updater.source(info: ["MuxboardSource": base + "/no-existe"]) == nil && Updater.source(info: [:]) == nil,
              "sin carpeta de código no ofrece actualizar")
        check(try Updater.check(source: source).commits.isEmpty, "sin cambios en GitHub está al día")

        try "2\n".write(toFile: other + "/version", atomically: true, encoding: .utf8)
        try Worktrees.git(other, ["commit", "-q", "-am", "feat: versión 2"])
        try "3\n".write(toFile: other + "/version", atomically: true, encoding: .utf8)
        try Worktrees.git(other, ["commit", "-q", "-am", "fix: versión 3"])
        try Worktrees.git(other, ["push", "-q", "origin", "main"])
        let pending = try Updater.check(source: source)
        check(pending.commits == ["fix: versión 3", "feat: versión 2"] && pending.upstream == "origin/main",
              "encuentra los commits nuevos de GitHub: \(pending)")

        try "local\n".write(toFile: source + "/version", atomically: true, encoding: .utf8)
        check(Updater.blocker(source: source) != nil && (try? Updater.update(source: source, installDir: install)) == nil &&
              !fm.fileExists(atPath: install + "/instalado"),
              "no actualiza si el código tiene cambios sin commit")
        try Worktrees.git(source, ["checkout", "--", "version"])
        try "nota\n".write(toFile: source + "/nota-sin-seguimiento.txt", atomically: true, encoding: .utf8)
        check(Updater.blocker(source: source) == nil, "un archivo nuevo sin seguimiento no impide actualizar")

        let output = try Updater.update(source: source, installDir: install)
        check((try? String(contentsOfFile: install + "/instalado", encoding: .utf8)) == install + "\n3\n",
              "baja los cambios y compila con el destino de la app")
        check(try Updater.check(source: source).commits.isEmpty, "después de actualizar queda al día")
        check(Updater.previousInstall(in: output) == install + "/.muxboard-install.ABC",
              "encuentra la copia anterior para mandarla a la Papelera")
        check(Updater.previousInstall(in: "Versión anterior conservada en /Users/x/Documentos/Muxboard anterior.app") == nil,
              "solo manda a la Papelera carpetas de instalación de Muxboard")

        try "#!/bin/bash\necho 'error: falló la compilación'; exit 1\n".write(toFile: other + "/build.sh", atomically: true, encoding: .utf8)
        try Worktrees.git(other, ["commit", "-q", "-am", "rompe build"])
        try Worktrees.git(other, ["push", "-q", "origin", "main"])
        _ = try Updater.check(source: source)
        var failure = ""
        do { try Updater.update(source: source, installDir: install) } catch { failure = error.localizedDescription }
        check(failure.contains("no se pudo compilar") && failure.contains("falló la compilación") &&
              (try? String(contentsOfFile: install + "/instalado", encoding: .utf8)) == install + "\n3\n",
              "si la compilación falla lo explica y la app instalada no cambia: \(failure)")
    }

    /// Selector de grids: separa guardadas, de Muxboard sin guardar y otras de tmux (servidor aislado).
    static func testTmuxSessions() {
        let tmux = ["tmux", "-L", "muxboard-test-grupos-\(ProcessInfo.processInfo.processIdentifier)", "-f", "/dev/null"]
        defer { _ = shell(tmux + ["kill-server"]) }
        check(TmuxSessions.list(tmux: tmux).isEmpty, "sin servidor tmux no hay sesiones")
        for name in ["guardada", "huerfana", "mia", TmuxSessions.shell] { _ = shell(tmux + ["new-session", "-d", "-s", name]) }
        _ = shell(tmux + ["split-window", "-t", "=huerfana:"])
        for target in ["=guardada:", "=huerfana:"] {
            for id in shell(tmux + ["list-panes", "-t", target, "-F", "#{pane_id}"]).1.split(separator: "\n") {
                _ = shell(tmux + ["set-option", "-p", "-t", String(id), "@pane_id", UUID().uuidString])
            }
        }
        let live = TmuxSessions.list(tmux: tmux)
        check(live == [TmuxSessionInfo(name: "guardada", panes: 1, fromMuxboard: true),
                       TmuxSessionInfo(name: "huerfana", panes: 2, fromMuxboard: true),
                       TmuxSessionInfo(name: "mia", panes: 1, fromMuxboard: false)],
              "lista las sesiones con sus paneles y si las creó Muxboard, sin la terminal flotante: \(live)")
        let groups = TmuxSessions.group(live, saved: ["guardada", "no-corre"])
        check(groups.saved.map(\.name) == ["guardada"] && groups.unsaved.map(\.name) == ["huerfana"] &&
              groups.others.map(\.name) == ["mia"],
              "separa guardadas, corriendo sin guardar y otras sesiones de tmux")
    }

    /// Bancos de proyectos: migración de la lista anterior, cambios y a qué proyecto pertenece cada sesión.
    /// El comando mux en un servidor tmux aislado: listar, leer, mensajes, preguntas y el director.
    static func testMux() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("muxboard-mux-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let socket = "muxboard-test-mux-\(ProcessInfo.processInfo.processIdentifier)"
        let tmux = ["tmux", "-L", socket, "-f", "/dev/null"]
        defer {
            _ = shell(tmux + ["kill-server"])
            try? FileManager.default.removeItem(at: root)
        }
        let tmuxPath = shell(["which", "tmux"]).1.trimmingCharacters(in: .whitespacesAndNewlines)
        let mux = try Mux.install(tmux: tmuxPath, root: root)
        check(FileManager.default.isExecutableFile(atPath: mux.path) && mux.path.hasSuffix("bin/mux"), "instala el comando mux")
        check(shell(["bash", "-n", mux.path]).0 == 0, "el comando mux es un script válido")

        func inbox(_ name: String) -> String { root.appendingPathComponent(name).path }
        let director = shell(tmux + ["new-session", "-d", "-s", "equipo", "-x", "160", "-y", "50", "-c", root.path, "-P", "-F", "#{pane_id}",
                                     "cat > \(TmuxScript.quote(inbox("director")))"]).1.trimmingCharacters(in: .newlines)
        func split(_ command: String) -> String {
            let id = shell(tmux + ["split-window", "-d", "-t", director, "-c", root.path, "-P", "-F", "#{pane_id}", command]).1
                .trimmingCharacters(in: .newlines)
            _ = shell(tmux + ["select-layout", "-t", director, "tiled"])
            return id
        }
        let first = split("cat > \(TmuxScript.quote(inbox("uno")))")
        let second = split("cat > \(TmuxScript.quote(inbox("dos")))")
        let busy = split("while [ ! -e \(TmuxScript.quote(inbox("listo"))) ]; do echo trabajando; sleep 0.2; done; cat > \(TmuxScript.quote(inbox("ocupado")))")
        for (pane, name) in [(director, "director"), (first, "Agente 1"), (second, "Agente 2"), (busy, "Ocupado")] {
            _ = shell(tmux + ["set-option", "-p", "-t", pane, "@agent", name])
        }
        let socketPath = shell(tmux + ["display-message", "-p", "#{socket_path}"]).1.trimmingCharacters(in: .newlines)

        func run(_ pane: String?, _ args: [String], env extra: [String: String] = [:]) -> (status: Int32, output: String) {
            let process = Process()
            process.executableURL = mux
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["TMUX"] = nil
            env["TMUX_PANE"] = nil
            if let pane {
                env["TMUX"] = "\(socketPath),0,0"
                env["TMUX_PANE"] = pane
            } else {
                // Nunca el servidor tmux real del usuario.
                env["MUX_SOCK"] = root.appendingPathComponent("sin-servidor").path
            }
            env["MUX_QUIET"] = "1"
            env.merge(extra) { _, new in new }
            process.environment = env
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try! process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }
        func contents(_ name: String, containing text: String, seconds: Double = 8) -> String {
            let deadline = Date().addingTimeInterval(seconds)
            var value = ""
            while Date() < deadline {
                value = (try? String(contentsOfFile: inbox(name), encoding: .utf8)) ?? ""
                if value.contains(text) { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return value
        }

        let noServer = run(nil, ["list"])
        check(noServer.status != 0 && noServer.output.contains("no puedo conectarme a tmux"), "avisa si no alcanza a tmux: \(noServer.output)")
        let outside = run(nil, ["list"], env: ["MUX_SOCK": socketPath])
        check(outside.status != 0 && outside.output.contains("solo funciona dentro"), "fuera de un panel explica que solo funciona en uno: \(outside.output)")
        let who = run(director, ["whoami"]).output
        check(who.contains("«director» (\(director))") && who.contains("«equipo»"), "sabe quién es y en qué grid vive: \(who)")
        let listed = run(director, ["list"]).output
        check(listed.contains("- director (tú) [\(director)]") && listed.contains("- Agente 1 [\(first)]") &&
              listed.contains("- Agente 2 [\(second)]") && listed.contains(root.path),
              "lista a los agentes con su panel y su carpeta: \(listed)")
        let unknown = run(director, ["send", "Nadie", "hola"])
        check(unknown.status != 0 && unknown.output.contains("no hay ningún agente llamado «Nadie»"), "avisa si el agente no existe")
        check(run(director, ["send", "director", "hola"]).output.contains("ese eres tú"), "no se manda mensajes a sí mismo")

        // Director: se le explica que vive en tmux y cómo hablar con los demás.
        let live = LiveSession(tmux: tmux)
        check(try live.toggleDirector(pane: director, sessionName: "equipo", mux: mux.path), "marca al agente como director")
        let briefing = contents("director", containing: "sigue con lo que estabas haciendo")
        check(briefing.contains("Ahora eres el DIRECTOR") && briefing.contains("tu nombre es «director»") &&
              ["«Agente 1»", "«Agente 2»", "«Ocupado»"].allSatisfy(briefing.contains) && briefing.contains(TmuxScript.quote(mux.path) + " ask"),
              "el director recibe sus instrucciones: \(briefing.debugDescription)")
        check(try live.role(pane: director) == "director" && run(director, ["whoami"]).output.contains("Rol: director"),
              "el panel queda marcado como director")
        check(try live.toggleDirector(pane: first, sessionName: "equipo", mux: mux.path) &&
              (try live.role(pane: director)).isEmpty &&
              contents("director", containing: "Ya no eres el director").contains("Ya no eres el director"),
              "solo hay un director por grid")
        check(try !live.toggleDirector(pane: first, sessionName: "equipo", mux: mux.path) && live.role(pane: first).isEmpty,
              "se le puede quitar el rol")
        check(try live.toggleDirector(pane: director, sessionName: "equipo", mux: mux.path), "vuelve a ser director")
        _ = contents("uno", containing: "Ya no eres el director")

        // Mensaje: llega entero, con quién lo manda y cómo contestarle.
        let sent = run(director, ["send", "agente 1", "revisa los tests;\ny dime ñ"])
        check(sent.status == 0 && sent.output.contains("«Agente 1»"), "deja el mensaje en el buzón: \(sent.output)")
        let got = contents("uno", containing: "send \"director\"")
        check(got.contains("[mensaje de director] revisa los tests;\ny dime ñ\n(Para contestarle: \"\(mux.path)\" send \"director\""),
              "el mensaje llega entero y con remitente: \(got.debugDescription)")
        let read = run(director, ["read", "Agente 1", "--lineas", "200"]).output
        check(read.contains("revisa los tests;"), "lee la pantalla de otro agente: \(read.debugDescription)")

        // El buzón espera a que el agente esté libre.
        check(run(director, ["send", "Ocupado", "cuando puedas"], env: ["MUX_QUIET": "2"]).status == 0, "deja un mensaje a un agente ocupado")
        Thread.sleep(forTimeInterval: 1.5)
        check(!shell(tmux + ["capture-pane", "-p", "-t", busy]).1.contains("[mensaje de director]"),
              "no interrumpe a un agente que está trabajando")
        FileManager.default.createFile(atPath: inbox("listo"), contents: nil)
        check(contents("ocupado", containing: "cuando puedas", seconds: 15).contains("[mensaje de director] cuando puedas"),
              "lo entrega cuando el agente queda libre")

        // Pregunta con respuesta a tiempo.
        let asking = Process()
        asking.executableURL = mux
        asking.arguments = ["ask", "--espera", "15", "Agente 2", "¿qué cambiaste?"]
        var env = ProcessInfo.processInfo.environment
        env["TMUX"] = "\(socketPath),0,0"
        env["TMUX_PANE"] = director
        env["MUX_QUIET"] = "1"
        asking.environment = env
        let answer = Pipe()
        asking.standardOutput = answer
        try asking.run()
        let question = contents("dos", containing: "tu respuesta")
        let id = question.components(separatedBy: "[pregunta #").dropFirst().first?.prefix(4) ?? ""
        check(question.contains("de director] ¿qué cambiaste?") && Int(id) != nil, "la pregunta llega con su número: \(question.debugDescription)")
        let replied = run(second, ["reply", String(id), "el login, y pasan los tests"])
        check(replied.status == 0 && replied.output.contains("«director»"), "contesta la pregunta: \(replied.output)")
        let output = String(decoding: answer.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        asking.waitUntilExit()
        check(output.contains("Respuesta de «Agente 2»:\nel login, y pasan los tests"), "el director recibe la respuesta: \(output)")
        check(run(second, ["reply", String(id), "otra vez"]).output.contains("no hay ninguna pregunta"), "una pregunta se contesta una vez")

        // Sin las variables de tmux (agentes que limpian el entorno): encuentra su panel por sus procesos padre.
        let bare = split("env -u TMUX -u TMUX_PANE MUX_SOCK=\(TmuxScript.quote(socketPath)) \(TmuxScript.quote(mux.path)) whoami > \(TmuxScript.quote(inbox("sin-variables"))); cat")
        let bareWho = contents("sin-variables", containing: "grid")
        check(bareWho.contains("(\(bare)) en el grid «equipo»"), "sin TMUX encuentra su panel: \(bareWho)")
        _ = shell(tmux + ["kill-pane", "-t", bare])

        // Pregunta que se responde tarde: la respuesta llega como mensaje al panel del director.
        let late = run(director, ["ask", "--espera", "1", "Agente 2", "¿y la rama?"])
        check(late.output.contains("aún no responde"), "avisa cuando la respuesta tarda: \(late.output)")
        let lateQuestion = contents("dos", containing: "¿y la rama?")
        let lateID = lateQuestion.components(separatedBy: "[pregunta #").last?.prefix(4) ?? ""
        let noEnv = run(nil, ["reply", String(lateID), "feat/login"], env: ["MUX_SOCK": socketPath])
        check(noEnv.status == 0 && noEnv.output.contains("«director»"), "contesta con solo el número, aunque no sepa su panel: \(noEnv.output)")
        check(contents("director", containing: "feat/login").contains("[respuesta de Agente 2 a tu pregunta #\(lateID)] feat/login"),
              "la respuesta tardía llega al panel del director")

        // Límite de mensajes para que dos agentes no se queden contestándose sin fin.
        let flood = run(director, ["send", "--todos", "uno más"], env: ["MUX_LIMIT": "3"])
        check(flood.status != 0 && flood.output.contains("demasiados mensajes"), "limita los mensajes por minuto: \(flood.output)")
        let everyone = run(director, ["send", "--todos", "junta"])
        check(everyone.status == 0 && everyone.output.components(separatedBy: "Mensaje para").count == 4,
              "--todos les escribe a todos menos a él: \(everyone.output)")
        check(contents("dos", containing: "junta").contains("[mensaje de director] junta"), "llega a todos")
        check(!shell(tmux + ["list-buffers", "-F", "#{buffer_name}"]).1.contains("mux-"), "no deja buffers de tmux")

        // Guardar una sesión que corre sin guardar: se leen sus paneles y su acomodo.
        let a = Pane(name: "A"), b = Pane(name: "B"), c = Pane(name: "C")
        let parsed = LiveSession.parseLayout("b25d,160x50,0,0{80x50,0,0,1,79x50,81,0[79x25,81,0,2,79x24,81,26,3]}",
                                             panes: ["1": a, "2": b, "3": c])
        var shape = ""
        if case .split(let outer)? = parsed, case .split(let inner) = outer.second {
            shape = "\(outer.sideBySide) \(outer.ratio) \(inner.sideBySide) \(inner.ratio)"
        }
        check(shape == "true 0.5 false 0.5" && parsed?.panes == [a, b, c],
              "lee el acomodo de tmux: \(String(describing: parsed))")
        let json = LiveSession.parseLayout(#"{"V":2,"L":{"t":"h","w":160,"h":50,"x":0,"y":0,"c":[{"t":"p","w":80,"h":50,"x":0,"y":0,"i":0,"I":"%1"},{"t":"v","w":79,"h":50,"x":81,"y":0,"c":[{"t":"p","w":79,"h":25,"x":81,"y":0,"i":1,"I":"%2"},{"t":"p","w":79,"h":24,"x":81,"y":26,"i":2,"I":"%3"}]}]}}"#,
                                           panes: ["1": a, "2": b, "3": c])
        var jsonShape = ""
        if case .split(let outer)? = json, case .split(let inner) = outer.second {
            jsonShape = "\(outer.sideBySide) \(outer.ratio) \(inner.sideBySide) \(inner.ratio)"
        }
        check(jsonShape == "true 0.5 false 0.5" && json?.panes == [a, b, c], "lee el acomodo en JSON de tmux 3.8: \(String(describing: json))")
        let listedAgain = run(director, ["list"]).output
        check(listedAgain.contains("- director (tú) (director) [\(director)] · ") && listedAgain.contains("· cat · ") && listedAgain.contains(root.path),
              "list muestra el rol, el programa y la carpeta: \(listedAgain)")
        check(LiveSession.parseLayout("b25d,10x10,0,0,9", panes: [:]) == nil && LiveSession.parseLayout("basura", panes: [:]) == nil,
              "no inventa un diseño si no lo entiende")
        let captured = try live.capture(sessionName: "equipo")
        check(Set(captured.panes.map(\.name)) == ["director", "Agente 1", "Agente 2", "Ocupado"] &&
              captured.panes.allSatisfy { $0.folder.hasSuffix(root.path) },
              "captura los agentes de la sesión con su carpeta: \(captured.panes)")
        let marks = shell(tmux + ["list-panes", "-t", "=equipo:", "-F", "#{@pane_id}"]).1.split(separator: "\n").map(String.init)
        check(Set(marks) == Set(captured.panes.map(\.id.uuidString)), "marca los paneles para reconocerlos en vivo")
        var adopted = Session(name: "equipo", layout: captured)
        adopted.folder = root.path
        check(try live.apply(adopted) == 0, "aplicar en vivo la sesión capturada no abre paneles de más")
    }

    /// El director se guarda con la sesión, vuelve al crear el grid y se ve en el título del panel.
    static func testDirectorPersistence() throws {
        let old = #"{"id":"3C0A4A9E-6A53-4C2B-9E0B-5B1B7F2E8D11","name":"Viejo","command":"","folder":""}"#
        let decoded = try JSONDecoder().decode(Pane.self, from: Data(old.utf8))
        check(decoded.role == nil && decoded.name == "Viejo", "director: lee sesiones guardadas antes de tener rol")
        let boss = Pane(name: "Jefe", command: "cat", role: Pane.director)
        let helper = Pane(name: "Ayudante", command: "cat")
        let again = try JSONDecoder().decode(Pane.self, from: JSONEncoder().encode(boss))
        check(again.role == Pane.director, "director: el rol se guarda en la sesión")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("muxboard-director-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let socket = "muxboard-test-director-\(ProcessInfo.processInfo.processIdentifier)"
        let tmux = ["tmux", "-L", socket, "-f", "/dev/null"]
        defer {
            _ = shell(tmux + ["kill-server"])
            try? FileManager.default.removeItem(at: root)
        }
        let session = Session(name: "director-test", layout: Node.grid([1, 1], reusing: [boss, helper]))
        let script = root.appendingPathComponent("grid.sh")
        let text = TmuxScript.build(session, tmux: tmux, attach: false)
        check(text.components(separatedBy: "@role director").count == 2, "director: el script marca solo a un agente")
        try text.write(to: script, atomically: true, encoding: .utf8)
        check(shell(["bash", script.path]).0 == 0, "director: crea el grid aislado")
        let rows = shell(tmux + ["list-panes", "-t", "=director-test:", "-F", "#{@agent}\t#{@role}"]).1
        let lines = rows.split(separator: "\n").map(String.init)
        check(lines.contains("Jefe\tdirector") && lines.contains("Ayudante\t"),
              "director: al crear el grid el agente guardado vuelve a ser director")
        let title = shell(tmux + ["list-panes", "-t", "=director-test:", "-F",
                                  "#{E:pane-border-format}"]).1
        check(title.contains("Jefe ♛") && !title.contains("Ayudante ♛"), "director: el título del panel muestra ♛ al director")
        let captured = try LiveSession(tmux: tmux).capture(sessionName: "director-test")
        check(captured.panes.first { $0.name == "Jefe" }?.role == Pane.director
              && captured.panes.first { $0.name == "Ayudante" }?.role == nil, "director: al adoptar un grid lee quién es el director")

        let window = shell(tmux + ["display-message", "-p", "-t", "=director-test:", "#{window_id}"]).1.trimmingCharacters(in: .newlines)
        _ = shell(tmux + ["set-option", "-w", "-t", window, "pane-border-format", TmuxScript.previousPaneBorderFormats[1]])
        try TmuxDropRouter(tmux: tmux).enableIdleIndicator(session: "director-test")
        check(shell(tmux + ["show-options", "-w", "-v", "-t", window, "pane-border-format"]).1
                .trimmingCharacters(in: .newlines) == TmuxScript.paneBorderFormat,
              "director: los grids abiertos con la versión anterior muestran la corona al reconectar")
    }

    static func testVibeKey() {
        let keys: [(UInt32, VibeKeyControl)] = [(0x2C, .voice), (0x28, .confirm), (0x29, .cancel),
                                                (0x04, .knobLeft), (0x05, .knobRight), (0x2A, .knobPress)]
        check(keys.allSatisfy { VibeKeyMap.control(usage: $0.0) == $0.1 }, "Vibe Key: reconoce sus 6 teclas de fábrica")
        check(VibeKeyMap.control(usage: 0x06) == nil && VibeKeyMap.control(usage: 0xE0) == nil, "Vibe Key: ignora otras teclas")
        check(VibeKeyMap.defaults.count == VibeKeyControl.allCases.count, "Vibe Key: cada control tiene una acción de inicio")
        check(VibeKeyMap.repeats(.keys(VibeKeyStroke(tmux: "Space", label: "Espacio"))) && !VibeKeyMap.repeats(.nextAgent)
              && !VibeKeyMap.repeats(.zoom), "Vibe Key: solo las teclas se repiten al mantener el botón")

        // Teclas grabadas desde el teclado de la Mac.
        func stroke(_ code: UInt16, _ chars: String?, ctrl: Bool = false, opt: Bool = false, shift: Bool = false, cmd: Bool = false) -> VibeKeyStroke? {
            VibeKeyMap.stroke(keyCode: code, characters: chars, control: ctrl, option: opt, shift: shift, command: cmd)
        }
        check(stroke(8, "c", ctrl: true) == VibeKeyStroke(tmux: "C-c", label: "⌃C"), "Vibe Key: graba ⌃C")
        check(stroke(49, " ") == VibeKeyStroke(tmux: "Space", label: "Espacio"), "Vibe Key: graba Espacio")
        check(stroke(48, "\t", shift: true) == VibeKeyStroke(tmux: "BTab", label: "⇧Tab"), "Vibe Key: graba ⇧Tab")
        check(stroke(126, nil, opt: true)?.tmux == "M-Up", "Vibe Key: graba ⌥↑")
        check(stroke(0, "A", shift: true) == VibeKeyStroke(tmux: "A", label: "A"), "Vibe Key: graba una letra mayúscula")
        check(stroke(41, ";")?.tmux == "\\;", "Vibe Key: escapa el «;» para tmux")
        check(stroke(8, "c", cmd: true) == nil, "Vibe Key: rechaza ⌘ porque no llega a la terminal")

        // La configuración se guarda y se completa con las acciones de inicio.
        let suite = "muxboard-test-vibe-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var custom = VibeKeyMap.defaults
        custom[.knobPress] = .nothing
        custom[.cancel] = .keys(VibeKeyStroke(tmux: "C-c", label: "⌃C"))
        VibeKeyMap.save(custom, defaults)
        check(VibeKeyMap.load(defaults) == custom, "Vibe Key: guarda y lee la configuración")
        defaults.set(try! JSONEncoder().encode(["knobLeft": VibeKeyAction.zoom]), forKey: VibeKey.bindingsKey)
        let partial = VibeKeyMap.load(defaults)
        check(partial[.knobLeft] == .zoom && partial[.voice] == VibeKeyMap.defaults[.voice],
              "Vibe Key: los controles sin configurar usan su acción de inicio")

        let socket = "muxboard-test-vibe-\(ProcessInfo.processInfo.processIdentifier)"
        let tmux = ["tmux", "-L", socket, "-f", "/dev/null"]
        defer { _ = shell(tmux + ["kill-server"]) }
        let first = shell(tmux + ["new-session", "-d", "-s", "vibe", "-x", "120", "-y", "40", "-P", "-F", "#{pane_id}", "cat"]).1
            .trimmingCharacters(in: .newlines)
        let second = shell(tmux + ["split-window", "-t", first, "-P", "-F", "#{pane_id}", "cat"]).1.trimmingCharacters(in: .newlines)
        func apply(_ action: VibeKeyAction) {
            for args in VibeKeyMap.commands(action, session: "vibe") { _ = shell(tmux + args) }
        }
        func active() -> String { shell(tmux + ["display-message", "-p", "-t", "vibe", "#{pane_id}"]).1.trimmingCharacters(in: .newlines) }
        func zoomed() -> Bool { shell(tmux + ["display-message", "-p", "-t", "vibe", "#{window_zoomed_flag}"]).1.hasPrefix("1") }
        check(VibeKeyMap.commands(.nothing, session: "vibe").isEmpty, "Vibe Key: «Nada» no manda nada a tmux")
        check(active() == second, "Vibe Key: el grid de prueba empieza en el segundo panel")
        apply(.nextAgent)
        check(active() == first, "Vibe Key: «Siguiente agente» pasa al siguiente")
        apply(.previousAgent)
        check(active() == second, "Vibe Key: «Agente anterior» regresa")
        apply(.zoom)
        check(zoomed(), "Vibe Key: «Agrandar» agranda al agente")
        apply(.zoom)
        check(!zoomed(), "Vibe Key: otra vez lo regresa al grid")
        let space = VibeKeyAction.keys(VibeKeyStroke(tmux: "Space", label: "Espacio"))
        apply(space); apply(space)
        _ = shell(tmux + ["send-keys", "-t", second, "-l", "x"])
        apply(.keys(VibeKeyStroke(tmux: "Enter", label: "Enter")))
        usleep(300_000)
        let screen = shell(tmux + ["capture-pane", "-p", "-t", second]).1
        check(screen.contains("  x"), "Vibe Key: las teclas llegan al agente seleccionado")
        check(!shell(tmux + ["capture-pane", "-p", "-t", first]).1.contains("x"), "Vibe Key: no escribe en los otros agentes")
        apply(.keys(stroke(8, "c", ctrl: true)!))
        usleep(300_000)
        let panes = shell(tmux + ["list-panes", "-t", "vibe", "-F", "#{pane_id}"]).1
        check(!panes.contains(second) && panes.contains(first), "Vibe Key: una tecla grabada (⌃C) interrumpe al agente seleccionado")

        // Scroll con la perilla: sin mouse en el programa, tmux recorre el historial del panel.
        _ = shell(tmux + ["respawn-pane", "-k", "-t", first, "seq 1 300; cat"])
        usleep(400_000)
        func state() -> VibeKeyPaneState {
            VibeKeyPaneState(output: shell(tmux + ["display-message", "-p", "-t", "vibe:.", VibeKeyPaneState.format]).1)
        }
        func scroll(_ up: Bool) { for args in VibeKeyMap.scroll(up: up, session: "vibe", state: state()) { _ = shell(tmux + args) } }
        func position() -> Int { Int(shell(tmux + ["display-message", "-p", "-t", "vibe:.", "#{scroll_position}"]).1
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1 }
        check(!state().inCopyMode, "Vibe Key: el panel empieza sin modo historial")
        scroll(false)
        check(!state().inCopyMode, "Vibe Key: scroll abajo al final no hace nada")
        scroll(true); scroll(true)
        check(state().inCopyMode && position() == 6, "Vibe Key: scroll arriba recorre el historial 3 renglones por vuelta")
        scroll(false)
        check(position() == 3, "Vibe Key: scroll abajo regresa")
        scroll(false)
        usleep(200_000)
        check(!state().inCopyMode, "Vibe Key: al llegar al final sale solo del historial")
        check(VibeKeyMap.commands(.scrollUp, session: "vibe").isEmpty && VibeKeyMap.commands(.showMuxboard, session: "vibe").isEmpty,
              "Vibe Key: el scroll y traer Muxboard no usan los comandos fijos")
        let wheelSGR = VibeKeyMap.scroll(up: true, session: "s", state: VibeKeyPaneState(mouse: true, sgr: true))
        check(wheelSGR == [["send-keys", "-t", "s:.", "-l", "\u{1b}[<64;1;1M"]], "Vibe Key: si el programa usa el mouse le manda la rueda (SGR)")
        let wheelOld = VibeKeyMap.scroll(up: false, session: "s", state: VibeKeyPaneState(mouse: true))
        check(wheelOld == [["send-keys", "-t", "s:.", "-l", "\u{1b}[Ma!!"]], "Vibe Key: rueda en el formato de mouse antiguo")
        check(VibeKeyMap.scroll(up: true, steps: 4, session: "s", state: VibeKeyPaneState()).first?.contains("12") == true
              && VibeKeyMap.scroll(up: true, steps: 4, session: "s", state: VibeKeyPaneState()).count == 1,
              "Vibe Key: varias vueltas juntas van en un solo comando de tmux")
        check(VibeKeyMap.scroll(up: true, steps: 3, session: "s", state: VibeKeyPaneState(mouse: true, sgr: true)).first?.last
              == String(repeating: "\u{1b}[<64;1;1M", count: 3), "Vibe Key: varias vueltas de rueda van juntas")
        check(VibeKeyMap.scroll(up: false, steps: 0, session: "s", state: VibeKeyPaneState(inCopyMode: true)).isEmpty,
              "Vibe Key: sin vueltas pendientes no manda nada")
        _ = shell(tmux + ["copy-mode", "-t", "vibe:."])
        for args in VibeKeyMap.scroll(up: true, steps: 5, session: "vibe", state: state()) { _ = shell(tmux + args) }
        check(position() == 15, "Vibe Key: 5 vueltas juntas recorren 15 renglones")
        for args in VibeKeyMap.scrollToBottom(session: "vibe", state: state()) { _ = shell(tmux + args) }
        check(!state().inCopyMode, "Vibe Key: «Ir al final» sale del historial y regresa abajo")
        check(VibeKeyMap.scrollToBottom(session: "vibe", state: state()).isEmpty, "Vibe Key: «Ir al final» ya abajo no hace nada")
        check(VibeKeyMap.scrollToBottom(session: "s", state: VibeKeyPaneState(mouse: true, sgr: true)).first?.last
              == String(repeating: "\u{1b}[<65;1;1M", count: 200), "Vibe Key: «Ir al final» baja la rueda en programas con mouse")
        check(VibeKeyMap.commands(.scrollBottom, session: "s").isEmpty, "Vibe Key: «Ir al final» depende del panel")
        check(VibeKeyPaneState(output: "1 0 1\n") == VibeKeyPaneState(inCopyMode: true, mouse: false, sgr: true),
              "Vibe Key: lee el estado del panel")

        // Combinaciones de dos botones.
        var chords = VibeKeyChords()
        check(chords.press(.confirm) == [.fire(.confirm, held: true)] && chords.release(.confirm) == [.stop(.confirm)],
              "Vibe Key: sin combinaciones un botón responde al instante")
        chords.active = [.confirmCancel]
        check(chords.press(.voice) == [.fire(.voice, held: true)], "Vibe Key: un botón sin combinación no espera")
        _ = chords.release(.voice)
        check(chords.press(.confirm) == [.wait(.confirm)], "Vibe Key: un botón con combinación espera a su pareja")
        check(chords.press(.cancel) == [.combo(.confirmCancel)], "Vibe Key: los dos juntos hacen la combinación")
        check(chords.release(.confirm).isEmpty && chords.release(.cancel).isEmpty, "Vibe Key: al soltar la combinación no hace nada más")
        check(chords.press(.cancel) == [.wait(.cancel)] && chords.release(.cancel) == [.fire(.cancel, held: false)],
              "Vibe Key: un toque rápido hace la acción del botón al soltarlo")
        check(chords.press(.cancel) == [.wait(.cancel)] && chords.timeout(.cancel) == [.fire(.cancel, held: true)]
              && chords.release(.cancel) == [.stop(.cancel)], "Vibe Key: si nadie llega, hace la acción del botón y puede repetir")
        check(chords.press(.confirm) == [.wait(.confirm)] && chords.press(.knobRight) == [.fire(.confirm, held: true), .fire(.knobRight, held: true)],
              "Vibe Key: otro control mientras espera hace que el botón vaya solo")
        check(chords.timeout(.confirm).isEmpty, "Vibe Key: el aviso viejo de espera ya no hace nada")
        _ = chords.release(.confirm); _ = chords.release(.knobRight)
        chords.active = [.voiceConfirm, .confirmCancel]
        check(chords.press(.voice) == [.wait(.voice)] && chords.press(.cancel) == [.fire(.voice, held: true), .wait(.cancel)],
              "Vibe Key: una pareja sin combinación no se junta")
        check(VibeKeyCombo.of(.cancel, .confirm) == .confirmCancel && VibeKeyCombo.of(.voice, .knobLeft) == nil, "Vibe Key: reconoce las parejas")
        check(VibeKeyMap.comboDefaults[.confirmCancel] == .showMuxboard, "Vibe Key: palomita + tache trae Muxboard al frente de inicio")
        VibeKeyMap.saveCombos([.voiceCancel: .zoom], defaults)
        let loaded = VibeKeyMap.loadCombos(defaults)
        check(loaded[.voiceCancel] == .zoom && loaded[.confirmCancel] == .showMuxboard, "Vibe Key: guarda las combinaciones")
        check(VibeKeyAction.Kind.allCases.allSatisfy { VibeKeyAction(kind: $0).kind == $0 }, "Vibe Key: cada opción del menú crea su acción")

        // Botón sostenido + perilla.
        var hold = VibeKeyChords()
        hold.holders = [.confirm]
        check(hold.press(.confirm).isEmpty, "Vibe Key: un botón con algo al sostenerlo no hace nada al presionarlo")
        check(hold.press(.knobRight) == [.turn(.confirm, forward: true)] && hold.release(.knobRight) == [.stop(.knobRight)]
              && hold.press(.knobLeft) == [.turn(.confirm, forward: false)], "Vibe Key: sostenido, la perilla cambia de ventana hacia los dos lados")
        _ = hold.release(.knobLeft)
        check(hold.press(.knobPress).isEmpty, "Vibe Key: sostenido, presionar la perilla no hace nada")
        _ = hold.release(.knobPress)
        check(hold.release(.confirm) == [.endHold(.confirm)], "Vibe Key: al soltar después de girar termina el cambio de ventana, sin Enter")
        check(hold.press(.confirm).isEmpty && hold.release(.confirm) == [.fire(.confirm, held: false)],
              "Vibe Key: un toque sin girar hace la acción del botón al soltarlo")
        check(hold.press(.knobRight) == [.fire(.knobRight, held: true)], "Vibe Key: sin botón sostenido la perilla hace lo suyo")
        _ = hold.release(.knobRight)
        hold.active = [.confirmCancel]
        check(hold.press(.confirm) == [.wait(.confirm)] && hold.timeout(.confirm).isEmpty,
              "Vibe Key: sostenido con combinación, el tiempo de espera no hace su acción")
        check(hold.press(.knobRight) == [.turn(.confirm, forward: true)], "Vibe Key: y la perilla sigue cambiando de ventana")
        _ = hold.release(.knobRight)
        check(hold.release(.confirm) == [.endHold(.confirm)], "Vibe Key: soltar termina el cambio")
        check(hold.press(.confirm) == [.wait(.confirm)] && hold.press(.cancel) == [.combo(.confirmCancel)]
              && hold.release(.confirm).isEmpty && hold.release(.cancel).isEmpty, "Vibe Key: la combinación le gana a sostener")
        check(hold.press(.voice) == [.fire(.voice, held: true)], "Vibe Key: los botones sin nada al sostenerlos no cambian")
        _ = hold.release(.voice)
        check(VibeKeyMap.holdDefaults[.confirm] == .windows && VibeKeyMap.holdDefaults[.voice] == .nothing,
              "Vibe Key: de inicio, sostener la palomita y girar cambia de ventana")
        check(VibeKeyMap.defaults[.knobLeft] == .scrollUp && VibeKeyMap.defaults[.knobRight] == .scrollDown
              && VibeKeyMap.defaults[.knobPress] == .nextAgent && VibeKeyMap.comboDefaults[.voiceConfirm] == .scrollBottom,
              "Vibe Key: de inicio la perilla hace scroll, presionarla cambia de agente y 1 + 2 va al final")
        VibeKeyMap.saveHolds([.cancel: .windows, .knobLeft: .apps], defaults)
        let holds = VibeKeyMap.loadHolds(defaults)
        check(holds[.cancel] == .windows && holds[.confirm] == .windows && holds[.knobLeft] == nil,
              "Vibe Key: guarda lo de sostener solo para los 3 botones")
    }

    static func testBanks() {
        let suite = "muxboard-test-bancos-\(ProcessInfo.processInfo.processIdentifier)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["/p/uno", "/p/dos"], forKey: Banks.legacyKey)
        let store = BankStore(defaults: defaults)
        check(store.banks.count == 1 && store.banks[0].name == "Principal" && store.banks[0].folders == ["/p/uno", "/p/dos"],
              "la lista de proyectos de antes se vuelve el banco Principal: \(store.banks)")
        let work = store.add(name: "  Trabajo ")
        store.addFolder("/p/tres", to: work)
        store.addFolder("/p/tres", to: work)
        store.addFolder("/p/uno", to: work)
        check(store.bank(work).name == "Trabajo" && store.bank(work).folders == ["/p/tres", "/p/uno"],
              "crea un banco y no repite proyectos: \(store.bank(work))")
        check(store.add(name: "   ") != work && store.banks.last?.name == "Banco 3", "un nombre vacío usa uno por omisión")
        store.rename(work, to: "Oficina")
        store.removeFolder("/p/uno", from: work)
        let reloaded = BankStore(defaults: defaults)
        check(reloaded.banks == store.banks && reloaded.bank(work).name == "Oficina" && reloaded.bank(work).folders == ["/p/tres"],
              "renombra, quita proyectos y lo guarda: \(reloaded.banks)")
        check(defaults.stringArray(forKey: Banks.legacyKey) == ["/p/uno", "/p/dos", "/p/tres"],
              "la lista anterior queda con todos los proyectos")
        store.remove(work)
        check(store.banks.count == 2 && store.bank(work).id == store.banks[0].id, "borra el banco y cae al primero")
        store.remove(store.banks[1].id)
        store.remove(store.banks[0].id)
        check(store.banks.count == 1, "siempre queda al menos un banco")

        let fresh = UserDefaults(suiteName: suite + "-nuevo")!
        fresh.removePersistentDomain(forName: suite + "-nuevo")
        defer { fresh.removePersistentDomain(forName: suite + "-nuevo") }
        let lastUsed = UUID()
        fresh.set(lastUsed.uuidString, forKey: "lastBank")
        let firstLaunch = BankStore(defaults: fresh).banks
        check(firstLaunch.count == 1 && firstLaunch[0].id == lastUsed && BankStore(defaults: fresh).banks == firstLaunch,
              "el banco de la primera vez se guarda y conserva su id entre arranques")

        let first = UUID(), second = UUID()
        check(BankWindowState.load(first, defaults) == BankWindowState(), "un banco nuevo empieza sin grid y con el visor visible")
        BankWindowState(session: "grid-a", viewerCollapsed: true).save(first, defaults)
        BankWindowState(session: "grid-b").save(second, defaults)
        check(BankWindowState.load(first, defaults) == BankWindowState(session: "grid-a", viewerCollapsed: true) &&
              BankWindowState.load(second, defaults) == BankWindowState(session: "grid-b"),
              "cada banco recuerda su grid y su visor de archivos")

        // Cada sesión es del banco donde se creó; las de antes (o de un banco borrado) son del primero.
        let banks = [Bank(name: "A"), Bank(name: "B")]
        var old = Session.new(name: "vieja")
        var mine = Session.new(name: "mia")
        mine.bank = banks[1].id
        check(Banks.owner(of: old, in: banks) == banks[0].id && Banks.owner(of: mine, in: banks) == banks[1].id,
              "una sesión sin banco es del primero")
        old.bank = UUID()
        check(Banks.owner(of: old, in: banks) == banks[0].id, "la de un banco que ya no existe pasa al primero")
        let shown = Banks.visible([TmuxSessionInfo(name: "mia", panes: 1, fromMuxboard: true),
                                   TmuxSessionInfo(name: "vieja", panes: 1, fromMuxboard: true),
                                   TmuxSessionInfo(name: "huerfana", panes: 1, fromMuxboard: true),
                                   TmuxSessionInfo(name: "tmux", panes: 1, fromMuxboard: false)],
                                  drafts: [old, mine], bank: banks[1].id, banks: banks)
        check(shown.map(\.name) == ["mia", "huerfana", "tmux"],
              "un banco ve sus grids y los que no son de ningún banco: \(shown.map(\.name))")
    }
}
