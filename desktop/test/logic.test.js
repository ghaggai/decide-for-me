'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const L = require('../src/logic');

const HEX = 'a'.repeat(64);
const salt = new Uint8Array(32).map((_, i) => i);
const H = 3600 * 1000;

test('parser: plain string randomness at depth, with round', () => {
  const p = L.parse(JSON.stringify({ a: [{ b: { randomness: HEX, round: 42 } }] }));
  assert.deepEqual(p, { value: HEX, round: 42 });
});

test('parser: DAG-JSON {"/":{"bytes"}} shape', () => {
  const p = L.parse(JSON.stringify({ pulse: { randomness: { '/': { bytes: 'AbC'.repeat(20) } }, round: 7 } }));
  assert.equal(p.value, 'AbC'.repeat(20));
  assert.equal(p.round, 7);
});

test('parser: rejects short values, bad JSON, missing field', () => {
  assert.equal(L.parse('{"randomness":"short"}'), null);
  assert.equal(L.parse('not json'), null);
  assert.equal(L.parse('{"x":1}'), null);
  assert.equal(L.parse('[]'), null);
  assert.equal(L.parse(JSON.stringify({ randomness: HEX })).round, null);
});

test('normalize: case, punctuation, spacing, unicode', () => {
  assert.equal(L.normalize('Skip breakfast? '), 'skip breakfast');
  assert.equal(L.normalize('skip   BREAKFAST'), 'skip breakfast');
  assert.equal(L.normalize('  Café, déjà-vu 2go!! '), 'café déjà vu 2go');
  assert.equal(L.normalize('???'), '');
});

test('answer matches an independent SHA-256 computation (UTF-8 bytes)', () => {
  const input = Buffer.concat([Buffer.from(HEX), Buffer.from(salt), Buffer.from('skip breakfast')]);
  const d = crypto.createHash('sha256').update(input).digest();
  assert.equal(L.answer(HEX, salt, 'skip breakfast'), (d[0] & 1) === 1);
  // null beacon behaves as empty string
  const d2 = crypto.createHash('sha256').update(Buffer.concat([Buffer.from(salt), Buffer.from('q')])).digest();
  assert.equal(L.answer(null, salt, 'q'), (d2[0] & 1) === 1);
});

test('answer is deterministic for a fixed salt and roughly fair over many salts', () => {
  assert.equal(L.answer(HEX, salt, 'x'), L.answer(HEX, salt, 'x'));
  let yes = 0;
  const n = 4000;
  for (let i = 0; i < n; i++) if (L.answer(HEX, L.newSalt(), 'should i') ) yes++;
  assert.ok(yes / n > 0.45 && yes / n < 0.55, `yes share ${yes / n}`);
  assert.equal(L.newSalt().length, 32);
});

test('options: parse, trim, de-duplicate, newline and comma', () => {
  assert.deepEqual(L.parseOptions(' rice, Eggs\n nothing ,, rice,EGGS\r\n'), ['rice', 'Eggs', 'nothing']);
  assert.deepEqual(L.parseOptions(''), []);
});

test('options: index = uint32 BE of digest[0..3] mod n, deterministic, in range, fair', () => {
  const opts = ['rice', 'Eggs', 'nothing'];
  const input = 'what for dinner|rice|eggs|nothing';
  const d = crypto.createHash('sha256').update(Buffer.concat([Buffer.from(HEX), Buffer.from(salt), Buffer.from(input)])).digest();
  const expected = d.readUInt32BE(0) % 3;
  assert.equal(L.optionIndex(HEX, salt, 'What for dinner?', opts), expected);
  const counts = [0, 0, 0];
  for (let i = 0; i < 3000; i++) counts[L.optionIndex(HEX, L.newSalt(), 'q', opts)]++;
  for (const c of counts) assert.ok(c > 850 && c < 1150, JSON.stringify(counts));
});

