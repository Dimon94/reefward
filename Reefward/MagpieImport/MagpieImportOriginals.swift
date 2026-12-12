import Foundation

extension MagpieImportReader.Inventory {
    func sourceHint(_ skill: Library.Skill) -> MagpieImport.SourceHint? {
        guard let source = skill.source ?? skill.shared else {
            guard let historical = skill.from, let key = SkillSourceKey.normalize(remoteURL: historical) else { return nil }
            return .init(kind: .git, location: key.displayString, relativePath: nil, revision: skill.commit)
        }
        let revision = skill.commit ?? source.ref
        switch source.kind {
        case "folder":
            guard let dir = source.dir, FS.absolute(dir) else { return nil }
            return .init(kind: .folder, location: dir, relativePath: source.path, revision: revision)
        case "git", "github":
            guard let repo = source.repo else { return nil }
            let remote = source.kind == "github" ? "https://github.com/" + repo : repo
            let cleaned = remote.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? remote
            guard let key = SkillSourceKey.normalize(remoteURL: cleaned) else { return nil }
            return .init(kind: source.kind == "github" ? .github : .git, location: key.displayString,
                         relativePath: source.path, revision: revision)
        default: return nil
        }
    }

    func original(_ skill: Library.Skill, id: MagpieImport.RecordID, slot: String, duplicate: Bool)
        -> (MagpieImport.OriginalEvidence, [MagpieImport.RuleEvidence]) {
        var gaps: [MagpieImport.Reason] = []
        var candidates: [MagpieImport.OriginalCandidate] = []
        var rules: [MagpieImport.RuleEvidence] = []
        var legacy: MagpieImport.Finding<Bool> = .known(false)
        if duplicate { gaps.append(note(.conflict, "库位被重复记录引用。核对原件", at: slot)) }
        if skill.pending == true || skill.missing?.isEmpty == false || skill.gone?.isEmpty == false {
            gaps.append(note(.incomplete, "旧库记录标注待取回、缺文件或原来源已移除", at: slot))
        }

        let physical: String
        do {
            physical = try disk.resolve(slot)
        } catch {
            let failure = FS.reason(error, at: slot)
            let destination = (try? disk.link(slot)).map { FS.url(FS.destination($0, at: slot)) }
            let reason = MagpieImport.Reason(failure.kind, detail: failure.detail,
                                             locations: failure.locations + (destination.map { [$0] } ?? []))
            if failure.kind == .missing {
                if hasUnverifiedOriginalHint(skill, slot: slot, missingTarget: destination?.path) {
                    gaps.append(note(.insufficientEvidence, "库位或链接目标不存在，旧来源仍待核实", at: slot))
                }
                legacy = gaps.first.map { .unknown($0) } ?? .known(false)
                return (.init(recordID: id, legacyCopy: legacy, candidates: [], gaps: gaps, absence: reason), [])
            }
            return (.init(recordID: id, legacyCopy: .unknown(reason), candidates: [], gaps: gaps + [reason]), [])
        }

        do {
            let stored = FS.contains(physical, in: store)
            let body = try disk.bytes(slot + "/SKILL.md")
            guard !body.isEmpty else { throw FS.Failure.invalid }
            legacy = stored && !gaps.isEmpty ? .unknown(gaps[0]) : .known(stored)
            if !stored {
                let link = try disk.link(slot)
                if link == nil { gaps.append(note(.insufficientEvidence, "旧库技能根已重定向，待核对逐技能链接", at: slot)) }
                let candidate = linkedOriginal(skill, physical: physical, slot: slot, body: body, hasLink: link != nil)
                candidates.append(candidate)
            } else if let mapping = scope.sourceMappings[physical], try disk.link(slot) == nil {
                let mapped = mappedOriginals(mapping, body: body)
                candidates = mapped.candidates
                gaps += mapped.gaps
                if candidates.isEmpty { gaps.append(note(.incomplete, "范围内未能复验来源映射的物理目标", at: slot)) }
            }
            if !duplicate, gaps.isEmpty, candidates.count == 1, let candidate = candidates.first,
               candidate.sourceMatches == .known(true), candidate.relativePathMatches == .known(true),
               candidate.bodyMatches == .known(true), case .known = candidate.reference,
               let text = String(data: body, encoding: .utf8) {
                let lines = text.split(whereSeparator: \.isNewline)
                if lines.first == "---" {
                    let flags = lines.dropFirst().prefix(while: { $0 != "---" })
                    if flags.contains("disable-model-invocation: true") {
                        let explicit = flags.contains("user-invocable: true")
                        rules.append(rule(.original, explicit ? .explicitManualOnly : .implicitDisabled,
                                          explicit ? "已核实原文明确仅允许用户调用" : "原文禁止隐式调用",
                                          path: physical + "/SKILL.md"))
                    }
                }
            }
        } catch {
            let reason = FS.reason(error, at: slot)
            gaps.append(reason)
            legacy = .unknown(reason)
        }
        return (.init(recordID: id, legacyCopy: legacy, candidates: candidates, gaps: gaps), rules)
    }

    private func hasUnverifiedOriginalHint(_ skill: Library.Skill, slot: String, missingTarget: String?) -> Bool {
        if scope.sourceMappings[slot] != nil || history(skill).contains(where: { FS.path($0) != missingTarget }) {
            return true
        }
        guard let source = skill.source ?? skill.shared else { return skill.from != nil }
        guard source.kind == "folder", let dir = source.dir, FS.absolute(dir) else { return true }
        let relative = source.path ?? ""
        return (!relative.isEmpty && !FS.relative(relative)) || FS.path(dir + "/" + relative) != missingTarget
    }

