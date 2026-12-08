// editors/vscode/extension.js
const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

let client;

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
      initializationOptions: { queryDirectories: config.get("queryDirectories") },
    },
  );
  return client.start();
}

async function stop() {
  if (client) await client.stop();
  client = undefined;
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
};

exports.deactivate = stop;
