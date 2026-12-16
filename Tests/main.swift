import Foundation
import CryptoKit

func check(_ ok: Bool, _ name: String) {
    if !ok { print("FAIL: \(name)"); exit(1) }
    print("ok: \(name)")
}

let hex = String(repeating: "ab", count: 64)
let plain = Data(#"[{"stage":"request","round":7},{"data":{"randomness":"\#(hex)","round":7}}]"#.utf8)
check(Decider.parse(plain) == Pulse(value: hex, round: 7), "parses a string value")

let dag = Data(#"{"payload":{"randomness":{"/":{"bytes":"\#(hex)"}}}}"#.utf8)
check(Decider.parse(dag)?.value == hex, "parses a DAG-JSON value")
check(Decider.parse(Data("<html>".utf8)) == nil, "rejects non-JSON")
check(Decider.normalize(" Skip   Breakfast? ") == "skip breakfast", "normalizes questions")

let yes = (0..<10_000).filter { _ in
    Decider.answer(beacon: hex, salt: Decider.newSalt(), question: "q")
}.count
check(yes > 4_700 && yes < 5_300, "close to 50/50 (\(yes) of 10000)")


// MARK: v2

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
let hours = 3600.0

// 1. stale beacon
check(Decider.isStale(storedRound: 5, storedFirstSeen: t0, fetchedRound: 5, now: t0.addingTimeInterval(6 * hours + 1)), "stale after 6h same round")
check(!Decider.isStale(storedRound: 5, storedFirstSeen: t0, fetchedRound: 5, now: t0.addingTimeInterval(6 * hours)), "not stale at exactly 6h")
check(!Decider.isStale(storedRound: 5, storedFirstSeen: t0, fetchedRound: 6, now: t0.addingTimeInterval(9 * hours)), "new round is not stale")
check(!Decider.isStale(storedRound: nil, storedFirstSeen: nil, fetchedRound: 6, now: t0), "nothing stored is not stale")
check(Decider.updateSeen(BeaconSeen(round: 5, firstSeen: t0), fetchedRound: 5, now: t0.addingTimeInterval(100))?.firstSeen == t0, "same round keeps firstSeen")
check(Decider.updateSeen(BeaconSeen(round: 5, firstSeen: t0), fetchedRound: 6, now: t0.addingTimeInterval(100))?.firstSeen == t0.addingTimeInterval(100), "new round resets firstSeen")
let staleMade = Decider.make(question: "go?", options: nil, quick: false, pulse: Pulse(value: hex, round: 5), device: "iPhone",
                             seen: BeaconSeen(round: 5, firstSeen: t0), now: t0.addingTimeInterval(7 * hours), salt: Decider.newSalt())
check(staleMade.stale && staleMade.decision.source.contains("stale, your device's randomness did most of the work")
      && staleMade.decision.source.hasPrefix("Beacon last updated "), "stale source line")
let freshMade = Decider.make(question: "go?", options: nil, quick: false, pulse: Pulse(value: hex, round: 6), device: "Mac",
                             seen: BeaconSeen(round: 5, firstSeen: t0), now: t0.addingTimeInterval(7 * hours), salt: Decider.newSalt())
check(!freshMade.stale && freshMade.decision.source == "CU Randomness Beacon round 6 + your Mac" && freshMade.seen?.round == 6, "fresh source line")

// 2. options
check(Decider.parseOptions(" Pizza, sushi\n\nPIZZA ,, Tacos ") == ["Pizza", "sushi", "Tacos"], "parses and de-duplicates options")
check(Decider.optionsValid(["a", "b"]) && !Decider.optionsValid(["a"]) && !Decider.optionsValid((1...9).map(String.init)) && Decider.optionsValid((1...8).map(String.init)), "2 to 8 options")
let salt = [UInt8](repeating: 7, count: 32)
var expectedInput = Data(hex.utf8)
expectedInput.append(contentsOf: salt)
expectedInput.append(Data("what to eat|pizza|sushi|tacos".utf8))
let dg = Array(SHA256.hash(data: expectedInput))
let expectedIndex = Int(((UInt32(dg[0]) << 24) | (UInt32(dg[1]) << 16) | (UInt32(dg[2]) << 8) | UInt32(dg[3])) % 3)
check(Decider.answerIndex(beacon: hex, salt: salt, question: "What to eat?", options: ["Pizza", "Sushi", "Tacos"]) == expectedIndex, "option index follows the spec")
let counts = (0..<3000).reduce(into: [0, 0, 0]) { acc, _ in
    acc[Decider.answerIndex(beacon: hex, salt: Decider.newSalt(), question: "x", options: ["a", "b", "c"])] += 1
}
check(counts.allSatisfy { $0 > 800 && $0 < 1200 }, "options roughly uniform \(counts)")
check(Decider.lockKey(question: "Skip breakfast?", options: nil) == "skip breakfast", "yes/no lock key")
check(Decider.lockKey(question: "Eat?", options: ["B", "a"]) == Decider.lockKey(question: " eat ", options: ["A", "b"]), "options lock key ignores order and case")
check(Decider.lockKey(question: "Eat?", options: ["a", "b"]) != Decider.lockKey(question: "Eat?", options: nil), "options and yes/no keys differ")
check(Decider.label(question: "", options: ["A", "B"]) == "A / B", "label from options")
check(Decider.label(question: "Dinner?", options: ["A", "B"]) == "Dinner?", "label from question")
let optMade = Decider.make(question: "", options: ["A", "B", "C"], quick: false, pulse: nil, device: "iPhone", seen: nil, now: t0, salt: salt)
check(optMade.decision.isOptions && ["A", "B", "C"].contains(optMade.decision.chosenText) && optMade.decision.label == "A / B / C", "options decision")
check(optMade.decision.source == "Beacon unreachable, used your iPhone's randomness only", "unreachable source line")
let quickMade = Decider.make(question: "ignored", options: nil, quick: true, pulse: nil, device: "iPhone", seen: nil, now: t0, salt: salt)
check(quickMade.decision.label == "Quick flip" && quickMade.decision.lockKey == nil && quickMade.decision.isQuick, "quick flip is never locked")

// 4. daily limit
var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "UTC")!
let noonSeconds: Int = 1_800_000_000 - 1_800_000_000 % 86_400 + 12 * 3600
let noon = Date(timeIntervalSince1970: TimeInterval(noonSeconds))
func entry(_ d: Date) -> Decision { Decision(question: "q", yes: true, date: d, source: "s") }
let hist = [entry(noon), entry(noon.addingTimeInterval(-3600)), entry(noon.addingTimeInterval(-13 * 3600)), entry(noon.addingTimeInterval(-86_400))]
check(Decider.decisionsToday(hist, now: noon, calendar: cal) == 2, "decisionsToday counts since local midnight")
check(Decider.limitReached(limit: 2, history: hist, now: noon, calendar: cal), "limit reached")
check(!Decider.limitReached(limit: 3, history: hist, now: noon, calendar: cal), "limit not reached")
check(!Decider.limitReached(limit: 0, history: hist, now: noon, calendar: cal), "unlimited never reached")

// 5. timer
check(Decider.clock(120) == "02:00" && Decider.clock(61) == "01:01" && Decider.clock(-3) == "00:00", "timer clock")

// 6. streak
check(Decider.milestoneText(7) == "Streak 7: a week of following through", "streak 7 text")
check([3, 7, 14, 30, 100].allSatisfy { Decider.milestoneText($0) != nil } && Decider.milestoneText(4) == nil && Decider.milestoneText(0) == nil, "milestones only on exact values")
var chain = [entry(noon), entry(noon), entry(noon)]
for i in chain.indices { chain[i].followed = true }
check(Decider.streak(chain) == 3, "streak counts consecutive follows")
chain[1].followed = false
check(Decider.streak(chain) == 1, "streak stops at a miss")

// 3. gut-check
var felt = [entry(noon), entry(noon), entry(noon)]
felt[0].feeling = "relieved"; felt[1].feeling = "disappointed"; felt[2].feeling = "relieved"
check(Decider.feelingSummary(felt) == "Relieved 2, disappointed 1", "feeling summary")
check(Decider.feelingSummary([entry(noon)]) == nil, "no summary without feelings")

// 9. themes
check(Decider.themes.map(\.name) == ["Indigo", "Sunset", "Forest", "Midnight"] && Decider.theme(id: "nope").name == "Indigo", "four themes, Indigo default")
for th in Decider.themes {
    check(Decider.contrast(th.background, th.text) >= 4.5 && Decider.contrast(th.accent, th.onAccent) >= 4.5
          && Decider.contrast(th.background, th.yes) >= 3 && Decider.contrast(th.background, th.no) >= 3
          && Decider.contrast(th.background, th.accent) >= 3, "readable contrast: \(th.name)")
}

// Data compatibility: v1 history still decodes
let v1 = Data(#"[{"id":"E621E1F8-C36C-41C2-A6AB-1A3B3A2B0B11","question":"skip breakfast","yes":true,"date":736000000.5,"source":"CU Randomness Beacon round 7 + your iPhone","followed":true},{"id":"A621E1F8-C36C-41C2-A6AB-1A3B3A2B0B12","question":"walk","yes":false,"date":736000100,"source":"Beacon unreachable"}]"#.utf8)
let old = try? JSONDecoder().decode([Decision].self, from: v1)
check(old?.count == 2 && old?[0].kindName == "yesno" && old?[0].options == nil && old?[0].feeling == nil && old?[0].followed == true && old?[1].followed == nil, "v1 history decodes")
let roundTrip = try? JSONDecoder().decode([Decision].self, from: JSONEncoder().encode([optMade.decision]))
check(roundTrip?.first == optMade.decision, "v2 decision round-trips")

// More Mac features
do {
    let now = Date()
    func entry(_ followed: Bool?, _ feeling: String? = nil, daysAgo: Double = 0) -> Decision {
        Decision(question: "q", yes: true, date: now.addingTimeInterval(-daysAgo * 86_400), source: "s",
                 followed: followed, feeling: feeling)
    }
    // newest first
    let sample = [entry(nil), entry(true, "relieved"), entry(true), entry(false, "disappointed"),
                  entry(true), entry(true), entry(true, daysAgo: 9)]
    let result = Decider.insights(sample, now: now)
    check(result.total == 7 && result.checkedIn == 6 && result.followed == 5, "insights count check-ins")
    check(result.thisWeek == 6, "insights count this week")
    check(result.bestStreak == 3, "insights best streak (\(result.bestStreak))")
    check(result.followRate == 83, "insights follow rate")
    check(result.relieved == 1 && result.disappointed == 1, "insights feelings")
    check(Decider.insightLines(Insights()).isEmpty, "no insight lines before any decision")
    check(Decider.insightLines(result).contains("Followed through on 5 of 6 (83%)"), "insight line text")
    check(Decider.suggestions.count >= 4 && Set(Decider.suggestions).count == Decider.suggestions.count, "suggestions are distinct")
    let yes = Decision(question: "skip breakfast?", yes: true, date: now, source: "s")
    check(Decider.shareText(yes) == "Should I skip breakfast? The universe says YES.", "share text for yes/no")
    let quick = Decision(question: "Quick flip", yes: false, date: now, source: "s", kind: "quick")
    check(Decider.shareText(quick) == "Quick flip: the universe says NO.", "share text for quick flip")
}
