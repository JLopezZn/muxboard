// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Muxboard",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.5.1")
    ],
    targets: [
        .executableTarget(
            name: "Muxboard",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: ".",
            exclude: ["README.md", "build.sh", "test.sh", "tests.swift", "icon.swift", "vscode", "manual", "build", "Tests"],
            sources: ["App.swift", "AppAppearance.swift", "Core.swift", "Live.swift", "Workspace.swift", "WorkspaceFiles.swift", "WorkspaceFilePanel.swift", "DropRouting.swift", "LiveAgentControls.swift", "ProjectDrag.swift", "SyntaxHighlight.swift", "TerminalTheme.swift", "Worktrees.swift", "WorktreeViews.swift", "Updater.swift", "UpdateControls.swift", "ShellPanel.swift", "Banks.swift", "BankViews.swift", "BroadcastSheet.swift", "Mux.swift", "VibeKey.swift", "VibeKeyViews.swift"]
        )
    ]
)
