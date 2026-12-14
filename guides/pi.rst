pi
==

.. contents::
   :local:

Installing
----------

``editors/pi`` is a `pi <https://pi.dev>`__ extension that runs
``treesitter-lsp`` for the files the agent works on. Put the executable on
``PATH`` first:

.. code-block:: sh

   ln -s "$PWD/bin/treesitter-lsp" ~/.local/bin/

The repository is a pi package:

.. code-block:: sh

   pi install git:github.com/shpeckman/treesitter-lsp

or, from a checkout, ``pi -e .`` (this session only) or ``pi install
"$PWD"`` (an absolute path: a relative one resolves from the settings file).

Environment variables configure it:

.. list-table::
   :header-rows: 1

   * - Variable
     - Default
     - Meaning
   * - ``TREESITTER_LSP``
     - ``treesitter-lsp``
     - the server executable
   * - ``TREESITTER_LSP_QUERIES``
     - none
     - query directories searched before the installed ones, separated by
       ``:`` (``;`` on Windows); sent as
       ``initializationOptions.queryDirectories``

The server starts on the first tool call or edit, with pi's working directory
as its workspace folder, and stops when the session ends; a server that exits
starts again on the next call.

Tools
-----

Paths are relative to the working directory or absolute (a leading ``@`` is
dropped). The position tools take a 1-based ``line`` and the ``symbol`` as
written on that line: the first whole-word occurrence, else the first
occurrence.

.. list-table::
   :header-rows: 1

   * - Tool
     - Parameters
     - Result
   * - ``ts_outline``
     - ``path``
     - the file's definitions, ``line: kind name``, nested by scope
   * - ``ts_symbols``
     - ``query``
     - definitions below the working directory whose names contain the query
       as a case-insensitive subsequence (at most 500)
   * - ``ts_definition``
     - ``path``, ``line``, ``symbol``
     - the definitions, in the same file or across the workspace
   * - ``ts_references``
     - ``path``, ``line``, ``symbol``
     - the references, definitions included
   * - ``ts_hover``
     - ``path``, ``line``, ``symbol``
     - the first line of each definition (at most 5), with its ``@doc``
       documentation
   * - ``ts_calls``
     - ``path``, ``line``, ``symbol``, ``direction`` (``incoming`` or
       ``outgoing``)
     - the callers or callees, each with the lines of its calls

Locations are ``path:line:column`` (1-based, the column in UTF-16 units)
followed by the text of their line. Results longer than 2000 lines or 50 KiB
are cut. See `features <features.rst>`__ for what each request finds.

Problems after edits
--------------------

After each successful ``edit`` or ``write``, the extension sends the file's
new text to the server and appends its diagnostics (syntax errors and the
grammar's ``diagnostics.scm`` findings) to the tool's result:

.. code-block:: text

   treesitter-lsp: 1 problem after the change:
   src/app.py:3:17 syntax error: unexpected ":"

Nothing is added when the file has no problems, when no grammar is installed for
it, or when the server does not answer within 2 seconds.

The grammar is chosen from the file's name and first line, so files without
an extension (``Makefile``, ``.bashrc``) and shebang scripts are covered.

Checks
------

.. code-block:: sh

   node editors/pi/test/run.ts

runs the extension with a stand-in pi against ``bin/treesitter-lsp`` (or
``TREESITTER_LSP``) on a temporary Python workspace. It needs Node.js 22.18
or later and the ``python`` grammar with its queries (treesitter's
``tools/grammars.sh install python``).
