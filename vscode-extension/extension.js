// Cuelight VS Code extension.
// 1. Colors the title bar with a color derived from the project name.
// 2. Writes ~/.cuelight/windows/<id>.json while the window is open.
// 3. Starts the Cuelight menu bar app if it isn't running.
const vscode = require('vscode');
const { execFile } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

// Must stay identical to PALETTES in menubar-app/main.swift (see docs/color.md).
const PALETTES = {
  vivid: ['#F72585', '#B5179E', '#7209B7', '#560BAD', '#480CA8', '#3A0CA3', '#3F37C9', '#4361EE', '#4895EF', '#4CC9F0'],
  pastel: ['#FFADAD', '#FFD6A5', '#FDFFB6', '#CAFFBF', '#9BF6FF', '#A0C4FF', '#BDB2FF', '#FFC6FF', '#CDB4DB', '#B5E48C'],
};
const STATE_DIR = path.join(os.homedir(), '.cuelight');
const TITLE_KEYS = ['titleBar.activeBackground', 'titleBar.activeForeground', 'titleBar.inactiveBackground', 'titleBar.inactiveForeground'];

const SETTINGS_FILE = path.join(STATE_DIR, 'settings.json');
const WINDOWS_DIR = path.join(STATE_DIR, 'windows');

let windowFile = null;
let windowId = null;
let windowRecord = null;
let projectName = null;

function readJSON(file) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return {}; }
}

function paletteColors() {
  return PALETTES[readJSON(SETTINGS_FILE).palette] || PALETTES.vivid;
}

// Index the project's name gives in a palette of `size` colors.
function preferredIndex(name, size) {
  return crypto.createHash('sha256').update(name, 'utf8').digest().readUInt32BE(0) % size;
}

function isAlive(pid) {
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; }
}

// The free index farthest from the taken ones (ties: the lowest), or `preferred` if it is free or none is.
function pickIndex(preferred, taken, size) {
  if (!taken.has(preferred)) return preferred;
  let best = preferred, bestDistance = 0;
  for (let i = 0; i < size; i++) {
    if (taken.has(i)) continue;
    const distance = Math.min(...[...taken].map(t => Math.abs(i - t)));
    if (distance > bestDistance) { best = i; bestDistance = distance; }
  }
  return best;
}

// Color of every open window, by window id, so that no two share one.
// Must stay identical to assignColors in menubar-app/main.swift (see "Assignment" in docs/color.md).
function assignColors() {
  const overrides = readJSON(path.join(STATE_DIR, 'colors.json'));
  const palette = paletteColors();
  let files = [];
  try { files = fs.readdirSync(WINDOWS_DIR).filter(f => f.endsWith('.json')); } catch {}
  const windows = [];
  for (const file of files) {
    const w = readJSON(path.join(WINDOWS_DIR, file));
    if (typeof w.path !== 'string' || typeof w.name !== 'string') continue;
    const pid = typeof w.pid === 'number' ? w.pid : (typeof w.pid === 'string' && /^\d+$/.test(w.pid) ? Number(w.pid) : null);
    if (pid !== null && !isAlive(pid)) continue;
    windows.push({ id: file.slice(0, -5), name: w.name, openedAt: typeof w.openedAt === 'string' ? w.openedAt : '' });
  }
  windows.sort((a, b) => a.openedAt !== b.openedAt ? (a.openedAt < b.openedAt ? -1 : 1) : (a.id < b.id ? -1 : 1));

  const colors = {};
  const taken = new Set();
  const upper = palette.map(c => c.toUpperCase());
  for (const w of windows) {
    if (typeof overrides[w.name] !== 'string') continue;
    colors[w.id] = overrides[w.name];
    const i = upper.indexOf(overrides[w.name].toUpperCase());
    if (i >= 0) taken.add(i);
  }
  for (const w of windows) {
    if (w.id in colors) continue;
    const i = pickIndex(preferredIndex(w.name, palette.length), taken, palette.length);
    taken.add(i);
    colors[w.id] = palette[i];
  }
  return colors;
}

