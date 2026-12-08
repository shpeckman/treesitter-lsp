Features
========

.. contents::
   :local:

Requests
--------

Every feature comes from the syntax tree or from a grammar's query files, so a
language gets the features whose queries it has installed.

.. list-table::
   :header-rows: 1
   :widths: 35 65

   * - LSP request / notification
     - From
   * - ``publishDiagnostics``
     - ``ERROR`` and missing nodes of the tree (syntax errors)
   * - ``semanticTokens/full``
     - ``highlights.scm``, with ``injections.scm`` and ``locals.scm``
   * - ``foldingRange``
     - ``folds.scm``, else every multi-line named node
   * - ``documentSymbol``
     - ``tags.scm`` definitions, else ``locals.scm`` ones, nested by range
   * - ``workspace/symbol``
     - the same definitions in every file below the workspace folders
   * - ``definition``, ``references``
     - ``locals.scm`` (same document)
   * - ``documentHighlight``
     - ``locals.scm``: the definition as a write, uses as reads
   * - ``prepareRename``, ``rename``
     - ``locals.scm`` (same document, only names with a definition)
   * - ``selectionRange``
     - the syntax tree
   * - ``onTypeFormatting`` (after newline)
     - ``indents.scm`` (Neovim or Helix captures)

Without a ``tags.scm``, ``documentSymbol`` lists the ``locals.scm``
definitions except parameters, imports and labels, each spanning the node
that holds its name. A highlight name without a semantic token type, such as
punctuation, produces no token.

Documents and positions
-----------------------

Documents sync incrementally and are parsed again incrementally after each
change. Positions use UTF-8 or UTF-32 when the client offers them
(``general.positionEncodings``), else UTF-16.

Grammars and queries
--------------------

The grammar of a document is the one its language id names
(``TreeSitter::FileType.for_language_id``), else the one its path or first
line detects (``FileType.detect``). A document without an installed grammar
gets empty results.

Grammars and queries are installed with treesitter's
``tools/grammars.sh install [NAME...]``: grammars go to
``~/.local/lib/libtree-sitter-<name>.so``, queries to
``${XDG_DATA_HOME:-~/.local/share}/tree-sitter/queries/<name>/``.

``--queries DIR`` (repeatable) is searched for query files before the
installed ones, and so is each directory in the ``initialize`` request's
``initializationOptions.queryDirectories`` (empty strings are ignored).
Grammar or query failures are reported once with ``window/logMessage``.

Workspace symbols
-----------------

``workspace/symbol`` searches the files below the workspace folders
(``workspaceFolders``, else ``rootUri``, else ``rootPath``), each read with
the grammar its path detects. It skips symbolic links, hidden directories,
``node_modules`` and files over 1 MiB. Open documents are searched first,
with their current text.

A name matches when it holds the characters of the query in order, ignoring
case. A search returns at most 500 symbols. Each file's definitions are
cached until its modification time changes, so only the first search reads
the whole workspace.
