// editors/vscode/test/suite.js: run inside VSCodium by run.sh; checks each feature through the editor's API.
const assert = require("assert");
const path = require("path");
const vscode = require("vscode");

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function until(what, probe) {
  for (let i = 0; i < 100; i++) {
    const value = await probe();
    if (value) return value;
    await sleep(100);
  }
  throw new Error(`timed out waiting for ${what}`);
}

exports.run = async () => {
  const file = vscode.Uri.file(path.join(process.env.TSLSP_WORKSPACE, "sample.py"));
  const document = await vscode.workspace.openTextDocument(file);
  const editor = await vscode.window.showTextDocument(document);
  const results = [];
  const check = async (name, body) => {
    try {
      await body();
      results.push(`ok   ${name}`);
    } catch (error) {
      results.push(`FAIL ${name}: ${error.message}`);
    }
  };

  await check("syntax error diagnostic", async () => {
    const diagnostics = await until("diagnostics", () => {
      const found = vscode.languages.getDiagnostics(file);
      return found.length ? found : null;
    });
    assert.strictEqual(diagnostics[0].source, "tree-sitter");
    assert.strictEqual(diagnostics[0].range.start.line, 5);
  });
  await check("semantic tokens", async () => {
    const tokens = await until("tokens", () => vscode.commands.executeCommand("vscode.provideDocumentSemanticTokens", file));
    assert.ok(tokens.data.length > 20, `${tokens.data.length} values`);
  });
  await check("semantic tokens api", async () => {
    const api = vscode.extensions.getExtension("shpeckman.treesitter-lsp").exports;
    const tokens = await api.semanticTokens(document);
    assert.ok(tokens.some(([line, , , type]) => line === 0 && type === "keyword"), JSON.stringify(tokens));
  });
  await check("folding ranges", async () => {
    const ranges = await vscode.commands.executeCommand("vscode.executeFoldingRangeProvider", file);
    assert.ok(ranges.some((range) => range.start === 0 && range.end === 3), JSON.stringify(ranges));
  });
  const use = new vscode.Position(3, 11); // `total` in `return total`
  await check("definition", async () => {
    const [location] = await vscode.commands.executeCommand("vscode.executeDefinitionProvider", file, use);
    const start = (location.range || location.targetRange).start;
    assert.deepStrictEqual([start.line, start.character], [1, 4]);
  });
  await check("references", async () => {
    const locations = await vscode.commands.executeCommand("vscode.executeReferenceProvider", file, use);
    assert.strictEqual(locations.length, 3);
  });
  await check("document highlights", async () => {
    const highlights = await vscode.commands.executeCommand("vscode.executeDocumentHighlights", file, use);
    assert.strictEqual(highlights.length, 3);
  });
  await check("rename", async () => {
    const edit = await vscode.commands.executeCommand("vscode.executeDocumentRenameProvider", file, use, "acc");
    assert.strictEqual(edit.get(file).length, 3);
    await vscode.workspace.applyEdit(edit);
    assert.match(document.lineAt(3).text, /return acc/);
  });
  await check("selection ranges", async () => {
    const [range] = await vscode.commands.executeCommand("vscode.executeSelectionRangeProvider", file, [use]);
    let depth = 0;
    for (let r = range; r; r = r.parent) depth++;
    assert.ok(depth >= 3, `depth ${depth}`);
  });
  await check("diagnostics clear after fix", async () => {
    await editor.edit((builder) => builder.replace(document.lineAt(5).range, "print(add([1, 2]))"));
    await until("no diagnostics", () => vscode.languages.getDiagnostics(file).length === 0);
  });
  await check("incremental edits keep tokens", async () => {
    await editor.edit((builder) => builder.insert(new vscode.Position(0, 0), "# header\n"));
    const tokens = await vscode.commands.executeCommand("vscode.provideDocumentSemanticTokens", file);
    assert.strictEqual(tokens.data[0], 0);
  });

  console.log(results.join("\n"));
  if (results.some((line) => line.startsWith("FAIL"))) throw new Error("treesitter-lsp checks failed");
};
