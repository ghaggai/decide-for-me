'use strict';
const {
  app, BrowserWindow, Tray, Menu, ipcMain, Notification, globalShortcut, nativeImage, dialog, clipboard,
} = require('electron');
const path = require('path');
const fs = require('fs');
const Logic = require('./src/logic');

if (process.env.DFM_USER_DATA) app.setPath('userData', process.env.DFM_USER_DATA);
app.setAppUserModelId('com.ghaggai.decideforme.desktop');

if (!process.env.DFM_USER_DATA && !app.requestSingleInstanceLock()) {
  app.quit();
}

let win = null;
let tray = null;
let quitting = false;
const iconPath = path.join(__dirname, 'build', 'icon.png');
const storeFile = () => path.join(app.getPath('userData'), 'decide-for-me.json');

// ---------- storage ----------

function loadData() {
  let raw = {};
  try {
    raw = JSON.parse(fs.readFileSync(storeFile(), 'utf8'));
  } catch (e) {
    raw = {};
  }
  return {
    history: Logic.historyFromArray(raw.history),
    settings: Logic.normalizeSettings(raw.settings),
    beacon: raw.beacon && Number.isInteger(raw.beacon.round) && typeof raw.beacon.firstSeen === 'number' ? raw.beacon : null,
  };
}

function saveData(data) {
  const file = storeFile();
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = file + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(data));
  fs.renameSync(tmp, file);
}

// ---------- beacon ----------

async function fetchBeacon() {
  for (const url of Logic.BEACON_URLS) {
    try {
      const res = await fetch(url, { cache: 'no-store', signal: AbortSignal.timeout(4000) });
      if (res.status !== 200) continue;
      const pulse = Logic.parse(await res.text());
      if (pulse) return pulse;
    } catch (e) {
      // try the next address
    }
  }
  return null;
}

// ---------- notifications ----------

const timers = new Map();
let nudgeTimer = null;

function showWindow(tab) {
  if (!win) createWindow();
  if (win.isMinimized()) win.restore();
  win.show();
  win.focus();
  if (tab) win.webContents.send('goto', tab);
}

function notify(title, body, tab) {
  try {
    if (!Notification.isSupported()) return;
    const n = new Notification({ title, body, icon: iconPath });
    n.on('click', () => showWindow(tab));
    n.show();
  } catch (e) {
    // notifications are best effort
  }
}

function schedule(id, at, title, body) {
  cancel(id);
  const delay = Math.max(0, at - Date.now());
  const tab = id === 'timer' ? 'decide' : 'history';
  timers.set(id, setTimeout(() => {
    timers.delete(id);
    notify(title, body, tab);
  }, Math.min(delay, 2147483000)));
}

function cancel(id) {
  const t = timers.get(id);
  if (t) clearTimeout(t);
  timers.delete(id);
}

function setNudge(enabled, minute) {
  if (nudgeTimer) clearTimeout(nudgeTimer);
  nudgeTimer = null;
  if (!enabled) return;
  const at = Logic.nextNudge(Date.now(), minute);
  nudgeTimer = setTimeout(() => {
    notify('Decide For Me', 'Anything to decide today?', 'decide');
    setNudge(true, minute);
  }, Math.min(at - Date.now(), 2147483000));
}

// ---------- window, tray, shortcut ----------

function quickFlip() {
  showWindow('decide');
  const send = () => win.webContents.send('quick-flip');
  if (win.webContents.isLoading()) win.webContents.once('did-finish-load', () => setTimeout(send, 200));
  else send();
}

function createWindow() {
  win = new BrowserWindow({
    width: 980,
    height: 800,
    minWidth: 700,
    minHeight: 640,
    title: 'Decide For Me',
    icon: iconPath,
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: false,
      backgroundThrottling: false,
    },
  });
  win.setMenuBarVisibility(false);
  win.loadFile(path.join(__dirname, 'index.html'));
  win.on('close', (e) => {
    if (!quitting) {
      e.preventDefault();
      win.hide();
    }
  });
  win.on('closed', () => { win = null; });
}

function createTray() {
  try {
    const img = nativeImage.createFromPath(iconPath).resize({ width: 24, height: 24 });
    tray = new Tray(img);
    tray.setToolTip('Decide For Me');
    tray.setContextMenu(Menu.buildFromTemplate([
      { label: 'Open Decide For Me', click: () => showWindow() },
      { label: 'Quick flip', accelerator: 'CommandOrControl+Shift+D', click: quickFlip },
      { type: 'separator' },
      { label: 'Quit', click: () => { quitting = true; app.quit(); } },
    ]));
    tray.on('click', () => showWindow());
  } catch (e) {
    tray = null;
  }
}

app.on('before-quit', () => { quitting = true; });
app.on('second-instance', () => showWindow());
app.on('window-all-closed', () => { /* stay in the tray */ });

app.whenReady().then(() => {
  Menu.setApplicationMenu(null);
  ipcMain.handle('beacon:fetch', () => fetchBeacon());
  ipcMain.handle('store:load', () => loadData());
  ipcMain.handle('store:save', (_e, data) => { saveData(data); return true; });
  ipcMain.handle('notify:schedule', (_e, id, at, title, body) => { schedule(id, at, title, body); return true; });
  ipcMain.handle('notify:cancel', (_e, id) => { cancel(id); return true; });
  ipcMain.handle('nudge:set', (_e, enabled, minute) => { setNudge(enabled, minute); return true; });
  ipcMain.handle('share:save', async (_e, dataUrl) => {
    const r = await dialog.showSaveDialog(win, { defaultPath: 'decide-for-me.png', filters: [{ name: 'PNG image', extensions: ['png'] }] });
    if (r.canceled || !r.filePath) return false;
    fs.writeFileSync(r.filePath, nativeImage.createFromDataURL(dataUrl).toPNG());
    return true;
  });
  ipcMain.handle('share:copy', (_e, dataUrl) => {
    clipboard.writeImage(nativeImage.createFromDataURL(dataUrl));
    return true;
  });

  createWindow();
  createTray();
  try {
    globalShortcut.register('CommandOrControl+Shift+D', quickFlip);
  } catch (e) {
    // another app may own the shortcut
  }
  // Re-arm the daily nudge from saved settings.
  const settings = loadData().settings;
  setNudge(settings.dailyNudge, settings.nudgeMinute);
});

app.on('will-quit', () => globalShortcut.unregisterAll());
