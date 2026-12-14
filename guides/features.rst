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
     - ``ERROR`` and missing nodes of the tree (syntax errors) and the captures of ``diagnostics.scm``
   * - ``semanticTokens/full``
     - ``highlights.scm``, with ``injections.scm`` and ``locals.scm``
   * - ``foldingRange``
     - ``folds.scm``, else every multi-line named node
   * - ``documentSymbol``
     - ``tags.scm`` definitions, else ``locals.scm`` ones, nested by range
   * - ``workspace/symbol``
     - the same definitions in every file below the workspace folders
   * - ``definition``, ``references``
     - ``locals.scm`` within a document, ``tags.scm`` names across files
   * - ``hover``
     - the first line and ``@doc`` of the ``tags.scm`` definitions
   * - ``prepareCallHierarchy``, ``incomingCalls``, ``outgoingCalls``
     - ``tags.scm`` definitions and ``@reference.call`` references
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

Diagnostics
-----------

Each missing node and each ``ERROR`` node is a syntax error. An ``ERROR`` node
with errors inside is reported by those instead, so a region the parser
recovers around as a whole (braces split across ``#ifdef`` branches) is not
underlined from end to end. ``initializationOptions.diagnostics`` sets their
severity: ``error`` (the default), ``warning``, ``information``, ``hint`` or
``off`` for none. An empty string keeps the default; an unknown value is
logged and ignored.

A grammar's ``diagnostics.scm`` query adds a diagnostic per captured node,
whatever that setting: ``@diagnostic.error``, ``@diagnostic.warning``,
``@diagnostic.information`` or ``@diagnostic.hint`` give the severity (a bare
``@diagnostic`` is a warning), and the pattern's ``(#set! message "...")`` the
message (else the node type). Other captures are ignored. treesitter's
``gitignore`` and ``gitattributes`` queries flag patterns git reads
differently from how they look, such as ``foo**`` or unescaped trailing
spaces. At most 100 diagnostics are published per document.

Workspace index
---------------

``workspace/symbol``, cross-file ``definition`` and ``references``,
``hover`` and the call hierarchy search the files below the workspace folders
(``workspaceFolders``, else ``rootUri``, else ``rootPath``), each read with
the grammar its path detects. They skip symbolic links, hidden directories,
``node_modules`` and files over 1 MiB. The requesting document is searched
first, then the other open documents with their current text, then the
files. Each file's ``tags.scm`` definitions and references (else its
``locals.scm`` definitions) are cached until its modification time changes,
so only the first request reads the whole workspace.

A symbol search matches a name that holds the characters of the query in
order, ignoring case, and returns at most 500 symbols.

Across files, names match by their text only, as in ctags:

- ``definition`` returns the ``locals.scm`` definition of the name at the
  cursor, else every ``tags.scm`` definition with its name.
- ``references`` returns the ``locals.scm`` occurrences, and unless the name
  is local (its ``locals.scm`` definition is no ``tags.scm`` definition)
  every ``tags.scm`` reference with its name; definitions when the request
  includes the declaration. It returns at most 500 locations.
- ``hover`` shows the first line of each definition with the name (at most
  5), with its ``@doc`` documentation; for a local name the line of its
  ``locals.scm`` definition.
- ``prepareCallHierarchy`` returns the definition named at the cursor, else
  every definition with that name. Incoming calls are the ``@reference.call``
  references with the item's name, grouped by the innermost definition
  holding them (else by file). Outgoing calls are the calls within the
  item's range, grouped by name, each to the first definition with that
  name, the item's file first; calls to names without a definition are left
  out.

The name at the cursor is the ``locals.scm`` symbol there, else the
``tags.scm`` name there, else the named leaf node there.
