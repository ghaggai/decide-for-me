import SwiftUI
import AppIntents
import GoogleMobileAds
import UserMessagingPlatform

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension Notification.Name {
    static let deviceShaken = Notification.Name("deviceShaken")
    static let quickFlipRequested = Notification.Name("quickFlipRequested")
}

// Shake: UIWindow sees motion events whichever view is first responder.
extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .deviceShaken, object: nil) }
        super.motionEnded(motion, with: event)
    }
}

// Quick flip from Siri / Shortcuts: sets a flag the app handles when it becomes active.
struct QuickFlipIntent: AppIntent {
    static var title: LocalizedStringResource = "Flip with Decide For Me"
    static var openAppWhenRun: Bool = true

    @MainActor func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(true, forKey: "pendingQuickFlip")
        NotificationCenter.default.post(name: .quickFlipRequested, object: nil)
        return .result()
    }
}

struct DecideShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuickFlipIntent(),
                    phrases: ["Flip with \(.applicationName)"],
                    shortTitle: "Quick flip",
                    systemImageName: "die.face.5")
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
    @Published var adsReady = false
    @Published var privacyChoicesNeeded = false
    @Published var timerRemaining: Int?
    @Published var timerDone = false
    @Published var adMessage = ""
    @Published var adLoading = false

    @Published var checkInReminders = UserDefaults.standard.object(forKey: "checkins") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(checkInReminders, forKey: "checkins")
            if checkInReminders { Notifier.requestPermission() } else { Notifier.cancelAllCheckIns() }
        }
    }
    @Published var dailyNudge = UserDefaults.standard.bool(forKey: "nudge") {
        didSet {
            UserDefaults.standard.set(dailyNudge, forKey: "nudge")
            if dailyNudge { Notifier.requestPermission() }
            Notifier.setNudge(enabled: dailyNudge, minuteOfDay: nudgeMinute)
        }
    }
    @Published var nudgeMinute = UserDefaults.standard.object(forKey: "nudgeMinute") as? Int ?? 9 * 60 {
        didSet {
            UserDefaults.standard.set(nudgeMinute, forKey: "nudgeMinute")
            Notifier.setNudge(enabled: dailyNudge, minuteOfDay: nudgeMinute)
        }
    }
    @Published var dailyLimit = UserDefaults.standard.object(forKey: "dailyLimit") != nil
        ? UserDefaults.standard.integer(forKey: "dailyLimit") : Decider.defaultDailyLimit {
        didSet { UserDefaults.standard.set(dailyLimit, forKey: "dailyLimit") }
    }
    @Published var themeId = UserDefaults.standard.string(forKey: "theme") ?? "indigo" {
        didSet { UserDefaults.standard.set(themeId, forKey: "theme") }
    }
    @Published var unlocked: [String] = UserDefaults.standard.stringArray(forKey: "unlockedThemes") ?? ["indigo"]

    private let key = "history"
    private var countdown: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Decision].self, from: data) {
            history = saved
        }
        if !unlocked.contains(themeId) { themeId = "indigo" }
        Notifier.setNudge(enabled: dailyNudge, minuteOfDay: nudgeMinute)
        startConsent()
    }

    var theme: ThemeSpec { Decider.theme(id: themeId) }
    var streak: Int { Decider.streak(history) }
    var parsedOptions: [String] { Decider.parseOptions(optionsText) }
    var canDecide: Bool {
        mode == .options ? Decider.optionsValid(parsedOptions) : !Decider.normalize(question).isEmpty
    }

    /// Test hook: `-timerSeconds 5` shortens the 2-minute timer in UI tests.
    private var timerLength: Int {
        let override = UserDefaults.standard.integer(forKey: "timerSeconds")
        return override > 0 ? override : Decider.timerSeconds
    }

    /// Asked for a check-in only after they've had time to act.
    var pending: Decision? {
        history.first { $0.followed == nil && Date().timeIntervalSince($0.date) > 5 * 60 }
    }

    var weekDecided: Int { history.filter { Date().timeIntervalSince($0.date) < 7 * 86_400 }.count }
    var weekFollowed: Int {
        history.filter { Date().timeIntervalSince($0.date) < 7 * 86_400 && $0.followed == true }.count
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
                note = "You already asked this. The first answer stands."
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
                                device: "iPhone", seen: seen, now: Date(), salt: Decider.newSalt())
        seen = made.seen
        staleNote = made.stale
        save(Array(([made.decision] + history).prefix(100)))
        current = made.decision
        busy = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if checkInReminders { Notifier.scheduleCheckIn(made.decision) }
        startCountdown()
    }

    /// Shake: ask the current question, or Quick flip when nothing is typed.
    func shake() async {
        let empty = mode == .options ? parsedOptions.isEmpty : Decider.normalize(question).isEmpty
        if empty || !canDecide { await decide(quick: true) } else { await decide() }
    }

    func consumeQuickFlip() async {
        guard UserDefaults.standard.bool(forKey: "pendingQuickFlip") else { return }
        UserDefaults.standard.set(false, forKey: "pendingQuickFlip")
        await decide(quick: true)
    }

    private func startCountdown() {
        countdown = Task {
            for n in stride(from: 5, to: 0, by: -1) {
                count = "Start in \(n)"
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            count = "GO"
            if checkInReminders { Notifier.requestPermission() }  // only after they have seen the answer
        }
    }

    func feel(_ value: String) {
        guard let shown = current else { return }
        save(history.map { var item = $0; if item.id == shown.id { item.feeling = value }; return item })
        current?.feeling = value
    }

    func checkIn(_ decision: Decision, followed: Bool) {
        Notifier.cancelCheckIn(decision)
        save(history.map { var item = $0; if item.id == decision.id { item.followed = followed }; return item })
        if current?.id == decision.id { current = nil }
    }

    func startTimer() {
        stopTimer()
        let length = timerLength
        timerRemaining = length
        Notifier.scheduleTimer(seconds: TimeInterval(length))
        let end = Date().addingTimeInterval(TimeInterval(length))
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

    private func save(_ updated: [Decision]) {
        history = updated
        if let data = try? JSONEncoder().encode(updated) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // Themes

    func select(_ id: String) {
        if unlocked.contains(id) { themeId = id }
    }

    func unlock(_ id: String) {
        if !unlocked.contains(id) { unlocked.append(id) }
        UserDefaults.standard.set(unlocked, forKey: "unlockedThemes")
        themeId = id
    }

    /// Rewarded ad (Google test id from Info.plist), requested only after consent allows ads.
    /// If it cannot load, the theme stays locked.
    func watchAd(toUnlock id: String) {
        adMessage = ""
        guard adsReady else {
            adMessage = "Ads are not available right now, so the theme stays locked."
            return
        }
        guard let unit = Bundle.main.object(forInfoDictionaryKey: "AdRewardedID") as? String, !unit.isEmpty else {
            adMessage = "No rewarded ad is configured, so the theme stays locked."
            return
        }
        adLoading = true
        RewardedAd.load(with: unit, request: Request()) { [weak self] ad, _ in
            Task { @MainActor in
                guard let self else { return }
                self.adLoading = false
                guard let ad else {
                    self.adMessage = "The ad could not load, so the theme stays locked. Try again later."
                    return
                }
                ad.present(from: Model.topViewController) {
                    Task { @MainActor in self.unlock(id) }
                }
            }
        }
    }

    static var topViewController: UIViewController? {
        var vc = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }

    // Ads are requested only after Google's consent flow allows it.
    private func startConsent() {
        ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters()) { [weak self] _ in
            ConsentForm.loadAndPresentIfRequired(from: nil) { _ in
                Task { @MainActor in self?.startAds() }
            }
        }
        startAds()
    }

    private func startAds() {
        guard !adsReady, ConsentInformation.shared.canRequestAds else { return }
        adsReady = true
        MobileAds.shared.start(completionHandler: nil)
        privacyChoicesNeeded =
            ConsentInformation.shared.privacyOptionsRequirementStatus == .required
    }
}

struct BannerAd: UIViewRepresentable {
    func makeUIView(context: Context) -> BannerView {
        let banner = BannerView(adSize: AdSizeBanner)
        banner.adUnitID = Bundle.main.object(forInfoDictionaryKey: "AdBannerID") as? String
        banner.rootViewController = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        banner.load(Request())
        return banner
    }

    func updateUIView(_ uiView: BannerView, context: Context) {}
}

struct ShareCardView: View {
    let decision: Decision

    var body: some View {
        VStack(spacing: 40) {
            if decision.isOptions {
                if !decision.question.isEmpty {
                    Text(decision.question).font(.system(size: 60)).lineLimit(3)
                }
                Text("The universe picked").font(.system(size: 44))
                Text(decision.chosenText).font(.system(size: 150, weight: .black)).minimumScaleFactor(0.3).lineLimit(3)
            } else {
                if !decision.isQuick {
                    Text("Should I \(decision.question.trimmingCharacters(in: CharacterSet(charactersIn: "? ")))?")
                        .font(.system(size: 60)).lineLimit(3)
                }
                Text("The universe says").font(.system(size: 44))
                Text(decision.yes ? "YES" : "NO").font(.system(size: 260, weight: .black))
            }
            Text("Decide For Me").font(.system(size: 40))
        }
        .multilineTextAlignment(.center)
        .foregroundColor(.white)
        .padding(80)
        .frame(width: 1080, height: 1080)
        .background(Color(red: 0.31, green: 0.27, blue: 0.9))
    }
}

struct ThemedButton: ButtonStyle {
    let theme: ThemeSpec
    var prominent = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .foregroundColor(prominent ? Color(hex: theme.onAccent) : Color(hex: theme.text))
            .background(prominent ? Color(hex: theme.accent) : Color(hex: theme.text).opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Result text that flips in (about 0.5 s).
struct FlipText: View {
    let text: String
    let color: Color
    let size: CGFloat
    @State private var shown = false

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .black, design: .rounded))
            .foregroundColor(color)
            .minimumScaleFactor(0.4)
            .lineLimit(2)
            .rotation3DEffect(.degrees(shown ? 0 : 90), axis: (x: 1, y: 0, z: 0))
            .scaleEffect(shown ? 1 : 0.6)
            .opacity(shown ? 1 : 0.01)
            .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.6)) { shown = true } }
            .accessibilityIdentifier("answer")
    }
}

