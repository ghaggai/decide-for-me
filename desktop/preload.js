'use strict';
const { contextBridge, ipcRenderer } = require('electron');
const logic = require('./src/logic');

contextBridge.exposeInMainWorld('Logic', logic);
contextBridge.exposeInMainWorld('api', {
  fetchBeacon: () => ipcRenderer.invoke('beacon:fetch'),
  load: () => ipcRenderer.invoke('store:load'),
  save: (data) => ipcRenderer.invoke('store:save', data),
  schedule: (id, at, title, body) => ipcRenderer.invoke('notify:schedule', id, at, title, body),
  cancel: (id) => ipcRenderer.invoke('notify:cancel', id),
  setNudge: (enabled, minute) => ipcRenderer.invoke('nudge:set', enabled, minute),
  saveImage: (dataUrl) => ipcRenderer.invoke('share:save', dataUrl),
  copyImage: (dataUrl) => ipcRenderer.invoke('share:copy', dataUrl),
  onQuickFlip: (cb) => ipcRenderer.on('quick-flip', () => cb()),
  onGoto: (cb) => ipcRenderer.on('goto', (_e, tab) => cb(tab)),
});