test('lock keys: yes/no normalized, options sorted and order independent', () => {
  assert.equal(L.lockKey('Skip breakfast?', null), 'skip breakfast');
  assert.equal(L.lockKey('Dinner', ['Rice', 'eggs']), L.lockKey('dinner!', ['EGGS', 'rice']));
  assert.equal(L.lockKey('', ['b', 'a']), '|a|b');
  assert.notEqual(L.lockKey('dinner', ['a', 'b']), L.lockKey('dinner', ['a', 'c']));
});

test('lock: same question locked for one hour, then free; quick flips never lock', () => {
  const now = 10 * H;
  const settings = { dailyLimit: 0 };
  const first = L.decide({ history: [], settings, mode: 'yesno', question: 'Go out?', pulse: null, salt, now });
  assert.equal(first.status, 'new');
  const history = [first.decision];
  const again = L.precheck({ history, settings, mode: 'yesno', question: ' go OUT ', now: now + 59 * 60000 });
  assert.equal(again.status, 'locked');
  const later = L.precheck({ history, settings, mode: 'yesno', question: 'go out', now: now + H });
  assert.equal(later.status, 'ok');
  const q = L.decide({ history, settings, quick: true, pulse: null, salt, now });
  assert.equal(q.decision.kind, 'quick');
  assert.equal(L.precheck({ history: [q.decision], settings, quick: true, now }).status, 'ok');
});

test('options mode: validation, empty question label, lock', () => {
  const settings = { dailyLimit: 0 };
  const base = { history: [], settings, mode: 'options', pulse: { value: HEX, round: 1 }, salt, now: 5 * H };
  assert.equal(L.precheck({ ...base, question: 'x', optionsText: 'only one' }).status, 'invalid');
  assert.equal(L.precheck({ ...base, question: 'x', optionsText: 'a,b,c,d,e,f,g,h,i' }).status, 'invalid');
  const r = L.decide({ ...base, question: '', optionsText: 'rice, eggs, nothing' });
  assert.equal(r.status, 'new');
  assert.equal(r.decision.question, 'rice / eggs / nothing');
  assert.equal(r.decision.kind, 'options');
  assert.ok(r.decision.chosen >= 0 && r.decision.chosen < 3);
  assert.equal(L.answerText(r.decision), ['rice', 'eggs', 'nothing'][r.decision.chosen]);
  const again = L.precheck({ ...base, history: [r.decision], question: '', optionsText: 'Nothing\neggs\nrice', now: 5 * H + 1000 });
  assert.equal(again.status, 'locked');
});

test('streak counts follow-throughs newest first, skipping unanswered', () => {
  const h = (f) => ({ followed: f });
  assert.equal(L.streak([h(true), h(null), h(true), h(false), h(true)]), 2);
  assert.equal(L.streak([h(false), h(true)]), 0);
  assert.equal(L.streak([]), 0);
});

test('milestone text', () => {
  assert.equal(L.milestoneText(3), 'Streak 3: three in a row');
  assert.equal(L.milestoneText(7), 'Streak 7: a week of following through');
  assert.equal(L.milestoneText(14), 'Streak 14: two weeks');
  assert.equal(L.milestoneText(30), 'Streak 30: a month');
  assert.equal(L.milestoneText(100), 'Streak 100: one hundred');
  assert.equal(L.milestoneText(4), null);
  assert.equal(L.milestoneText(0), null);
});

test('decisionsToday counts since local midnight only; daily limit blocks', () => {
  const now = new Date(2026, 5, 10, 15, 0, 0).getTime();
  const midnight = new Date(2026, 5, 10, 0, 0, 0).getTime();
  const history = [
    { time: now - 1000 }, { time: midnight }, { time: midnight - 1 }, { time: now - 30 * H },
  ];
  assert.equal(L.decisionsToday(history, now), 2);
  assert.equal(L.limitReached(history, 2, now), true);
  assert.equal(L.limitReached(history, 3, now), false);
  assert.equal(L.limitReached(history, 0, now), false);
  const r = L.precheck({ history, settings: { dailyLimit: 2 }, mode: 'yesno', question: 'new one', now });
  assert.equal(r.status, 'limit');
  assert.equal(r.message, "That's enough deciding for today. Go do something.");
  assert.equal(L.precheck({ history, settings: { dailyLimit: 2 }, quick: true, now }).status, 'limit');
});

