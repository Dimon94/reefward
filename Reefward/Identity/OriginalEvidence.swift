import Foundation

enum SourceAnchor: Hashable, Sendable {
    case git(sourceKey: SkillSourceKey, checkout: URL, relativePath: String)
    case folder(root: URL, skill: URL)
}

enum Original: Equatable, Sendable {
    case verified(SourceAnchor)
    case legacyOnly
    case missing
    case conflict([MagpieImport.Reason])
    case unknown(MagpieImport.Reason)
}

extension SkillDirectory {
    static func original(for evidence: MagpieImport.OriginalEvidence) -> Original {
        .unknown(.init(.notImplemented, detail: "原件归因尚未实现"))
    }
}
