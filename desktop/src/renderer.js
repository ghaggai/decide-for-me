'use strict';
const $ = (id) => document.getElementById(id);
const L = window.Logic;
const bridge = window.api;

let data = { history: [], settings: L.normalizeSettings(null), beacon: null };
let mode = 'yesno';
let busy = false;
let current = null; // history entry shown on the stage
let timerEnd = 0;
let timerTick = null;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const persist = () => bridge.save(data);

// ---------- theme ----------
function applyTheme() {
  const t = L.THEMES[data.settings.theme];
  const root = document.documentElement.style;
  root.setProperty('--bg', t.bg); root.setProperty('--card', t.card); root.setProperty('--text', t.text);
  root.setProperty('--muted', t.muted); root.setProperty('--accent', t.accent); root.setProperty('--on-accent', t.onAccent);
  root.setProperty('--yes', t.yes); root.setProperty('--no', t.no); root.setProperty('--border', t.border);
  document.documentElement.dataset.theme = data.settings.theme;
  renderThemes();
}

function renderThemes() {
  const box = $('themes');
  box.textContent = '';
  for (const name of L.THEME_NAMES) {
    const t = L.THEMES[name];
    const b = document.createElement('button');
    b.className = 'theme';
    b.id = 'theme-' + name;
    b.setAttribute('aria-pressed', String(data.settings.theme === name));
    const n = document.createElement('div');
    n.className = 'name';
    n.textContent = name;
    const sw = document.createElement('div');
    sw.className = 'swatches';
    for (const c of [t.bg, t.accent, t.yes, t.no, t.text]) {
      const i = document.createElement('i');
      i.style.background = c;
      sw.appendChild(i);
    }
    b.append(n, sw);
    b.addEventListener('click', () => {
      data.settings.theme = name;
      persist();
      applyTheme();
    });
    box.appendChild(b);
  }
}

// ---------- tabs ----------
function showTab(tab) {
  for (const t of ['decide', 'history', 'settings']) {
    $('view-' + t).hidden = t !== tab;
    $('tab-' + t).classList.toggle('active', t === tab);
  }
  if (tab === 'history') renderHistory();
  if (tab === 'settings') renderSettings();
  if (tab === 'decide') renderCheckin();
}

// ---------- header, checkin ----------
function renderStreak() {
  const n = L.streak(data.history);
  $('streak').textContent = n > 0 ? `Streak: ${n}` : 'No streak yet';
  const m = L.milestoneText(n);
  $('milestone').hidden = !m;
  $('milestone').textContent = m || '';
}

function pendingCheckin() {
  const now = Date.now();
  return data.history.find((e) => (e.followed === null || e.followed === undefined) && now - e.time >= L.CHECKIN_MS) || null;
}

function renderCheckin() {
  const e = pendingCheckin();
  $('checkin').hidden = !e;
  if (!e) return;
  $('checkin-text').textContent = `Did you follow it? ${e.question}: ${L.answerText(e)}`;
  $('checkin-yes').onclick = () => setFollowed(e, true);
  $('checkin-no').onclick = () => setFollowed(e, false);
}

function setFollowed(e, v) {
  e.followed = v;
  bridge.cancel('checkin:' + e.time);
  persist();
  renderStreak();
  renderCheckin();
  renderHistory();
}

function scheduleCheckin(e) {
  if (!data.settings.checkinReminder || e.followed !== null) return;
  const at = e.time + L.CHECKIN_MS;
  if (at > Date.now() - 1000) bridge.schedule('checkin:' + e.time, at, 'Did you follow it?', `${e.question}: ${L.answerText(e)}`);
}

