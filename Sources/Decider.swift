import Foundation
import CryptoKit

/// A value read from the CU Randomness Beacon (CURBy).
struct Pulse: Equatable {
    let value: String
    let round: Int?
}

enum Decider {
    static let beaconURLs = [
        "https://random.colorado.edu/api/curbyq/round/latest",
        "https://random.colorado.edu/api/chains/bafyriqhijw5soalbtppuwwjbskfiriqy6swa5qd5trgbzx4nypnu7mp7iyhx7m2iin2nxnglmngvjgirzb7bvlisxq3uygoik7ozbybxnftiw/pulses/latest"
    ]

    /// How long an answer stands before the same question can be asked again.
    static let lockSeconds: TimeInterval = 60 * 60

    /// Finds the first "randomness" field anywhere in the beacon's JSON.
    /// Accepts a plain string or the DAG-JSON form {"/": {"bytes": "..."}}.
    static func parse(_ data: Data) -> Pulse? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return search(json)
    }

    private static func search(_ node: Any) -> Pulse? {
        if let list = node as? [Any] {
            for item in list {
                if let found = search(item) { return found }
            }
        }
        if let dict = node as? [String: Any] {
            if let raw = dict["randomness"], let value = text(raw), value.count >= 32 {
                return Pulse(value: value, round: dict["round"] as? Int)
            }
            for child in dict.values {
                if let found = search(child) { return found }
            }
        }
        return nil
    }

    private static func text(_ raw: Any) -> String? {
        if let string = raw as? String { return string }
        let link = (raw as? [String: Any])?["/"] as? [String: Any]
        return link?["bytes"] as? String
    }

    /// A fair yes/no: one bit of a hash over the beacon value, local randomness and the question.
    /// The local salt means two clicks during the same beacon round are independent.
    static func answer(beacon: String?, salt: [UInt8], question: String) -> Bool {
        var input = Data((beacon ?? "").utf8)
        input.append(contentsOf: salt)
        input.append(Data(question.utf8))
        let digest = Array(SHA256.hash(data: input))
        return digest[0] & 1 == 1
    }

    static func newSalt() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    /// "Skip breakfast? " and "skip   breakfast" count as the same question.
    static func normalize(_ question: String) -> String {
        question.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func fetchPulse() async -> Pulse? {
        for address in beaconURLs {
            guard let url = URL(string: address) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 4
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let pulse = parse(data) else { continue }
            return pulse
        }
        return nil
    }
}


// MARK: - v2 shared model and logic

/// One saved answer. Shared by the iPhone and Mac apps. Every field added after v1 is optional
/// so history saved by v1 still decodes.
struct Decision: Codable, Identifiable, Equatable {
    var id = UUID()
    var question: String
    var yes: Bool
    var date: Date
    var source: String
    /// nil until the person checks in.
    var followed: Bool?
    /// Options mode only.
    var options: [String]?
    var chosen: Int?
    /// "relieved" or "disappointed".
    var feeling: String?
    /// "yesno" (default when missing), "options" or "quick".
    var kind: String?

    var kindName: String { kind ?? "yesno" }
    var isOptions: Bool { kindName == "options" && options != nil && chosen != nil }
    var isQuick: Bool { kindName == "quick" }
    var chosenText: String {
        guard isOptions, let options, let chosen, options.indices.contains(chosen) else { return "" }
        return options[chosen]
    }
    /// What the history shows as the answer.
    var answerText: String { isOptions ? chosenText : (yes ? "YES" : "NO") }
    var label: String { Decider.label(question: question, options: options) }
    /// Quick flips are never locked.
    var lockKey: String? { isQuick ? nil : Decider.lockKey(question: question, options: options) }
    /// Result worth a 2-minute timer: YES or a chosen option.
    var timerEligible: Bool { isOptions || yes }
}

/// The newest beacon round seen on this device and when it was first seen.
struct BeaconSeen: Codable, Equatable {
    var round: Int
    var firstSeen: Date
}

struct ThemeSpec: Equatable {
    let id: String
    let name: String
    let dark: Bool
    let background: UInt32
    let text: UInt32
    let accent: UInt32
    let onAccent: UInt32
    let yes: UInt32
    let no: UInt32
}

struct MadeDecision {
    let decision: Decision
    let seen: BeaconSeen?
    let stale: Bool
}

extension Decider {
    static let staleSeconds: TimeInterval = 6 * 60 * 60
    static let minOptions = 2
    static let maxOptions = 8
    static let dailyLimitChoices = [3, 5, 10, 0]
    static let defaultDailyLimit = 5
    static let limitMessage = "That's enough deciding for today. Go do something."
    static let disappointedNote = "That feeling tells you what you wanted. It's still your call."
    static let timerDoneMessage = "Two minutes done. Keep going or stop, your call."
    static let timerSeconds = 120
    static let staleNote = "The beacon has not updated in over 6 hours. Your device's randomness did most of the work."

