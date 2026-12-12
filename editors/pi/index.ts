// editors/pi/index.ts: the pi extension; code-navigation tools and syntax errors after edits, from treesitter-lsp.
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { readFileSync } from "node:fs";
import { delimiter, isAbsolute, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { Client, type Diagnostic, type Position, type Range } from "./client.ts";

interface Location {
  uri: string;
  range: Range;
}

interface DocumentSymbol {
  name: string;
  kind: number;
  range: Range;
  children?: DocumentSymbol[];
}

interface SymbolInformation {
  name: string;
  kind: number;
  location: Location;
}

interface CallItem {
  name: string;
  kind: number;
  uri: string;
  selectionRange: Range;
}

interface Call {
  from?: CallItem;
  to?: CallItem;
  fromRanges: Range[];
}

interface Target {
  path: string;
  line: number;
  symbol: string;
}

const DIAGNOSTICS_TIMEOUT = 2000;
const MAX_LINES = 2000;
const MAX_BYTES = 50 * 1024;

const SYMBOL_KINDS = [
  "", "file", "module", "namespace", "package", "class", "method", "property", "field", "constructor", "enum",
  "interface", "function", "variable", "constant", "string", "number", "boolean", "array", "object", "key", "null",
  "enum member", "struct", "event", "operator", "type parameter",
];

const IDENTIFIER = /[\p{L}\p{N}_$]/u;

const TARGET = {
  path: { type: "string", description: "File path, relative to the working directory or absolute" },
  line: { type: "integer", minimum: 1, description: "1-based line holding the symbol" },
  symbol: { type: "string", minLength: 1, description: "The symbol's name as written on that line (first occurrence)" },
};

export default function (pi: ExtensionAPI): void {
  const queries = (process.env.TREESITTER_LSP_QUERIES ?? "").split(delimiter).filter((directory) => directory !== "");
  const client = new Client(process.env.TREESITTER_LSP || "treesitter-lsp", queries);

  pi.on("session_shutdown", async () => {
    await client.stop();
  });

  pi.on("tool_result", async (event, ctx) => {
    if ((event.toolName !== "edit" && event.toolName !== "write") || event.isError) return;
    const input = event.input.path;
    if (typeof input !== "string") return;
    const path = absolute(ctx.cwd, input);
    let diagnostics: Diagnostic[] | undefined;
    try {
      diagnostics = await client.diagnostics(ctx.cwd, path, DIAGNOSTICS_TIMEOUT);
    } catch {
      return;
    }
    if (!diagnostics?.length) return;
    const lines = diagnostics.map((diagnostic) => `${place(ctx.cwd, path, diagnostic.range.start)} ${diagnostic.message}`);
    const text = `treesitter-lsp: ${count(diagnostics.length, "syntax error")} after the change:\n${lines.join("\n")}`;
    return { content: [...event.content, { type: "text", text }] };
  });

  pi.registerTool({
    name: "ts_outline",
    label: "Outline",
    description: "List the definitions of a file (classes, functions, methods, …) with their lines, nested by scope.",
    promptSnippet: "List a file's definitions with their lines",
    parameters: {
      type: "object",
      properties: { path: TARGET.path },
      required: ["path"],
      additionalProperties: false,
    },
    async execute(_id: string, params: { path: string }, signal: AbortSignal | undefined, _update: unknown, ctx: { cwd: string }) {
      const path = absolute(ctx.cwd, params.path);
      const symbols = (await client.request(ctx.cwd, path, "textDocument/documentSymbol",
        (uri) => ({ textDocument: { uri } }), signal)) as DocumentSymbol[] | null;
      const lines: string[] = [];
      const walk = (list: DocumentSymbol[], depth: number) => {
        for (const symbol of list) {
          lines.push(`${"  ".repeat(depth)}${symbol.range.start.line + 1}: ${kind(symbol.kind)} ${symbol.name}`);
          walk(symbol.children ?? [], depth + 1);
        }
      };
      walk(symbols ?? [], 0);
      return result(lines.length ? lines.join("\n") : `No definitions found in ${params.path}.`);
    },
  });

  pi.registerTool({
    name: "ts_symbols",
    label: "Workspace symbols",
    description:
      "Find definitions by name in the files below the working directory. The query matches names by " +
      "case-insensitive subsequence; at most 500 symbols are returned.",
    promptSnippet: "Find definitions by name across the workspace",
    parameters: {
      type: "object",
      properties: { query: { type: "string", minLength: 1, description: "Name or part of a name" } },
      required: ["query"],
      additionalProperties: false,
    },
    async execute(_id: string, params: { query: string }, signal: AbortSignal | undefined, _update: unknown, ctx: { cwd: string }) {
      const symbols = (await client.call(ctx.cwd, "workspace/symbol", { query: params.query }, signal)) as
        SymbolInformation[] | null;
      const lines = (symbols ?? []).map((symbol) =>
        `${locate(ctx.cwd, symbol.location)} ${kind(symbol.kind)} ${symbol.name}`);
      return result(lines.length ? lines.join("\n") : `No definitions match ${JSON.stringify(params.query)}.`);
    },
  });

  pi.registerTool({
    name: "ts_definition",
    label: "Definition",
    description: "Find where the symbol named on a line is defined, in the same file or across the workspace.",
    promptSnippet: "Go to the definition of a symbol",
    promptGuidelines: [
      "ts_definition, ts_references, ts_hover and ts_calls take a file, a 1-based line and the symbol's name as written on that line.",
    ],
    parameters: { type: "object", properties: TARGET, required: ["path", "line", "symbol"], additionalProperties: false },
    async execute(_id: string, params: Target, signal: AbortSignal | undefined, _update: unknown, ctx: { cwd: string }) {
      const found = (await position(ctx.cwd, params, "textDocument/definition", signal)) as Location | Location[] | null;
      const locations = found === null ? [] : Array.isArray(found) ? found : [found];
      return result(locations.length ? quote(ctx.cwd, locations) : `No definition found for ${params.symbol}.`);
    },
  });

  pi.registerTool({
    name: "ts_references",
    label: "References",
    description: "Find the references to the symbol named on a line, its definitions included, across the workspace.",
    promptSnippet: "Find the references to a symbol",
    parameters: { type: "object", properties: TARGET, required: ["path", "line", "symbol"], additionalProperties: false },
    async execute(_id: string, params: Target, signal: AbortSignal | undefined, _update: unknown, ctx: { cwd: string }) {
      const locations = ((await position(ctx.cwd, params, "textDocument/references", signal,
        { context: { includeDeclaration: true } })) ?? []) as Location[];
      return result(locations.length ? quote(ctx.cwd, locations) : `No references found for ${params.symbol}.`);
    },
  });

  pi.registerTool({
    name: "ts_hover",
    label: "Hover",
    description:
      "Show the first line of each definition of the symbol named on a line (at most 5), with its documentation " +
      "when the grammar's tags query captures it.",
    promptSnippet: "Show the definition lines of a symbol",
    parameters: { type: "object", properties: TARGET, required: ["path", "line", "symbol"], additionalProperties: false },
    async execute(_id: string, params: Target, signal: AbortSignal | undefined, _update: unknown, ctx: { cwd: string }) {
      const hover = (await position(ctx.cwd, params, "textDocument/hover", signal)) as
        { contents: { value: string } } | null;
      return result(hover?.contents.value || `No information found for ${params.symbol}.`);
    },
  });

  pi.registerTool({
    name: "ts_calls",
    label: "Calls",
    description:
      "List the callers of the function named on a line (incoming) or the functions it calls (outgoing), " +
      "with the lines of the calls.",
    promptSnippet: "List the callers or callees of a function",
    parameters: {
      type: "object",
      properties: {
        ...TARGET,
        direction: { type: "string", enum: ["incoming", "outgoing"], description: "incoming: callers; outgoing: callees" },
      },
      required: ["path", "line", "symbol", "direction"],
      additionalProperties: false,
    },
    async execute(_id: string, params: Target & { direction: "incoming" | "outgoing" }, signal: AbortSignal | undefined,
      _update: unknown, ctx: { cwd: string }) {
      const items = ((await position(ctx.cwd, params, "textDocument/prepareCallHierarchy", signal)) ?? []) as CallItem[];
      const sections: string[] = [];
      for (const item of items) {
        const calls = ((await client.call(ctx.cwd, `callHierarchy/${params.direction}Calls`, { item }, signal)) ??
          []) as Call[];
        for (const call of calls) {
          const other = (params.direction === "incoming" ? call.from : call.to)!;
          const file = params.direction === "incoming" ? other.uri : item.uri;
          const header = `${kind(other.kind)} ${other.name} (${locate(ctx.cwd, { uri: other.uri, range: other.selectionRange })})`;
          const sites = quote(ctx.cwd, call.fromRanges.map((range) => ({ uri: file, range })));
          sections.push(`${header}\n${indent(sites)}`);
        }
      }
      const none = params.direction === "incoming" ? "No callers found" : "No calls found";
      return result(sections.length ? sections.join("\n") : `${none} for ${params.symbol}.`);
    },
  });

  // Sends *method* for the position of *target*'s symbol, with *extra* parameters.
  async function position(root: string, target: Target, method: string, signal: AbortSignal | undefined,
    extra: object = {}): Promise<unknown> {
    const path = absolute(root, target.path);
    const at = find(path, target.line, target.symbol);
    return client.request(root, path, method, (uri) => ({ textDocument: { uri }, position: at, ...extra }), signal);
  }
}

// Resolves *path* (a leading "@" is dropped) against *root*.
function absolute(root: string, path: string): string {
  const name = path.startsWith("@") ? path.slice(1) : path;
  return isAbsolute(name) ? name : resolve(root, name);
}

// Returns the position of the first whole-word occurrence of *symbol* on 1-based *line* of *path*, else its first
// occurrence.
function find(path: string, line: number, symbol: string): Position {
  const lines = readFileSync(path, "utf8").split(/\r\n|\r|\n/);
  const text = lines[line - 1];
  if (text === undefined) throw new Error(`${path} has ${lines.length} lines, not ${line}`);
  let first = -1;
  for (let index = text.indexOf(symbol); index >= 0; index = text.indexOf(symbol, index + 1)) {
    if (first < 0) first = index;
    const before = text[index - 1];
    const after = text[index + symbol.length];
    if (!(before && IDENTIFIER.test(before)) && !(after && IDENTIFIER.test(after))) return { line: line - 1, character: index };
  }
  if (first < 0) throw new Error(`${symbol} is not on line ${line} of ${path}: ${text.trim()}`);
  return { line: line - 1, character: first };
}

function kind(value: number): string {
  return SYMBOL_KINDS[value] || "symbol";
}

function count(n: number, noun: string): string {
  return `${n} ${noun}${n === 1 ? "" : "s"}`;
}

function indent(text: string): string {
  return text.replace(/^/gm, "  ");
}

// Formats *path* and *at* as `path:line:column`, 1-based, the path relative to *root* when below it.
function place(root: string, path: string, at: Position): string {
  const name = relative(root, path);
  const shown = name.startsWith("..") || isAbsolute(name) ? path : name;
  return `${shown}:${at.line + 1}:${at.character + 1}`;
}

function locate(root: string, location: Location): string {
  return place(root, fileURLToPath(location.uri), location.range.start);
}

// Formats *locations* one per line, each followed by the text of its line.
function quote(root: string, locations: Location[]): string {
  const files = new Map<string, string[]>();
  return locations
    .map((location) => {
      const path = fileURLToPath(location.uri);
      let lines = files.get(path);
      if (!lines) {
        try {
          lines = readFileSync(path, "utf8").split(/\r\n|\r|\n/);
        } catch {
          lines = [];
        }
        files.set(path, lines);
      }
      const text = lines[location.range.start.line]?.trim();
      return text ? `${locate(root, location)}: ${text}` : locate(root, location);
    })
    .join("\n");
}

// Returns a tool result holding *text*, cut to MAX_LINES lines and MAX_BYTES bytes.
function result(text: string) {
  const lines = text.split("\n");
  const kept: string[] = [];
  let bytes = 0;
  for (const line of lines) {
    bytes += Buffer.byteLength(line) + 1;
    if (kept.length >= MAX_LINES || bytes > MAX_BYTES) break;
    kept.push(line);
  }
  const cut = kept.length < lines.length ? `\n[${lines.length - kept.length} more lines not shown]` : "";
  return { content: [{ type: "text" as const, text: kept.join("\n") + cut }], details: {} };
}