// ---------- history ----------
function fmtTime(ms) {
  return new Date(ms).toLocaleString(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
}

function answerClass(e) {
  return e.kind === 'options' ? 'pick' : e.yes ? 'yes' : 'no';
}

function renderHistory() {
  $('feeling-summary').textContent = L.feelingSummary(data.history);
  $('history-empty').hidden = data.history.length > 0;
  const ul = $('history-list');
  ul.textContent = '';
  for (const e of data.history) {
    const li = document.createElement('li');
    const top = document.createElement('div');
    top.className = 'h-top';
    const q = document.createElement('span');
    q.className = 'h-q';
    q.textContent = e.question;
    const a = document.createElement('span');
    a.className = 'h-a ' + answerClass(e);
    a.textContent = L.answerText(e);
    top.append(q, a);
    const meta = document.createElement('div');
    meta.className = 'h-meta';
    meta.textContent = `${fmtTime(e.time)} · ${e.source}`;
    li.append(top, meta);
    const act = document.createElement('div');
    act.className = 'h-actions';
    if (e.followed === true || e.followed === false) {
      const c = document.createElement('span');
      c.className = 'chip';
      c.textContent = e.followed ? 'Followed it' : "Didn't follow it";
      act.appendChild(c);
    } else {
      const y = document.createElement('button');
      y.className = 'btn small';
      y.textContent = 'I did it';
      y.onclick = () => setFollowed(e, true);
      const n = document.createElement('button');
      n.className = 'btn small ghost';
      n.textContent = "I didn't";
      n.onclick = () => setFollowed(e, false);
      act.append(y, n);
    }
    if (e.feeling) {
      const c = document.createElement('span');
      c.className = 'chip';
      c.textContent = e.feeling === 'relieved' ? 'Relieved' : 'Disappointed';
      act.appendChild(c);
    }
    li.appendChild(act);
    ul.appendChild(li);
  }
  $('rem-checkin').checked = data.settings.checkinReminder;
  $('rem-nudge').checked = data.settings.dailyNudge;
  const m = data.settings.nudgeMinute;
  $('nudge-time').value = String(Math.floor(m / 60)).padStart(2, '0') + ':' + String(m % 60).padStart(2, '0');
}

function renderSettings() {
  $('daily-limit').value = String(data.settings.dailyLimit);
  const n = L.decisionsToday(data.history, Date.now());
  $('today-count').textContent = `Answers so far today: ${n}`;
}

// ---------- stage ----------
function setMessage(text, limit) {
  const m = $('message');
  m.hidden = !text;
  m.textContent = text || '';
  m.classList.toggle('limit', !!limit);
}

function resetTimer() {
  clearInterval(timerTick);
  timerTick = null;
  timerEnd = 0;
  bridge.cancel('timer');
  $('timer-start').hidden = false;
  $('timer-run').hidden = true;
  $('timer-done').hidden = true;
}

function tickTimer() {
  const left = Math.max(0, Math.ceil((timerEnd - Date.now()) / 1000));
  $('timer-clock').textContent = String(Math.floor(left / 60)).padStart(2, '0') + ':' + String(left % 60).padStart(2, '0');
  if (left === 0) {
    clearInterval(timerTick);
    timerTick = null;
    $('timer-run').hidden = true;
    $('timer-done').hidden = false;
  }
}

function startTimer() {
  timerEnd = Date.now() + L.TIMER_SECONDS * 1000;
  $('timer-start').hidden = true;
  $('timer-run').hidden = false;
  $('timer-done').hidden = true;
  tickTimer();
  timerTick = setInterval(tickTimer, 250);
  bridge.schedule('timer', timerEnd, 'Two minutes done', 'Keep going or stop, your call.');
}

function stopTimer() {
  resetTimer();
}

function paintAnswer(e) {
  const a = $('answer');
  a.hidden = false;
  a.textContent = L.answerText(e);
  a.className = 'answer ' + answerClass(e);
  void a.offsetWidth;
  a.classList.add('flip');
}

function paintSource(e, stale, lockedNote) {
  $('source').textContent = e.source;
  $('stale-note').hidden = !stale;
  $('lock-note').hidden = !lockedNote;
}

function showGut(e) {
  $('gut').hidden = false;
  $('gut-note').hidden = true;
  $('gut-relieved').disabled = !!e.feeling;
  $('gut-disappointed').disabled = !!e.feeling;
}

function showAfterGo(e) {
  showGut(e);
  $('timer').hidden = !L.offersTimer(e);
  resetTimer();
  $('share').hidden = false;
}

async function run(quick) {
  if (busy) return;
  setMessage('');
  const args = {
    history: data.history, settings: data.settings, mode, quick,
    question: $('question').value, optionsText: $('options').value, now: Date.now(),
  };
  const pre = L.precheck(args);
  if (pre.status === 'invalid' || pre.status === 'limit') {
    $('stage').hidden = true;
    resetTimer();
    return setMessage(pre.message, pre.status === 'limit');
  }
  $('stage').hidden = false;
  resetTimer();
  $('gut').hidden = true;
  $('timer').hidden = true;
  $('share').hidden = true;
  $('answer').hidden = true;
  if (pre.status === 'locked') {
    current = pre.decision;
    $('stage-label').textContent = current.question;
    $('countdown').textContent = '';
    paintAnswer(current);
    paintSource(current, false, true);
    showAfterGo(current);
    if (current.feeling) $('gut').hidden = true;
    return;
  }
  busy = true;
  $('decide').disabled = true;
  $('quick').disabled = true;
  try {
    $('stage-label').textContent = pre.label;
    $('countdown').className = 'countdown';
    $('countdown').textContent = '...';
    $('source').textContent = 'Asking the beacon...';
    $('stale-note').hidden = true;
    $('lock-note').hidden = true;
    const pulse = await bridge.fetchBeacon();
    const now = Date.now();
    const stored = data.beacon;
    const stale = !!pulse && L.isStale(stored && stored.round, stored && stored.firstSeen, pulse.round, now);
    const firstSeen = stored && pulse && stored.round === pulse.round ? stored.firstSeen : now;
    data.beacon = L.nextBeaconState(stored, pulse, now);
    const source = L.sourceLine(pulse, stale, firstSeen);
    const res = L.decide(Object.assign({}, args, { now, pulse, salt: L.newSalt(), source }));
    if (res.status !== 'new') return setMessage(res.message || '');
    const e = res.decision;
    data.history.unshift(e);
    persist();
    current = e;
    renderStreak();
    scheduleCheckin(e);
    $('source').textContent = source;
    for (let n = 5; n >= 1; n--) {
      $('countdown').textContent = String(n);
      await sleep(1000);
    }
    $('countdown').textContent = 'GO';
    $('countdown').className = 'countdown go';
    paintAnswer(e);
    paintSource(e, stale, false);
    showAfterGo(e);
  } finally {
    busy = false;
    $('decide').disabled = false;
    $('quick').disabled = false;
  }
}

function setFeeling(f) {
  if (!current || current.feeling) return;
  current.feeling = f;
  persist();
  $('gut-relieved').disabled = true;
  $('gut-disappointed').disabled = true;
  const note = $('gut-note');
  note.hidden = f !== 'disappointed';
  note.textContent = f === 'disappointed' ? L.DISAPPOINTED_NOTE : '';
}

// ---------- share image ----------
function shareImage() {
  const c = document.createElement('canvas');
  c.width = 1080; c.height = 1080;
  const g = c.getContext('2d');
  const t = L.THEMES[data.settings.theme];
  g.fillStyle = t.accent; g.fillRect(0, 0, 1080, 1080);
  g.fillStyle = t.onAccent; g.textAlign = 'center';
  g.font = '600 48px sans-serif';
  g.fillText(current.kind === 'options' ? 'The universe picked' : 'The universe said', 540, 330);
  const text = L.answerText(current);
  let size = 200;
  g.font = `900 ${size}px sans-serif`;
  while (g.measureText(text).width > 920 && size > 40) { size -= 8; g.font = `900 ${size}px sans-serif`; }
  g.fillText(text, 540, 560);
  g.font = '500 40px sans-serif';
  const q = current.question.length > 60 ? current.question.slice(0, 57) + '...' : current.question;
  g.fillText(q, 540, 700, 960);
  g.font = '500 30px sans-serif';
  g.fillText('Decide For Me, with the CU Randomness Beacon', 540, 980);
  return c.toDataURL('image/png');
}

// ---------- wiring ----------
function setMode(m) {
  mode = m;
  $('mode-yesno').classList.toggle('active', m === 'yesno');
  $('mode-options').classList.toggle('active', m === 'options');
  $('mode-yesno').setAttribute('aria-pressed', String(m === 'yesno'));
  $('mode-options').setAttribute('aria-pressed', String(m === 'options'));
  $('options-wrap').hidden = m !== 'options';
  $('question-label').textContent = m === 'options' ? 'Question (optional)' : 'Should I…';
  $('question').placeholder = m === 'options' ? 'what should I have for dinner?' : 'take a walk after lunch?';
  setMessage('');
}

function saveNudge() {
  const [h, m] = ($('nudge-time').value || '20:00').split(':').map(Number);
  data.settings.nudgeMinute = h * 60 + m;
  data.settings.dailyNudge = $('rem-nudge').checked;
  persist();
  bridge.setNudge(data.settings.dailyNudge, data.settings.nudgeMinute);
}

async function init() {
  data = await bridge.load();
  data.settings = L.normalizeSettings(data.settings);
  applyTheme();
  renderStreak();
  renderCheckin();
  for (const t of ['decide', 'history', 'settings']) $('tab-' + t).addEventListener('click', () => showTab(t));
  $('mode-yesno').addEventListener('click', () => setMode('yesno'));
  $('mode-options').addEventListener('click', () => setMode('options'));
  $('decide').addEventListener('click', () => run(false));
  $('quick').addEventListener('click', () => run(true));
  $('question').addEventListener('keydown', (e) => { if (e.key === 'Enter') run(false); });
  $('gut-relieved').addEventListener('click', () => setFeeling('relieved'));
  $('gut-disappointed').addEventListener('click', () => setFeeling('disappointed'));
  $('timer-start').addEventListener('click', startTimer);
  $('timer-stop').addEventListener('click', stopTimer);
  $('share-save').addEventListener('click', () => current && bridge.saveImage(shareImage()));
  $('share-copy').addEventListener('click', () => current && bridge.copyImage(shareImage()));
  $('rem-checkin').addEventListener('change', () => {
    data.settings.checkinReminder = $('rem-checkin').checked;
    persist();
    if (data.settings.checkinReminder) data.history.forEach(scheduleCheckin);
    else data.history.forEach((e) => bridge.cancel('checkin:' + e.time));
  });
  $('rem-nudge').addEventListener('change', saveNudge);
  $('nudge-time').addEventListener('change', saveNudge);
  $('daily-limit').addEventListener('change', () => {
    data.settings.dailyLimit = Number($('daily-limit').value);
    persist();
    renderSettings();
  });
  bridge.onQuickFlip(() => { showTab('decide'); run(true); });
  bridge.onGoto((tab) => showTab(tab));
  data.history.forEach(scheduleCheckin);
  setInterval(renderCheckin, 30000);
  document.body.dataset.ready = '1';
}

init();