enum Screen { case decide, history, themes }

struct ContentView: View {
    @StateObject private var model = Model()
    @State private var screen = Screen.decide
    @FocusState private var typing: Bool

    private var theme: ThemeSpec { model.theme }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    switch screen {
                    case .decide: decideView
                    case .history: historyView
                    case .themes: themesView
                    }
                }
                .padding(20)
            }
            if screen == .history && model.adsReady {
                BannerAd().frame(width: 320, height: 50)
            }
        }
        .foregroundColor(Color(hex: theme.text))
        .background(Color(hex: theme.background).ignoresSafeArea())
        .tint(Color(hex: theme.accent))
        .preferredColorScheme(theme.dark ? .dark : .light)
        .onReceive(NotificationCenter.default.publisher(for: .deviceShaken)) { _ in
            guard screen == .decide else { return }
            typing = false
            Task { await model.shake() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await model.consumeQuickFlip() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .quickFlipRequested)) { _ in
            screen = .decide
            Task { await model.consumeQuickFlip() }
        }
        .onAppear { Task { await model.consumeQuickFlip() } }
    }

    private var decideView: some View {
        Group {
            Text("Streak: \(model.streak)").font(.callout)
            if let milestone = Decider.milestoneText(model.streak) {
                Text(milestone).font(.callout.bold()).foregroundColor(Color(hex: theme.accent))
                    .accessibilityIdentifier("milestone")
            }
            Text("Should I…").font(.title.bold())

            Picker("Mode", selection: $model.mode) {
                Text("Yes or no").tag(Mode.yesno)
                Text("Pick one").tag(Mode.options)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("mode")

            TextField(model.mode == .options ? "what to eat (optional)" : "skip breakfast", text: $model.question)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .focused($typing)
                .submitLabel(.go)
                .accessibilityIdentifier("question")
                .onSubmit { typing = false; Task { await model.decide() } }

            if model.mode == .options {
                TextField("Options, comma separated (2 to 8)", text: $model.optionsText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .focused($typing)
                    .accessibilityIdentifier("options")
            }

            HStack {
                Button(model.busy ? "Asking the universe…" : "Decide") {
                    typing = false
                    Task { await model.decide() }
                }
                .buttonStyle(ThemedButton(theme: theme))
                .disabled(model.busy || !model.canDecide)
                .accessibilityIdentifier("decide")
                Button("Quick flip") {
                    typing = false
                    Task { await model.decide(quick: true) }
                }
                .buttonStyle(ThemedButton(theme: theme, prominent: false))
                .disabled(model.busy)
                .accessibilityIdentifier("quickflip")
            }

            if model.limitHit {
                Text(Decider.limitMessage).font(.title3.bold()).accessibilityIdentifier("limit")
            }

            if let decision = model.current {
                result(decision)
            }

            if let pending = model.pending, !model.busy {
                Text("Check in: “\(pending.label)” got \(pending.answerText). Did you follow it?")
                    .multilineTextAlignment(.center).padding(.top)
                HStack {
                    Button("I did") { model.checkIn(pending, followed: true) }
                    Button("I didn't") { model.checkIn(pending, followed: false) }
                }
                .buttonStyle(ThemedButton(theme: theme, prominent: false))
            }
            HStack {
                Button("History") { typing = false; screen = .history }
                    .accessibilityIdentifier("history")
                Button("Themes") { typing = false; screen = .themes }
                    .accessibilityIdentifier("themes")
            }
            .buttonStyle(ThemedButton(theme: theme, prominent: false))
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private func result(_ decision: Decision) -> some View {
        if decision.isOptions {
            FlipText(text: decision.chosenText, color: Color(hex: theme.accent), size: 56).id(decision.id)
        } else {
            FlipText(text: decision.yes ? "YES" : "NO",
                     color: Color(hex: decision.yes ? theme.yes : theme.no), size: 96).id(decision.id)
            Text(decision.yes ? "Do it." : "Don't. Do the other thing.").font(.title3)
        }
        if decision.isQuick { Text("Quick flip").font(.callout) }
        if !model.note.isEmpty { Text(model.note).font(.callout) }
        if model.staleNote {
            Text(Decider.staleNote).font(.callout).accessibilityIdentifier("stalenote")
        }
        Text(model.count).font(.system(size: 44, weight: .bold)).accessibilityIdentifier("count")
        Text(decision.source).font(.caption).opacity(0.75)

        if decision.timerEligible { timerView }
        if model.count == "GO" || decision.feeling != nil { gutCheck(decision) }
        shareButton(decision)
    }

    @ViewBuilder private var timerView: some View {
        if let left = model.timerRemaining {
            HStack {
                Text(Decider.clock(left)).font(.title2.monospacedDigit().bold())
                    .accessibilityIdentifier("timerclock")
                Button("Stop") { model.stopTimer() }
                    .buttonStyle(ThemedButton(theme: theme, prominent: false))
                    .accessibilityIdentifier("timerstop")
            }
        } else if model.timerDone {
            Text(Decider.timerDoneMessage).font(.headline).accessibilityIdentifier("timerdone")
        } else {
            Button("Start 2-minute timer") { model.startTimer() }
                .buttonStyle(ThemedButton(theme: theme, prominent: false))
                .accessibilityIdentifier("timer")
        }
    }

    @ViewBuilder private func gutCheck(_ decision: Decision) -> some View {
        if decision.feeling == nil {
            Text("How do you feel about this answer?").font(.callout)
            HStack {
                Button("Relieved") { model.feel("relieved") }.accessibilityIdentifier("relieved")
                Button("Disappointed") { model.feel("disappointed") }.accessibilityIdentifier("disappointed")
            }
            .buttonStyle(ThemedButton(theme: theme, prominent: false))
        } else if decision.feeling == "disappointed" {
            Text(Decider.disappointedNote).font(.callout).accessibilityIdentifier("feelnote")
        }
    }

    @ViewBuilder private func shareButton(_ decision: Decision) -> some View {
        let renderer = ImageRenderer(content: ShareCardView(decision: decision))
        if let ui = renderer.uiImage {
            let image = Image(uiImage: ui)
            ShareLink(item: image, preview: SharePreview("Decide For Me", image: image)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
        }
    }

    private var remindersView: some View {
        VStack(spacing: 8) {
            Text("Settings").font(.headline).padding(.top, 8)
            Toggle("Ask if I did it, 30 minutes later", isOn: $model.checkInReminders)
            Toggle("Daily nudge", isOn: $model.dailyNudge)
            if model.dailyNudge {
                DatePicker("Nudge time", selection: nudgeTime, displayedComponents: .hourAndMinute)
            }
            Picker("Daily limit", selection: $model.dailyLimit) {
                ForEach(Decider.dailyLimitChoices, id: \.self) { Text(Decider.limitName($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("Daily limit: \(Decider.limitName(model.dailyLimit))").font(.caption)
        }
        .font(.callout)
        .padding(.bottom, 8)
    }

    private var nudgeTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: model.nudgeMinute / 60, minute: model.nudgeMinute % 60, second: 0, of: Date()
                ) ?? Date()
            },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                model.nudgeMinute = (parts.hour ?? 9) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private var historyView: some View {
        Group {
            Button("Back") { screen = .decide }.buttonStyle(ThemedButton(theme: theme, prominent: false))
            Text("Last 7 days: \(model.weekDecided) decided, \(model.weekFollowed) followed")
                .accessibilityIdentifier("summary")
            if let feelings = Decider.feelingSummary(model.history) {
                Text(feelings).accessibilityIdentifier("feelings")
            }
            remindersView
            ForEach(model.history) { item in
                VStack(spacing: 4) {
                    Text("\(item.label): \(item.answerText)").font(.headline)
                    Text(item.date, style: .relative) + Text(" ago · ") +
                        Text(item.followed == nil ? "not checked in" : (item.followed! ? "followed" : "not followed"))
                    if let feeling = item.feeling { Text(feeling.capitalized) }
                    if item.followed == nil {
                        HStack {
                            Button("I did") { model.checkIn(item, followed: true) }
                            Button("I didn't") { model.checkIn(item, followed: false) }
                        }
                        .buttonStyle(ThemedButton(theme: theme, prominent: false)).font(.callout)
                    }
                }
                .font(.callout)
                .padding(.vertical, 6)
            }
            if model.privacyChoicesNeeded {
                Button("Ad privacy choices") {
                    ConsentForm.presentPrivacyOptionsForm(from: nil) { _ in }
                }
                .buttonStyle(.bordered)
            }
        }
        .multilineTextAlignment(.center)
    }

    private var themesView: some View {
        Group {
            Button("Back") { screen = .decide }.buttonStyle(ThemedButton(theme: theme, prominent: false))
            Text("Themes").font(.title.bold())
            Text("Watch a short ad to unlock a theme.").font(.callout)
            ForEach(Decider.themes, id: \.id) { t in
                let open = model.unlocked.contains(t.id)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach([t.background, t.accent, t.yes, t.no, t.text], id: \.self) { c in
                            Circle().fill(Color(hex: c)).frame(width: 26, height: 26)
                                .overlay(Circle().stroke(Color.gray.opacity(0.5)))
                        }
                    }
                    Text(t.name).font(.headline)
                    if open {
                        Button(model.themeId == t.id ? "In use" : "Use") { model.select(t.id) }
                            .buttonStyle(ThemedButton(theme: theme, prominent: model.themeId != t.id))
                            .accessibilityIdentifier("use-\(t.id)")
                    } else {
                        Text("Locked").font(.callout).accessibilityIdentifier("locked-\(t.id)")
                        Button(model.adLoading ? "Loading ad…" : "Watch ad to unlock") {
                            model.watchAd(toUnlock: t.id)
                        }
                        .buttonStyle(ThemedButton(theme: theme))
                        .disabled(model.adLoading)
                        .accessibilityIdentifier("unlock-\(t.id)")
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Color(hex: t.background))
                .foregroundColor(Color(hex: t.text))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.gray.opacity(0.4)))
            }
            if !model.adMessage.isEmpty {
                Text(model.adMessage).font(.callout).accessibilityIdentifier("admessage")
            }
        }
        .multilineTextAlignment(.center)
    }
}

@main
struct DecideForMeApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
