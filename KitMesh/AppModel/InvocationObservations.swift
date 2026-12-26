import Foundation

struct EvidenceRef: Equatable, Sendable {
    enum Proof: Equatable, Sendable {
        case firstRequestInjected, firstRequestIndexedListExposed, firstRequestExcludedWithControl
        case indexResourceRead, indexCompleteMiss, indexExcludedWithControl
        case nativeResourceRead, nativeRejected, nativeDifferentResourceRead
    }

    let sessionAlias: String
    let observedAt: Date
    let location: String
    let matchedTarget: String?
    let basis: String
    let proof: Proof?
    let validUntil: Date?

    init(
        sessionAlias: String, observedAt: Date, location: String, matchedTarget: String?, basis: String,
        proof: Proof? = nil, validUntil: Date? = nil
    ) {
        self.sessionAlias = sessionAlias
        self.observedAt = observedAt
        self.location = location
        self.matchedTarget = matchedTarget
        self.basis = basis
        self.proof = proof
        self.validUntil = validUntil
    }
}

enum Observation: Equatable, Sendable {
    case yes(EvidenceRef)
    case no(EvidenceRef)
    case unknown(String)
}

struct SurfaceObservation: Sendable {
    enum Target: Equatable, Sendable {
        case node(SkillDirectoryNode)
        case path(String)
    }

    enum Dimension: Hashable, CaseIterable, Sendable {
        case firstRequest
        case indexDiscovery
        case nativeCall
    }

    struct QualifiedEvidence: Sendable {
        let target: Target
        let positive: Bool
        let reference: EvidenceRef
    }

    let target: Target
    let scope: SurfaceScope
    let level: ExposureLevel?
    let dimension: Dimension
    let result: Observation
}

