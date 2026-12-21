import SwiftUI

/// Einstellungen, Zustand und Diagnose für NetBird.
struct NetBirdSettingsView: View {
    @State private var nb = NetBirdManager.shared
    @Environment(ServerStore.self) private var serverStore
    @State private var confirmReset = false
    @State private var showGoLog = false

    var body: some View {
        @Bindable var nb = nb
        Form {
            Group {
                if !nb.lastCrash.isEmpty {
                    Section {
                        ScrollView(.horizontal) {
                            Text(nb.lastCrash.prefix(6000))
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 220)
                        Button("Absturzmeldung kopieren", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = nb.lastCrash
                        }
                        Button("Verwerfen", role: .destructive) { nb.clearCrash() }
                    } header: {
                        Label("NetBird-Absturz im letzten Lauf", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    Picker("NetBird verwenden", selection: $nb.mode) {
                        ForEach(NetBirdManager.Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    switch nb.mode {
                    case .off:
                        Text("Die App verbindet sich nur direkt (Heimnetz oder eigenes VPN).")
                    case .auto:
                        Text("Beim Öffnen der App wird geprüft, ob der Server direkt erreichbar ist. Wenn nicht, verbindet sich die App über NetBird. Keine VPN-App und kein VPN-Profil nötig.")
                    case .always:
                        Text("Adressen im Heimnetz laufen immer über NetBird, auch im WLAN zuhause.")
                    }
                }

                Section {
                    TextField("https://api.netbird.io", text: $nb.managementURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.body.monospaced())
                    SecureField("Setup-Key (optional)", text: $nb.setupKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                } header: {
                    Text("NetBird-Konto")
                } footer: {
                    if nb.peerRegistered {
                        Text("Dieses Gerät ist als Peer „mediastack-\(NetBirdManager.deviceSlug)“ angemeldet. Der Setup-Key wird nur gebraucht, wenn NetBird den Peer neu anmelden muss; ist er verbraucht, kommt der Login im Browser.")
                    } else {
                        Text("Management-URL ohne Pfad (selbst gehostet oder api.netbird.io). Mit Setup-Key meldet sich die App ohne Browser an, sonst öffnet sich beim ersten Start der NetBird-Login.")
                    }
                }

                Section {
                    TextField("automatisch (aus den Routen)", text: $nb.homeDNS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.numbersAndPunctuation)
                        .font(.body.monospaced())
                    if !nb.learnedHosts.isEmpty {
                        DisclosureGroup("Gemerkte Namen (\(nb.learnedHosts.count))") {
                            ForEach(nb.learnedHosts, id: \.self) { line in
                                Text(line).font(.caption.monospaced()).textSelection(.enabled)
                            }
                            Button("Vergessen", role: .destructive) { nb.forgetLearnedHosts() }
                        }
                    }
                } header: {
                    Text("DNS im Heimnetz")
                } footer: {
                    Text("Für Namen, die es nur zuhause gibt (z. B. emby.media.example.de über Traefik). Unterwegs fragt die App diesen DNS über NetBird, z. B. 192.168.178.1. Leer: die App probiert die Router-Adressen aus deinen Routen. Zuhause merkt sie sich Namen und IPs automatisch.")
                }

                Section("Verbindung") {
                    switch nb.state {
                    case .running:
                        LabeledContent("Eigene IP", value: nb.ownIP).font(.body.monospaced())
                        LabeledContent("Management", value: nb.managementConnected ? "verbunden" : "getrennt")
                        Button("Aktualisieren", systemImage: "arrow.clockwise") { nb.refreshPeers() }
                        Button("Trennen", role: .destructive) { Task { await nb.stopOverlay() } }
                    case .starting:
                        HStack {
                            ProgressView()
                            if let since = nb.startingSince {
                                TimelineView(.periodic(from: since, by: 1)) { context in
                                    Text(nb.loginBusy || nb.loginPrompt != nil ? "Anmeldung …" : "Verbinde … \(Int(context.date.timeIntervalSince(since))) s")
                                        .monospacedDigit()
                                }
                            } else {
                                Text("Verbinde …")
                            }
                        }
                        if let prompt = nb.loginPrompt, !prompt.userCode.isEmpty {
                            LabeledContent("Code", value: prompt.userCode).font(.body.monospaced())
                        }
                        Button("Abbrechen", role: .destructive) { nb.cancelOverlayStart() }
                    default:
                        Button("Jetzt über NetBird verbinden", systemImage: "point.3.connected.trianglepath.dotted") {
                            Task { await nb.startOverlay() }
                        }
                        .disabled(nb.managementURL.trimmed.isEmpty || !nb.isEnabled)
                        if nb.mode == .auto, nb.directReachable == true {
                            Label("Server ist direkt erreichbar, NetBird wird gerade nicht gebraucht.", systemImage: "house")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if case .failed(let message) = nb.state {
                        Text(message).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
                    }
                }

                if nb.isRunning {
                    Section {
                        if let host = serverStore.config?.host {
                            if let hit = nb.route(for: host) {
                                Label("Server \(host) über \(hit.route) von \(hit.peer.fqdn)", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else if !nb.peers.isEmpty {
                                Label("Für \(host) gibt es keine Subnetz-Route. Lege in NetBird unter Networks eine Route für dein Heimnetz an (z. B. 192.168.1.0/24 mit dem Unraid-Server als Routing-Peer).", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .font(.footnote)
                            }
                        }
                        ForEach(nb.allRoutes) { item in
                            LabeledContent(item.route, value: item.peer.fqdn.split(separator: ".").first.map(String.init) ?? item.peer.fqdn)
                                .font(.body.monospaced())
                        }
                        if nb.allRoutes.isEmpty {
                            Text("Noch keine Routen bekannt.").foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Subnetz-Routen")
                    }

                    if !nb.peers.isEmpty {
                        Section("Peers (\(nb.peers.count))") {
                            ForEach(nb.peers) { peer in
                                HStack {
                                    Image(systemName: "circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(peer.isConnected ? .green : .secondary)
                                    VStack(alignment: .leading) {
                                        Text(peer.fqdn).font(.subheadline)
                                        Text("\(peer.ip) · \(peer.status)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                if nb.isEnabled {
                Section {
                    LabeledContent("Proxy", value: nb.proxyPortText).font(.body.monospaced())
                    LabeledContent("Zustand") {
                        Text(nb.proxyHealthy ? (nb.usingProxy ? "antwortet" : "antwortet, App verbindet direkt") : "antwortet nicht")
                            .foregroundStyle(nb.proxyHealthy ? .green : .red)
                    }
                    LabeledContent("Neu geöffnet", value: "\(nb.proxyRestartCount)×")
                    LabeledContent("Weg ins Heimnetz", value: nb.isRunning ? "NetBird" : (nb.state == .starting ? "NetBird startet" : "direkt"))
                    Button("Proxy prüfen", systemImage: "stethoscope") {
                        nb.ensureProxy()
                        nb.refreshPeers()
                    }
                    ForEach(nb.proxyRoutes) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.target).font(.caption.monospaced())
                            Text(item.info).font(.caption2.monospaced())
                                .foregroundStyle(item.info.contains("Fehler") ? .red : .secondary)
                        }
                        .textSelection(.enabled)
                    }
                } header: {
                    Text("Verbindungswege")
                } footer: {
                    Text("Welcher Weg (direkt oder NetBird) zuletzt für welches Ziel genommen wurde.")
                }
            }

            if !nb.proxyErrors.isEmpty {
                    Section {
                        ForEach(Array(nb.proxyErrors.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                        Button("Kopieren", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = nb.proxyErrors.joined(separator: "\n")
                        }
                    } header: {
                        Text("Fehlgeschlagene Verbindungen")
                    } footer: {
                        Text("Ziele, die der eingebaute Proxy nicht erreicht hat (neueste oben).")
                    }
                }

                Section {
                    Button("NetBird-Log anzeigen", systemImage: "doc.text.magnifyingglass") {
                        nb.loadGoLog()
                        showGoLog = true
                    }
                    Button("NetBird-Daten zurücksetzen", systemImage: "trash", role: .destructive) {
                        confirmReset = true
                    }
                    .disabled(nb.state == .starting)
                } header: {
                    Text("Diagnose")
                } footer: {
                    Text("Zurücksetzen löscht den Peer-Schlüssel. Danach meldet sich die App als neuer Peer an.")
                }

                Section("Protokoll") {
                    if nb.log.isEmpty {
                        Text("Noch nichts passiert.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(nb.log.enumerated().reversed()), id: \.offset) { _, line in
                        Text(line).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                    if !nb.log.isEmpty {
                        Button("Protokoll kopieren", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = nb.log.joined(separator: "\n")
                        }
                        Button("Protokoll leeren", role: .destructive) { nb.clearLog() }
                    }
                }
            }
            .glassRows()
        }
        .appBackground()
        .navigationTitle("NetBird")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            nb.loadDiagnostics()
            nb.refreshPeers()
            nb.loadProxyErrors()
        }
        .refreshable { nb.refreshPeers() }
        .confirmationDialog("NetBird-Daten zurücksetzen?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Zurücksetzen", role: .destructive) { Task { await nb.resetData() } }
        } message: {
            Text("Der Peer-Schlüssel wird gelöscht. Den alten Peer im NetBird-Dashboard bitte selbst entfernen.")
        }
        .sheet(isPresented: $showGoLog) {
            NavigationStack {
                ScrollView([.vertical, .horizontal]) {
                    Text(nb.goLog)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .padding()
                }
                .navigationTitle("NetBird-Log")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Kopieren", systemImage: "doc.on.doc") { UIPasteboard.general.string = nb.goLog }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Fertig") { showGoLog = false }
                    }
                }
            }
        }
    }
}

/// Zeile für Listen (Status, Einrichtung): öffnet die NetBird-Einstellungen.
struct NetBirdRow: View {
    @State private var nb = NetBirdManager.shared

    var body: some View {
        NavigationLink {
            NetBirdSettingsView()
        } label: {
            LabeledContent {
                Text(statusText)
            } label: {
                Label("NetBird", systemImage: "point.3.connected.trianglepath.dotted")
            }
        }
    }

    private var statusText: String {
        switch nb.state {
        case .running: return "verbunden"
        case .starting: return "verbindet …"
        case .failed: return "Fehler"
        case .idle: return nb.mode == .off ? "aus" : (nb.mode == .auto ? "automatisch" : "bereit")
        }
    }
}
