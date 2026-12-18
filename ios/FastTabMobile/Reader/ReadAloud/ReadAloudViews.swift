import SwiftUI

/// Play/Pause control in the reader's bottom bar.
struct ReadAloudButton: View {
    @ObservedObject var controller: ReadAloudController
    let article: ReaderArticle

    var body: some View {
        Button {
            controller.togglePlayback(article: article)
        } label: {
            Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle")
                .readerBarGlyph()
                .readerBarTapTarget()
        }
        .accessibilityLabel(isPlaying ? "Pause reading aloud" : "Read aloud")
        #if DEMO_MODE
        .task {
            // App Store screenshots: the `listen` screen opens with Read Aloud already playing.
            guard AppStoreDemo.isEnabled, AppStoreDemo.screen == .listen else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if controller.state == .idle { controller.togglePlayback(article: article) }
        }
        #endif
    }

    private var isPlaying: Bool { controller.state == .playing }
}

/// What the reader's bottom bar shows while Read Aloud plays: back 15 s, pause, forward 15 s.
/// Pause hands the bar back to its normal controls (whose Read Aloud button resumes).
struct ReadAloudTransportControls: View {
    @ObservedObject var controller: ReadAloudController

    var body: some View {
        HStack(spacing: DS.Space.xl) {
            control("gobackward.15", label: "Back 15 seconds", font: .title3) { controller.skip(.backward) }
            control("pause.fill", label: "Pause", font: .title2) { controller.pause() }
            control("goforward.15", label: "Forward 15 seconds", font: .title3) { controller.skip(.forward) }
        }
    }

    private func control(_ symbol: String, label: String, font: Font, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(font)
                .readerBarTapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Centred play/pause glyph that fades in and out after a tap on the article.
struct ReadAloudTapFeedbackView: View {
    let feedback: ReadAloudController.TapFeedback?
    @State private var isVisible = false

    var body: some View {
        Image(systemName: feedback?.kind == .paused ? "pause.fill" : "play.fill")
            .font(.system(size: DS.IconSize.inline, weight: .semibold))
            .foregroundStyle(DS.Style.primary)
            .frame(width: 72, height: 72)
            .background(.regularMaterial, in: Circle())
            .opacity(isVisible ? 1 : 0)
            .scaleEffect(isVisible ? 1 : 0.85)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: feedback) { _, newValue in
                guard newValue != nil else { return }
                withAnimation(.easeOut(duration: 0.15)) { isVisible = true }
                withAnimation(.easeIn(duration: 0.35).delay(0.5)) { isVisible = false }
            }
    }
}

/// Small capsule (e.g. "Multi-language voice unavailable, using device voice") shown for a few
/// seconds whenever the controller posts a new engine notice.
struct ReadAloudNoticeView: View {
    let notice: ReadAloudController.EngineNotice?
    @State private var visibleMessage: String?

    var body: some View {
        Group {
            if let visibleMessage {
                Text(visibleMessage)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DS.Space.lg)
                    .padding(.vertical, DS.Space.sm)
                    .background(.regularMaterial, in: Capsule())
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .task(id: notice) {
            guard let notice else { return }
            withAnimation { visibleMessage = notice.message }
            try? await Task.sleep(for: .seconds(4))
            withAnimation { visibleMessage = nil }
        }
    }
}

/// Shown after the user scrolls away during Read Aloud; resumes following the spoken word.
struct ReadAloudBackToReadingButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Back to reading", systemImage: "arrow.down.to.line")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, DS.Space.lg)
                .padding(.vertical, DS.Space.sm)
                .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .dsShadow(.floating)
    }
}

/// "Read Aloud Settings" sheet, opened from the reader's ••• menu (separate from the
/// typography-only "Reading Settings"). Same settings store as the reader.
struct ReadAloudSettingsSheet: View {
    @ObservedObject var store: ReaderReadingSettingsStore
    /// Voices for the open article's language; empty hides the device voice picker.
    let voices: [ReadAloudVoiceOption]
    /// The open article's language; English articles can list the Paradee voices instead.
    let articleLanguage: String?
    @Environment(\.dismiss) private var dismiss

    init(store: ReaderReadingSettingsStore? = nil, voices: [ReadAloudVoiceOption] = [],
         articleLanguage: String? = nil) {
        self.store = store ?? .shared
        self.voices = voices
        self.articleLanguage = articleLanguage
    }

