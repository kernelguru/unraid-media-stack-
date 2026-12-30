import SwiftUI

/// Tab „Server“: früher getrennte Tabs Status und Admin auf einer Seite.
/// Oben Erreichbarkeit (Mount, Dienste, NetBird), darunter mit Admin-Login
/// Script-Läufe (Update, Full-Update, Doctor, Self-Update), Protokoll und Container.
struct ServerView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var confirmDisconnect = false

    @State private var info: AgentInfo?
    @State private var loggedIn = AgentClient.hasCredentials
    @State private var error: String?
    @State private var working = false
    @State private var pendingAction: AgentAction?
    @State private var pendingRestart: AgentContainer?
    @State private var pendingUpdate: AgentContainer?
    @State private var showLog = false
    @State private var notice: String?

    private var jobRunning: Bool { info?.job.running == true }

    var body: some View {
        containerDialogs(actionDialogs(list))
            .confirmationDialog("Server trennen?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Trennen und Schlüssel löschen", role: .destructive) { serverStore.disconnect() }
            } message: {
                Text("Die Server-Adresse und alle gespeicherten API-Keys werden von diesem Gerät entfernt.")
            }
    }

    /// Aufgeteilt, damit der Compiler den Ausdruck in vertretbarer Zeit prüft.
    private var list: some View {
        List {
            Group {
                statusSections
                extrasSection
                adminSections
                connectionSections
            }
            .glassRows()
        }
        .appBackground()
        .navigationTitle("Server")
        .refreshable {
            await serverStore.refresh(includeCatalog: true)
            await reload()
        }
        // status.json schreibt der Server minütlich; die App fragt alle 30 s nach.
        .task {
            while !Task.isCancelled {
                await serverStore.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task(id: loggedIn) {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: jobRunning ? .seconds(3) : .seconds(15))
            }
        }
        .toolbar { serverMenu }
    }

    private func actionDialogs<V: View>(_ content: V) -> some View {
        content
        .confirmationDialog(pendingAction.map { "\($0.title) starten?" } ?? "",
                            isPresented: Binding(get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingAction) { action in
            Button("\(action.title) starten") { start(action) }
        } message: { action in
            Text(action.summary + " Dienste können währenddessen kurz nicht erreichbar sein.")
        }
    }

    private func containerDialogs<V: View>(_ content: V) -> some View {
        content
        .confirmationDialog(pendingRestart.map { "\($0.name) neu starten?" } ?? "",
                            isPresented: Binding(get: { pendingRestart != nil }, set: { if !$0 { pendingRestart = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingRestart) { container in
            Button("Neu starten", role: .destructive) { restart(container) }
        }
        .confirmationDialog(pendingUpdate.map { "\($0.name) aktualisieren?" } ?? "",
                            isPresented: Binding(get: { pendingUpdate != nil }, set: { if !$0 { pendingUpdate = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingUpdate) { container in
            if info?.canUpdateContainers == true {
                Button("Image laden und aktualisieren") { update(container) }
            } else {
                // Älteres Server-Script (API < 3): kein Einzel-Update, aber die Wege dorthin anbieten
                Button("Self-Update starten") { start(.selfUpdate) }
                Button("Full-Update (alle Container)") { start(.fullUpdate) }
            }
        } message: { container in
            if info?.canUpdateContainers != true {
                Text("Einzelne Container aktualisieren braucht mediastack 4.9.0 auf dem Server, installiert ist \(info?.local ?? "eine ältere Version"). Self-Update holt die neue Version, Full-Update lädt die Images aller Container.")
            } else {
                Text(info?.imageUpdate(for: container.name) == true
                 ? "Ein neues Image ist verfügbar. \(container.name) wird damit neu angelegt, die Daten bleiben erhalten."
                 : "Lädt das aktuelle Image. Ist es neuer, wird \(container.name) neu angelegt, die Daten bleiben erhalten.")
            }
        }
        .sheet(isPresented: $showLog) {
            NavigationStack { AgentLogView() }
        }
    }

    // MARK: Menü

    @ToolbarContentBuilder private var serverMenu: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Apps neu laden", systemImage: "arrow.clockwise") {
                    Task { await serverStore.refresh(includeCatalog: true) }
                }
                if loggedIn {
                    Button("Admin abmelden", systemImage: "rectangle.portrait.and.arrow.right") {
                        Task {
                            await serverStore.agent?.logout()
                            loggedIn = false
                        }
                    }
                }
                Divider()
                Button("Server trennen", systemImage: "xmark.circle", role: .destructive) {
                    confirmDisconnect = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    // MARK: Abschnitte

    @ViewBuilder private var statusSections: some View {
        if let error = serverStore.lastError {
            Section {
                Label(error, systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.red)
            }
        }
        MountSection(status: serverStore.status)
        servicesSection
    }

    /// Plex und Such-Statistik, sobald der Server sie anbietet
    @ViewBuilder private var extrasSection: some View {
        let plex = serverStore.app(named: "Plex") != nil
        let prowlarr = serverStore.app(named: "Prowlarr") != nil
        if plex || prowlarr {
            Section {
                if plex {
                    NavigationLink { PlexView() } label: { Label("Plex", systemImage: "play.rectangle.on.rectangle") }
                }
                if prowlarr {
                    NavigationLink { SearchStatsView() } label: {
                        Label(serverStore.app(named: "Such-Wrapper") != nil ? "Such-Statistik" : "Indexer-Statistik",
                              systemImage: "chart.bar.xaxis")
                    }
                }
            }
        }
    }

    @ViewBuilder private var adminSections: some View {
        if let error {
            Section {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }

        if !loggedIn {
            AgentLoginSection { loggedIn = true; error = nil; Task { await reload() } }
        } else {
            if let notice {
                Section { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.green) }
            }
            versionSection
            jobSection
            actionsSection
            if info?.canChooseInfinidysk == true {
                Section {
                    NavigationLink {
                        InfinidyskVersionView()
                    } label: {
                        Label("InfiniDysk-Version", systemImage: "shippingbox")
                    }
                } footer: {
                    Text("Version wählen (latest, nightly, Releases). Sie wird getestet, bei Problemen läuft automatisch wieder die letzte stabile.")
                }
            }
            containersSection
        }
    }

    @ViewBuilder private var connectionSections: some View {
        Section {
            NetBirdRow()
        } footer: {
            Text("Von unterwegs ohne VPN-App: eingebauter NetBird-Client mit Subnetz-Routen ins Heimnetz.")
        }

        if let catalog = serverStore.catalog, let host = serverStore.config?.host {
            Section("Server") {
                LabeledContent("Adresse", value: host)
                if let version = catalog.version { LabeledContent("mediastack", value: version) }
                if let generated = catalog.generated { LabeledContent("Konfiguration vom", value: generated) }
            }
        }
    }

    @ViewBuilder private var servicesSection: some View {
        Section("Dienste") {
            if let apps = serverStore.catalog?.apps, !apps.isEmpty {
                ForEach(apps) { app in
                    Link(destination: app.url) {
                        AppRow(app: app, up: serverStore.status?.isUp(app))
                    }
                    .foregroundStyle(.primary)
                }
            } else {
                Text("Keine Dienste geladen.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var versionSection: some View {
        Section("Version") {
            LabeledContent("Installiert", value: info?.local ?? "–")
            LabeledContent("Verfügbar", value: info?.remote ?? "–")
            if info?.update == true {
                Label("Neue Version verfügbar: Self-Update, danach Update", systemImage: "arrow.up.circle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var jobSection: some View {
        Section("Letzter Lauf") {
            if let job = info?.job, job.action != nil {
                Button { showLog = true } label: {
                    HStack(spacing: 12) {
                        JobBadge(job: job)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.title).foregroundStyle(.primary)
                            Text(jobDetail(job)).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    }
                }
            } else {
                Button("Protokoll anzeigen") { showLog = true }
            }
        }
    }

    @ViewBuilder private var actionsSection: some View {
        Section {
            ForEach(AgentAction.allCases) { action in
                Button { pendingAction = action } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(action.title, systemImage: action.systemImage)
                        Text(action.summary).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .disabled(jobRunning || working)
            }
        } header: {
            Text("Aktionen")
        } footer: {
            if jobRunning { Text("Es läuft gerade ein Lauf. Weitere Aktionen gehen erst danach.") }
        }
    }

    @ViewBuilder private var containersSection: some View {
        Section {
            if let containers = info?.containers {
                ForEach(containers) { container in
                    HStack(spacing: 12) {
                        Circle().fill(container.running ? Color.green : Color.red).frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(container.name)
                            if let status = container.status { Text(status).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        let hasUpdate = info?.imageUpdate(for: container.name) == true
                        if info?.canUpdateContainers == true {
                            Button { pendingUpdate = container } label: {
                                Image(systemName: hasUpdate ? "arrow.down.circle.fill" : "arrow.down.circle")
                                    .foregroundStyle(hasUpdate ? Color.orange : Color.accentColor)
                            }
                            .buttonStyle(.borderless)
                            .disabled(working || jobRunning)
                            .accessibilityLabel(hasUpdate ? "\(container.name) aktualisieren (neues Image)" : "\(container.name) aktualisieren")
                        } else if hasUpdate {
                            Button { pendingUpdate = container } label: {
                                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange)
                            }
                            .buttonStyle(.borderless)
                            .disabled(working || jobRunning)
                            .accessibilityLabel("Neues Image verfügbar für \(container.name)")
                        }
                        Button { pendingRestart = container } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(working)
                        .accessibilityLabel("\(container.name) neu starten")
                    }
                }
            } else if info != nil {
                Text("Die Container-Liste braucht mediastack 4.8.0 oder neuer. Bitte Self-Update und Update ausführen.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Container")
        } footer: {
            if info?.images?.items.contains(where: { $0.update == true }) == true {
                Text(info?.canUpdateContainers == true
                     ? "Orange markierte Container haben ein neues Image. Der Pfeil lädt es für diesen Container, Full-Update für alle."
                     : "Orange markierte Container haben ein neues Image. Full-Update lädt es.")
            }
        }
    }

    // MARK: Aktionen

    private func reload() async {
        guard loggedIn, let agent = serverStore.agent else { return }
        do {
            info = try await agent.info()      // erneuert eine abgelaufene Sitzung
            error = nil
        } catch AgentError.notLoggedIn {
            loggedIn = false
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func start(_ action: AgentAction) {
        guard let agent = serverStore.agent else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await agent.run(action)
                notice = nil
                showLog = true
                await reload()
            } catch AgentError.notLoggedIn {
                loggedIn = false
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func update(_ container: AgentContainer) {
        guard let agent = serverStore.agent else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await agent.updateContainer(container.name)
                notice = nil
                showLog = true
                await reload()
            } catch AgentError.notLoggedIn {
                loggedIn = false
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func restart(_ container: AgentContainer) {
        guard let agent = serverStore.agent else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await agent.restart(container: container.name)
                notice = container.name == "mediastack-backdrops"
                    ? "Backdrops-Lauf angestoßen."
                    : "\(container.name) wird neu gestartet."
                error = nil
                try? await Task.sleep(for: .seconds(3))
                await reload()
            } catch AgentError.notLoggedIn {
                loggedIn = false
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func jobDetail(_ job: AgentJob) -> String {
        let when = job.startedDate.map { $0.formatted(.relative(presentation: .named)) } ?? ""
        if job.running { return "läuft seit \(when)" }
        switch job.rc {
        case 0: return "erfolgreich, gestartet \(when)"
        case -1: return "abgebrochen, gestartet \(when)"
        case let rc?: return "Fehler (Exit \(rc)), gestartet \(when)"
        case nil: return "gestartet \(when)"
        }
    }
}

struct JobBadge: View {
    let job: AgentJob

    var body: some View {
        if job.running {
            ProgressView()
        } else if job.succeeded == true {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else if job.succeeded == false {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        } else {
            Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        }
    }
}

/// Anmeldung mit dem Admin-Login der Apps (ADMIN_USER / ADMIN_PASS).
private struct AgentLoginSection: View {
    @Environment(ServerStore.self) private var serverStore
    var onSuccess: () -> Void

    @State private var user = AgentClient.savedUser ?? "admin"
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Section {
            TextField("Benutzer", text: $user)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Passwort", text: $password)
                .textContentType(.password)
                .onSubmit(submit)
            Button(action: submit) {
                if busy { ProgressView() } else { Text("Anmelden") }
            }
            .disabled(busy || user.isEmpty || password.isEmpty)
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Admin-Login")
        } footer: {
            Text("Derselbe Login wie für Radarr, Sonarr und Jellyfin. Er wird nur in der Keychain dieses Geräts gespeichert.")
        }
    }

    private func submit() {
        guard let agent = serverStore.agent, !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await agent.login(user: user.trimmingCharacters(in: .whitespaces), password: password)
                password = ""
                onSuccess()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
