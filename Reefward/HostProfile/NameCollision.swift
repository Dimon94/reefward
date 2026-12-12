import Foundation

// L3 COORD: Reefward/HostProfile/NameCollision.swift
// POS: HostProfile 模块。owns 同名共存组与逐宿主遮蔽/歧义共存诊断的纯函数派生。
// TEST: repo://ReefwardTests/NameCollisionTests.swift。

/// 一个 Skill 在某个 Agent Host 下的安装范围事实。
struct HostSkillLocation: Hashable, Sendable {
    let host: AgentHost
    let scope: HostSkillScope
}

/// 同名共存组派生所需的最小 Skill 输入。
struct NameCollisionCandidate: Hashable, Sendable {
    let id: String
    let frontmatterName: String?
    let installationDirectoryName: String
    let locations: Set<HostSkillLocation>

    var displayName: String {
        if let name = frontmatterName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return installationDirectoryName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedName: String? { NameCollisionEngine.normalizedName(displayName) }
}

enum CollisionDiagnosticKind: Hashable, Sendable {
    case shadowed
    case ambiguous
}

/// 一个同名共存组在单个 Agent Host 下的客观诊断。
struct CollisionDiagnostic: Hashable, Sendable {
    let host: AgentHost
    let kind: CollisionDiagnosticKind

    var message: String {
        switch kind {
        case .shadowed:
            return "\(host.displayName)：Personal Skill 覆盖同名 Project Skill；Project Skill 被遮蔽。"
        case .ambiguous:
            return "\(host.displayName)：多个同名 Skill 歧义共存。"
        }
    }
}

/// 基于展示名聚合的同名共存组。它与 Skill Identity 正交，不参与归因或更新资格。
struct NameCollisionGroup: Hashable, Sendable {
    let normalizedName: String
    let displayName: String
    let memberIDs: [String]
    let diagnostics: [CollisionDiagnostic]
}

enum NameCollisionEngine {
    static func normalizedName(_ displayName: String) -> String? {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        return trimmedName.folding(
            options: [.caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    static func groups(from candidates: [NameCollisionCandidate]) -> [NameCollisionGroup] {
        let namedCandidates = candidates.compactMap { candidate in
            candidate.normalizedName.map { (name: $0, candidate: candidate) }
        }

        return Dictionary(grouping: namedCandidates, by: \.name)
            .compactMap { normalizedName, namedMembers -> NameCollisionGroup? in
                let members = namedMembers.map(\.candidate)
                let ids = Set(members.map(\.id))
                guard ids.count > 1 else { return nil }

                return NameCollisionGroup(
                    normalizedName: normalizedName,
                    displayName: members.map(\.displayName).min() ?? normalizedName,
                    memberIDs: ids.sorted(),
                    diagnostics: diagnostics(for: members)
                )
            }
            .sorted { $0.normalizedName < $1.normalizedName }
    }

    private static func diagnostics(for candidates: [NameCollisionCandidate]) -> [CollisionDiagnostic] {
        HostProfiles.all.compactMap { profile in
            let hostCandidates = candidates.filter { candidate in
                candidate.locations.contains { $0.host == profile.host }
            }
            guard Set(hostCandidates.map(\.id)).count > 1 else { return nil }

            switch profile.nameCollisionRule {
            case .personalShadowsProject:
                let scopes = Set(hostCandidates.flatMap { candidate in
                    candidate.locations.filter { $0.host == profile.host }.map(\.scope)
                })
                guard scopes.contains(.personal), scopes.contains(.project) else { return nil }
                return CollisionDiagnostic(host: profile.host, kind: .shadowed)
            case .ambiguousCoexistence:
                return CollisionDiagnostic(host: profile.host, kind: .ambiguous)
            }
        }
    }
}
