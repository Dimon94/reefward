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
        var legacyBodyDependency: MagpieImport.Reason?
        if duplicate { gaps.append(note(.conflict, "库位被重复记录引用。核对原件", at: slot)) }
        if skill.pending == true || skill.missing?.isEmpty == false || skill.gone?.isEmpty == false {
            gaps.append(note(.incomplete, "旧库记录标注待取回、缺文件或原来源已移除", at: slot))
        }

        let physical: String
        do {
            physical = try disk.resolve(slot)
        } catch {
            let failure = FS.reason(error, at: slot)
            let link = try? disk.link(slot)
            let destination = link.map { FS.url(FS.destination($0, at: slot)) }
            let detail = failure.detail + (link.map { "。旧库位链接文本「\($0)」" } ?? "")
            let reason = MagpieImport.Reason(failure.kind, detail: detail,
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
            let bodyPath = stored ? try disk.resolve(slot + "/SKILL.md") : try independentBodyPath(physical)
            if stored, !FS.contains(bodyPath, in: root) {
                legacyBodyDependency = .init(.insufficientEvidence, detail: "旧库正文依赖库外文件。核对独立原件后重新核实",
                                             locations: [FS.url(slot + "/SKILL.md"), FS.url(bodyPath)])
            }
            let body = try disk.bytes(bodyPath)
            guard !body.isEmpty else { throw FS.Failure.invalid }
            let hasLegacyCopy = stored && legacyBodyDependency == nil
            legacy = hasLegacyCopy && !gaps.isEmpty ? .unknown(gaps[0]) : .known(hasLegacyCopy)
            if !stored {
                let link = try disk.link(slot)
                if link == nil { gaps.append(note(.insufficientEvidence, "旧库技能根已重定向，待核对逐技能链接", at: slot)) }
                let candidate = linkedOriginal(skill, physical: physical, slot: slot, hasLink: link != nil)
                candidates.append(candidate)
            } else if let mapping = scope.sourceMappings[physical], try disk.link(slot) == nil {
                let mapped = mappedOriginals(mapping, body: body)
                candidates = mapped.candidates
                gaps += mapped.gaps
                if candidates.isEmpty { gaps.append(note(.incomplete, "范围内未能复验来源映射的物理目标", at: slot)) }
            }
            if !duplicate, gaps.isEmpty, candidates.count == 1, let candidate = candidates.first,
               candidate.sourceMatches == .known(true), candidate.relativePathMatches == .known(true),
               candidate.bodyMatches == .known(true), case .known = candidate.reference {
                let url = FS.url(bodyPath)
                if let text = String(data: body, encoding: .utf8), let markdown = try? SkillMarkdown(content: text, path: url) {
                    if markdown.disablesModelInvocation {
                        let explicit = markdown.userInvocable
                        rules.append(rule(.original, explicit ? .explicitManualOnly : .implicitDisabled,
                                          explicit ? "已核实原文明确仅允许用户调用" : "原文禁止隐式调用",
                                          path: bodyPath))
                    }
                } else {
                    rules.append(rule(.original, .unresolved, "原文的调用限制无法核实", path: bodyPath, kind: .incomplete))
                }
            }
        } catch {
            let failure = FS.reason(error, at: slot)
            let body = physical + "/SKILL.md"
            let reason: MagpieImport.Reason
            if failure.kind == .outsideScope, FS.contains(physical, in: store), let link = try? disk.link(body) {
                reason = .init(failure.kind, detail: failure.detail + "。旧库正文链接文本「\(link)」",
                               locations: [FS.url(body), FS.url(FS.destination(link, at: body))])
            } else {
                reason = failure
            }
            gaps.append(reason)
            legacy = .unknown(reason)
        }
        return (.init(recordID: id, legacyCopy: legacy, candidates: candidates, gaps: gaps,
                      legacyBodyDependency: legacyBodyDependency,
                      legacyDirectory: legacy == .known(true) ? FS.url(physical) : nil), rules)
    }

    func folderCheckout(for original: Original) -> SourceAnchor? {
        guard case .verified(.folder(_, let skill)) = original,
              scope.managedRecords.contains(where: { matchesManagedPath(skill.path, record: $0) }),
              let (checkout, source) = checkout(for: skill.path) else { return nil }
        let relative = skill.path == checkout ? "" : String(skill.path.dropFirst(checkout.count + 1))
        return .git(sourceKey: source, checkout: FS.url(checkout), relativePath: relative)
    }

    func matchesManagedOriginal(_ anchor: SourceAnchor, record: ManagedSkillRecord) -> Bool {
        guard case .git(let source, let checkout, let relative) = anchor else { return false }
        return source.registryValue == record.skillSourceKey && relative == record.repositoryRelativePath
            && checkout.path == FS.path(record.upstreamCheckoutCanonicalPath)
    }

    private func matchesManagedPath(_ path: String, record: ManagedSkillRecord) -> Bool {
        path == FS.path(record.upstreamCheckoutCanonicalPath + "/" + record.repositoryRelativePath)
    }

    func managedOriginalProblem(_ record: ManagedSkillRecord, original: Original?, folderCheckout: SourceAnchor?,
                                at path: String) -> MagpieImport.Reason? {
        let unknown = note(.insufficientEvidence, "尚未核实本条旧记录的独立原件。核对原件与受管投影的来源", at: path)
        guard case .verified(let anchor) = original else { return unknown }
        let mismatch = note(.conflict, "受管投影与本条旧记录的来源、相对路径或检出不符。核对原件", at: path)
        let gitAnchor: SourceAnchor
        switch anchor {
        case .git:
            gitAnchor = anchor
        case .folder(_, let skill):
            guard matchesManagedPath(skill.path, record: record) else { return mismatch }
            guard let folderCheckout else { return unknown }
            gitAnchor = folderCheckout
        }
        return matchesManagedOriginal(gitAnchor, record: record) ? nil : mismatch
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

    private func linkedOriginal(_ skill: Library.Skill, physical: String, slot: String,
                        hasLink: Bool) -> MagpieImport.OriginalCandidate {
        let unknown = note(.insufficientEvidence, "当前链接仍需核对来源、路径或正文", at: slot)
        let reference: MagpieImport.Finding<MagpieImport.OriginalCandidate.Reference> = hasLink
            ? .known(.libraryLink(target: FS.url(physical))) : .unknown(unknown)
        if skill.source?.kind == "folder", let dir = skill.source?.dir, FS.absolute(dir) {
            let declared = try? disk.resolve(dir)
            let relative = skill.source?.path ?? ""
            let expected = relative.isEmpty ? declared : (FS.relative(relative) ? declared.map { $0 + "/" + relative } : nil)
            return .init(anchor: .folder(root: FS.url(declared ?? physical), skill: FS.url(physical)),
                         reference: reference, sourceMatches: declared.map { .known(FS.contains(physical, in: $0)) } ?? .unknown(unknown),
                         relativePathMatches: expected.map { .known($0 == physical) } ?? .unknown(unknown), bodyMatches: .known(true))
        }
        guard let (checkout, key) = checkout(for: physical) else {
            return .init(anchor: .folder(root: FS.url(physical), skill: FS.url(physical)), reference: reference,
                         sourceMatches: .unknown(unknown), relativePathMatches: .unknown(unknown), bodyMatches: .known(true))
        }
        let relative = physical == checkout ? "" : String(physical.dropFirst(checkout.count + 1))
        let expected = skill.source == nil ? nil : sourceHint(skill)
        return .init(anchor: .git(sourceKey: key, checkout: FS.url(checkout), relativePath: relative),
                     reference: reference, sourceMatches: expected.map { .known(key.displayString == $0.location) } ?? .unknown(unknown),
                     relativePathMatches: expected.map { .known(relative == ($0.relativePath ?? "")) } ?? .unknown(unknown),
                     bodyMatches: .known(true))
    }

    private func independentBodyPath(_ directory: String) throws -> String {
        let path = try disk.resolve(directory + "/SKILL.md")
        guard !FS.contains(path, in: root) else { throw FS.Failure.legacyBody(path) }
        return path
    }

    private func checkout(for path: String) -> (String, SkillSourceKey)? {
        let registered = Set(scope.managedRecords.compactMap { record -> String? in
            let checkout = FS.path(record.upstreamCheckoutCanonicalPath)
            let original = FS.path(checkout + "/" + record.repositoryRelativePath)
            return FS.contains(path, in: original) ? checkout : nil
        })
        var dir = path
        while dir != "/" {
            if disk.roots.contains(where: { FS.contains(dir, in: $0) }) {
                do {
                    _ = try disk.resolve(dir + "/.git", followLeaf: false)
                    return (dir, try checkoutKey(at: dir))
                } catch FS.Failure.missing {
                } catch {
                    return nil
                }
            } else if registered.contains(dir) {
                guard let key = try? checkoutKey(at: dir) else { return nil }
                return (dir, key)
            }
            dir = FS.parent(dir)
        }
        return nil
    }

    private func checkoutKey(at directory: String) throws -> SkillSourceKey {
        let path = directory + "/.git/config"
        let config = try disk.bytes(path, within: path)
        let sections = String(decoding: config, as: UTF8.self).components(separatedBy: "\n[")
        let origins = sections.filter { $0.hasPrefix("remote \"origin\"]") || $0.hasPrefix("[remote \"origin\"]") }
        let urls = origins.flatMap { section in
            section.split(whereSeparator: \.isNewline).dropFirst().compactMap { line -> String? in
                let fields = line.split(separator: "=", maxSplits: 1)
                guard fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces) == "url" else { return nil }
                return fields[1].trimmingCharacters(in: .whitespaces)
            }
        }
        if urls.count == 1, let key = SkillSourceKey.normalize(remoteURL: urls[0]) { return key }
        if urls.isEmpty, !sections.contains(where: { $0.lowercased().contains("include") }) { return .localPath(directory) }
        throw FS.Failure.invalid
    }

    private func mappedOriginals(_ mapping: SourceMappingRecord, body: Data)
        -> (candidates: [MagpieImport.OriginalCandidate], gaps: [MagpieImport.Reason]) {
        let relative = mapping.repositoryRelativePath
        guard relative.isEmpty || FS.relative(relative), let key = SkillSourceKey(registryValue: mapping.skillSourceKey) else { return ([], []) }
        let identity = SkillIdentity(sourceKey: key, repositoryRelativePath: relative)
        let roots = projectRoots.map(FS.path)
        let discovered = (scope.discoveredCheckouts ?? []).map(FS.path).filter { dir in
            roots.contains { FS.contains(dir, in: $0) }
        }
        let registered = scope.managedRecords.filter {
            $0.skillSourceKey == mapping.skillSourceKey && $0.repositoryRelativePath == relative
        }.map { FS.path($0.upstreamCheckoutCanonicalPath) }
        var failures: [MagpieImport.Reason] = []
        if !roots.isEmpty && scope.discoveredCheckouts == nil {
            failures.append(note(.incomplete, "项目发现结果不完整。完成扫描后重新打开预览"))
        }
        let candidates: [MagpieImport.OriginalCandidate] = Set(discovered + registered).sorted().compactMap { dir in
            guard !FS.contains(dir, in: root) else { return nil }
            let expected = FS.path(dir + "/" + relative)
            do {
                let actualKey = try checkoutKey(at: dir)
                guard actualKey == key else { return nil }
                let target = try disk.resolve(expected)
                let bytes = try disk.bytes(independentBodyPath(target))
                return .init(anchor: .git(sourceKey: key, checkout: FS.url(dir), relativePath: relative),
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
