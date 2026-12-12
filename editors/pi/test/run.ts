// editors/pi/test/run.ts: checks the pi extension against bin/treesitter-lsp on a temporary Python workspace.
// Run from the repository root: node editors/pi/test/run.ts (needs the python grammar and its queries installed).
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { after, before, test } from "node:test";
import extension from "../index.ts";

type Handler = (event: any, ctx: { cwd: string }) => Promise<any>;

interface Tool {
  name: string;
  execute(id: string, params: object, signal: AbortSignal | undefined, update: unknown, ctx: { cwd: string }): Promise<any>;
}

const A = `def greet(name):
    """Says hello."""
    return "hi " + name


def main():
    greet("x")
`;

const B = `from a import greet


def run():
    greet("y")
`;

process.env.TREESITTER_LSP ??= resolve("bin/treesitter-lsp");
const root = mkdtempSync(join(tmpdir(), "treesitter-lsp-pi-"));
const handlers = new Map<string, Handler>();
const tools = new Map<string, Tool>();
extension({
  on: (name: string, handler: Handler) => handlers.set(name, handler),
  registerTool: (tool: Tool) => tools.set(tool.name, tool),
} as any);
const ctx = { cwd: root };

async function run(name: string, params: object): Promise<string> {
  const result = await tools.get(name)!.execute("call", params, undefined, undefined, ctx);
  return result.content.map((part: { text: string }) => part.text).join("\n");
}

async function edited(path: string, text: string): Promise<string[] | undefined> {
  writeFileSync(join(root, path), text);
  const event = { toolName: "edit", input: { path }, content: [{ type: "text", text: "edited" }], isError: false };
  const patch = await handlers.get("tool_result")!(event, ctx);
  return patch?.content.map((part: { text: string }) => part.text);
}

before(() => {
  writeFileSync(join(root, "a.py"), A);
  writeFileSync(join(root, "b.py"), B);
});

after(async () => {
  await handlers.get("session_shutdown")!({ reason: "quit" }, ctx);
  rmSync(root, { recursive: true, force: true });
});

test("registers the tools", () => {
  assert.deepEqual([...tools.keys()].sort(),
    ["ts_calls", "ts_definition", "ts_hover", "ts_outline", "ts_references", "ts_symbols"]);
});

test("ts_outline lists the definitions with their lines", async () => {
  assert.equal(await run("ts_outline", { path: "a.py" }), "1: function greet\n6: function main");
});

test("ts_symbols finds definitions across files", async () => {
  const text = await run("ts_symbols", { query: "run" });
  assert.match(text, /^b\.py:4:1 function run$/m);
});

test("ts_definition resolves a name to another file", async () => {
  assert.equal(await run("ts_definition", { path: "@b.py", line: 5, symbol: "greet" }), "a.py:1:5: def greet(name):");
});

test("ts_references lists the references in every file", async () => {
  const text = await run("ts_references", { path: "a.py", line: 1, symbol: "greet" });
  assert.match(text, /^a\.py:7:5: greet\("x"\)$/m);
  assert.match(text, /^b\.py:5:5: greet\("y"\)$/m);
});

test("ts_hover shows the definition line", async () => {
  assert.equal(await run("ts_hover", { path: "a.py", line: 7, symbol: "greet" }), "```python\ndef greet(name):\n```");
});

test("ts_calls lists callers and callees", async () => {
  const incoming = await run("ts_calls", { path: "a.py", line: 1, symbol: "greet", direction: "incoming" });
  assert.match(incoming, /^function main \(a\.py:6:5\)\n {2}a\.py:7:5: greet\("x"\)$/m);
  assert.match(incoming, /^function run \(b\.py:4:5\)\n {2}b\.py:5:5: greet\("y"\)$/m);
  const outgoing = await run("ts_calls", { path: "a.py", line: 6, symbol: "main", direction: "outgoing" });
  assert.match(outgoing, /^function greet \(a\.py:1:5\)\n {2}a\.py:7:5: greet\("x"\)$/m);
});

test("a symbol missing from the line is an error", async () => {
  await assert.rejects(run("ts_definition", { path: "a.py", line: 1, symbol: "nothing" }), /nothing is not on line 1/);
});

test("an edit that breaks the syntax gets its errors appended", async () => {
  const content = await edited("a.py", "def greet(name:\n    return name\n");
  assert.equal(content?.[0], "edited");
  assert.match(content?.[1] ?? "", /^treesitter-lsp: \d+ syntax errors? after the change:\na\.py:\d+:\d+ /);
});

test("an edit that fixes the syntax leaves the result unchanged", async () => {
  assert.equal(await edited("a.py", A), undefined);
});

test("a file without a grammar gets no errors", async () => {
  assert.equal(await edited("notes.unknown-extension", "def ("), undefined);
});
