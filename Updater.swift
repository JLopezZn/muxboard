import Foundation

/// Actualiza Muxboard desde su repositorio: trae los cambios de GitHub, recompila con build.sh
/// y reinstala la app donde está. Funciona con la copia compilada por build.sh, que guarda
/// en su Info.plist la carpeta del código (`MuxboardSource`).
enum Updater {
    struct Pending: Equatable {
        /// Títulos de los commits nuevos, del más reciente al más antiguo.
        let commits: [String]
        let upstream: String
    }

    /// Carpeta del código de esta copia, si existe y es un repo de git.
    static func source(info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        guard let path = info?["MuxboardSource"] as? String,
              FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")),
              FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent("build.sh"))
        else { return nil }
        return path
    }

    /// Busca commits nuevos en GitHub (hace git fetch). Lanza un error si no se puede.
    static func check(source: String) throws -> Pending {
        try ensureReadable(source)
        guard let state = Worktrees.sync(source) else {
            throw Worktrees.Failure.message("La rama del código de Muxboard no sigue a ninguna rama de GitHub.")
        }
        do {
            try Worktrees.git(source, ["fetch", "--quiet"], timeout: 60)
        } catch {
            throw Worktrees.Failure.message("No se pudo consultar GitHub: \(error.localizedDescription)")
        }
        let log = try Worktrees.git(source, ["log", "--format=%s", "HEAD..@{upstream}"])
        let commits = log.split(separator: "\n").map(String.init)
        return Pending(commits: commits, upstream: Worktrees.sync(source)?.upstream ?? state.upstream)
    }

    /// macOS puede pedir permiso para leer carpetas como Descargas o Documentos; mientras no se
    /// responde, git se queda esperando. Con un tiempo límite se avisa en vez de quedarse colgado.
    static func ensureReadable(_ source: String, timeout: TimeInterval = 15) throws {
        do {
            try Worktrees.git(source, ["rev-parse", "--git-dir"], timeout: timeout)
        } catch {
            throw Worktrees.Failure.message("Muxboard no pudo leer la carpeta de su código (\(source)). Si macOS te preguntó si Muxboard puede acceder a esa carpeta, responde Permitir y vuelve a intentarlo; también puedes darle acceso en Configuración del Sistema → Privacidad y seguridad → Archivos y carpetas.")
        }
    }

    /// Por qué no se puede actualizar ahora mismo, o nil si se puede.
    static func blocker(source: String) -> String? {
        let tracked = (try? Worktrees.git(source, ["status", "--porcelain", "--untracked-files=no"])) ?? ""
        if !tracked.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "El código de Muxboard en \(source) tiene cambios sin commit. Haz commit o descártalos antes de actualizar, para no compilar algo a medias."
        }
        return nil
    }

    /// Baja los cambios (solo fast-forward) y ejecuta el script de compilación con la carpeta de destino.
    /// Devuelve la salida del script. Si la compilación falla, el código queda actualizado pero la app instalada no cambia.
    @discardableResult
    static func update(source: String, installDir: String, build: String = "./build.sh") throws -> String {
        try ensureReadable(source)
        if let blocker = blocker(source: source) { throw Worktrees.Failure.message(blocker) }
        try Worktrees.pull(source)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [build, installDir]
        process.currentDirectoryURL = URL(fileURLWithPath: source)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let tail = text.split(separator: "\n").suffix(8).joined(separator: "\n")
            throw Worktrees.Failure.message("Se bajaron los cambios pero no se pudo compilar; la app instalada no cambió.\n\n\(tail)")
        }
        return text
    }

    /// Carpeta temporal donde build.sh dejó la versión anterior, para mandarla a la Papelera.
    static func previousInstall(in output: String) -> String? {
        let prefix = "Versión anterior conservada en "
        guard let line = output.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) else { return nil }
        let app = String(line.dropFirst(prefix.count))
        let folder = (app as NSString).deletingLastPathComponent
        return URL(fileURLWithPath: folder).lastPathComponent.hasPrefix(".muxboard-install.") ? folder : nil
    }
}