    // 1. Stale beacon

    static func isStale(storedRound: Int?, storedFirstSeen: Date?, fetchedRound: Int?, now: Date) -> Bool {
        guard let stored = storedRound, let first = storedFirstSeen, let fetched = fetchedRound,
              stored == fetched else { return false }
        return now.timeIntervalSince(first) > staleSeconds
    }

    /// Same round keeps its firstSeen; a new round resets it to now.
    static func updateSeen(_ stored: BeaconSeen?, fetchedRound: Int?, now: Date) -> BeaconSeen? {
        guard let round = fetchedRound else { return stored }
        if let stored, stored.round == round { return stored }
        return BeaconSeen(round: round, firstSeen: now)
    }

    static func sourceText(pulse: Pulse?, device: String, staleSince: Date?) -> String {
        guard let pulse else { return "Beacon unreachable, used your \(device)'s randomness only" }
        if let since = staleSince {
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            return "Beacon last updated \(f.string(from: since)): stale, your device's randomness did most of the work"
        }
        return "CU Randomness Beacon" + (pulse.round.map { " round \($0)" } ?? "") + " + your \(device)"
    }

    // 2. Options mode

    /// Comma or newline separated; trimmed, empties dropped, case-insensitive de-duplication.
    static func parseOptions(_ text: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for part in text.components(separatedBy: CharacterSet(charactersIn: ",\n")) {
            let item = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if item.isEmpty { continue }
            if seen.insert(item.lowercased()).inserted { out.append(item) }
        }
        return out
    }

    static func optionsValid(_ options: [String]) -> Bool {
        options.count >= minOptions && options.count <= maxOptions
    }

    static func normalizedOptions(_ options: [String]) -> [String] { options.map(normalize) }

    static func answerIndex(beacon: String?, salt: [UInt8], question: String, options: [String]) -> Int {
        var input = Data((beacon ?? "").utf8)
        input.append(contentsOf: salt)
        let tail = normalize(question) + "|" + normalizedOptions(options).joined(separator: "|")
        input.append(Data(tail.utf8))
        let d = Array(SHA256.hash(data: input))
        let value = (UInt32(d[0]) << 24) | (UInt32(d[1]) << 16) | (UInt32(d[2]) << 8) | UInt32(d[3])
        return Int(value % UInt32(max(options.count, 1)))
    }

    static func lockKey(question: String, options: [String]?) -> String {
        let q = normalize(question)
        guard let options, !options.isEmpty else { return q }
        return q + "|" + normalizedOptions(options).sorted().joined(separator: "|")
    }

