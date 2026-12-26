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
        var issues = evidence.gaps
        var matchedAnchors: [SourceAnchor] = []
        for candidate in evidence.candidates {
            let candidateIssues = originalIssues(for: candidate)
            if !candidateIssues.isEmpty {
                issues.append(contentsOf: candidateIssues)
            } else if !matchedAnchors.contains(candidate.anchor) {
                matchedAnchors.append(candidate.anchor)
            }
        }

        let conflicts = issues.filter { $0.kind == .conflict }
        if !conflicts.isEmpty || matchedAnchors.count > 1 {
            return .conflict(conflicts + matchedAnchors.map {
                .init(.conflict, detail: "当前证据指向此原件，请核对物理目标。", locations: [$0.skillURL])
            })
        }
        if let reason = issues.first { return .unknown(reason) }

        switch evidence.legacyCopy {
        case .unknown(let reason): return .unknown(reason)
        case .known(let hasCopy):
            if let anchor = matchedAnchors.first { return .verified(anchor) }
            if let reason = evidence.legacyBodyDependency { return .unknown(reason) }
            return hasCopy ? .legacyOnly : .missing
        }
    }

    private static func originalIssues(for candidate: MagpieImport.OriginalCandidate) -> [MagpieImport.Reason] {
        let skillURL = candidate.anchor.skillURL
        switch candidate.reference {
        case .unknown(let reason): return [reason]
        case .known(.libraryLink(let target)):
            guard target.path == skillURL.path else {
                return [.init(.conflict, detail: "库链接指向另一处，请核对链接目标和原件。", locations: [target, skillURL])]
            }
        case .known(.sourceMapping(let target)):
            guard case let .git(sourceKey, _, relativePath) = candidate.anchor,
                  target.sourceKey == sourceKey, target.repositoryRelativePath == relativePath else {
                return [.init(.conflict, detail: "来源映射与原件的来源或相对路径不一致，请核对映射。", locations: [skillURL])]
            }
        }

        let checks = [
            (candidate.sourceMatches, "原件来源与记录不一致，请核对来源。"),
            (candidate.relativePathMatches, "原件相对路径与记录不一致，请核对目录。"),
            (candidate.bodyMatches, "原件正文与记录不一致，请核对内容。")
        ]
        return checks.compactMap { finding, detail in
            switch finding {
            case .known(true): return nil
            case .known(false): return .init(.conflict, detail: detail, locations: [skillURL])
            case .unknown(let reason): return reason
            }
        }
    }
}

private extension SourceAnchor {
    var skillURL: URL {
        switch self {
        case let .git(_, checkout, relativePath):
            return relativePath.isEmpty ? checkout : checkout.appendingPathComponent(relativePath, isDirectory: true)
        case let .folder(_, skill): return skill
        }
    }
}
