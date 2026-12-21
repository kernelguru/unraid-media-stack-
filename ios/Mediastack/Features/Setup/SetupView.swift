import SwiftUI

/// Ersteinrichtung: Server-Adresse eingeben, apps.json/status.json prüfen, speichern.
struct SetupView: View {
    @Environment(ServerStore.self) private var serverStore

    @AppStorage("setup.lastInput") private var input = ""
    @State private var probe: ServerStore.Probe?
    @State private var error: String?
    @State private var isLoading = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        Form {
            Group {
                Section {
                    TextField("z. B. 192.168.1.10", text: $input)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($fieldFocused)
                        .submitLabel(.go)
                        .onSubmit { Task { await check() } }
                        .onChange(of: input) { probe = nil; error = nil }
                } header: {
                    Text("Server")
                } footer: {
                    Text("IP-Adresse deines Unraid-Servers. Das Dashboard läuft standardmäßig auf Port \(ServerConfig.defaultDashboardPort). Der Server ist nur im Heimnetz oder per VPN erreichbar.")
                }

                Section {
                    Button {
                        Task { await check() }
                    } label: {
                        HStack {
                            Text("Verbindung prüfen")
                            Spacer()
                            if isLoading { ProgressView() }
                        }
                    }
                    .disabled(isLoading || ServerConfig(userInput: input) == nil)
                }

                Section {
                    NetBirdRow()
                } footer: {
                    Text("Nicht zuhause? Mit NetBird erreicht die App den Server über eine Subnetz-Route ins Heimnetz, ohne VPN-App.")
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }

                if let probe {
                    ProbeResultSection(probe: probe)

                    Section {
                        Button("Server speichern") {
                            serverStore.connect(probe)
                        }
                        .bold()
                    } footer: {
                        Text("Die \(probe.keyCount) Schlüssel aus apps.json werden nur in der Keychain dieses Geräts gespeichert.")
                    }
                }
            }
            .glassRows()
        }
        .appBackground()
        .navigationTitle("Einrichtung")
        .onAppear { fieldFocused = input.isEmpty }
    }

    private func check() async {
        guard let config = ServerConfig(userInput: input) else {
            error = "Bitte eine gültige IP-Adresse oder URL eingeben."
            return
        }
        isLoading = true
        error = nil
        probe = nil
        defer { isLoading = false }
        do {
            probe = try await serverStore.probe(config)
            fieldFocused = false
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ProbeResultSection: View {
    let probe: ServerStore.Probe

    var body: some View {
        Section {
            LabeledContent("Adresse", value: probe.config.dashboardURL.absoluteString)
            if let version = probe.catalog.version {
                LabeledContent("mediastack", value: version)
            }
            if let platform = probe.catalog.platform {
                LabeledContent("Plattform", value: platform)
            }
            if let status = probe.status {
                LabeledContent("Mount", value: status.mountOK ? "in Ordnung" : (status.detail ?? "Problem"))
            } else if let statusError = probe.statusError {
                Label("status.json: \(statusError)", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Gefunden")
        }

        Section("Dienste") {
            ForEach(probe.catalog.apps) { app in
                AppRow(app: app, up: probe.status?.isUp(app))
            }
        }
    }
}
