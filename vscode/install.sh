#!/bin/bash
# Empaqueta la extensión y la instala en VS Code.
set -euo pipefail
cd "$(dirname "$0")"

CODE="$(command -v code || echo "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code")"
VSIX="$(mktemp -d)/muxboard-worktrees.vsix"
npx --yes @vscode/vsce@3 package --allow-missing-repository --skip-license -o "$VSIX"
"$CODE" --install-extension "$VSIX" --force
rm -rf "$(dirname "$VSIX")"
echo "Listo. En VS Code: Cmd+Shift+P → Developer: Reload Window."
