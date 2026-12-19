import Foundation

// Typed read-only views over rclone rc responses.

struct RcloneSnapshot {
    let date: Date
    let latency: TimeInterval
    let stats: RcloneStats
    let version: RcloneVersion?
    let memory: RcloneMemory?
    let mounts: [RcloneMount]
    let vfs: [RcloneVFS]
    let remotes: [String]
    let bwlimit: RcloneBwLimit?
    let completed: [RcloneCompleted]
    let runningJobs: Int

    var vfsUploadsPending: Int {
        vfs.reduce(0) { $0 + $1.uploadsQueued + $1.uploadsInProgress }
    }
}

struct RcloneStats {
    let raw: JSONValue
    var bytes: Double { raw["bytes"].double ?? 0 }
    var totalBytes: Double { raw["totalBytes"].double ?? 0 }
    var speed: Double { raw["speed"].double ?? 0 }
    var eta: Double? { raw["eta"].double }
    var elapsedTime: Double { raw["elapsedTime"].double ?? 0 }
    var transferTime: Double { raw["transferTime"].double ?? 0 }
    var errors: Int { raw["errors"].int ?? 0 }
    var fatalError: Bool { raw["fatalError"].bool ?? false }
    var lastError: String? { raw["lastError"].text }
    var checks: Int { raw["checks"].int ?? 0 }
    var totalChecks: Int { raw["totalChecks"].int ?? 0 }
    var transfers: Int { raw["transfers"].int ?? 0 }
    var totalTransfers: Int { raw["totalTransfers"].int ?? 0 }
    var deletes: Int { raw["deletes"].int ?? 0 }
    var renames: Int { raw["renames"].int ?? 0 }
    var serverSideCopies: Int { raw["serverSideCopies"].int ?? 0 }
    var serverSideMoves: Int { raw["serverSideMoves"].int ?? 0 }
    var transferring: [RcloneTransfer] { raw["transferring"].list.map { RcloneTransfer(raw: $0) } }
    var checking: [String] { raw["checking"].list.compactMap { $0.text ?? $0["name"].text } }
    var progress: Double? { totalBytes > 0 ? (bytes / totalBytes).clamped01 : nil }
}

struct RcloneTransfer: Identifiable {
    let raw: JSONValue
    var id: String { (raw["group"].text ?? "") + "/" + name }
    var name: String { raw["name"].text ?? "–" }
    var size: Double { raw["size"].double ?? 0 }
    var bytes: Double { raw["bytes"].double ?? 0 }
    var percentage: Double { raw["percentage"].double ?? 0 }
    var speed: Double { raw["speed"].double ?? 0 }
    var speedAvg: Double { raw["speedAvg"].double ?? 0 }
    var eta: Double? { raw["eta"].double }
    var group: String? { raw["group"].text }
    var srcFs: String? { raw["srcFs"].text }
    var dstFs: String? { raw["dstFs"].text }
    var progress: Double { size > 0 ? (bytes / size).clamped01 : (percentage / 100).clamped01 }
}

struct RcloneVersion {
    let raw: JSONValue
    var version: String { raw["version"].text ?? "–" }
    var goVersion: String? { raw["goVersion"].text }
    var os: String? { raw["os"].text }
    var arch: String? { raw["arch"].text }
    var isBeta: Bool { raw["isBeta"].bool ?? false }
    var platform: String { [os, arch].compactMap { $0 }.joined(separator: "/") }
}

struct RcloneMemory {
    let raw: JSONValue
    var alloc: Double { raw["Alloc"].double ?? 0 }
    var heapInuse: Double { raw["HeapInuse"].double ?? 0 }
    var heapSys: Double { raw["HeapSys"].double ?? 0 }
    var sys: Double { raw["Sys"].double ?? 0 }
    var totalAlloc: Double { raw["TotalAlloc"].double ?? 0 }
    var heapObjects: Double { raw["HeapObjects"].double ?? 0 }
    var mallocs: Double { raw["Mallocs"].double ?? 0 }
    var frees: Double { raw["Frees"].double ?? 0 }
}

struct RcloneMount: Identifiable {
    let raw: JSONValue
    var id: String { mountPoint }
    var fs: String { raw["Fs"].text ?? "–" }
    var mountPoint: String { raw["MountPoint"].text ?? "–" }
    var mountedOn: Date? { Fmt.parseRFC3339(raw["MountedOn"].text) }
}

struct RcloneVFS: Identifiable {
    let name: String
    let raw: JSONValue
    var id: String { name }
    var inUse: Int { raw["inUse"].int ?? 0 }
    var metaDirs: Int { raw["metadataCache"]["dirs"].int ?? 0 }
    var metaFiles: Int { raw["metadataCache"]["files"].int ?? 0 }
    var hasDiskCache: Bool { raw["diskCache"] != nil }
    var cacheBytes: Double { raw["diskCache"]["bytesUsed"].double ?? 0 }
    var cacheFiles: Int { raw["diskCache"]["files"].int ?? 0 }
    var cacheErrored: Int { raw["diskCache"]["erroredFiles"].int ?? 0 }
    var outOfSpace: Bool { raw["diskCache"]["outOfSpace"].bool ?? false }
    var cachePath: String? { raw["diskCache"]["path"].text }
    var uploadsQueued: Int { raw["diskCache"]["uploadsQueued"].int ?? 0 }
    var uploadsInProgress: Int { raw["diskCache"]["uploadsInProgress"].int ?? 0 }
    var cacheMode: String? { raw["opt"]["CacheMode"].text }
    /// Bytes, or nil when unlimited / unknown.
    var cacheMaxSize: Double? {
        guard let v = raw["opt"]["CacheMaxSize"].double, v > 0 else { return nil }
        return v
    }
    var cacheFill: Double? { cacheMaxSize.map { (cacheBytes / $0).clamped01 } }
}

struct RcloneBwLimit {
    let raw: JSONValue
    var rate: String { raw["rate"].text ?? "off" }
    var bytesPerSecond: Double { raw["bytesPerSecond"].double ?? -1 }
    var isLimited: Bool { bytesPerSecond > 0 }
    var label: String { isLimited ? Fmt.speed(bytesPerSecond) : "Unbegrenzt" }
}

struct RcloneCompleted: Identifiable {
    let raw: JSONValue
    var id: String { name + (raw["completed_at"].text ?? raw["started_at"].text ?? "") }
    var name: String { raw["name"].text ?? "–" }
    var size: Double { raw["size"].double ?? 0 }
    var bytes: Double { raw["bytes"].double ?? 0 }
    var checked: Bool { raw["checked"].bool ?? false }
    var error: String? { raw["error"].text }
    var group: String? { raw["group"].text }
    var srcFs: String? { raw["srcFs"].text }
    var dstFs: String? { raw["dstFs"].text }
    var startedAt: Date? { Fmt.parseRFC3339(raw["started_at"].text) }
    var completedAt: Date? { Fmt.parseRFC3339(raw["completed_at"].text) }
    var duration: TimeInterval? {
        guard let s = startedAt, let c = completedAt else { return nil }
        return c.timeIntervalSince(s)
    }
}

struct RcloneAbout {
    let raw: JSONValue
    var total: Double? { raw["total"].double }
    var used: Double? { raw["used"].double }
    var free: Double? { raw["free"].double }
    var trashed: Double? { raw["trashed"].double }
    var other: Double? { raw["other"].double }
    var objects: Double? { raw["objects"].double }
    var fill: Double? {
        guard let total, total > 0, let used else { return nil }
        return (used / total).clamped01
    }
}
