'use strict';
const { _electron: electron } = require('@playwright/test');
const path = require('path');
const fs = require('fs');
const os = require('os');

const shots = path.join(__dirname, '..', 'shots');
fs.mkdirSync(shots, { recursive: true });
const userData = fs.mkdtempSync(path.join(os.tmpdir(), 'dfm-'));

(async () => {
  const app = await electron.launch({
    args: [path.join(__dirname, '..'), '--no-sandbox'],
    env: { ...process.env, DFM_USER_DATA: userData },
  });
  try {
    const win = await app.firstWindow();
    win.on('console', (m) => console.log('[console]', m.text()));
    win.on('pageerror', (e) => console.log('[pageerror]', e.message));
    await win.waitForSelector('body[data-ready="1"]', { state: 'attached', timeout: 30000 });
    const shot = (name) => win.screenshot({ path: path.join(shots, name + '.png') });
    const waitGo = async () => {
      await win.waitForSelector('#countdown.go', { timeout: 40000 });
      await win.waitForTimeout(800);
    };
    await shot('01-home');

    // yes/no
    await win.fill('#question', 'Should I take a walk after lunch?');
    await win.click('#decide');
    await win.waitForTimeout(1500);
    await shot('02-countdown');
    await waitGo();
    const ans = (await win.textContent('#answer')).trim();
    if (!/^(YES|NO)$/.test(ans)) throw new Error('bad answer ' + ans);
    const src = await win.textContent('#source');
    console.log('answer:', ans, '| source:', src);
    if (!/Beacon/.test(src)) console.log('WARNING: beacon not used in this run');
    await shot('03-answer');
    await win.click('#gut-disappointed');
    await shot('04-gutcheck');

    // locked repeat
    await win.click('#decide');
    await win.waitForSelector('#lock-note:not([hidden])');
    await shot('05-locked');

    // options mode
    await win.click('#mode-options');
    await win.fill('#question', 'What for dinner?');
    await win.fill('#options', 'rice, eggs, nothing');
    await shot('06-options-input');
    await win.click('#decide');
    await waitGo();
    const pick = (await win.textContent('#answer')).trim();
    if (!['rice', 'eggs', 'nothing'].includes(pick)) throw new Error('bad pick ' + pick);
    await win.click('#gut-relieved');
    await win.click('#timer-start');
    await win.waitForTimeout(1300);
    await shot('07-options-timer');
    await win.click('#timer-stop');

    // history, settings, themes
    await win.click('#tab-history');
    await shot('08-history');
    await win.click('#tab-settings');
    await shot('09-settings-indigo');
    for (const t of ['Sunset', 'Forest', 'Midnight']) {
      await win.click('#theme-' + t);
      await win.waitForTimeout(400);
      await shot('10-theme-' + t.toLowerCase());
    }
    await win.click('#tab-decide');
    await shot('11-midnight-home');
    await win.click('#tab-settings');
    await win.click('#theme-Indigo');

    // quick flip through the same path as the tray item and shortcut
    await win.click('#tab-decide');
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].webContents.send('quick-flip'));
    await win.waitForSelector('#stage-label:text-is("Quick flip")');
    await win.waitForSelector('#countdown:not(.go)');
    await waitGo();
    if ((await win.textContent('#stage-label')).trim() !== 'Quick flip') throw new Error('quick flip label');
    await shot('12-quickflip');

    // daily limit
    await win.click('#tab-settings');
    await win.selectOption('#daily-limit', '3');
    await shot('13-limit-setting');
    await win.click('#tab-decide');
    await win.click('#mode-yesno');
    await win.fill('#question', 'Should I decide one more thing?');
    await win.click('#decide');
    await win.waitForSelector('#message:not([hidden])');
    const msg = await win.textContent('#message');
    if (!msg.includes("That's enough deciding for today. Go do something.")) throw new Error('limit msg: ' + msg);
    await shot('14-daily-limit');
    await win.click('#quick');
    await win.waitForTimeout(300);
    console.log('SMOKE OK');
  } finally {
    await app.close().catch(() => {});
  }
})().catch((e) => { console.error(e); process.exit(1); });
