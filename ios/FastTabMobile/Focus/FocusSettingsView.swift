import SwiftUI
#if FOCUS_SCREEN_TIME
import FamilyControls

/// More → Focus reading: block picked apps until today's reading goal is met (or for a timed
/// session, or while the reader is open). Rules: `FocusGate`; Screen Time: `FocusShield`.
struct FocusSettingsView: View {
    @ObservedObject private var focus = FocusCoordinator.shared
    @State private var showPicker = false
    @State private var selection = FamilyActivitySelection()

    var body: some View {
        List {
            if !focus.isPowerUpEnabled {
                Section(footer: Text("Focus reading is a power-up.")) {
                    Label("Unlock Focus reading to block distracting apps until you've read today.", systemImage: "lock.fill")
                }
            } else {
                content
            }
        }
        .navigationTitle("Focus reading")
        .onAppear {
            selection = focus.selection
            focus.refresh()
        }
        .familyActivityPicker(isPresented: $showPicker, selection: $selection)
        .onChange(of: selection) { _, new in focus.setSelection(new) }
        .alert("Focus reading", isPresented: Binding(get: { focus.notice != nil }, set: { if !$0 { focus.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(focus.notice ?? "")
        }
    }

    @ViewBuilder private var content: some View {
        Section(footer: Text(footer)) {
            Toggle("Block apps until I read", isOn: Binding(get: { focus.store.switchedOn }, set: { focus.setSwitchedOn($0) }))
            HStack {
                Text("Status")
                Spacer()
                Text(FocusGate.statusLabel(focus.state, wordsToday: focus.wordsToday, goalWords: focus.goalWords,
                                           sessionEndsAt: focus.store.mode == .timedSession ? focus.store.sessionEndsAt : nil))
                    .foregroundStyle(DS.Style.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }

        if focus.auth != .approved {
            Section(footer: Text("Screen Time permission lets FastTab block the apps you pick. Nothing leaves your phone.")) {
                Button("Allow Screen Time access") { Task { await focus.requestAuthorization() } }
            }
        }

        Section(footer: Text("Tip: pick the Social Networking category.")) {
            Button {
                showPicker = true
            } label: {
                HStack {
                    Text("Apps to block")
                    Spacer()
                    Text(pickedSummary).foregroundStyle(DS.Style.secondary)
                }
            }
            .disabled(focus.auth != .approved)
        }

        Section("Mode") {
            Picker("Mode", selection: Binding(get: { focus.store.mode }, set: { focus.setMode($0) })) {
                Text("Until daily goal").tag(FocusMode.dailyGoal)
                Text("Timed session").tag(FocusMode.timedSession)
                Text("While reading").tag(FocusMode.whileReading)
            }
            .pickerStyle(.segmented)
            if focus.store.mode == .timedSession {
                if let end = focus.store.sessionEndsAt, end > Date() {
                    Button("End session", role: .destructive) { focus.endSession() }
                } else {
                    ForEach(FocusGate.sessionLengths, id: \.self) { minutes in
                        Button("Start \(minutes) min session") { focus.startSession(minutes: minutes) }
                    }
                }
            }
        }

        Section {
            if focus.state == .shielding {
                let left = FocusGate.escapesLeft(focus.record, now: Date(), calendar: .current)
                Button("Unblock for \(FocusGate.escapeMinutes) min (\(left) left today)") { focus.useEscape() }
                    .disabled(left == 0)
            }
            HStack {
                Text("Temptations resisted")
                Spacer()
                Text("\(todayTemptations) today · \(focus.temptationsTotal) total")
                    .font(DS.Font.body.monospacedDigit())
                    .foregroundStyle(DS.Style.secondary)
            }
        }
    }

    private var footer: String {
        "Picked apps stay blocked each day until you read \(FocusGate.goalMinutes(words: focus.goalWords)) min (your daily goal, at 250 words a minute), then unlock till midnight."
    }

    private var todayTemptations: Int {
        let r = focus.record
        return r?.day == FocusDay(Date(), calendar: .current) ? r?.temptationsResisted ?? 0 : 0
    }

    private var pickedSummary: String {
        let apps = selection.applicationTokens.count, cats = selection.categoryTokens.count
        if apps + cats == 0 { return "None" }
        return [apps > 0 ? "\(apps) apps" : nil, cats > 0 ? "\(cats) categories" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}
#else
/// No-Screen-Time build: Focus reading is hidden (`FocusCoordinator.isAvailable`), so this is never
/// reached; it only keeps the More screen compiling. See ios/project.yml to bring Focus back.
struct FocusSettingsView: View {
    var body: some View {
        Text("Focus reading isn't available in this version.")
            .navigationTitle("Focus reading")
    }
}
#endif
