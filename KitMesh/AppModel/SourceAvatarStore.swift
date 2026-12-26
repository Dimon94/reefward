import AppKit
import Foundation

struct SourceAvatarStore: Sendable {
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    let directory: URL

    func cachedData(for owner: String, now: Date) -> Data? {
        let file = cacheFile(for: owner)
        guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
              let modified = values.contentModificationDate else { return nil }
        let age = now.timeIntervalSince(modified)
        guard age >= 0, age < Self.maxAge,
              let data = try? Data(contentsOf: file),
              NSImage(data: data) != nil else { return nil }
        return data
    }

    func store(_ data: Data, for owner: String, now: Date) {
        guard NSImage(data: data) != nil else { return }
        let file = cacheFile(for: owner)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
    }

    private func cacheFile(for owner: String) -> URL {
        let safe = owner.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return directory.appendingPathComponent("\(safe).png")
    }

    static func fetchAnonymousGitHubAvatar(owner: String) async -> Data? {
        guard let url = URL(string: "https://github.com/\(owner).png?size=64") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              NSImage(data: data) != nil else { return nil }
        return data
    }
}

extension SkillSourceKey {
    var githubOwner: String? {
        guard case .remoteURL(let value) = self else { return nil }
        let parts = value.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0].lowercased() == "github.com" else { return nil }
        let owner = String(parts[1])
        guard !owner.isEmpty, owner.unicodeScalars.allSatisfy({
            ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90)
                || ($0.value >= 97 && $0.value <= 122) || $0.value == 45
        }) else { return nil }
        return owner
    }
}
