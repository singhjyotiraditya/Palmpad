// Palmpad's helper for VS Code. One copy runs in each VS Code window and connects to a private
// socket that only your own Mac account can open. It never uses the network, and says nothing
// about your projects until you open the VS Code page on your phone.
const vscode = require('vscode');
const net = require('net'), os = require('os'), path = require('path');
const { execFile } = require('child_process');

const address = process.env.PALMPAD_SOCKET || path.join(os.homedir(), 'Library/Application Support/Palmpad/vscode.sock');
const jobs = new Map();   // terminal → its last command
const ids = new Map();
let socket = null, retry = null, gone = false, nextId = 1;
let watchedUntil = 0, focusedAt = vscode.window.state.focused ? Date.now() : 0, updateTimer = null;

const idOf = terminal => { if (!ids.has(terminal)) ids.set(terminal, nextId++); return ids.get(terminal); };
const terminals = () => vscode.window.terminals.filter(t => !t.creationOptions.hideFromUser);
function find(id) {
  const terminal = terminals().find(t => idOf(t) === id);
  if (!terminal) throw Error('gone');
  return terminal;
}

/** Turns raw terminal output into its last few plain lines. */
function plain(raw) {
  const text = raw
    .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, '')       // titles and other hidden notes
    .replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '')                   // colours and cursor moves
    .replace(/\x1b[ -/]*[0-~]/g, '')
    .replace(/\r+\n/g, '\n');
  return text.split('\n')
    .map(line => line.slice(line.lastIndexOf('\r') + 1).replace(/[\x00-\x08\x0b-\x1f\x7f]/g, '').trimEnd().slice(0, 200))
    .filter(line => line).slice(-5).join('\n');
}

/** Whether something is running in a terminal. Commands from before the helper started have no record, so look. */
async function busy(terminal) {
  const job = jobs.get(terminal);
  if (job) return job.running;
  const shell = await terminal.processId;
  if (!shell) return false;
  return new Promise(done => execFile('/usr/bin/pgrep', ['-P', String(shell)], (error, out) => done(!error && !!out.trim())));
}

async function state() {
  const list = await Promise.all(terminals().map(async terminal => {
    const job = jobs.get(terminal);
    return {
      id: idOf(terminal), name: terminal.name.slice(0, 80), front: terminal === vscode.window.activeTerminal,
      command: job?.command.slice(0, 300) ?? '', running: await busy(terminal), done: !!job && !job.running, exit: job?.exit ?? null,
      seconds: job ? Math.round((Date.now() - job.since) / 1000) : 0, output: job ? plain(job.output) : '',
    };
  }));
  const folders = vscode.workspace.workspaceFolders ?? [];
  return {
    t: 'state', pid: process.ppid, focused: focusedAt, trusted: vscode.workspace.isTrusted,
    name: (vscode.workspace.name ?? '').slice(0, 120), path: vscode.workspace.workspaceFile?.fsPath ?? folders[0]?.uri.fsPath ?? '',
    unsaved: vscode.workspace.textDocuments.filter(d => d.isDirty).length, terminals: list,
  };
}

function send(message) { if (socket && !socket.connecting && socket.writable) socket.write(JSON.stringify(message) + '\n'); }
async function update() {
  clearTimeout(updateTimer); updateTimer = null;
  if (Date.now() < watchedUntil) send(await state());
}
function soon() { if (!updateTimer && Date.now() < watchedUntil) updateTimer = setTimeout(update, 300); }

const actions = {
  async watch() { watchedUntil = Date.now() + 8000; await update(); },
  async new() {
    if (!vscode.workspace.isTrusted) throw Error('untrusted');
    const terminal = vscode.window.createTerminal();
    terminal.show(true);
    return { id: idOf(terminal) };
  },
  // Runs in the terminal you chose, or in a new one if that is busy or there is none.
  async run({ id, s }) {
    if (!vscode.workspace.isTrusted) throw Error('untrusted');
    if (typeof s !== 'string' || !s.trim() || /[\x00-\x1f\x7f]/.test(s)) throw Error('empty');
    let terminal = id ? find(id) : null;
    if (!terminal || await busy(terminal)) terminal = vscode.window.createTerminal();
    terminal.show(true);
    terminal.sendText(s, true);
    return { id: idOf(terminal) };
  },
  async stop({ id }) { find(id).sendText('\x03', false); },   // Control-C
  async closeTerminal({ id }) { find(id).dispose(); },
  async show() {
    const here = vscode.workspace.workspaceFile ?? vscode.workspace.workspaceFolders?.[0]?.uri;
    // Opening a project that is already open brings its window to the front.
    if (here) await vscode.commands.executeCommand('vscode.openFolder', here, { forceNewWindow: true });
  },
  async open({ s }) { await vscode.commands.executeCommand('vscode.openFolder', vscode.Uri.file(s), { forceNewWindow: true }); },
  async recent() {
    const { workspaces = [] } = await vscode.commands.executeCommand('_workbench.getRecentlyOpened') ?? {};
    const places = workspaces.map(w => w.folderUri ?? w.workspace?.configPath).filter(uri => uri?.scheme === 'file');
    return { list: places.slice(0, 60).map(uri => vscode.Uri.from(uri).fsPath) };
  },
  // Answers first, because the window takes this helper with it.
  async close() { setTimeout(() => vscode.commands.executeCommand('workbench.action.closeWindow'), 60); },
};

function connect() {
  if (gone) return;
  let waiting = '';
  const mine = socket = net.connect(address);
  mine.setEncoding('utf8');
  mine.on('error', () => {});   // Palmpad isn't open; try again in a moment
  mine.on('close', () => { if (!gone) retry = setTimeout(connect, 3000); });
  mine.on('connect', () => send({ t: 'hello' }));
  mine.on('data', text => {
    waiting += text;
    const lines = waiting.split('\n');
    waiting = lines.pop();
    for (const line of lines) {
      let message;
      try { message = JSON.parse(line); } catch { continue; }
      const action = Object.hasOwn(actions, message.a) ? actions[message.a] : null;
      Promise.resolve().then(() => { if (!action) throw Error('unknown'); return action(message); })
        .then(result => send({ t: 'done', n: message.n, ok: true, ...result }), error => send({ t: 'done', n: message.n, ok: false, why: error.message }))
        .then(() => { if (message.a !== 'watch') soon(); });
    }
  });
}

exports.activate = context => {
  const w = vscode.window;
  context.subscriptions.push(
    w.onDidOpenTerminal(soon), w.onDidChangeActiveTerminal(soon),
    w.onDidCloseTerminal(terminal => { jobs.delete(terminal); ids.delete(terminal); soon(); }),
    w.onDidChangeWindowState(e => { if (e.focused) focusedAt = Date.now(); soon(); }),
    vscode.workspace.onDidChangeWorkspaceFolders(soon), vscode.workspace.onDidGrantWorkspaceTrust(soon),
    w.onDidStartTerminalShellExecution(async event => {
      const job = { command: event.execution.commandLine.value, running: true, exit: null, since: Date.now(), output: '' };
      jobs.set(event.terminal, job);
      soon();
      for await (const part of event.execution.read()) { job.output = (job.output + part).slice(-8000); soon(); }
    }),
    w.onDidEndTerminalShellExecution(event => {
      const job = jobs.get(event.terminal);
      if (job) { job.running = false; job.exit = event.exitCode ?? null; job.since = Date.now(); }
      soon();
    }));
  connect();
};
exports.deactivate = () => { gone = true; clearTimeout(retry); clearTimeout(updateTimer); socket?.destroy(); };