    var body: some View {
        NavigationStack {
            List {
                ReadAloudSettingsSection(store: store, voices: voices, articleLanguage: articleLanguage)
            }
            .dsListStyle()
            .navigationTitle("Read Aloud Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Read Aloud speed, voice and voice switches (the body of `ReadAloudSettingsSheet`).
struct ReadAloudSettingsSection: View {
    @ObservedObject var store: ReaderReadingSettingsStore
    let voices: [ReadAloudVoiceOption]
    /// The open article's language (BCP-47); English articles may use the Paradee voices.
    var articleLanguage: String? = nil
    @State private var showsPaywall = false
    private var access: NaturalVoiceAccess { .shared }

    var body: some View {
        Section {
            Picker("Speed", selection: Binding(
                get: { store.settings.effectiveSpeechRate },
                set: { store.setSpeechRate($0) }
            )) {
                ForEach(ReaderReadingSettings.speechRateOptions, id: \.self) { rate in
                    Text(Self.rateLabel(rate)).tag(rate)
                }
            }
            if usesParadee {
                Picker("Voice", selection: Binding(
                    get: { ParadeeVoice.resolve(store.settings.paradeeVoiceID) },
                    set: { store.setParadeeVoice($0) }
                )) {
                    ForEach(ParadeeVoice.allCases, id: \.self) { voice in
                        Text("\(voice.name) · \(voice.accentLabel)").tag(voice)
                    }
                }
            } else if !voices.isEmpty {
                Picker("Voice", selection: Binding(
                    get: { selectedVoiceID },
                    set: { store.setSpeechVoice(identifier: $0) }
                )) {
                    Text("Automatic").tag(String?.none)
                    ForEach(voices) { voice in
                        Text(Self.voiceLabel(voice)).tag(Optional(voice.id))
                    }
                }
            }
            if ParadeeGate.isOfferedInThisBuild {
                Toggle(isOn: Binding(
                    get: { store.settings.wantsParadeeVoice },
                    set: { store.setParadeeVoiceEnabled($0) }
                )) {
                    Text("English voice (beta)")
                    Text("Free, on-device voice for English articles")
                }
            }
            Toggle(isOn: Binding(
                get: { store.settings.wantsNaturalVoice && access.isEntitled },
                set: { wantsOn in
                    switch NaturalVoiceGate.toggleAction(wantsOn: wantsOn, entitled: access.isEntitled) {
                    case .turnOn: store.setNaturalVoiceEnabled(true)
                    case .turnOff: store.setNaturalVoiceEnabled(false)
                    case .showPaywall: showsPaywall = true
                    }
                }
            )) {
                Text("Multi-language voice")
                Text(naturalVoiceRow.subtitle)
            }
            .sheet(isPresented: $showsPaywall) {
                NaturalVoicePaywallView { store.setNaturalVoiceEnabled(true) }
            }
            if naturalVoiceRow.offersRestore {
                Button("Restore Purchases") { showsPaywall = true }
            }
        } footer: {
            Text(footer)
        }
    }

    private var naturalVoiceRow: NaturalVoiceGate.SettingsRow {
        NaturalVoiceGate.settingsRow(entitled: access.isEntitled, awaitingConfirmation: access.isAwaitingConfirmation)
    }

    /// English article with the English voice on: the picker lists the Paradee voices.
    private var usesParadee: Bool {
        ParadeeGate.routesToParadee(languageCode: articleLanguage, setting: store.settings.paradeeVoiceEnabled,
                                    offered: ParadeeGate.isOfferedInThisBuild)
    }

    private var footer: String {
        let voices = "Automatic picks the best voice installed for the article's language. Download Enhanced or Premium voices in Settings › Accessibility › Spoken Content › Voices."
        let paradee = ParadeeGate.isOfferedInThisBuild
            ? " English voice reads English articles with a voice that runs on this iPhone, no internet needed."
            : ""
        return voices + paradee + " Multi-language voice streams a more human voice from the internet (subscription) and falls back to the device voice when it isn't available."
    }

    /// The saved voice when it is in this language's list; otherwise "Automatic".
    private var selectedVoiceID: String? {
        let saved = store.settings.speechVoiceIdentifier
        return voices.contains { $0.id == saved } ? saved : nil
    }

    static func rateLabel(_ rate: Double) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    private static func voiceLabel(_ voice: ReadAloudVoiceOption) -> String {
        let region = Locale.current.localizedString(forIdentifier: voice.languageCode) ?? voice.languageCode
        let quality = voice.quality.label.map { " · \($0)" } ?? ""
        return "\(voice.name) (\(region))\(quality)"
    }
}
