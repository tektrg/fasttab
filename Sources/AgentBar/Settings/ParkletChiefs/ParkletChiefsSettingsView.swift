import SwiftUI

/// "Parklet → Chiefs" tab: which Parklet tag (`project/<name>`) sends a note to which chief's inbox.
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
                Label("Parklet is connected. Notes tagged below go to that chief's inbox.", systemImage: "checkmark.circle.fill")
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
            Text("Tag → chief")
        } footer: {
            Text("A Parklet note with the tag is sent to that chief's inbox. The chief is woken only when idle, and never 00:00–07:00.")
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
                TextField("project/name", text: row.mapping.tag).frame(minWidth: 120)
                Picker("", selection: Binding(
                    get: { current.mapping.chief },
                    set: { model.setChief($0, for: current.id) })) {
                    if current.mapping.chief.isEmpty { Text("Pick a chief").tag("") }
                    ForEach(model.chiefs) { Text($0.name).tag($0.name) }
                    if !current.mapping.chief.isEmpty, !model.chiefs.contains(where: { $0.name == current.mapping.chief }) {
                        Text("\(current.mapping.chief) (not in roster)").tag(current.mapping.chief)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 150)
                Toggle("On", isOn: row.mapping.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                Button("Test") { Task { await model.test(tag: current.mapping.tag) } }
                    .disabled(!model.canTest(current))
                    .help(model.saved.contains(current.mapping) ? "Send a harmless test message to this chief's inbox" : "Save first")
                Button(role: .destructive) { model.delete(current.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
            }
            if let error = model.validationError(for: current) {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            testResultText(model.testResults[current.mapping.tag])
        }
    }

    @ViewBuilder
    private func testResultText(_ status: ParkletChiefsModel.TestStatus?) -> some View {
        switch status {
        case nil: EmptyView()
        case .running: Text("Sending test…").font(.caption).foregroundStyle(.secondary)
        case .passed: Text("Test message delivered to the chief's inbox.").font(.caption).foregroundStyle(.green)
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
                            Text("→ \(suggestion.chief)").font(.caption).foregroundStyle(.secondary)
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
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(delivery.state.rawValue.capitalized)
                            .foregroundStyle(delivery.state == .failed ? .red : delivery.state == .queued ? .orange : .green)
                        Text("\(delivery.tag) → \(delivery.chief)")
                        if delivery.woke { Text("woke chief").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Text(delivery.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Item \(delivery.itemId)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let error = delivery.error {
                        Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                    }
                }
            }
        }
    }
}
