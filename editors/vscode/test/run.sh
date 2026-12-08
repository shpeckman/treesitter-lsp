#!/usr/bin/env bash
# Runs test/suite.js in VSCodium with the extension and the server in bin/, in a throwaway profile.
# CODIUM: the editor executable (default codium). TSLSP_QUERIES: extra query directory (with locals and folds for python).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/user/User" "$work/ws"
cat > "$work/ws/sample.py" <<'PY'
def add(values):
    total = 0
    for value in values: total += value
    return total

print(add([1, 2])
PY
codium=${CODIUM:-codium}
[[ -n ${CODIUM:-} || ! -x /usr/share/codium/codium ]] || codium=/usr/share/codium/codium # not the launcher, which can hand off to a running editor
queries=${TSLSP_QUERIES:-}
cat > "$work/user/User/settings.json" <<JSON
{
  "treesitterLsp.path": "$root/bin/treesitter-lsp",
  "treesitterLsp.queryDirectories": [${queries:+\"$queries\"}],
  "workbench.startupEditor": "none",
  "security.workspace.trust.enabled": false,
  "editor.semanticHighlighting.enabled": true
}
JSON
unset VSCODE_IPC_HOOK_CLI ELECTRON_RUN_AS_NODE
TSLSP_WORKSPACE="$work/ws" "$codium" --user-data-dir "$work/user" --extensions-dir "$work/ext" \
  --disable-extensions ${TSLSP_DEBUG_PORT:+--remote-debugging-port=$TSLSP_DEBUG_PORT} --extensionDevelopmentPath="$here/.." --extensionTestsPath="$here/suite.js" "$work/ws"
