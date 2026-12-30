import SwiftUI
import UIKit

/// Einstieg „Plex“ (Tab Server): Anmeldung per Code, dann Läuft gerade, Watchlist,
/// Zuletzt hinzugefügt, Verlauf, Bibliotheks-Scan und Server-Info.
struct PlexView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var loggedIn = PlexAccount.isLoggedIn
    @State private var showLogin = false
    @State private var confirmLogout = false

    var body: some View {
        List {
            Group {
                if serverStore.app(named: "Plex") == nil {
                    Section {
                        Label("Plex ist auf dem Server nicht aktiviert.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } footer: {
                        Text("Im Dashboard unter Einstellungen → Mediaserver „Plex“ einschalten, danach hier Apps neu laden.")
                    }
                }
                if !loggedIn {
                    Section {
                        Button {
                            showLogin = true
                        } label: {
                            Label("Bei Plex anmelden", systemImage: "person.crop.circle.badge.plus")
                        }
                    } footer: {
                        Text("Anmeldung mit einem Code auf plex.tv/link. Das Passwort bleibt bei Plex, die App bekommt nur ein Token, das in der Keychain dieses Geräts liegt.")
                    }
                } else {
                    Section {
                        NavigationLink { PlexNowPlayingView() } label: { Label("Läuft gerade", systemImage: "play.tv") }
                        NavigationLink { PlexWatchlistView() } label: { Label("Watchlist", systemImage: "bookmark") }
                        NavigationLink { PlexRecentView() } label: { Label("Zuletzt hinzugefügt", systemImage: "sparkles.tv") }
                        NavigationLink { PlexHistoryView() } label: { Label("Verlauf", systemImage: "clock.arrow.circlepath") }
                        NavigationLink { PlexScanView() } label: { Label("Bibliotheken scannen", systemImage: "arrow.triangle.2.circlepath") }
                        NavigationLink { PlexInfoView() } label: { Label("Server-Info", systemImage: "info.circle") }
                    }
                    Section {
                        LabeledContent("Konto", value: PlexAccount.userName ?? "angemeldet")
                        Button("Bei Plex abmelden", role: .destructive) { confirmLogout = true }
                    } footer: {
                        Text("Abmelden löscht das Token auf diesem Gerät. Unter plex.tv → Autorisierte Geräte lässt es sich zusätzlich widerrufen („Mediastack-App“).")
                    }
                }
            }
            .glassRows()
        }
        .appBackground()
        .navigationTitle("Plex")
        .sheet(isPresented: $showLogin) {
            NavigationStack {
                PlexLoginView { loggedIn = true; showLogin = false }
            }
        }
        .confirmationDialog("Bei Plex abmelden?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Abmelden", role: .destructive) {
                PlexAccount.logout()
                loggedIn = false
            }
        }
    }
}

// MARK: - Anmeldung

struct PlexLoginView: View {
    var onDone: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var pin: PlexPin?
    @State private var error: String?
    @State private var requested: Date?
    @State private var attempt = 0

