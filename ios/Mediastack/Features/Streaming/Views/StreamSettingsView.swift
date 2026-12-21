import SwiftUI

/// Einstellungen für infinidysk, rclone und den Live-Verlauf (aus InfiniStream).
/// Standard: alles automatisch aus apps.json des Dashboards.
struct StreamSettingsView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft = StreamConfig()
    @State private var secrets = StreamSecrets()
    @State private var loaded = false
    @State private var testing = false
    @State private var results: [TestResult] = []
    @State private var saved = false
    @State private var confirmClear = false

    private var hasChanges: Bool {
        draft != store.settings || secrets != store.settingsSecrets
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Toggle("Automatisch aus mediastack", isOn: $draft.autoConfigure)
                    } footer: {
                        Text(draft.autoConfigure
                             ? "Adressen und Schlüssel von InfiniDysk und rclone kommen aus apps.json des Dashboards und bleiben so immer aktuell."
                             : "Eigene Adressen und Schlüssel, z. B. für einen anderen Server.")
                    }

                    Section("Aktualisierung") {
                        if !draft.autoConfigure {
                            TextField("Name", text: $draft.serverName)
                        }
                        Stepper(value: $draft.refreshInterval, in: 2...120, step: 1) {
                            LabeledContent("Aktualisierung", value: "alle \(Int(draft.refreshInterval)) s")
                        }
                        Toggle("Selbstsignierte Zertifikate erlauben", isOn: $draft.allowInsecureTLS)
                    }

                    if draft.autoConfigure {
                        autoSection
                    } else {
                        infiniSection
                        rcloneSection
                    }

                    Section {
                        Button {
                            Task { await runTest() }
                        } label: {
                            HStack {
                                Label("Verbindung testen", systemImage: "antenna.radiowaves.left.and.right")
                                Spacer()
                                if testing { ProgressView() }
                            }
                        }
                        .disabled(testing)
                        ForEach(results) { r in
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.service).font(.subheadline.weight(.semibold))
                                    Text(r.message).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(r.ok ? Color.green : Color.red)
                            }
                        }
                    }

                    Section {
                        Button("Lokalen Verlauf löschen", role: .destructive) { confirmClear = true }
                        LabeledContent("Gespeicherte Messungen", value: Fmt.number(store.samples.count))
                    } header: {
                        Text("Daten")
                    } footer: {
                        Text("Der Live-Verlauf wird nur aufgezeichnet, solange die App geöffnet ist, und bleibt auf diesem Gerät.")
                    }

                    Section("Info") {
                        LabeledContent("App-Version", value: "\(AppInfo.version) (\(AppInfo.build))")
                        Link(destination: URL(string: "https://www.infinidysk.com/")!) {
                            Label("InfiniDysk-Dokumentation", systemImage: "book")
                        }
                        Link(destination: URL(string: "https://rclone.org/rc/")!) {
                            Label("rclone Remote Control", systemImage: "book")
                        }
                    }
                }
                .glassRows()
            }
            .scrollContentBackground(.hidden)
            .background { AppBackground() }
            .navigationTitle("Streaming-Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { save() }
                        .fontWeight(.semibold)
                        .disabled(!hasChanges && !store.needsSetup)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
            .sensoryFeedback(.success, trigger: saved)
            .confirmationDialog("Lokalen Verlauf löschen?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { store.clearHistory() }
            }
            .onAppear {
                if !loaded {
                    load()
                    loaded = true
                }
            }
        }
    }

    // MARK: Automatik

    @ViewBuilder
    private var autoSection: some View {
        let apps = store.serverApps
        Section {
            if let i = apps?.infini {
                LabeledContent("Adresse", value: i.url)
                LabeledContent("Version", value: i.major == 2 ? "2.x" : "1.x")
                LabeledContent("Schlüssel", value: i.major == 2
                               ? (i.adminKey.isEmpty ? "kein Admin-API-Key" : "Admin-API-Key")
                               : (i.sabKey.isEmpty ? "kein SABnzbd-Key" : "SABnzbd-API-Key"))
                if i.major != 2 {
                    TextField("Benutzer (Weboberfläche, optional)", text: $draft.infiniUser)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("Passwort (Weboberfläche, optional)", text: $secrets.infiniPassword)
                        .textContentType(.password)
                }
            } else {
                Text("InfiniDysk steht nicht in apps.json.").foregroundStyle(.secondary)
            }
        } header: {
            Label("InfiniDysk", systemImage: "externaldrive.connected.to.line.below")
        } footer: {
            if apps?.infini?.major != 2 {
                Text("Bei InfiniDysk 1.x zeigt die App Live-Verbindungszahlen nur mit Benutzer und Passwort der InfiniDysk-Weboberfläche.")
            } else if apps?.infini?.adminKey.isEmpty == true {
                Text("Für alle Werte mediastack auf 4.10.0 oder neuer aktualisieren, dann steht der Admin-API-Key in apps.json.")
            }
        }

        Section {
            if let r = apps?.rclone {
                LabeledContent("Adresse", value: r.url)
                LabeledContent("Benutzer", value: r.user)
            } else {
                Text("rclone ist auf dem Server aus, daher auch hier.").foregroundStyle(.secondary)
            }
        } header: {
            Label("rclone", systemImage: "arrow.up.arrow.down.circle")
        } footer: {
            if apps?.rclone == nil {
                Text("Die App zeigt rclone nur, wenn es auf dem Server mit Remote Control läuft (RCLONE_RC=true, nicht beim eingebauten Mount von InfiniDysk 2.x).")
            }
        }
    }

    private var infiniSection: some View {
        Section {
            Toggle("InfiniDysk überwachen", isOn: $draft.infiniEnabled)
            if draft.infiniEnabled {
                urlField("http://server:3000", text: $draft.infiniURL)
                Picker("Version", selection: $draft.infiniVersion) {
                    ForEach(InfiniVersion.allCases) { v in
                        if v == .auto, let found = store.detectedInfiniVersion, draft.infiniVersion == .auto {
                            Text("Automatisch (\(found.label) erkannt)").tag(v)
                        } else {
                            Text(v.label).tag(v)
                        }
                    }
                }
                if draft.infiniVersion == .v1 || (draft.infiniVersion == .auto && store.detectedInfiniVersion == .v1) {
                    SecureField("SABnzbd-API-Key", text: $secrets.infiniAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Benutzer (Weboberfläche)", text: $draft.infiniUser)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("Passwort (Weboberfläche)", text: $secrets.infiniPassword)
                        .textContentType(.password)
                } else {
                    Picker("Anmeldung", selection: $draft.infiniAuth) {
                        ForEach(InfiniAuth.allCases) { Text($0.label).tag($0) }
                    }
                    infiniAuthFields
                }
            }
        } header: {
            Label("InfiniDysk", systemImage: "externaldrive.connected.to.line.below")
        } footer: {
            Text("Adresse der InfiniDysk-Weboberfläche (Standard-Port 3000).\n\n**1.x:** API-Key aus InfiniDysk → Einstellungen → SABnzbd → API Key und/oder Benutzer & Passwort der Weboberfläche. Für Live-Verbindungszahlen wird die Anmeldung benötigt.\n**2.x:** API-Key unter Einstellungen → Admin API oder Benutzer & Passwort.")
        }
    }

    @ViewBuilder
    private var infiniAuthFields: some View {
        Group {
                switch draft.infiniAuth {
                case .apiKey:
                    SecureField("API-Key", text: $secrets.infiniAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                case .login:
                    TextField("Benutzer", text: $draft.infiniUser)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("Passwort", text: $secrets.infiniPassword)
                        .textContentType(.password)
                case .none:
                    EmptyView()
                }
        }
    }

    private var rcloneSection: some View {
        Section {
            Toggle("rclone überwachen", isOn: $draft.rcloneEnabled)
            if draft.rcloneEnabled {
                urlField("http://server:5572", text: $draft.rcloneURL)
                TextField("Benutzer (--rc-user)", text: $draft.rcloneUser)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Passwort (--rc-pass)", text: $secrets.rclonePassword)
            }
        } header: {
            Label("rclone", systemImage: "arrow.up.arrow.down.circle")
        } footer: {
            Text("rclone muss mit Remote Control laufen, z. B. „rclone mount … --rc --rc-addr=:5572 --rc-user=admin --rc-pass=geheim“. Ohne Benutzer/Passwort sind nur einige Abfragen erlaubt (oder --rc-no-auth).")
        }
    }

    private func urlField(_ prompt: String, text: Binding<String>) -> some View {
        TextField("URL", text: text, prompt: Text(prompt))
            .keyboardType(.URL)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private func load() {
        draft = store.settings
        secrets = store.settingsSecrets
        results = []
    }

    private func save() {
        draft.serverName = draft.serverName.trimmed.isEmpty ? "Medienserver" : draft.serverName.trimmed
        draft.infiniURL = draft.infiniURL.trimmed
        draft.rcloneURL = draft.rcloneURL.trimmed
        secrets.infiniAPIKey = secrets.infiniAPIKey.trimmed
        store.apply(config: draft, secrets: secrets)
        saved.toggle()
    }

    private func runTest() async {
        testing = true
        defer { testing = false }
        let (config, effectiveSecrets) = store.effective(draft, secrets)
        results = await store.test(config: config, secrets: effectiveSecrets)
    }
}
