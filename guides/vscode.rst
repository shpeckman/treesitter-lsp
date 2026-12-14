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
   * - ``treesitterLsp.diagnostics``
     - severity of syntax errors: ``error`` (default), ``warning``,
       ``information``, ``hint`` or ``off``
   * - ``treesitterLsp.languages``
     - language ids to handle; empty for every file

The command *Tree-sitter LSP: Restart Server* restarts the server.

Extension API
-------------

VS Code shows only the semantic tokens of the provider whose document selector
matches best, and a language-specific provider beats this client's
every-file selector. Such an extension can merge the server's tokens into its
own through the API the client exports:

.. code-block:: js

   const api = await vscode.extensions.getExtension("shpeckman.treesitter-lsp").activate();
   const tokens = await api.semanticTokens(document);
   // [[line, column, length, "keyword", ["defaultLibrary"]], ...], or undefined

Lines and columns are zero-based UTF-16 positions. ``semanticTokens`` returns
``undefined`` while no server runs or when ``treesitterLsp.languages`` excludes
the document. The Crystal doc comment extension (``shpeckman.crystal-doc``)
uses it.

Integration checks
------------------

``editors/vscode/test/run.sh`` runs the extension's checks inside VSCodium
with a throwaway profile (needs ``bin/treesitter-lsp``). ``CODIUM`` names the
editor executable, ``TSLSP_QUERIES`` an extra query directory.
