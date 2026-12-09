import SwiftUI
import GoogleMobileAds
import UserMessagingPlatform

struct Decision: Codable, Identifiable, Equatable {
    var id = UUID()
    let question: String
    let yes: Bool
    let date: Date
    let source: String
    /// nil until the person checks in.
    var followed: Bool?
}

@MainActor
final class Model: ObservableObject {
    @Published var question = ""
    @Published var current: Decision?
    @Published var note = ""
    @Published var count = ""
    @Published var busy = false
    @Published var history: [Decision] = []
    @Published var adsReady = false
    @Published var privacyChoicesNeeded = false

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

    private let key = "history"
    private var countdown: Task<Void, Never>?

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Decision].self, from: data) {
            history = saved
        }
        Notifier.setNudge(enabled: dailyNudge, minuteOfDay: nudgeMinute)
        startConsent()
    }

    var streak: Int { history.compactMap(\.followed).prefix(while: { $0 }).count }

    /// Asked for a check-in only after they've had time to act.
    var pending: Decision? {
        history.first { $0.followed == nil && Date().timeIntervalSince($0.date) > 5 * 60 }
    }

    var weekDecided: Int { history.filter { Date().timeIntervalSince($0.date) < 7 * 86_400 }.count }
    var weekFollowed: Int {
        history.filter { Date().timeIntervalSince($0.date) < 7 * 86_400 && $0.followed == true }.count
    }

    func decide() async {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = Decider.normalize(asked)
        guard !wanted.isEmpty, !busy else { return }
        countdown?.cancel()
        count = ""
        note = ""

        // No re-rolling: the first answer stands for an hour.
        if let earlier = history.first(where: {
            Decider.normalize($0.question) == wanted && Date().timeIntervalSince($0.date) < Decider.lockSeconds
        }) {
            current = earlier
            note = "You already asked this. The first answer stands."
            return
        }

        busy = true
        current = nil
        let pulse = await Decider.fetchPulse()
        let yes = Decider.answer(beacon: pulse?.value, salt: Decider.newSalt(), question: wanted)
        let source: String
        if let pulse {
            source = "CU Randomness Beacon" + (pulse.round.map { " round \($0)" } ?? "") + " + your iPhone"
        } else {
            source = "Beacon unreachable, used your iPhone's randomness only"
        }
        let decision = Decision(question: asked, yes: yes, date: Date(), source: source, followed: nil)
        save(Array(([decision] + history).prefix(100)))
        current = decision
        busy = false
        if checkInReminders { Notifier.scheduleCheckIn(decision) }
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
            if checkInReminders { Notifier.requestPermission() }  // only after they have seen the answer
        }
    }

    func checkIn(_ decision: Decision, followed: Bool) {
        Notifier.cancelCheckIn(decision)
        save(history.map { var item = $0; if item.id == decision.id { item.followed = followed }; return item })
        if current?.id == decision.id { current = nil }
    }

    private func save(_ updated: [Decision]) {
        history = updated
        if let data = try? JSONEncoder().encode(updated) {
            UserDefaults.standard.set(data, forKey: key)
        }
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
            Text("Should I \(decision.question.trimmingCharacters(in: CharacterSet(charactersIn: "? ")))?")
                .font(.system(size: 60)).lineLimit(3)
            Text("The universe says").font(.system(size: 44))
            Text(decision.yes ? "YES" : "NO").font(.system(size: 260, weight: .black))
            Text("Decide For Me").font(.system(size: 40))
        }
        .multilineTextAlignment(.center)
        .foregroundColor(.white)
        .padding(80)
        .frame(width: 1080, height: 1080)
        .background(Color(red: 0.31, green: 0.27, blue: 0.9))
    }
}

struct ContentView: View {
    @StateObject private var model = Model()
    @State private var showHistory = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    if showHistory { historyView } else { decideView }
                }
                .padding(20)
            }
            if showHistory && model.adsReady {
                BannerAd().frame(width: 320, height: 50)
            }
        }
    }

    private var decideView: some View {
        Group {
            Text("Streak: \(model.streak)").font(.callout)
            Text("Should I…").font(.title.bold())
            TextField("skip breakfast", text: $model.question)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .focused($typing)
                .submitLabel(.go)
                .accessibilityIdentifier("question")
                .onSubmit { typing = false; Task { await model.decide() } }
            Button(model.busy ? "Asking the universe…" : "Decide") {
                typing = false
                Task { await model.decide() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.busy || Decider.normalize(model.question).isEmpty)
            .accessibilityIdentifier("decide")

            if let decision = model.current {
                Text(decision.yes ? "YES" : "NO")
                    .font(.system(size: 96, weight: .black, design: .rounded))
                    .foregroundColor(decision.yes ? .green : .red)
                    .accessibilityIdentifier("answer")
                Text(decision.yes ? "Do it." : "Don't. Do the other thing.").font(.title3)
                if !model.note.isEmpty { Text(model.note).font(.callout) }
                Text(model.count).font(.system(size: 44, weight: .bold)).accessibilityIdentifier("count")
                Text(decision.source).font(.caption).foregroundColor(.secondary)
                shareButton(decision)
            }

            if let pending = model.pending, !model.busy {
                let word = pending.yes ? "YES" : "NO"
                Text("Check in: “\(pending.question)” got \(word). Did you follow it?")
                    .multilineTextAlignment(.center).padding(.top)
                HStack {
                    Button("I did") { model.checkIn(pending, followed: true) }
                    Button("I didn't") { model.checkIn(pending, followed: false) }
                }
                .buttonStyle(.bordered)
            }
            Button("History") { typing = false; showHistory = true }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("history")
        }
        .multilineTextAlignment(.center)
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
            Text("Reminders").font(.headline).padding(.top, 8)
            Toggle("Ask if I did it, 30 minutes later", isOn: $model.checkInReminders)
            Toggle("Daily nudge", isOn: $model.dailyNudge)
            if model.dailyNudge {
                DatePicker("Nudge time", selection: nudgeTime, displayedComponents: .hourAndMinute)
            }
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
            Button("Back") { showHistory = false }.buttonStyle(.bordered)
            Text("Last 7 days: \(model.weekDecided) decided, \(model.weekFollowed) followed")
                .accessibilityIdentifier("summary")
            remindersView
            ForEach(model.history) { item in
                VStack(spacing: 4) {
                    Text("\(item.question): \(item.yes ? "YES" : "NO")").font(.headline)
                    Text(item.date, style: .relative) + Text(" ago · ") +
                        Text(item.followed == nil ? "not checked in" : (item.followed! ? "followed" : "not followed"))
                    if item.followed == nil {
                        HStack {
                            Button("I did") { model.checkIn(item, followed: true) }
                            Button("I didn't") { model.checkIn(item, followed: false) }
                        }
                        .buttonStyle(.bordered).font(.callout)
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
}

@main
struct DecideForMeApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
