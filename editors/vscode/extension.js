// editors/vscode/extension.js
const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

let client;
let ready;

function start() {
  const config = vscode.workspace.getConfiguration("treesitterLsp");
  const command = config.get("path");
  const languages = config.get("languages");
  const documentSelector = languages.length
    ? languages.map((language) => ({ language }))
    : [{ scheme: "file" }, { scheme: "untitled" }];
  client = new LanguageClient(
    "treesitterLsp",
    "Tree-sitter LSP",
    { command, args: ["--stdio"] },
    {
      documentSelector,
      initializationOptions: {
        queryDirectories: config.get("queryDirectories"),
        diagnostics: config.get("diagnostics"),
      },
    },
  );
  ready = client.start();
  return ready;
}

async function stop() {
  if (client) await client.stop();
  client = undefined;
  ready = undefined;
}

// Returns the server's semantic tokens of *document* as absolute
// `[line, column, length, type, modifiers]` entries, with the type name and
// the modifier names, or `undefined` when the server does not handle it.
async function semanticTokens(document) {
  const current = client;
  if (!current) return undefined;
  await ready;
  if (current !== client || !vscode.languages.match(current.clientOptions.documentSelector, document)) return undefined;
  const legend = current.initializeResult?.capabilities.semanticTokensProvider?.legend;
  if (!legend) return undefined;
  const result = await current.sendRequest("textDocument/semanticTokens/full", {
    textDocument: { uri: current.code2ProtocolConverter.asUri(document.uri) },
  });
  if (!result) return undefined;
  const tokens = [];
  const data = result.data;
  let line = 0;
  let column = 0;
  for (let index = 0; index + 4 < data.length; index += 5) {
    if (data[index] > 0) column = 0;
    line += data[index];
    column += data[index + 1];
    const modifiers = legend.tokenModifiers.filter((_, bit) => data[index + 4] & (1 << bit));
    tokens.push([line, column, data[index + 2], legend.tokenTypes[data[index + 3]], modifiers]);
  }
  return tokens;
}

exports.activate = async (context) => {
  context.subscriptions.push(
    vscode.commands.registerCommand("treesitterLsp.restart", async () => {
      await stop();
      await start();
    }),
    vscode.workspace.onDidChangeConfiguration(async (event) => {
      if (!event.affectsConfiguration("treesitterLsp")) return;
      await stop();
      await start();
    }),
  );
  await start();
  return { semanticTokens };
};

exports.deactivate = stop;
