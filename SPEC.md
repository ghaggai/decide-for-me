# Decide For Me v2: feature spec (all platforms)

Every platform implements the same behaviour. Platforms: Android (`android/`), iPhone (`ios/`),
Mac (`Sources/`), Windows and Linux (`desktop/`). Where a feature is marked **mobile** it is not built
for desktop, and the reason is in README.

## 0. Existing behaviour (keep)
Yes/no answer from SHA-256 over beacon value + local salt + normalized question, first bit of byte 0.
5-second countdown. Same question is locked for 1 hour. Check-in "did you follow it?" with streak.
Share image. Reminders (check-in after 30 min, optional daily nudge). History screen.

## 1. Stale-beacon warning
Persist `{round, firstSeen}` for the latest beacon round seen. When a fetch returns the same round
and `now - firstSeen > 6 hours`, the answer still works (local randomness is mixed in) but the source
line reads `Beacon last updated <date firstSeen>: stale, your device's randomness did most of the work`
and a short note shows on the answer screen. If the round changes, reset `firstSeen = now`.
Pure function (unit-test it): `isStale(storedRound, storedFirstSeen, fetchedRound, now) -> Bool`.

## 2. Pick one of several options (also covers group decisions)
Second mode next to yes/no: the person enters 2 to 8 options (comma or newline separated; trim,
drop empties, de-duplicate case-insensitively). Answer index =
`UInt32 big-endian of digest[0..3] mod n` where digest = SHA-256(beacon + salt + normalizedQuestion + "|" + normalizedOptions.joined("|")).
Result screen shows the chosen option large. Lock key = normalizedQuestion + "|" + normalizedOptions
sorted. A question may be empty in options mode: the label is then the options joined with " / ".
Group decisions are this mode with names pasted in; the share image says "The universe picked <option>".

## 3. Gut-check
After the countdown reaches GO, ask "How do you feel about this answer?" with `Relieved` and
`Disappointed`. Store as `feeling`. If `Disappointed`, show once: "That feeling tells you what you
wanted. It's still your call." The 1-hour lock stays (no re-roll). History shows per-item feeling and a
summary line: `Relieved N, disappointed M`. Skippable (no forced answer).

## 4. Daily limit
Setting `dailyLimit` in {3, 5, 10, unlimited(0)}, default 5. Counts only NEW answers (not locked
repeats) since local midnight. At the limit, show "That's enough deciding for today. Go do something."
instead of answering. Quick flip (section 8) counts too. Pure function: `decisionsToday(history, now)`.

## 5. Two-minute start timer
On the answer screen when the result is YES or an option was chosen, a button `Start 2-minute timer`.
Counts down mm:ss, has `Stop`, and at zero shows "Two minutes done. Keep going or stop, your call."
Mobile and desktop both post a local notification at zero if notifications are allowed.

## 6. Streak milestones
When the current streak is exactly 3, 7, 14, 30 or 100, show under the streak line:
`Streak 7: a week of following through` (3: "three in a row", 14: "two weeks", 30: "a month", 100: "one hundred").

## 7. Feel: haptics, flip animation, shake
Result label flips/scales in (about 0.5 s). Mobile: haptic tick when the answer appears. Mobile: shaking
the phone asks the current question (or Quick flip if the field is empty). Not on desktop.

## 8. Quick flip
A `Quick flip` button: yes/no with no question text, label "Quick flip", never locked, counts toward
the daily limit, still has countdown, gut-check, history entry. Entry points:
- Android: launcher long-press shortcut "Quick flip".
- iPhone: App Shortcut / Siri phrase "Flip with Decide For Me" (AppIntents, opens the app and flips).
- Mac: menu item with Cmd+Shift+D.
- Windows/Linux: tray menu item and global shortcut Ctrl+Shift+D.
True home-screen widgets are NOT built (cannot be tested without a device); say so in README.

## 9. Themes
Four themes: `Indigo` (default), `Sunset`, `Forest`, `Midnight` (dark). Each defines background, text,
accent, yes colour, no colour; ensure readable contrast. Chosen theme persisted.
- Mobile: non-default themes locked; unlock one by watching a rewarded ad (Google TEST rewarded ids,
  after UMP consent allows ads); unlock persisted. Android test id `ca-app-pub-3940256099942544/5224354917`,
  iOS test id `ca-app-pub-3940256099942544/1712485313`. Put ids in the same build-setting mechanism as
  the banner id.
- Desktop and Mac: all themes free, no ads (desktop ad networks are not practical; say so in README).

## 10. Not built
"Remove ads" purchase: needs Play Billing / StoreKit products created in the store consoles. Leave a
documented TODO in README, no code.

## Data compatibility
Stored history from v1 must still load. New optional fields: `options: [String]?`, `chosen: Int?`
(options mode), `feeling: String?` ("relieved" | "disappointed"), `kind` ("yesno" | "options" | "quick",
default "yesno"). A yes/no entry keeps `yes`.

## Engineering rules
- Pure logic goes in the shared logic file of each platform with unit tests (Android `Logic.kt`,
  Apple `Sources/Decider.swift` + `Tests/main.swift`, desktop `desktop/src/logic.js` + node:test).
- Each platform's CI workflow must pass and, where there is a UI, save screenshots proving the new
  screens (existing workflows show how: `.github/workflows/*.yml`, `.github/scripts/smoke.py`, `ios/UITests`).
- Commit messages end with:
  `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>` and
  `Claude-Session: https://claude.ai/code/session_01G129MecQ6nqB7p9rw8HSrN`
