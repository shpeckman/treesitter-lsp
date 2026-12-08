VSCodium / VS Code
==================

.. contents::
   :local:

Installing
----------

``editors/vscode`` is a client extension that starts the server for every
file:

.. code-block:: sh

   cd editors/vscode && npm install && npx vsce package
   codium --install-extension treesitter-lsp-0.1.0.vsix

Settings
--------

.. list-table::
   :header-rows: 1
   :widths: 35 65

   * - Setting
     - Meaning
   * - ``treesitterLsp.path``
     - the executable (default ``treesitter-lsp``)
   * - ``treesitterLsp.queryDirectories``
     - directories searched for query files before the installed ones
   * - ``treesitterLsp.languages``
     - language ids to handle; empty for every file

The command *Tree-sitter LSP: Restart Server* restarts the server.

Integration checks
------------------

``editors/vscode/test/run.sh`` runs the extension's checks inside VSCodium
with a throwaway profile (needs ``bin/treesitter-lsp``). ``CODIUM`` names the
editor executable, ``TSLSP_QUERIES`` an extra query directory.