    var body: some View {
        List {
            Group {
                if let error {
                    Section { ErrorBanner(message: error) }
                }
                Section {
                    VStack(spacing: 14) {
                        if let pin {
                            Text(pin.code)
                                .font(.system(size: 52, weight: .bold, design: .monospaced))
                                .kerning(6)
                                .textSelection(.enabled)
                            HStack {
                                Button {
                                    UIPasteboard.general.string = pin.code
                                } label: {
                                    Label("Kopieren", systemImage: "doc.on.doc")
                                }
                                .buttonStyle(.bordered)
                                Button {
                                    UIPasteboard.general.string = pin.code
                                    openURL(PlexAuth.linkURL)
                                } label: {
                                    Label("plex.tv/link öffnen", systemImage: "safari")
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Warte auf Bestätigung…").font(.footnote).foregroundStyle(.secondary)
                            }
                        } else if error == nil {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } footer: {
                    Text("Auf plex.tv/link (auch an einem anderen Gerät) mit deinem Plex-Konto anmelden und den Code eingeben. Die App merkt es von selbst.")
                }
                if error != nil {
                    Section {
                        Button("Neuen Code anfordern") { attempt += 1 }
                    }
                }
            }
            .glassRows()
        }
        .appBackground()
        .navigationTitle("Plex-Anmeldung")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
        }
        .task(id: attempt) { await run() }
    }

    private func run() async {
        error = nil
        pin = nil
        do {
            let p = try await PlexAuth.requestPin()
            pin = p
            let deadline = Date.now.addingTimeInterval(TimeInterval(p.expiresIn ?? 900))
            while !Task.isCancelled && Date.now < deadline {
                try await Task.sleep(for: .seconds(2))
                if let token = try await PlexAuth.checkPin(p) {
                    let name = await PlexAuth.userName(token: token)
                    PlexAccount.store(token: token, user: name)
                    onDone()
                    return
                }
            }
            if !Task.isCancelled { throw PlexError.expired }
        } catch is CancellationError {
        } catch {
            pin = nil
            self.error = plexMessage(error)
        }
    }
}

func plexMessage(_ error: Error) -> String {
    if let text = AppNetwork.proxyErrorText(error) { return text }
    if let e = error as? URLError {
        switch e.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .timedOut, .networkConnectionLost:
            return "Nicht erreichbar (im LAN oder VPN?)"
        default: break
        }
    }
    return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}

// MARK: - Gemeinsame Zeile

struct PlexItemRow: View {
    var item: PlexItem
    var imageURL: URL?
    var lines: [String] = []

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NetImage(url: imageURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: item.symbol)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.tertiarySystemFill))
            }
            .frame(width: 44, height: item.isTrack ? 44 : 66)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.mainTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let sub = item.subtitle, !sub.isEmpty {
                    Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                ForEach(lines, id: \.self) { line in
                    Text(line).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Lädt eine Liste vom Plex-Server; gemeinsamer Rahmen für Verlauf und Zuletzt hinzugefügt.
private struct PlexListScreen<Row: View>: View {
    var title: String
    var empty: String
    var load: (PlexServerClient) async throws -> [PlexItem]
    @ViewBuilder var row: (PlexItem, PlexServerClient) -> Row

    @Environment(ServerStore.self) private var serverStore
    @State private var items: [PlexItem] = []
    @State private var client: PlexServerClient?
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        List {
            if let error {
                ErrorBanner(message: error).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if let client {
                ForEach(items) { row($0, client) }.glassRows()
            }
        }
        .overlay {
            if !loaded { ProgressView() }
            else if items.isEmpty && error == nil { ContentUnavailableView(empty, systemImage: "tray") }
        }
        .appBackground()
        .navigationTitle(title)
        .refreshable { await reload() }
        .task { await reload() }
    }

    private func reload() async {
        do {
            let c = try PlexServerClient(store: serverStore)
            client = c
            items = try await load(c)
            error = nil
        } catch {
            self.error = plexMessage(error)
        }
        loaded = true
    }
}

struct PlexRecentView: View {
    var body: some View {
        PlexListScreen(title: "Zuletzt hinzugefügt", empty: "Noch nichts hinzugefügt", load: { try await $0.recentlyAdded() }) { item, client in
            PlexItemRow(item: item, imageURL: client.imageURL(item.posterPath),
                        lines: [item.librarySectionTitle,
                                item.addedAt.map { "hinzugefügt " + Date(timeIntervalSince1970: TimeInterval($0)).formatted(.relative(presentation: .named)) }]
                            .compactMap { $0 })
        }
    }
}

struct PlexHistoryView: View {
    @State private var names: [Int: String] = [:]

    var body: some View {
        PlexListScreen(title: "Verlauf", empty: "Noch nichts geschaut", load: { client in
            let items = try await client.history()
            let accounts = (try? await client.accounts()) ?? [:]
            await MainActor.run { names = accounts }
            return items
        }) { item, client in
            PlexItemRow(item: item, imageURL: client.imageURL(item.posterPath),
                        lines: [[item.accountID.flatMap { names[$0] },
                                 item.viewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)).formatted(date: .abbreviated, time: .shortened) }]
                            .compactMap { $0 }.joined(separator: " · ")])
        }
    }
}

// MARK: - Läuft gerade (ausführlich)

