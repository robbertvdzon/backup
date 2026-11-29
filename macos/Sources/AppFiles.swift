import Foundation

enum AppFiles {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/WerkmapBackup", isDirectory: true)
    static let source = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("data").path

    static var buildDescription: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let timestamp = bundle.object(forInfoDictionaryKey: "BuildTimestamp") as? String
        let date = timestamp.flatMap { ISO8601DateFormatter().date(from: $0) }
        return "Versie \(version) (build \(build)) · \(date?.formatted(date: .abbreviated, time: .standard) ?? "")"
    }
}