extension SkillReadModel {
    func observationsForSurface(
        _ observations: [SurfaceObservation], node: SkillDirectoryNode, scope: SurfaceScope,
        claim: ExposureLevel?, paths: Set<String>, routes: [String: String], indexRoutes: [String: String],
        membership: SurfaceReport.IndexMembership, originalCount: Int
    ) -> [SurfaceObservation.Dimension: (result: Observation, evidence: [SurfaceObservation.QualifiedEvidence])] {
        let dimensions = SurfaceObservation.Dimension.allCases
        guard let version = scope.version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let mode = scope.mode else {
            return Dictionary(uniqueKeysWithValues: dimensions.map { ($0, (.unknown("请核实宿主版本与索引模式后复核。"), [])) })
        }
        if let actual = entryInventory.indexes[scope.host]?.actualMode, actual != mode {
            return Dictionary(uniqueKeysWithValues: dimensions.map { ($0, (.unknown("观测模式与当前磁盘索引模式不同。"), [])) })
        }

        let now = Date()
        let matching = observations.filter { $0.scope == scope && $0.level == claim }
        let indexPaths = Set(indexRoutes.keys)
        var firstRequestRoutes = routes
        if case .included(_, let bodies) = membership {
            for body in bodies {
                let path = Self.observationDirectory(body)
                guard let target = indexRoutes[path] else { continue }
                firstRequestRoutes[path] = target
                firstRequestRoutes[target] = target
            }
        }
        let firstRequestPaths = paths.union(firstRequestRoutes.keys)
        var candidates: [SurfaceObservation.Dimension: [SurfaceObservation.QualifiedEvidence]] = [:]
        var missingReasons: [SurfaceObservation.Dimension: String] = [:]
        var sessionUses: [String: Int] = [:]
        for dimension in dimensions {
            var reason = "缺少当前宿主、版本、工作区、模式和档位的新会话证据。"
            for observation in matching where observation.dimension == dimension {
                let (probePaths, probeRoutes) = switch (dimension, observation.result) {
                case (.indexDiscovery, _):
                    (indexPaths, indexRoutes)
                case (.firstRequest, .yes(let reference)) where reference.proof == .firstRequestIndexedListExposed,
                     (.firstRequest, .no(let reference)) where reference.proof == .firstRequestExcludedWithControl:
                    (firstRequestPaths, firstRequestRoutes)
                default:
                    (paths, routes)
                }
                switch observation.target {
                case .node(let target) where target != node: continue
                case .path(let path) where !probePaths.contains(Self.observationDirectory(path)): continue
                default: break
                }
                let positive: Bool
                let reference: EvidenceRef
                switch observation.result {
                case .yes(let evidence): positive = true; reference = evidence
                case .no(let evidence): positive = false; reference = evidence
                case .unknown(let detail): reason = detail; continue
                }
                if let expiry = reference.validUntil, expiry <= now {
                    reason = "该格证据已过期。请在当前范围重开会话复核。"
                    continue
                }
                if case .node = observation.target, originalCount > 1 {
                    reason = "此条目包含多个物理目标。请按确切路径复核。"
                    continue
                }
                guard !reference.sessionAlias.isEmpty, !reference.location.isEmpty, !reference.basis.isEmpty,
                      !probePaths.isEmpty, Self.proves(
                        observation, positive: positive, reference: reference,
                        paths: probePaths, routes: probeRoutes, canConfirmIndexExclusion: membership == .notIncluded(mode)
                      ) else {
                    reason = "缺少完整对照、确切目标或独有资源的读取证据。"
                    continue
                }
                candidates[dimension, default: []].append(.init(target: observation.target, positive: positive, reference: reference))
                sessionUses[reference.sessionAlias, default: 0] += 1
            }
            missingReasons[dimension] = reason
        }
        return Dictionary(uniqueKeysWithValues: dimensions.map { dimension in
            let samples = candidates[dimension, default: []]
            let verified = samples.filter { sessionUses[$0.reference.sessionAlias] == 1 }
            guard let latest = verified.max(by: { $0.reference.observedAt < $1.reference.observedAt }) else {
                let reason = samples.isEmpty ? missingReasons[dimension]! : "会话证据重复。请分开使用新会话复核。"
                return (dimension, (.unknown(reason), []))
            }
            let result: Observation = verified.contains { $0.positive != latest.positive }
                ? .unknown("同范围的观测互相矛盾。请用独立新会话复核。")
                : (latest.positive ? .yes(latest.reference) : .no(latest.reference))
            return (dimension, (result, verified))
        })
    }

    private static func proves(
        _ observation: SurfaceObservation, positive: Bool, reference: EvidenceRef,
        paths: Set<String>, routes: [String: String], canConfirmIndexExclusion: Bool
    ) -> Bool {
        let matched = reference.matchedTarget.map(observationDirectory)
        let targetMatches: Bool
        if case .path(let path) = observation.target {
            let target = observationDirectory(path)
            targetMatches = matched.map { (routes[$0] ?? $0) == (routes[target] ?? target) } == true
        } else {
            targetMatches = matched.map(paths.contains) == true
        }
        switch (observation.dimension, positive, reference.proof) {
        case (.firstRequest, true, .firstRequestInjected), (.firstRequest, true, .firstRequestIndexedListExposed),
             (.indexDiscovery, true, .indexResourceRead), (.nativeCall, true, .nativeResourceRead):
            return targetMatches && matched.map { routes[$0] != nil } == true
        case (.firstRequest, false, .firstRequestExcludedWithControl), (.indexDiscovery, false, .indexCompleteMiss),
             (.nativeCall, false, .nativeRejected):
            return matched == nil || targetMatches
        case (.indexDiscovery, false, .indexExcludedWithControl):
            return canConfirmIndexExclusion && (matched == nil || targetMatches)
        case (.nativeCall, false, .nativeDifferentResourceRead):
            return matched?.hasPrefix("/") == true && !targetMatches
        default:
            return false
        }
    }

    private static func observationDirectory(_ path: String) -> String {
        let path = path as NSString
        return path.lastPathComponent == "SKILL.md" ? path.deletingLastPathComponent : path as String
    }
}
