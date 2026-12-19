import Foundation

/// Version der App aus dem Bundle (MARKETING_VERSION und CURRENT_PROJECT_VERSION),
/// damit man sieht, welche IPA installiert ist.
enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    static var versionText: String { "Mediastack-App \(version) (\(build))" }
}
