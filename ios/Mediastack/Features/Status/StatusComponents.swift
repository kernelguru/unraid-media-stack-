import SwiftUI

// Bausteine für den Status-Teil des Server-Tabs (ServerView) und die Einrichtung.

/// rclone-Mount aus status.json.
struct MountSection: View {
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
