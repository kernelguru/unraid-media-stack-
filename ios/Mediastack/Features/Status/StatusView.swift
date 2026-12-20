import SwiftUI

/// Zeigt, welche Dienste erreichbar sind und ob der rclone-Mount läuft (aus status.json).
struct StatusView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var confirmDisconnect = false

    /// Der Server schreibt status.json minütlich; die App fragt alle 30 s nach.
    private let refreshInterval: Duration = .seconds(30)

    var body: some View {
        List {
            if let error = serverStore.lastError {
                Section {
                    Label(error, systemImage: "wifi.exclamationmark")
                        .foregroundStyle(.red)
                }
            }

            MountSection(status: serverStore.status)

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

            Section {
                NetBirdRow()
            } footer: {
                Text("Von unterwegs ohne VPN-App: eingebauter NetBird-Client mit Subnetz-Routen ins Heimnetz.")
            }

            if let catalog = serverStore.catalog, let host = serverStore.config?.host {
                Section {
                    LabeledContent("Server", value: host)
                    if let version = catalog.version { LabeledContent("mediastack", value: version) }
                    if let generated = catalog.generated { LabeledContent("Konfiguration vom", value: generated) }
                }
            }
        }
        .appBackground()
        .navigationTitle("Status")
        .refreshable { await serverStore.refresh(includeCatalog: true) }
        .task {
            while !Task.isCancelled {
                await serverStore.refresh()
                try? await Task.sleep(for: refreshInterval)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Apps neu laden", systemImage: "arrow.clockwise") {
                        Task { await serverStore.refresh(includeCatalog: true) }
                    }
                    Button("Server trennen", systemImage: "xmark.circle", role: .destructive) {
                        confirmDisconnect = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Server trennen?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Trennen und Schlüssel löschen", role: .destructive) { serverStore.disconnect() }
        } message: {
            Text("Die Server-Adresse und alle gespeicherten API-Keys werden von diesem Gerät entfernt.")
        }
    }
}

private struct MountSection: View {
    let status: ServiceStatus?

    var body: some View {
        Section {
            if let status {
                let stale = status.isStale()
                HStack(spacing: 12) {
                    StatusDot(up: stale ? nil : status.mountOK)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("rclone-Mount")
                        Text(status.mountOK ? "in Ordnung" : (status.detail?.isEmpty == false ? status.detail! : "Problem"))
                            .font(.footnote)
                            .foregroundStyle(status.mountOK ? Color.secondary : Color.red)
                        if let path = status.path, !path.isEmpty {
                            Text(path).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    StatusDot(up: nil)
                    Text("Noch kein Status geladen").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Mount")
        } footer: {
            if let status {
                if status.isStale() {
                    Text("Status veraltet (letzte Prüfung \(status.checked.formatted(date: .abbreviated, time: .shortened))). Läuft der Status-Job auf dem Server?")
                } else {
                    Text("Vom Server geprüft \(status.checked.formatted(.relative(presentation: .named))).")
                }
            }
        }
    }
}

/// Zeile für eine App mit Icon und Status-Punkt. Wird auch in der Einrichtung genutzt.
struct AppRow: View {
    let app: DashboardApp
    /// nil = unbekannt
    let up: Bool?

    var body: some View {
        HStack(spacing: 12) {
            NetImage(url: app.icon) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "app.dashed").foregroundStyle(.secondary)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                if let desc = app.desc {
                    Text(desc).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
            StatusDot(up: up)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(up == nil ? "unbekannt" : (up! ? "online" : "nicht erreichbar"))
    }
}

struct StatusDot: View {
    let up: Bool?

    var body: some View {
        Circle()
            .fill(up == nil ? Color.gray : (up! ? Color.green : Color.red))
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}
