import Foundation

enum AppFiles {
    static let productionDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/WerkmapBackup", isDirectory: true)
    static let testing = CommandLine.arguments.contains("--testomgeving") ||
        (Bundle.main.object(forInfoDictionaryKey: "ArchiefStartsInTestEnvironment") as? Bool == true)
#if ARCHIEF_TESTS
    static let testRoot = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARCHIEF_FIXTURE_PARENT"]!)
        .resolvingSymlinksInPath().appendingPathComponent("Archief Testomgeving")
#else
    static let testRoot = productionDirectory.deletingLastPathComponent().appendingPathComponent("Archief Testomgeving", isDirectory: true)
#endif
    static let directory = testing ? testRoot.appendingPathComponent("Status") : productionDirectory
    static let workLimit: Int64 = testing ? 600_000 : 600_000_000_000
    static let limitText = testing ? "600 kB" : "600 GB"
    static let source = testing ? testRoot.appendingPathComponent("data").path : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("data").path

    static var buildDescription: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let timestamp = bundle.object(forInfoDictionaryKey: "BuildTimestamp") as? String
        let date = timestamp.flatMap { ISO8601DateFormatter().date(from: $0) }
        return "Versie \(version) (build \(build)) · \(date?.formatted(date: .abbreviated, time: .standard) ?? "")"
    }
}
