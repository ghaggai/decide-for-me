import SwiftUI
import UserNotifications

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Local notification for the 2-minute timer. Only works inside the built .app bundle.
enum Notifier {
    private static var available: Bool { Bundle.main.bundleIdentifier != nil }

    static func scheduleTimer(seconds: TimeInterval) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Two minutes done"
            content.body = "Keep going or stop, your call."
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
            center.add(UNNotificationRequest(identifier: "timer", content: content, trigger: trigger))
        }
    }

    static func cancelTimer() {
        guard available else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["timer"])
    }
}

enum Mode: String { case yesno, options }

@MainActor
final class Model: ObservableObject {
    @Published var question = ""
    @Published var optionsText = ""
    @Published var mode: Mode = .yesno
    @Published var current: Decision?
    @Published var note = ""
    @Published var count = ""
    @Published var busy = false
    @Published var staleNote = false
    @Published var limitHit = false
    @Published var history: [Decision] = []
    @Published var timerRemaining: Int?
    @Published var timerDone = false

    @Published var dailyLimit = UserDefaults.standard.object(forKey: "dailyLimit") as? Int ?? Decider.defaultDailyLimit {
        didSet { UserDefaults.standard.set(dailyLimit, forKey: "dailyLimit") }
    }
    @Published var themeId = UserDefaults.standard.string(forKey: "theme") ?? "indigo" {
        didSet { UserDefaults.standard.set(themeId, forKey: "theme") }
    }