// This window's color; the name alone decides if its file can't be read.
function colorFor(id, name) {
  const assigned = assignColors()[id];
  if (assigned) return assigned;
  const forced = readJSON(path.join(STATE_DIR, 'colors.json'))[name];
  if (typeof forced === 'string') return forced;
  const palette = paletteColors();
  return palette[preferredIndex(name, palette.length)];
}

// Dark text on light colors (WCAG relative luminance > 0.4), white otherwise.
function textColorFor(hex) {
  const [r, g, b] = [1, 3, 5].map(i => {
    const c = parseInt(hex.slice(i, i + 2), 16) / 255;
    return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.4 ? '#1D1D22' : '#FFFFFF';
}

function writeAtomic(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, text);
  fs.renameSync(tmp, file);
}

async function colorTitleBar(color) {
  const config = vscode.workspace.getConfiguration('workbench');
  const current = config.inspect('colorCustomizations').workspaceValue || {};
  const text = textColorFor(color);
  const wanted = {
    'titleBar.activeBackground': color,
    'titleBar.activeForeground': text,
    'titleBar.inactiveBackground': color + 'B3',
    'titleBar.inactiveForeground': text + '99',
  };
  if (TITLE_KEYS.every(k => current[k] === wanted[k])) return; // already set: don't touch the file
  await config.update('colorCustomizations', { ...current, ...wanted }, vscode.ConfigurationTarget.Workspace);
}

function registerWindow(folderPath, name) {
  windowId = crypto.createHash('sha1').update(folderPath).digest('hex').slice(0, 12);
  windowFile = path.join(WINDOWS_DIR, `${windowId}.json`);
  windowRecord = { path: folderPath, name, pid: process.pid, openedAt: new Date().toISOString() };
  writeFocus(vscode.window.state.focused);
}

// Rewrites the window file with the focus state. lastFocusedAt is updated when the window gains
// and when it loses the focus, so the app knows whether a finished Claude turn was seen.
function writeFocus(focused) {
  if (!windowFile) return;
  const wasFocused = windowRecord.focused;
  windowRecord.focused = focused;
  if (focused || wasFocused) windowRecord.lastFocusedAt = new Date().toISOString();
  writeAtomic(windowFile, JSON.stringify(windowRecord, null, 2));
}

function unregisterWindow() {
  if (windowFile) { try { fs.unlinkSync(windowFile); } catch {} }
  windowFile = null;
  windowId = null;
  windowRecord = null;
}

async function setup() {
  unregisterWindow();
  const folder = vscode.workspace.workspaceFolders && vscode.workspace.workspaceFolders[0];
  if (!folder || folder.uri.scheme !== 'file') return;
  const folderPath = folder.uri.fsPath.replace(/\/+$/, '');
  const name = path.basename(folderPath);
  registerWindow(folderPath, name);
  projectName = name;
  // -g: stay in the background. Does nothing visible if the app is already running.
  execFile('/usr/bin/open', ['-g', '-b', 'com.louisbadr.cuelight'], () => {});
  await recolor();
}

async function recolor() {
  if (windowId) await colorTitleBar(colorFor(windowId, projectName));
}

function activate(context) {
  setup().catch(err => console.error('Cuelight:', err));
  context.subscriptions.push(vscode.workspace.onDidChangeWorkspaceFolders(() => setup()));
  context.subscriptions.push(vscode.window.onDidChangeWindowState(state => {
    if (windowRecord && state.focused !== windowRecord.focused) writeFocus(state.focused);
  }));
  // Palette changed from the app's menu. watchFile polls the path, so it survives atomic renames.
  const onChange = () => recolor().catch(() => {});
  fs.watchFile(SETTINGS_FILE, { interval: 1000 }, onChange);
  context.subscriptions.push({ dispose: () => fs.unwatchFile(SETTINGS_FILE, onChange) });
  // Another window opened or closed: the assignment may have changed. Bursts of changes become one recolor.
  let pending = null;
  try {
    fs.mkdirSync(WINDOWS_DIR, { recursive: true });
    const watcher = fs.watch(WINDOWS_DIR, () => {
      clearTimeout(pending);
      pending = setTimeout(onChange, 200);
    });
    context.subscriptions.push({ dispose: () => { clearTimeout(pending); watcher.close(); } });
  } catch {}
}

function deactivate() {
  unregisterWindow();
}

module.exports = { activate, deactivate };