test('stale-beacon check and state', () => {
  const t0 = 1000 * H;
  assert.equal(L.isStale(5, t0, 5, t0 + 6 * H), false);
  assert.equal(L.isStale(5, t0, 5, t0 + 6 * H + 1), true);
  assert.equal(L.isStale(5, t0, 6, t0 + 20 * H), false);
  assert.equal(L.isStale(null, null, 5, t0), false);
  assert.equal(L.isStale(5, t0, null, t0 + 20 * H), false);
  assert.deepEqual(L.nextBeaconState({ round: 5, firstSeen: t0 }, { round: 5 }, t0 + H), { round: 5, firstSeen: t0 });
  assert.deepEqual(L.nextBeaconState({ round: 5, firstSeen: t0 }, { round: 6 }, t0 + H), { round: 6, firstSeen: t0 + H });
  assert.deepEqual(L.nextBeaconState(null, { round: 1 }, 9), { round: 1, firstSeen: 9 });
  assert.match(L.sourceLine({ value: HEX, round: 5 }, true, t0), /^Beacon last updated .*: stale, your device's randomness did most of the work$/);
  assert.match(L.sourceLine(null, false, 0), /device/);
});

test('v1 history JSON loads and round-trips with new optional fields', () => {
  const v1 = '[{"question":"Skip it?","yes":false,"time":1700000000000,"source":"CU Randomness Beacon","followed":true},' +
    '{"question":"Old","yes":true,"time":1699999999000,"source":"Device"}]';
  const h = L.fromJson(v1);
  assert.equal(h.length, 2);
  assert.equal(h[0].kind, 'yesno');
  assert.equal(h[0].followed, true);
  assert.equal(h[1].followed, null);
  assert.equal(h[1].feeling, null);
  assert.equal(h[0].options, null);
  assert.deepEqual(L.fromJson(L.toJson(h)), h);
  assert.deepEqual(L.fromJson('garbage'), []);
  // v1 entries still lock by normalized question
  assert.ok(L.findLocked(h, 'skip it', 1700000000000 + 1000));
});

test('feeling summary and settings normalisation', () => {
  const h = [{ feeling: 'relieved' }, { feeling: 'disappointed' }, { feeling: 'relieved' }, {}];
  assert.equal(L.feelingSummary(h), 'Relieved 2, disappointed 1');
  assert.deepEqual(L.normalizeSettings({ theme: 'Nope', dailyLimit: 7 }).theme, 'Indigo');
  assert.equal(L.normalizeSettings({ dailyLimit: 0 }).dailyLimit, 0);
  assert.equal(L.normalizeSettings(null).dailyLimit, 5);
});

test('timer offered only for YES or options; themes complete', () => {
  assert.equal(L.offersTimer({ kind: 'yesno', yes: true }), true);
  assert.equal(L.offersTimer({ kind: 'yesno', yes: false }), false);
  assert.equal(L.offersTimer({ kind: 'options', yes: true }), true);
  assert.deepEqual(L.THEME_NAMES, ['Indigo', 'Sunset', 'Forest', 'Midnight']);
  for (const t of Object.values(L.THEMES)) for (const k of ['bg', 'text', 'accent', 'yes', 'no']) assert.ok(t[k]);
});

test('nextNudge is strictly in the future', () => {
  const now = new Date(2026, 0, 5, 21, 0, 0).getTime();
  const n = new Date(L.nextNudge(now, 20 * 60));
  assert.equal(n.getDate(), 6);
  assert.equal(n.getHours(), 20);
  assert.equal(new Date(L.nextNudge(now, 22 * 60)).getDate(), 5);
});

test('beacon urls match the other platforms', () => {
  assert.equal(L.BEACON_URLS.length, 2);
  assert.equal(L.BEACON_URLS[0], 'https://random.colorado.edu/api/curbyq/round/latest');
  assert.ok(L.BEACON_URLS[1].endsWith('/pulses/latest'));
});
