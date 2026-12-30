#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
swiftc -swift-version 5 -parse-as-library Core.swift AppAppearance.swift Live.swift WorkspaceFiles.swift WorkspaceFilePanel.swift DropRouting.swift LiveAgentControls.swift ProjectDrag.swift SyntaxHighlight.swift tests.swift -o build/tests
./build/tests
swift build
swiftc -swift-version 5 -parse-as-library -I .build/debug/Modules TerminalTheme.swift Tests/TerminalThemeTests.swift .build/debug/SwiftTerm.build/*.o -o build/terminal-theme-tests
./build/terminal-theme-tests
