'use strict';
// All pure logic for the desktop app. Same rules as Sources/Decider.swift and
// android/.../Logic.kt. CommonJS, unit-tested in test/logic.test.js.
const crypto = require('crypto');

const BEACON_URLS = [
  'https://random.colorado.edu/api/curbyq/round/latest',
  'https://random.colorado.edu/api/chains/bafyriqhijw5soalbtppuwwjbskfiriqy6swa5qd5trgbzx4nypnu7mp7iyhx7m2iin2nxnglmngvjgirzb7bvlisxq3uygoik7ozbybxnftiw/pulses/latest',
];
const LOCK_MS = 60 * 60 * 1000;
const STALE_MS = 6 * 60 * 60 * 1000;
const CHECKIN_MS = 30 * 60 * 1000;
const TIMER_SECONDS = 120;
const LIMIT_CHOICES = [3, 5, 10, 0];
const MAX_OPTIONS = 8;
const LIMIT_MESSAGE = "That's enough deciding for today. Go do something.";
const DISAPPOINTED_NOTE = "That feeling tells you what you wanted. It's still your call.";

const DEFAULT_SETTINGS = {
  theme: 'Indigo',
  dailyLimit: 5,
  checkinReminder: true,
  dailyNudge: false,
  nudgeMinute: 20 * 60,
};

const THEMES = {
  Indigo: { bg: '#F4F5FF', card: '#FFFFFF', text: '#1E1B4B', muted: '#5B5F7A', accent: '#4F46E5', onAccent: '#FFFFFF', yes: '#15803D', no: '#B91C1C', border: '#D9DBF2' },
  Sunset: { bg: '#FFF3E8', card: '#FFFFFF', text: '#431407', muted: '#7C4A33', accent: '#C2410C', onAccent: '#FFFFFF', yes: '#166534', no: '#9F1239', border: '#F3D3BC' },
  Forest: { bg: '#EDF6EF', card: '#FFFFFF', text: '#10281A', muted: '#3F6150', accent: '#166534', onAccent: '#FFFFFF', yes: '#14632F', no: '#9A3412', border: '#C8E0D0' },
  Midnight: { bg: '#0F172A', card: '#1E293B', text: '#E8EDF6', muted: '#A3B0C7', accent: '#818CF8', onAccent: '#0F172A', yes: '#4ADE80', no: '#F87171', border: '#334155' },
};
const THEME_NAMES = Object.keys(THEMES);

// ---------- beacon ----------

function text(raw) {
  if (typeof raw === 'string') return raw;
  const link = raw && typeof raw === 'object' ? raw['/'] : null;
  if (link && typeof link === 'object' && typeof link.bytes === 'string') return link.bytes;
  return null;
}

function search(node) {
  if (Array.isArray(node)) {
    for (const item of node) {
      const found = search(item);
      if (found) return found;
    }
  } else if (node && typeof node === 'object') {
    const value = text(node.randomness);
    if (value !== null && value.length >= 32) {
      return { value, round: Number.isInteger(node.round) ? node.round : null };
    }
    for (const child of Object.values(node)) {
      const found = search(child);
      if (found) return found;
    }
  }
  return null;
}

/** Finds the first "randomness" field at any depth. Returns {value, round} or null. */
function parse(body) {
  try {
    return search(typeof body === 'string' ? JSON.parse(body) : body);
  } catch (e) {
    return null;
  }
}

// ---------- hashing ----------

function sha256(parts) {
  const h = crypto.createHash('sha256');
  for (const p of parts) h.update(typeof p === 'string' ? Buffer.from(p, 'utf8') : Buffer.from(p));
  return h.digest();
}

function newSalt() {
  return new Uint8Array(crypto.randomBytes(32));
}

/** Lowercase, split on anything that is not a letter or digit, join with one space. */
function normalize(question) {
  return String(question == null ? '' : question)
    .toLowerCase()
    .split(/[^\p{L}\p{N}]+/u)
    .filter((s) => s.length > 0)
    .join(' ');
}

/** Yes/no: low bit of digest[0] of beacon + salt + question (all UTF-8 bytes). */
function answer(beacon, salt, question) {
  const digest = sha256([beacon || '', salt, question]);
  return (digest[0] & 1) === 1;
}

/** Splits on commas and new lines, trims, drops empties, de-duplicates case-insensitively. */
function parseOptions(input) {
  const seen = new Set();
  const out = [];
  for (const piece of String(input == null ? '' : input).split(/[,\n\r]+/)) {
    const t = piece.trim();
    if (!t) continue;
    const k = t.toLowerCase();
    if (seen.has(k)) continue;
    seen.add(k);
    out.push(t);
  }
  return out;
}

function normalizeOptions(options) {
  return options.map(normalize);
}

/** Options mode: UInt32 big-endian of digest[0..3] mod n over
 *  beacon + salt + normalizedQuestion + "|" + normalizedOptions.join("|"). */
