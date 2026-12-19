import Foundation

/// Client for the rclone remote control API (`rclone rcd` or any rclone command with `--rc`).
/// Every call is a POST with a JSON body; see https://rclone.org/rc/
struct RcloneClient {
    let config: StreamConfig
    let secrets: StreamSecrets
    let http: HTTPClient

    func call(_ method: String, params: [String: String] = [:]) async throws -> JSONValue {
        let url = try HTTPClient.url(base: config.rcloneURL, path: "/" + method)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONEncoder().encode(params)
        if !config.rcloneUser.isEmpty || !secrets.rclonePassword.isEmpty {
            req.setValue(HTTPClient.basicAuth(user: config.rcloneUser, password: secrets.rclonePassword),
                         forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await http.send(req)
        let value = JSONValue.decode(data)
        guard (200..<300).contains(resp.statusCode) else {
            if resp.statusCode == 401 || resp.statusCode == 403 {
                throw MonitorError.unauthorized("rclone hat die Anmeldung abgelehnt (HTTP \(resp.statusCode)). Prüfe --rc-user/--rc-pass.")
            }
            if let message = value["error"].text { throw MonitorError.server(message) }
            throw MonitorError.http(resp.statusCode, nil)
        }
        return value ?? .null
    }

    private func optional(_ method: String, params: [String: String] = [:]) async -> JSONValue? {
        try? await call(method, params: params)
    }

    func snapshot() async throws -> RcloneSnapshot {
        let start = Date()
        let stats = try await call("core/stats")
        let latency = Date().timeIntervalSince(start)

        async let version = optional("core/version")
        async let mem = optional("core/memstats")
        async let mounts = optional("mount/listmounts")
        async let vfsList = optional("vfs/list")
        async let remotes = optional("config/listremotes")
        async let bwlimit = optional("core/bwlimit")
        async let transferred = optional("core/transferred")
        async let jobs = optional("job/list")

        var vfs: [RcloneVFS] = []
        for name in (await vfsList)["vfses"].list.compactMap(\.string) {
            if let raw = await optional("vfs/stats", params: ["fs": name]) {
                vfs.append(RcloneVFS(name: name, raw: raw))
            }
        }

        return RcloneSnapshot(
            date: Date(),
            latency: latency,
            stats: RcloneStats(raw: stats),
            version: (await version).map { RcloneVersion(raw: $0) },
            memory: (await mem).map { RcloneMemory(raw: $0) },
            mounts: (await mounts)["mountPoints"].list.map { RcloneMount(raw: $0) },
            vfs: vfs,
            remotes: (await remotes)["remotes"].list.compactMap(\.string).sorted(),
            bwlimit: (await bwlimit).map { RcloneBwLimit(raw: $0) },
            completed: (await transferred)["transferred"].list.map { RcloneCompleted(raw: $0) },
            runningJobs: (await jobs)["runningIds"].list.count
        )
    }

    func about(remote: String) async throws -> RcloneAbout {
        let fs = remote.hasSuffix(":") ? remote : remote + ":"
        return RcloneAbout(raw: try await call("operations/about", params: ["fs": fs]))
    }
}
