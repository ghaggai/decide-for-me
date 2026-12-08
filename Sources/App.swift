import SwiftUI

struct Decision: Codable, Identifiable {
    var id = UUID()
    let question: String
    let yes: Bool
    let date: Date
    let source: String
}

@MainActor
final class Model: ObservableObject {
    @Published var question = ""
    @Published var current: Decision?
    @Published var note = ""
    @Published var busy = false
    @Published var history: [Decision] = []

    private let key = "history"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Decision].self, from: data) {
            history = saved
        }
    }

    func decide() async {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = Decider.normalize(asked)
        guard !wanted.isEmpty, !busy else { return }

        // No re-rolling: the first answer stands for an hour.
        if let earlier = history.first(where: {
            Decider.normalize($0.question) == wanted &&
            Date().timeIntervalSince($0.date) < Decider.lockSeconds
        }) {
            current = earlier
            note = "You already asked this. The first answer stands. Go."
            return
        }

        busy = true
        current = nil
        note = ""
        let pulse = await Decider.fetchPulse()
        let yes = Decider.answer(beacon: pulse?.value, salt: Decider.newSalt(), question: wanted)

        let source: String
        if let pulse {
            let round = pulse.round.map { " round \($0)" } ?? ""
            source = "CU Randomness Beacon\(round) + your Mac"
        } else {
            source = "Beacon unreachable, used your Mac's randomness only"
        }

        let decision = Decision(question: asked, yes: yes, date: Date(), source: source)
        history = Array(([decision] + history).prefix(50))
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: key)
        }
        current = decision
        busy = false
    }
}

struct ContentView: View {
    @StateObject private var model = Model()
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 16) {
            Text("Should I…").font(.title2.bold())

            TextField("skip breakfast", text: $model.question)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .focused($typing)
                .onSubmit { Task { await model.decide() } }

            Button(model.busy ? "Asking the universe…" : "Decide") {
                Task { await model.decide() }
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || Decider.normalize(model.question).isEmpty)

            Group {
                if let decision = model.current {
                    VStack(spacing: 6) {
                        Text(decision.yes ? "YES" : "NO")
                            .font(.system(size: 72, weight: .black, design: .rounded))
                            .foregroundStyle(decision.yes ? Color.green : Color.red)
                        Text(decision.yes ? "Do it now." : "Don't. Do the other thing now.")
                            .font(.headline)
                        if !model.note.isEmpty { Text(model.note).font(.callout) }
                        Text(decision.source).font(.caption).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                }
            }
            .frame(height: 170)

            if !model.history.isEmpty {
                Divider()
                List(model.history) { item in
                    HStack {
                        Text(item.question).lineLimit(1)
                        Spacer()
                        Text(item.yes ? "YES" : "NO").bold()
                        Text(item.date, style: .time).foregroundStyle(.secondary)
                    }
                }
            } else {
                Spacer()
            }
        }
        .padding(20)
        .frame(minWidth: 360, minHeight: 520)
        .onAppear { typing = true }
    }
}

@main
struct DecideForMeApp: App {
    var body: some Scene {
        WindowGroup("Decide For Me") { ContentView() }
    }
}
