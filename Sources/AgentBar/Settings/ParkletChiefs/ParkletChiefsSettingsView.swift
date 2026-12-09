import SwiftUI

/// "Parklet → Chiefs" tab: which Parklet tag (any tag, e.g. `project/parklet` or `ideas`) sends a note to which agent session.
/// The dashboard owns the list and does the delivering; this screen only edits and tests the mapping.
struct ParkletChiefsSettingsView: View {
    static let parkletHint = "Open Parklet for Mac → Settings → turn on AI Access and 'Send events to Agent Bar'."

    @StateObject private var model: ParkletChiefsModel

    init(settings: AgentBarSettings) {
        _model = StateObject(wrappedValue: ParkletChiefsModel(
            source: DashboardStatusSource(endpoint: DashboardEndpoint(baseURL: settings.dashboardBaseURL))))
    }

    var body: some View {
        Form {
            switch model.phase {
            case .loading:
                Section { ProgressView().controlSize(.small) }
            case .unreachable:
                Section {
                    Label("Dashboard not running", systemImage: "bolt.horizontal.circle").fontWeight(.semibold)
                    Text("Agent Bar can't reach the dashboard, which keeps this list and delivers the notes. Start it, then try again.")
                        .foregroundStyle(.secondary)
                    Button("Try again") { Task { await model.reload() } }
                }
            case .failed(let text):
                Section {
                    Text(text).foregroundStyle(.red)
                    Button("Try again") { Task { await model.reload() } }
                }
            case .loaded:
                statusSection
                mappingsSection
                suggestionsSection
                recentSection
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Button { Task { await model.reload() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
        .task { await model.reload() }
    }

    // MARK: - Sections

    private var statusSection: some View {
        Section {
            if model.parkletReady {
                Label("Parklet is connected. Notes tagged below go to that session.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label(model.parkletProblem ?? "Parklet isn't connected.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(Self.parkletHint).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var mappingsSection: some View {
        Section {
            if model.rows.isEmpty {
                Text("No mappings yet. Add one, or pick a suggestion below.").foregroundStyle(.secondary)
            }
            ForEach($model.rows) { $row in
                mappingRow($row)
            }
            HStack {
                Button { model.addMapping() } label: { Label("Add mapping", systemImage: "plus") }
                Spacer()
                saveStatusText
                if model.isDirty {
                    Button("Revert") { model.revert() }.disabled(model.saveStatus == .saving)
                }
                Button("Save") { Task { await model.save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
            }
        } header: {
            Text("Tag → session")
        } footer: {
            Text("Any Parklet tag works, e.g. project/parklet or ideas. A Parklet note with the tag is saved as a file in the session's project and the session gets a one-line message with its path, only when it is idle and never 00:00–07:00. The session is found by name, so a restarted one with the same name still gets notes; while none runs, notes wait.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var saveStatusText: some View {
        switch model.saveStatus {
        case .idle: EmptyView()
        case .saving: ProgressView().controlSize(.small)
        case .saved: Text("Saved").foregroundStyle(.secondary)
        case .failed(let text): Text(text).foregroundStyle(.red).lineLimit(2)
        }
    }

    private func mappingRow(_ row: Binding<ParkletChiefsModel.Row>) -> some View {
        let current = row.wrappedValue
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("project/parklet or ideas", text: row.mapping.tag).frame(minWidth: 120)
                    .help("Any Parklet tag, e.g. project/parklet or ideas")
                Picker("", selection: Binding(
                    get: { current.mapping.target?.key ?? "" },
                    set: { key in model.setTarget(targetOptions(for: current).first { $0.key == key }, for: current.id) })) {
                    if current.mapping.target == nil { Text("Pick a session").tag("") }
                    ForEach(targetOptions(for: current), id: \.key) { target in
                        Text(target == current.mapping.target && !model.targetOptions.contains(target)
                             ? "\(target.label) (not running)" : target.label).tag(target.key)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                Toggle("On", isOn: row.mapping.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                Button("Test") { Task { await model.test(tag: current.mapping.tag) } }
                    .disabled(!model.canTest(current))
                    .help(model.saved.contains(current.mapping) ? "Send a harmless test message to this session now" : "Save first")
                Button(role: .destructive) { model.delete(current.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
            }
            if model.targetRunning(current) == false {
                Text("Target not running — notes wait and are sent when a session with this name starts.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error = model.validationError(for: current) {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            testResultText(model.testResults[current.mapping.tag])
        }
    }

    /// The live options, plus the row's own target when it isn't running (so the picker can show it).
    private func targetOptions(for row: ParkletChiefsModel.Row) -> [ParkletChiefMapping.Target] {
        let options = model.targetOptions
        guard let own = row.mapping.target, !options.contains(own) else { return options }
        return [own] + options
    }

    @ViewBuilder
    private func testResultText(_ status: ParkletChiefsModel.TestStatus?) -> some View {
        switch status {
        case nil: EmptyView()
        case .running: Text("Sending test…").font(.caption).foregroundStyle(.secondary)
        case .passed: Text("Test message sent.").font(.caption).foregroundStyle(.green)
        case .failed(let text): Text("Test failed: \(text)").font(.caption).foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var suggestionsSection: some View {
        let suggestions = model.suggestions
        if !suggestions.isEmpty {
            Section("Suggestions") {
                ForEach(suggestions, id: \.tag) { suggestion in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(suggestion.tag).fontWeight(.semibold)
                            Text("→ \(suggestion.target?.label ?? "?")").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Add") { model.add(suggestion: suggestion) }
                    }
                }
            }
        }
    }

    private var recentSection: some View {
        Section("Recent deliveries") {
            if model.recent.isEmpty {
                Text("Nothing delivered yet.").foregroundStyle(.secondary)
            }
            ForEach(Array(model.recent.enumerated()), id: \.offset) { _, delivery in
                deliveryRow(delivery)
            }
            if !model.skippedRecent.isEmpty {
                DisclosureGroup("Skipped (\(model.skippedRecent.count))") {
                    ForEach(Array(model.skippedRecent.enumerated()), id: \.offset) { _, delivery in
                        deliveryRow(delivery)
                    }
                }
                .help("Notes whose tag has no mapping. Map the tag and they are sent (last 3 days), or press Send.")
            }
        }
    }

    private func deliveryRow(_ delivery: ParkletChiefDelivery) -> some View {
        let stateColor: Color = Self.color(for: delivery.state)
        let muted: Bool = delivery.state == .skipped || delivery.state == .unknown
        let errorColor: Color = muted ? Color.secondary : Color.red
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(delivery.state.rawValue.capitalized)
                    .foregroundStyle(stateColor)
                Text("\(delivery.tag) → \(delivery.chief)")
                Spacer()
                Text(delivery.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                if delivery.state == .skipped {
                    Button("Send") { Task { await model.resend(delivery) } }
                        .disabled(!model.canResend(delivery))
                        .help("Send this note now, if its tag is mapped to a session")
                }
            }
            Text("Item \(delivery.itemId)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let error = delivery.error {
                Text(error).font(.caption)
                    .foregroundStyle(errorColor)
                    .lineLimit(2)
            }
            resendResultText(model.resendResults[delivery.resendKey])
        }
    }

    @ViewBuilder
    private func resendResultText(_ status: ParkletChiefsModel.ResendStatus?) -> some View {
        switch status {
        case nil: EmptyView()
        case .running: Text("Sending…").font(.caption).foregroundStyle(.secondary)
        case .done(let text): Text(text).font(.caption).foregroundStyle(.green)
        case .failed(let text): Text("Not sent: \(text)").font(.caption).foregroundStyle(.red)
        }
    }

    private static func color(for state: ParkletChiefDelivery.State) -> Color {
        switch state {
        case .delivered: .green
        case .queued: .orange
        case .failed: .red
        case .skipped, .unknown: .secondary
        }
    }
}
