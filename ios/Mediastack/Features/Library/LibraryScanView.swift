import SwiftUI

/// Bibliotheks-Scan von Emby bzw. Jellyfin über deren REST-API.
struct LibraryScanClient {
    let endpoint: ServiceEndpoint
    let isEmby: Bool
    var session: URLSession = AppNetwork.shared

    struct Library: Decodable, Identifiable, Hashable {
        let name: String
        let itemId: String?
        let collectionType: String?
        let locations: [String]?

        var id: String { itemId ?? name }

        enum CodingKeys: String, CodingKey {
            case name = "Name", itemId = "ItemId", collectionType = "CollectionType", locations = "Locations"
        }

        var symbol: String {
            switch collectionType?.lowercased() {
            case "movies": return "film"
            case "tvshows": return "tv"
            case "music": return "music.note"
            case "homevideos", "photos": return "photo"
            default: return "folder"
            }
        }
    }

    /// Geplante Aufgabe "Medienbibliothek scannen" (Key RefreshLibrary).
    struct ScanTask: Decodable, Hashable {
        let name: String?
        let key: String?
        let state: String?
        let currentProgressPercentage: Double?
        let lastExecutionResult: ExecResult?

        struct ExecResult: Decodable, Hashable {
            let endTimeUtc: String?
            let status: String?
            enum CodingKeys: String, CodingKey { case endTimeUtc = "EndTimeUtc", status = "Status" }
        }

        enum CodingKeys: String, CodingKey {
            case name = "Name", key = "Key", state = "State"
            case currentProgressPercentage = "CurrentProgressPercentage"
            case lastExecutionResult = "LastExecutionResult"
        }

        var isRunning: Bool { state == "Running" || state == "Cancelling" }

        var lastRun: Date? {
            guard let raw = lastExecutionResult?.endTimeUtc else { return nil }
            return Fmt.parseRFC3339(raw)
        }
    }

    func libraries() async throws -> [Library] {
        try JSONDecoder().decode([Library].self, from: try await send("GET", "Library/VirtualFolders"))
    }

    /// Alle Bibliotheken scannen (wie "Alle Bibliotheken scannen" im Dashboard).
    func scanAll() async throws {
        _ = try await send("POST", "Library/Refresh")
    }

    /// Eine Bibliothek scannen: neue und geänderte Dateien, Metadaten nur wo nötig.
    func scan(_ library: Library) async throws {
        guard let id = library.itemId else { return try await scanAll() }
        _ = try await send("POST", "Items/\(id)/Refresh", query: [
            "Recursive": "true",
            "MetadataRefreshMode": "Default",
            "ImageRefreshMode": "Default",
            "ReplaceAllMetadata": "false",
            "ReplaceAllImages": "false",
        ])
    }

    func scanTask() async throws -> ScanTask? {
        let tasks = try JSONDecoder().decode([ScanTask].self, from: try await send("GET", "ScheduledTasks"))
        return tasks.first { $0.key == "RefreshLibrary" }
    }

    private func send(_ method: String, _ path: String, query: [String: String] = [:]) async throws -> Data {
        guard let key = endpoint.apiKey, !key.isEmpty else { throw ArrError.missingAPIKey(endpoint.name) }
        var url = (isEmby ? endpoint.baseURL.appending(path: "emby") : endpoint.baseURL).appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if isEmby {
            request.setValue(key, forHTTPHeaderField: "X-Emby-Token")
        } else {
            request.setValue("MediaBrowser Token=\"\(key)\"", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ArrError.http(service: endpoint.name, status: status, message: nil)
        }
        return data
    }
}

/// Bibliotheken des Mediaservers mit Scan-Knöpfen und Fortschritt.
struct LibraryScanView: View {
    let app: DashboardApp

    @Environment(ServerStore.self) private var serverStore
    @State private var libraries: [LibraryScanClient.Library] = []
    @State private var scan: LibraryScanClient.ScanTask?
    @State private var notice: LibraryNotice?
    @State private var busy: String?
    @State private var isLoading = false

    private var client: LibraryScanClient {
        LibraryScanClient(endpoint: serverStore.endpoint(for: app), isEmby: app.ct == "emby")
    }

    var body: some View {
        List {
            Group {
                if let notice {
                    Section { notice.view }
                }

                Section {
                    Button {
                        run("Alle") {
                            try await client.scanAll()
                            notice = .success("\(app.name) scannt jetzt alle Bibliotheken.")
                        }
                    } label: {
                        HStack {
                            Label("Alle Bibliotheken scannen", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if busy == "Alle" { ProgressView() }
                        }
                    }
                    .disabled(busy != nil)
                    scanStatus
                } footer: {
                    Text("Sucht nach neuen, geänderten und gelöschten Dateien. Radarr und Sonarr stoßen nach einem Import normalerweise selbst einen Scan an.")
                }

                Section("Bibliotheken") {
                    if isLoading && libraries.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    ForEach(libraries) { library in
                        HStack(spacing: 12) {
                            Image(systemName: library.symbol)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(library.name)
                                if let path = library.locations?.first {
                                    Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            if busy == library.id {
                                ProgressView()
                            } else {
                                Button("Scannen") {
                                    run(library.id) {
                                        try await client.scan(library)
                                        notice = .success("\(app.name) scannt jetzt „\(library.name)“.")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(busy != nil)
                            }
                        }
                    }
                }
            }
            .glassRows()
        }
        .appBackground()
        .navigationTitle("\(app.name)-Scan")
        .refreshable { await load() }
        .task {
            await load()
            // Fortschritt verfolgen, solange die Seite offen ist
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(scan?.isRunning == true ? 2 : 6))
                if Task.isCancelled { break }
                scan = try? await client.scanTask()
            }
        }
    }

    @ViewBuilder
    private var scanStatus: some View {
        if let task = scan, task.isRunning {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Scan läuft").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(Fmt.percent((task.currentProgressPercentage ?? 0) / 100))
                        .font(.subheadline.monospacedDigit())
                }
                ProgressView(value: min(max((task.currentProgressPercentage ?? 0) / 100, 0), 1))
            }
        } else if let task = scan, let last = task.lastRun {
            LabeledContent("Letzter Scan", value: Fmt.relative(last))
                .font(.subheadline)
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            libraries = try await client.libraries()
            scan = try? await client.scanTask()
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            notice = .failure(error.localizedDescription)
        }
    }

    private func run(_ id: String, _ action: @escaping () async throws -> Void) {
        Task {
            busy = id
            defer { busy = nil }
            do {
                try await action()
                try? await Task.sleep(for: .seconds(1))
                scan = try? await client.scanTask()
            } catch {
                notice = .failure(error.localizedDescription)
            }
        }
    }
}