    static func label(question: String, options: [String]?) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { return q }
        return (options ?? []).joined(separator: " / ")
    }

    // 4. Daily limit

    static func decisionsToday(_ history: [Decision], now: Date, calendar: Calendar = .current) -> Int {
        history.filter { calendar.isDate($0.date, inSameDayAs: now) }.count
    }

    /// limit 0 means unlimited.
    static func limitReached(limit: Int, history: [Decision], now: Date, calendar: Calendar = .current) -> Bool {
        limit > 0 && decisionsToday(history, now: now, calendar: calendar) >= limit
    }

    static func limitName(_ limit: Int) -> String { limit == 0 ? "Unlimited" : "\(limit)" }

    // 5. Timer

    static func clock(_ seconds: Int) -> String {
        let s = max(seconds, 0)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    // 6. Streak

    static func streak(_ history: [Decision]) -> Int {
        history.compactMap(\.followed).prefix(while: { $0 }).count
    }

    static func milestoneText(_ streak: Int) -> String? {
        switch streak {
        case 3: return "Streak 3: three in a row"
        case 7: return "Streak 7: a week of following through"
        case 14: return "Streak 14: two weeks of following through"
        case 30: return "Streak 30: a month of following through"
        case 100: return "Streak 100: one hundred in a row"
        default: return nil
        }
    }

    // 3. Gut-check

    static func feelingSummary(_ history: [Decision]) -> String? {
        let relieved = history.filter { $0.feeling == "relieved" }.count
        let disappointed = history.filter { $0.feeling == "disappointed" }.count
        if relieved + disappointed == 0 { return nil }
        return "Relieved \(relieved), disappointed \(disappointed)"
    }

    // 9. Themes

    static let themes: [ThemeSpec] = [
        ThemeSpec(id: "indigo", name: "Indigo", dark: false, background: 0xF4F3FF, text: 0x1E1B4B,
                  accent: 0x4F46E5, onAccent: 0xFFFFFF, yes: 0x15803D, no: 0xB91C1C),
        ThemeSpec(id: "sunset", name: "Sunset", dark: false, background: 0xFFF4E8, text: 0x4A1D0A,
                  accent: 0xC2410C, onAccent: 0xFFFFFF, yes: 0x166534, no: 0x9F1239),
        ThemeSpec(id: "forest", name: "Forest", dark: false, background: 0xECF7EE, text: 0x0F2E1A,
                  accent: 0x15803D, onAccent: 0xFFFFFF, yes: 0x166534, no: 0xB91C1C),
        ThemeSpec(id: "midnight", name: "Midnight", dark: true, background: 0x0B1020, text: 0xE8EAF6,
                  accent: 0x818CF8, onAccent: 0x0B1020, yes: 0x4ADE80, no: 0xF87171)
    ]

    static func theme(id: String?) -> ThemeSpec { themes.first { $0.id == id } ?? themes[0] }

    private static func luminance(_ rgb: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((rgb >> 16) & 0xFF) + 0.7152 * channel((rgb >> 8) & 0xFF) + 0.0722 * channel(rgb & 0xFF)
    }

    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    // Making a decision

    /// Builds the answer for any mode. `quick` ignores the question and options.
    static func make(question: String, options: [String]?, quick: Bool, pulse: Pulse?, device: String,
                     seen: BeaconSeen?, now: Date, salt: [UInt8]) -> MadeDecision {
        let stale = isStale(storedRound: seen?.round, storedFirstSeen: seen?.firstSeen,
                            fetchedRound: pulse?.round, now: now)
        let newSeen = updateSeen(seen, fetchedRound: pulse?.round, now: now)
        let source = sourceText(pulse: pulse, device: device, staleSince: stale ? seen?.firstSeen : nil)
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let decision: Decision
        if quick {
            let yes = answer(beacon: pulse?.value, salt: salt, question: "")
            decision = Decision(question: "Quick flip", yes: yes, date: now, source: source, kind: "quick")
        } else if let options {
            let index = answerIndex(beacon: pulse?.value, salt: salt, question: asked, options: options)
            decision = Decision(question: asked, yes: true, date: now, source: source,
                                options: options, chosen: index, kind: "options")
        } else {
            let yes = answer(beacon: pulse?.value, salt: salt, question: normalize(asked))
            decision = Decision(question: asked, yes: yes, date: now, source: source, kind: "yesno")
        }
        return MadeDecision(decision: decision, seen: newSeen, stale: stale)
    }
}

// MARK: - More Mac features: insights, suggestions, copy text

struct Insights: Equatable {
    var total = 0
    var checkedIn = 0
    var followed = 0
    var thisWeek = 0
    var relieved = 0
    var disappointed = 0
    var bestStreak = 0

    /// Whole percent of checked-in decisions that were followed, or nil before any check-in.
    var followRate: Int? {
        checkedIn == 0 ? nil : Int((Double(followed) / Double(checkedIn) * 100).rounded())
    }
}

extension Decider {
    static let suggestions = [
        "take a break", "go for a walk", "start the hard task now",
        "skip the gym", "reply to that message", "order takeout",
    ]

    static func insights(_ history: [Decision], now: Date) -> Insights {
        var result = Insights()
        result.total = history.count
        let answered = history.compactMap(\.followed)
        result.checkedIn = answered.count
        result.followed = answered.filter { $0 }.count
        result.thisWeek = history.filter { now.timeIntervalSince($0.date) < 7 * 86_400 }.count
        result.relieved = history.filter { $0.feeling == "relieved" }.count
        result.disappointed = history.filter { $0.feeling == "disappointed" }.count
        var run = 0
        for followed in answered {
            run = followed ? run + 1 : 0
            result.bestStreak = max(result.bestStreak, run)
        }
        return result
    }

    static func insightLines(_ insights: Insights) -> [String] {
        guard insights.total > 0 else { return [] }
        var lines = ["\(insights.thisWeek) decided this week"]
        if let rate = insights.followRate {
            lines.append("Followed through on \(insights.followed) of \(insights.checkedIn) (\(rate)%)")
        }
        if insights.bestStreak > 0 { lines.append("Best streak: \(insights.bestStreak)") }
        if insights.relieved + insights.disappointed > 0 {
            lines.append("Relieved \(insights.relieved), disappointed \(insights.disappointed)")
        }
        return lines
    }

    /// Text for the clipboard.
    static func shareText(_ decision: Decision) -> String {
        let word = decision.yes ? "YES" : "NO"
        if decision.isOptions { return "\(decision.label): the universe picked \(decision.chosenText)." }
        if decision.isQuick { return "Quick flip: the universe says \(word)." }
        let question = decision.question.trimmingCharacters(in: CharacterSet(charactersIn: "? "))
        return "Should I \(question)? The universe says \(word)."
    }
}