function optionIndex(beacon, salt, question, options) {
  const input = normalize(question) + '|' + normalizeOptions(options).join('|');
  const digest = sha256([beacon || '', salt, input]);
  return digest.readUInt32BE(0) % options.length;
}

// ---------- locks, streak, counts ----------

function lockKey(question, options) {
  if (options && options.length) {
    return normalize(question) + '|' + normalizeOptions(options).sort().join('|');
  }
  return normalize(question);
}

function entryKey(entry) {
  if (entry.kind === 'quick') return null;
  if (entry.key) return entry.key;
  if (entry.kind === 'options') return null;
  return normalize(entry.question);
}

/** The standing answer for this key, if it was given within the last hour (history is newest first). */
function findLocked(history, key, now) {
  if (key === null || key === undefined) return null;
  return history.find((e) => entryKey(e) === key && now - e.time < LOCK_MS) || null;
}

/** Follow-throughs in a row, newest first. Unanswered check-ins are skipped. */
function streak(history) {
  let n = 0;
  for (const e of history) {
    if (e.followed === null || e.followed === undefined) continue;
    if (!e.followed) break;
    n++;
  }
  return n;
}

const MILESTONES = {
  3: 'three in a row',
  7: 'a week of following through',
  14: 'two weeks',
  30: 'a month',
  100: 'one hundred',
};

function milestoneText(n) {
  return MILESTONES[n] ? `Streak ${n}: ${MILESTONES[n]}` : null;
}

function startOfDay(now) {
  const d = new Date(now);
  d.setHours(0, 0, 0, 0);
  return d.getTime();
}

/** New answers since local midnight (locked repeats are never stored, so they never count). */
function decisionsToday(history, now) {
  const start = startOfDay(now);
  return history.filter((e) => e.time >= start && e.time <= now).length;
}

function limitReached(history, dailyLimit, now) {
  return dailyLimit > 0 && decisionsToday(history, now) >= dailyLimit;
}

function feelingSummary(history) {
  const r = history.filter((e) => e.feeling === 'relieved').length;
  const d = history.filter((e) => e.feeling === 'disappointed').length;
  return `Relieved ${r}, disappointed ${d}`;
}

// ---------- stale beacon ----------

/** True when the beacon returned the round we already saw more than 6 hours ago. */
function isStale(storedRound, storedFirstSeen, fetchedRound, now) {
  if (storedRound === null || storedRound === undefined) return false;
  if (fetchedRound === null || fetchedRound === undefined) return false;
  if (storedFirstSeen === null || storedFirstSeen === undefined) return false;
  return storedRound === fetchedRound && now - storedFirstSeen > STALE_MS;
}

/** New persisted {round, firstSeen}: unchanged for the same round, reset when the round changes. */
function nextBeaconState(stored, pulse, now) {
  if (!pulse || pulse.round === null || pulse.round === undefined) return stored || null;
  if (stored && stored.round === pulse.round) return stored;
  return { round: pulse.round, firstSeen: now };
}

function formatDate(ms) {
  return new Date(ms).toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' });
}

function sourceLine(pulse, stale, firstSeen) {
  if (!pulse) return "Your device's randomness only (the beacon could not be reached)";
  if (stale) {
    return `Beacon last updated ${formatDate(firstSeen)}: stale, your device's randomness did most of the work`;
  }
  return 'CU Randomness Beacon, mixed with your device';
}

// ---------- deciding ----------

/** Validates and applies the lock and the daily limit before any beacon is fetched.
 *  Returns {status: 'invalid'|'locked'|'limit'|'ok', ...}. */
function precheck({ history, settings, mode, question, optionsText, quick, now }) {
  const q = String(question || '').trim();
  const dailyLimit = settings && settings.dailyLimit !== undefined ? settings.dailyLimit : DEFAULT_SETTINGS.dailyLimit;
  if (quick) {
    if (limitReached(history, dailyLimit, now)) return { status: 'limit', message: LIMIT_MESSAGE };
    return { status: 'ok', kind: 'quick', label: 'Quick flip', question: '', options: null, key: null };
  }
  if (mode === 'options') {
    const options = parseOptions(optionsText);
    if (options.length < 2) return { status: 'invalid', message: 'Enter at least 2 options, separated by commas or new lines.' };
    if (options.length > MAX_OPTIONS) return { status: 'invalid', message: `Enter at most ${MAX_OPTIONS} options.` };
    const key = lockKey(q, options);
    const label = q || options.join(' / ');
    const locked = findLocked(history, key, now);
    if (locked) return { status: 'locked', decision: locked };
    if (limitReached(history, dailyLimit, now)) return { status: 'limit', message: LIMIT_MESSAGE };
    return { status: 'ok', kind: 'options', label, question: q, options, key };
  }
  if (!q) return { status: 'invalid', message: 'Type a question first.' };
  const key = lockKey(q, null);
  if (!key) return { status: 'invalid', message: 'Type a question first.' };
  const locked = findLocked(history, key, now);
  if (locked) return { status: 'locked', decision: locked };
  if (limitReached(history, dailyLimit, now)) return { status: 'limit', message: LIMIT_MESSAGE };
  return { status: 'ok', kind: 'yesno', label: q, question: q, options: null, key };
}