    private func linkedOriginal(_ skill: Library.Skill, physical: String, slot: String, body: Data,
                        hasLink: Bool) -> MagpieImport.OriginalCandidate {
        let unknown = note(.insufficientEvidence, "当前链接仍需核对来源、路径或正文", at: slot)
        let reference: MagpieImport.Finding<MagpieImport.OriginalCandidate.Reference> = hasLink
            ? .known(.libraryLink(target: FS.url(physical))) : .unknown(unknown)
        let comparedBody = try? disk.bytes(physical + "/SKILL.md")
        let bodyMatches: MagpieImport.Finding<Bool> = comparedBody.map { .known($0 == body) } ?? .unknown(unknown)
        if skill.source?.kind == "folder", let dir = skill.source?.dir, FS.absolute(dir) {
            let declared = try? disk.resolve(dir)
            let relative = skill.source?.path ?? ""
            let expected = relative.isEmpty ? declared : (FS.relative(relative) ? declared.map { $0 + "/" + relative } : nil)
            return .init(anchor: .folder(root: FS.url(declared ?? physical), skill: FS.url(physical)),
                         reference: reference, sourceMatches: declared.map { .known(FS.contains(physical, in: $0)) } ?? .unknown(unknown),
                         relativePathMatches: expected.map { .known($0 == physical) } ?? .unknown(unknown), bodyMatches: bodyMatches)
        }
        guard let (checkout, key) = checkout(for: physical) else {
            return .init(anchor: .folder(root: FS.url(physical), skill: FS.url(physical)), reference: reference,
                         sourceMatches: .unknown(unknown), relativePathMatches: .unknown(unknown), bodyMatches: bodyMatches)
        }
        let relative = physical == checkout ? "" : String(physical.dropFirst(checkout.count + 1))
        let expected = skill.source == nil ? nil : sourceHint(skill)
        return .init(anchor: .git(sourceKey: key, checkout: FS.url(checkout), relativePath: relative),
                     reference: reference, sourceMatches: expected.map { .known(key.displayString == $0.location) } ?? .unknown(unknown),
                     relativePathMatches: expected.map { .known(relative == ($0.relativePath ?? "")) } ?? .unknown(unknown),
                     bodyMatches: bodyMatches)
    }

    private func checkout(for path: String) -> (String, SkillSourceKey)? {
        var dir = path
        while disk.roots.contains(where: { FS.contains(dir, in: $0) }), dir != "/" {
            if let config = try? disk.bytes(dir + "/.git/config") {
                let sections = String(decoding: config, as: UTF8.self).components(separatedBy: "\n[")
                let origins = sections.filter { $0.hasPrefix("remote \"origin\"]") || $0.hasPrefix("[remote \"origin\"]") }
                let urls = origins.flatMap { section in
                    section.split(whereSeparator: \.isNewline).dropFirst().compactMap { line -> String? in
                        let fields = line.split(separator: "=", maxSplits: 1)
                        guard fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces) == "url" else { return nil }
                        return fields[1].trimmingCharacters(in: .whitespaces)
                    }
                }
                if urls.count == 1, let key = SkillSourceKey.normalize(remoteURL: urls[0]) { return (dir, key) }
                if urls.isEmpty, !sections.contains(where: { $0.lowercased().contains("include") }) { return (dir, .localPath(dir)) }
                return nil
            }
            if (try? disk.resolve(dir + "/.git")) != nil { return nil }
            dir = FS.parent(dir)
        }
        return nil
    }

    private func mappedOriginals(_ mapping: SourceMappingRecord, body: Data)
        -> (candidates: [MagpieImport.OriginalCandidate], gaps: [MagpieImport.Reason]) {
        let relative = mapping.repositoryRelativePath
        guard relative.isEmpty || FS.relative(relative), let key = SkillSourceKey(registryValue: mapping.skillSourceKey) else { return ([], []) }
        let identity = SkillIdentity(sourceKey: key, repositoryRelativePath: relative)
        let roots = (projectRoots + scope.registeredOriginals.map(\.path)).map(FS.path)
        var failures: [MagpieImport.Reason] = []
        let children = roots.flatMap { root -> [String] in
            do { return try disk.names(root).filter { !$0.hasPrefix(".") }.map { root + "/" + $0 } }
            catch { failures.append(FS.reason(error, at: root)); return [] }
        }
        let managed = scope.managedRecords.filter { $0.skillSourceKey == mapping.skillSourceKey }
        let checkouts = Set(roots + children + managed.map(\.upstreamCheckoutCanonicalPath))
        let candidates: [MagpieImport.OriginalCandidate] = checkouts.sorted().compactMap { dir in
            guard !FS.contains(dir, in: root), let physical = try? disk.resolve(dir), physical == dir,
                  let checkout = checkout(for: physical), checkout.0 == physical, checkout.1 == key else { return nil }
            let expected = relative.isEmpty ? physical : physical + "/" + relative
            do {
                let target = try disk.resolve(expected)
                let bytes = try disk.bytes(target + "/SKILL.md")
                return .init(anchor: .git(sourceKey: key, checkout: FS.url(physical), relativePath: relative),
                             reference: .known(.sourceMapping(target: identity)), sourceMatches: .known(true),
                             relativePathMatches: .known(expected == target), bodyMatches: .known(body == bytes))
            } catch {
                failures.append(FS.reason(error, at: expected))
                return nil
            }
        }
        return (candidates, failures)
    }
}