    private let key = "history"
    private var countdown: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Decision].self, from: data) {
            history = saved
        }
    }

    var theme: ThemeSpec { Decider.theme(id: themeId) }
    var streak: Int { Decider.streak(history) }
    var parsedOptions: [String] { Decider.parseOptions(optionsText) }

    var canDecide: Bool {
        mode == .options ? Decider.optionsValid(parsedOptions) : !Decider.normalize(question).isEmpty
    }

    private var seen: BeaconSeen? {
        get {
            guard let data = UserDefaults.standard.data(forKey: "beaconSeen") else { return nil }
            return try? JSONDecoder().decode(BeaconSeen.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: "beaconSeen")
            }
        }
    }

    func decide(quick: Bool = false) async {
        guard !busy else { return }
        countdown?.cancel()
        stopTimer()
        count = ""
        note = ""
        staleNote = false
        limitHit = false

        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        var chosenOptions: [String]?
        if !quick {
            if mode == .options {
                let parsed = parsedOptions
                guard Decider.optionsValid(parsed) else { return }
                chosenOptions = parsed
            } else {
                guard !Decider.normalize(asked).isEmpty else { return }
            }
            // No re-rolling: the first answer stands for an hour. Repeats do not count toward the limit.
            let wanted = Decider.lockKey(question: asked, options: chosenOptions)
            if let earlier = history.first(where: {
                $0.lockKey == wanted && Date().timeIntervalSince($0.date) < Decider.lockSeconds
            }) {
                current = earlier
                note = "You already asked this. The first answer stands. Go."
                return
            }
        }

        if Decider.limitReached(limit: dailyLimit, history: history, now: Date()) {
            current = nil
            limitHit = true
            return
        }

        busy = true
        current = nil
        let pulse = await Decider.fetchPulse()
        let made = Decider.make(question: asked, options: chosenOptions, quick: quick, pulse: pulse,
                                device: "Mac", seen: seen, now: Date(), salt: Decider.newSalt())
        seen = made.seen
        staleNote = made.stale
        history = Array(([made.decision] + history).prefix(100))
        persist()
        current = made.decision
        busy = false
        startCountdown()
    }

    private func startCountdown() {
        countdown = Task {
            for n in stride(from: 5, to: 0, by: -1) {
                count = "Start in \(n)"
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            count = "GO"
        }
    }

    func feel(_ value: String) {
        guard let shown = current else { return }
        history = history.map { var item = $0; if item.id == shown.id { item.feeling = value }; return item }
        current?.feeling = value
        persist()
    }

    func checkIn(_ decision: Decision, followed: Bool) {
        history = history.map { var item = $0; if item.id == decision.id { item.followed = followed }; return item }
        if current?.id == decision.id { current?.followed = followed }
        persist()
    }

    func startTimer() {
        stopTimer()
        timerDone = false
        timerRemaining = Decider.timerSeconds
        Notifier.scheduleTimer(seconds: TimeInterval(Decider.timerSeconds))
        let end = Date().addingTimeInterval(TimeInterval(Decider.timerSeconds))
        timer = Task {
            while !Task.isCancelled {
                let left = Int(end.timeIntervalSinceNow.rounded(.up))
                if left <= 0 { break }
                timerRemaining = left
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            if Task.isCancelled { return }
            timerRemaining = nil
            timerDone = true
        }
    }

    func stopTimer() {
        timer?.cancel()
        timer = nil
        timerRemaining = nil
        timerDone = false
        Notifier.cancelTimer()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct ThemedButton: ButtonStyle {
    let theme: ThemeSpec
    var prominent = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .foregroundColor(prominent ? Color(hex: theme.onAccent) : Color(hex: theme.text))
            .background(prominent ? Color(hex: theme.accent) : Color(hex: theme.text).opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct ContentView: View {
    @ObservedObject var model: Model
    @FocusState private var typing: Bool

    private var theme: ThemeSpec { model.theme }
    private var text: Color { Color(hex: theme.text) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("Streak: \(model.streak)").font(.callout)
                if let milestone = Decider.milestoneText(model.streak) {
                    Text(milestone).font(.callout.bold()).foregroundColor(Color(hex: theme.accent))
                }
                Text("Should I…").font(.title2.bold())

                Picker("Mode", selection: $model.mode) {
                    Text("Yes or no").tag(Mode.yesno)
                    Text("Pick one").tag(Mode.options)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)

                TextField(model.mode == .options ? "what to eat (optional)" : "skip breakfast", text: $model.question)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    .focused($typing)
                    .onSubmit { Task { await model.decide() } }

                if model.mode == .options {
                    TextField("Options, separated by commas (2 to 8)", text: $model.optionsText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await model.decide() } }
                }

                HStack {
                    Button(model.busy ? "Asking the universe…" : "Decide") {
                        Task { await model.decide() }
                    }
                    .buttonStyle(ThemedButton(theme: theme))
                    .disabled(model.busy || !model.canDecide)
                    Button("Quick flip") { Task { await model.decide(quick: true) } }
                        .buttonStyle(ThemedButton(theme: theme, prominent: false))
                        .disabled(model.busy)
                }

                result
                if model.limitHit {
                    Text(Decider.limitMessage).font(.title3.bold()).multilineTextAlignment(.center)
                }

                if !model.history.isEmpty {
                    Divider()
                    historyList
                }
                settings
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .foregroundColor(text)
        .background(Color(hex: theme.background))
        .preferredColorScheme(theme.dark ? .dark : .light)
        .frame(minWidth: 420, minHeight: 640)
        .onAppear { typing = true }
    }

    @ViewBuilder private var result: some View {
        if let decision = model.current {
            VStack(spacing: 8) {
                if decision.isOptions {
                    Text(decision.chosenText)
                        .font(.system(size: 48, weight: .black, design: .rounded))
                        .minimumScaleFactor(0.4).lineLimit(2)
                        .foregroundColor(Color(hex: theme.accent))
                } else {
                    Text(decision.yes ? "YES" : "NO")
                        .font(.system(size: 72, weight: .black, design: .rounded))
                        .foregroundColor(Color(hex: decision.yes ? theme.yes : theme.no))
                    Text(decision.yes ? "Do it now." : "Don't. Do the other thing now.").font(.headline)
                }
                if !model.note.isEmpty { Text(model.note).font(.callout) }
                if model.staleNote { Text(Decider.staleNote).font(.callout) }
                Text(model.count).font(.title.bold())
                Text(decision.source).font(.caption).opacity(0.75)

                if decision.timerEligible { timerView }
                if model.count == "GO" || decision.feeling != nil { gutCheck(decision) }
            }
            .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder private var timerView: some View {
        if let left = model.timerRemaining {
            HStack {
                Text(Decider.clock(left)).font(.title2.monospacedDigit().bold())
                Button("Stop") { model.stopTimer() }.buttonStyle(ThemedButton(theme: theme, prominent: false))
            }
        } else if model.timerDone {
            Text(Decider.timerDoneMessage).font(.headline)
        } else {
            Button("Start 2-minute timer") { model.startTimer() }
                .buttonStyle(ThemedButton(theme: theme, prominent: false))
        }
    }

    @ViewBuilder private func gutCheck(_ decision: Decision) -> some View {
        if decision.feeling == nil {
            Text("How do you feel about this answer?").font(.callout)
            HStack {
                Button("Relieved") { model.feel("relieved") }
                Button("Disappointed") { model.feel("disappointed") }
            }
            .buttonStyle(ThemedButton(theme: theme, prominent: false))
        } else if decision.feeling == "disappointed" {
            Text(Decider.disappointedNote).font(.callout)
        }
    }

    private var historyList: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let summary = Decider.feelingSummary(model.history) { Text(summary).font(.callout.bold()) }
            ForEach(model.history.prefix(30)) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(item.label).lineLimit(1)
                        Spacer()
                        Text(item.answerText).bold().lineLimit(1)
                        Text(item.date, style: .time).opacity(0.7)
                    }
                    HStack(spacing: 8) {
                        if let feeling = item.feeling { Text(feeling.capitalized).font(.caption).opacity(0.8) }
                        if let followed = item.followed {
                            Text(followed ? "followed" : "not followed").font(.caption).opacity(0.8)
                        } else {
                            Button("I did") { model.checkIn(item, followed: true) }
                            Button("I didn't") { model.checkIn(item, followed: false) }
                        }
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }

    private var settings: some View {
        VStack(spacing: 8) {
            Divider()
            HStack {
                Text("Theme")
                Picker("Theme", selection: $model.themeId) {
                    ForEach(Decider.themes, id: \.id) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().frame(width: 130)
            }
            HStack {
                Text("Daily limit")
                Picker("Daily limit", selection: $model.dailyLimit) {
                    ForEach(Decider.dailyLimitChoices, id: \.self) { Text(Decider.limitName($0)).tag($0) }
                }
                .labelsHidden().frame(width: 130)
            }
        }
        .font(.callout)
    }
}

@main
struct DecideForMeApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        WindowGroup("Decide For Me") { ContentView(model: model) }
            .commands {
                CommandGroup(after: .newItem) {
                    Button("Quick flip") { Task { await model.decide(quick: true) } }
                        .keyboardShortcut("d", modifiers: [.command, .shift])
                }
            }
    }
}