struct PlexNowPlayingView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var items: [PlexItem] = []
    @State private var client: PlexServerClient?
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        List {
            if let error {
                ErrorBanner(message: error).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if let client {
                ForEach(items) { item in
                    let pb = item.playback
                    VStack(alignment: .leading, spacing: 8) {
                        PlexItemRow(item: item, imageURL: client.imageURL(item.posterPath),
                                    lines: [[item.User?.title, item.Player?.title, item.Player?.product].compactMap { $0 }.joined(separator: " · ")])
                        if let p = item.progress {
                            ProgressView(value: p).tint(item.Player?.state == "paused" ? Color.gray : Color.orange)
                        }
                        HStack(spacing: 8) {
                            Text(pb.method.label).font(.caption.weight(.semibold)).foregroundStyle(pb.method.tint)
                            if item.Player?.state == "paused" { Label("pausiert", systemImage: "pause.fill").font(.caption) }
                            if let loc = item.Session?.location {
                                Text(loc == "lan" ? "Heimnetz" : "Internet").font(.caption).foregroundStyle(.secondary)
                            }
                            if let ts = item.TranscodeSession, ts.throttled == true {
                                Text("gedrosselt").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let d = pb.detail { Text(d).font(.caption).foregroundStyle(.secondary) }
                    }
                    .padding(.vertical, 2)
                }
                .glassRows()
            }
        }
        .overlay {
            if !loaded { ProgressView() }
            else if items.isEmpty && error == nil {
                ContentUnavailableView("Gerade läuft nichts", systemImage: "moon.zzz")
            }
        }
        .appBackground()
        .navigationTitle("Läuft gerade")
        .refreshable { await reload() }
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func reload() async {
        do {
            let c = try PlexServerClient(store: serverStore)
            client = c
            items = try await c.sessions()
            error = nil
        } catch {
            self.error = plexMessage(error)
        }
        loaded = true
    }
}

// MARK: - Bibliotheks-Scan

struct PlexScanView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var sections: [PlexSection] = []
    @State private var activities: [PlexActivity] = []
    @State private var error: String?
    @State private var notice: String?
    @State private var loaded = false

    private var scanning: Bool {
        sections.contains { $0.refreshing == true } || activities.contains { ($0.type ?? "").hasPrefix("library") }
    }

    var body: some View {
        List {
            Group {
                if let error { Section { ErrorBanner(message: error) } }
                if let notice { Section { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.green) } }
                ForEach(activities.filter { ($0.type ?? "").hasPrefix("library") }) { a in
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(a.title ?? "Scan").font(.subheadline.weight(.semibold))
                            if let s = a.subtitle { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            ProgressView(value: Double(a.progress ?? 0), total: 100)
                        }
                    }
                }
                Section {
                    Button {
                        Task { await scan(nil) }
                    } label: {
                        Label("Alle Bibliotheken scannen", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                Section("Bibliotheken") {
                    ForEach(sections) { s in
                        HStack {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.title)
                                    Text(sectionDetail(s)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            } icon: {
                                Image(systemName: s.symbol)
                            }
                            Spacer()
                            if s.refreshing == true {
                                ProgressView()
                            } else {
                                Button("Scannen") { Task { await scan(s) } }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
            .glassRows()
        }
        .overlay { if !loaded { ProgressView() } }
        .appBackground()
        .navigationTitle("Plex-Scan")
        .refreshable { await reload() }
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: scanning ? .seconds(2) : .seconds(10))
            }
        }
    }

    private func sectionDetail(_ s: PlexSection) -> String {
        let paths = (s.Location ?? []).compactMap(\.path).joined(separator: ", ")
        let when = s.scannedAt.map { "gescannt " + Date(timeIntervalSince1970: TimeInterval($0)).formatted(.relative(presentation: .named)) }
        return [paths.isEmpty ? nil : paths, when].compactMap { $0 }.joined(separator: " · ")
    }

    private func scan(_ section: PlexSection?) async {
        do {
            try await PlexServerClient(store: serverStore).scan(section)
            notice = section.map { "Scan von „\($0.title)“ gestartet" } ?? "Scan aller Bibliotheken gestartet"
            error = nil
            try? await Task.sleep(for: .seconds(1))
            await reload()
        } catch {
            self.error = plexMessage(error)
        }
    }

    private func reload() async {
        do {
            let c = try PlexServerClient(store: serverStore)
            async let s = c.sections()
            async let a = c.activities()
            sections = try await s
            activities = (try? await a) ?? []
            error = nil
        } catch {
            self.error = plexMessage(error)
        }
        loaded = true
    }
}

// MARK: - Server-Info

struct PlexInfoView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var info: PlexServerInfo?
    @State private var sections: [PlexSection] = []
    @State private var error: String?

    var body: some View {
        List {
            Group {
                if let error { Section { ErrorBanner(message: error) } }
                if let info {
                    Section("Server") {
                        row("Name", info.friendlyName)
                        row("Version", info.version)
                        row("System", [info.platform, info.platformVersion].compactMap { $0 }.joined(separator: " "))
                        row("Plex-Konto", info.myPlexUsername)
                        row("Fernzugriff", remote(info.myPlexMappingState))
                        row("Anmeldung", info.myPlexSigninState == "ok" ? "verbunden" : info.myPlexSigninState)
                        row("Transcodes gerade", info.transcoderActiveVideoSessions.map(String.init))
                    }
                    Section("Bibliotheken") {
                        ForEach(sections) { s in
                            Label(s.title, systemImage: s.symbol)
                        }
                    }
                }
                if let app = serverStore.app(named: "Plex") {
                    Section {
                        Link(destination: app.url) { Label("Plex Web öffnen", systemImage: "safari") }
                    }
                }
            }
            .glassRows()
        }
        .overlay { if info == nil && error == nil { ProgressView() } }
        .appBackground()
        .navigationTitle("Server-Info")
        .refreshable { await reload() }
        .task { await reload() }
    }

    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty { LabeledContent(title, value: value) }
    }

    private func remote(_ state: String?) -> String? {
        switch state {
        case "mapped": return "erreichbar"
        case "unknown", nil: return nil
        case "failed": return "nicht erreichbar"
        default: return state
        }
    }

    private func reload() async {
        do {
            let c = try PlexServerClient(store: serverStore)
            info = try await c.info()
            sections = (try? await c.sections()) ?? []
            error = nil
        } catch {
            self.error = plexMessage(error)
        }
    }
}
