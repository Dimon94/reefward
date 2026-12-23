import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class SourceAvatarSlot {
    private(set) var image: NSImage?

    func setImage(_ image: NSImage) {
        self.image = image
    }
}

@MainActor
@Observable
final class SourceAvatarController {
    @ObservationIgnored private let store: SourceAvatarStore
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let fetchAvatar: @Sendable (String) async -> Data?
    @ObservationIgnored private let decodeImage: @MainActor (Data) -> NSImage?
    @ObservationIgnored private var slots: [String: SourceAvatarSlot] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []

    init(
        store: SourceAvatarStore,
        now: @escaping () -> Date,
        fetchAvatar: @escaping @Sendable (String) async -> Data?,
        decodeImage: @escaping @MainActor (Data) -> NSImage? = { NSImage(data: $0) }
    ) {
        self.store = store
        self.now = now
        self.fetchAvatar = fetchAvatar
        self.decodeImage = decodeImage
    }

    func slot(for owner: String) -> SourceAvatarSlot {
        let key = owner.lowercased()
        if let existing = slots[key] {
            return existing
        }
        let created = SourceAvatarSlot()
        slots[key] = created
        return created
    }

    func loadIfNeeded(owner: String) async {
        let key = owner.lowercased()
        let targetSlot = slot(for: key)
        if targetSlot.image != nil { return }
        let current = now()
        if let cached = store.cachedImage(for: key, now: current, decode: decodeImage) {
            targetSlot.setImage(cached)
            return
        }
        guard inFlight.insert(key).inserted else { return }
        defer { inFlight.remove(key) }
        if let fetched = await fetchAvatar(key),
           let decoded = store.decodeAndStore(fetched, for: key, now: now(), decode: decodeImage) {
            targetSlot.setImage(decoded)
        }
    }
}

struct SourceAvatarStore: Sendable {
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    let directory: URL

    @MainActor
    func cachedImage(
        for owner: String,
        now: Date,
        decode: @MainActor (Data) -> NSImage? = { NSImage(data: $0) }
    ) -> NSImage? {
        let file = cacheFile(for: owner)
        guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
              let modified = values.contentModificationDate else { return nil }
        let age = now.timeIntervalSince(modified)
        guard age >= 0, age < Self.maxAge,
              let data = try? Data(contentsOf: file) else { return nil }
        return decode(data)
    }

    @MainActor
    func decodeAndStore(
        _ data: Data,
        for owner: String,
        now: Date,
        decode: @MainActor (Data) -> NSImage? = { NSImage(data: $0) }
    ) -> NSImage? {
        guard let image = decode(data) else { return nil }
        let file = cacheFile(for: owner)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        return image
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
              !data.isEmpty else { return nil }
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
