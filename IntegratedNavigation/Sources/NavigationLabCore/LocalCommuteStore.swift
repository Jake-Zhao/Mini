import Foundation

/// Local profile and consent receipt. Only the iOS app path uses the system Application Support
/// directory; tests pass an isolated temporary directory and use the same file format.
public struct LocalCommuteStore {
    private struct ConsentReceipt: Codable { let version: Int }
    private let directory: URL
    private var preferencesFile: URL { directory.appending(path: "preferences.json") }
    private var consentFile: URL { directory.appending(path: "privacy-consent.json") }

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "PrivateCockpitNavigation", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    func load() throws -> CommutePreferences {
        try read(CommutePreferences.self, at: preferencesFile) ?? CommutePreferences()
    }

    func save(_ preferences: CommutePreferences) throws { try write(preferences, to: preferencesFile) }

    func hasConsent(for version: Int) throws -> Bool {
        try read(ConsentReceipt.self, at: consentFile)?.version == version
    }

    func recordConsent(for version: Int) throws { try write(ConsentReceipt(version: version), to: consentFile) }

    func revokeConsent() throws {
        // Separate receipt: revocation does not need a rewrite of the profile or delete POI choices.
        do { try FileManager.default.removeItem(at: consentFile) }
        catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) { }
    }

    private func read<T: Decodable>(_ type: T.Type, at file: URL) throws -> T? {
        do { return try JSONDecoder().decode(T.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func write<T: Encodable>(_ value: T, to file: URL) throws {
        let data = try JSONEncoder().encode(value)
        #if os(iOS)
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        #endif
    }
}
