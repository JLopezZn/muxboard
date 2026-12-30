import Foundation

struct GitChange: Identifiable {
    let path: String
    let status: String
    let originalPath: String?
    var id: String { path }
}

enum WorkspaceFiles {
    static let maxBytes = 2 * 1024 * 1024

    static func projectPath(_ url: URL) -> String? {
        guard url.isFileURL else { return nil }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else { return nil }
        return url.path
    }

    @discardableResult
    static func launchVSCode(folder: String, application: URL,
                             onExit: @escaping (Int32) -> Void = { _ in }) throws -> Process {
        let executable = application.appendingPathComponent("Contents/Resources/app/bin/code")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Failure.message("No se encontró el comando de Visual Studio Code en \(application.path).")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--new-window", folder]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { onExit($0.terminationStatus) }
        try process.run()
        return process
    }

    static func findFiles(in folder: URL, matching query: String, limit: Int = 100,
                          isCancelled: () -> Bool = { false }) -> [URL] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, limit > 0,
              let enumerator = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [], errorHandler: { _, _ in true }) else { return [] }
        var matches: [URL] = []
        while let entry = enumerator.nextObject() as? URL {
            if isCancelled() { break }
            if entry.lastPathComponent == ".git" { enumerator.skipDescendants(); continue }
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]) else { continue }
            if values.isSymbolicLink == true { enumerator.skipDescendants() }
            guard values.isRegularFile == true, entry.lastPathComponent.localizedStandardContains(query) else { continue }
            matches.append(entry)
            if matches.count == limit { break }
        }
        return matches
    }

    static func text(_ url: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw Failure.message("Solo se pueden abrir archivos normales.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw Failure.message("El archivo supera 2 MB.") }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw Failure.message("Este archivo no es texto UTF-8.")
        }
        return text
    }

    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? {
            if case let .message(text) = self { return text }
            return nil
        }
    }

    static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging([
            "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "en_US.UTF-8"
        ]) { _, new in new }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.message("No se pudo ejecutar \(URL(fileURLWithPath: executable).lastPathComponent).")
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func git(_ folder: String, _ args: [String]) throws -> String {
        try run("/usr/bin/git", ["-C", folder] + args)
    }

    static func changes(in folder: String) throws -> (String, [GitChange]) {
        let root = try git(folder, ["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .newlines)
        let output = try git(root, ["status", "--porcelain=v1", "-z", "--untracked-files=all"])
        let records = output.split(separator: "\0", omittingEmptySubsequences: true)
        var changes: [GitChange] = []
        var index = 0
        while index < records.count {
            let entry = String(records[index])
            if entry.count >= 4 {
                let status = String(entry.prefix(2))
                let path = String(entry.dropFirst(3))
                var originalPath: String?
                if (status.contains("R") || status.contains("C")), index + 1 < records.count {
                    index += 1
                    originalPath = String(records[index])
                }
                changes.append(GitChange(path: path, status: status, originalPath: originalPath))
            }
            index += 1
        }
        return (root, changes)
    }

    static func diff(root: String, change: GitChange) throws -> String {
        if change.status == "??" {
            return "Archivo nuevo sin seguimiento:\n\n" + (try text(URL(fileURLWithPath: root).appendingPathComponent(change.path)))
        }
        let flags = ["--no-ext-diff", "--no-textconv", "--no-color"]
        let paths = [change.path] + [change.originalPath].compactMap { $0 }
        let staged = try git(root, ["diff", "--cached"] + flags + ["--"] + paths)
        let unstaged = try git(root, ["diff"] + flags + ["--"] + paths)
        var sections: [String] = []
        if !staged.isEmpty { sections.append("── Preparados (staged) ──\n" + staged) }
        if !unstaged.isEmpty { sections.append("── Sin preparar ──\n" + unstaged) }
        return sections.isEmpty ? "No hay diferencias de texto disponibles para este archivo." : sections.joined(separator: "\n")
    }
}
