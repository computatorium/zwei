const vscode = require("vscode");
const { execFile } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");

const home = os.homedir();
const configDir = () => process.env.ZWEI_CONFIG_DIR || path.join(process.env.XDG_CONFIG_HOME || path.join(home, ".config"), "zwei");
const dataDir = () => process.env.ZWEI_DATA_DIR || path.join(process.env.XDG_DATA_HOME || path.join(home, ".local", "share"), "zwei");
const inside = (dir, file) => {
  const rel = path.relative(dir, file);
  return rel !== ".." && !rel.startsWith(".." + path.sep) && !path.isAbsolute(rel);
};
const realpath = (file) => {
  try { return fs.realpathSync(file); } catch { return null; }
};

function ours(file) {
  const cfg = configDir();
  const plugins = path.join(dataDir(), "plugins");
  if (inside(cfg, file) || inside(plugins, file)) return true;
  const real = realpath(file);
  const cfgReal = realpath(cfg);
  const pluginsReal = realpath(plugins);
  if (!real) return false;
  if ((cfgReal && inside(cfgReal, real)) || (pluginsReal && inside(pluginsReal, real))) return true;
  try {
    return fs.readdirSync(plugins, { withFileTypes: true }).some((entry) => {
      if (!entry.isSymbolicLink()) return false;
      const linked = realpath(path.join(plugins, entry.name));
      return linked && inside(linked, real);
    });
  } catch {
    return false;
  }
}

function run(args, quiet) {
  const bin = vscode.workspace.getConfiguration("zwei").get("path") || "zwei";
  execFile(bin, args, (err, stdout, stderr) => {
    const msg = (stderr || stdout || "").trim();
    if (err) vscode.window.showErrorMessage(`Zwei: ${msg || err.message}`);
    else if (msg && !quiet) vscode.window.showInformationMessage(msg);
  });
}

function activate(context) {
  context.subscriptions.push(
    vscode.commands.registerCommand("zwei.reload", () => run(["reload"])),
    vscode.commands.registerCommand("zwei.show", () => run(["show"], true)),
    vscode.commands.registerCommand("zwei.log", () => vscode.window.showTextDocument(vscode.Uri.file(path.join(dataDir(), "zwei.log")))),
    vscode.commands.registerCommand("zwei.config", () => vscode.window.showTextDocument(vscode.Uri.file(path.join(configDir(), "init.lua")))),
    vscode.commands.registerCommand("zwei.eval", () => {
      const ed = vscode.window.activeTextEditor;
      if (!ed) return;
      const text = ed.selection.isEmpty ? ed.document.lineAt(ed.selection.active.line).text : ed.document.getText(ed.selection);
      run(["eval", "--", text]);
    }),
    vscode.workspace.onDidSaveTextDocument((doc) => {
      if (doc.uri.scheme === "file" && doc.languageId === "lua" &&
          vscode.workspace.getConfiguration("zwei").get("reloadOnSave") && ours(doc.fileName)) run(["reload"], true);
    })
  );
}

module.exports = { activate, deactivate() {} };