/** Full decision. `pulse` may be null (device randomness only). Returns precheck result,
 *  or {status:'new', decision} where decision is a history entry. */
function decide(args) {
  const pre = precheck(args);
  if (pre.status !== 'ok') return pre;
  const { pulse, salt, now, source } = args;
  const beacon = pulse ? pulse.value : '';
  const entry = {
    question: pre.label,
    yes: true,
    time: now,
    source: source || sourceLine(pulse, false, now),
    followed: null,
    options: null,
    chosen: null,
    feeling: null,
    kind: pre.kind,
  };
  if (pre.key) entry.key = pre.key;
  if (pre.kind === 'options') {
    entry.options = pre.options;
    entry.chosen = optionIndex(beacon, salt, pre.question, pre.options);
  } else {
    entry.yes = answer(beacon, salt, pre.kind === 'quick' ? 'quick flip' : normalize(pre.question));
  }
  return { status: 'new', decision: entry };
}

/** What the big label says. */
function answerText(entry) {
  if (entry.kind === 'options' && entry.options) return entry.options[entry.chosen];
  return entry.yes ? 'YES' : 'NO';
}

/** True when the 2-minute timer button is offered. */
function offersTimer(entry) {
  return entry.kind === 'options' || entry.yes === true;
}

// ---------- reminders ----------

/** Next time the local clock reads minuteOfDay, strictly after now. */
function nextNudge(now, minuteOfDay) {
  const d = new Date(now);
  d.setHours(Math.floor(minuteOfDay / 60), minuteOfDay % 60, 0, 0);
  if (d.getTime() <= now) d.setDate(d.getDate() + 1);
  return d.getTime();
}

// ---------- persistence (v1 compatible) ----------

function entryFromObject(o) {
  if (!o || typeof o !== 'object') return null;
  if (typeof o.question !== 'string' || typeof o.time !== 'number') return null;
  const options = Array.isArray(o.options) && o.options.every((x) => typeof x === 'string') ? o.options : null;
  let kind = o.kind;
  if (kind !== 'yesno' && kind !== 'options' && kind !== 'quick') kind = options ? 'options' : 'yesno';
  const e = {
    question: o.question,
    yes: typeof o.yes === 'boolean' ? o.yes : true,
    time: o.time,
    source: typeof o.source === 'string' ? o.source : '',
    followed: typeof o.followed === 'boolean' ? o.followed : null,
    options,
    chosen: Number.isInteger(o.chosen) ? o.chosen : null,
    feeling: o.feeling === 'relieved' || o.feeling === 'disappointed' ? o.feeling : null,
    kind,
  };
  if (typeof o.key === 'string') e.key = o.key;
  if (kind === 'options' && (!options || e.chosen === null || e.chosen >= options.length)) return null;
  return e;
}

function historyFromArray(arr) {
  if (!Array.isArray(arr)) return [];
  return arr.map(entryFromObject).filter(Boolean);
}

function fromJson(textValue) {
  try {
    return historyFromArray(JSON.parse(textValue));
  } catch (e) {
    return [];
  }
}

function toJson(history) {
  return JSON.stringify(history);
}

function normalizeSettings(s) {
  const out = Object.assign({}, DEFAULT_SETTINGS, s && typeof s === 'object' ? s : {});
  if (!THEMES[out.theme]) out.theme = DEFAULT_SETTINGS.theme;
  if (!LIMIT_CHOICES.includes(out.dailyLimit)) out.dailyLimit = DEFAULT_SETTINGS.dailyLimit;
  out.checkinReminder = out.checkinReminder !== false;
  out.dailyNudge = out.dailyNudge === true;
  if (!Number.isInteger(out.nudgeMinute) || out.nudgeMinute < 0 || out.nudgeMinute >= 1440) out.nudgeMinute = DEFAULT_SETTINGS.nudgeMinute;
  return out;
}

module.exports = {
  BEACON_URLS, LOCK_MS, STALE_MS, CHECKIN_MS, TIMER_SECONDS, LIMIT_CHOICES, MAX_OPTIONS,
  LIMIT_MESSAGE, DISAPPOINTED_NOTE, DEFAULT_SETTINGS, THEMES, THEME_NAMES,
  parse, normalize, newSalt, answer, parseOptions, normalizeOptions, optionIndex,
  lockKey, findLocked, streak, milestoneText, startOfDay, decisionsToday, limitReached,
  feelingSummary, isStale, nextBeaconState, formatDate, sourceLine, precheck, decide,
  answerText, offersTimer, nextNudge, historyFromArray, fromJson, toJson, normalizeSettings,
};
