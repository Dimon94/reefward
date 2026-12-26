import AppKit
import SwiftUI

extension CheckoutCardReadModel {
    var summary: String {
        if isChecking { return "正在检查…" }
        if facts.dirty.isDirty { return "本地有未提交修改 · 暂停更新" }
        if state == .updateAvailable, case .behindOnly(let count) = facts.relativePosition {
            return "可安全更新（\(count) 个新提交）"
        }
        return state.displayName
    }
}

struct SkillReaderSelection {
    let node: SkillDirectoryNode
    let name: String
}

struct SkillFileReader: View {
    @ObservedObject var model: AppModel
    let selection: SkillReaderSelection
    let close: () -> Void
    let update: (SkillDirectoryEntry, String) -> Void
    @State private var files: [SkillFileReadModel] = []
    @State private var selected: SkillFileReadModel?
    @State private var fields: [(key: String, value: String)] = []
    @State private var contents: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                Text(selection.name).font(DesignTokens.Fonts.panelTitle)
                if !files.isEmpty {
                    Menu(selected?.name ?? "选择文件") {
                        ForEach(files) { file in
                            Button(file.name) { select(file) }
                        }
                    }
                    .fixedSize().accessibilityLabel("选择文件").accessibilityValue(selected?.name ?? "")
                }
                Spacer()
                Label("只读", systemImage: "lock").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                Button("关闭", systemImage: "xmark") { close() }
                    .labelStyle(.iconOnly).keyboardShortcut(.cancelAction)
            }
            ActionFeedbackBannerStack(feedback: model.feedback, scope: .skillReader)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
                    if selected?.name == "SKILL.md" {
                        Grid(alignment: .topLeading, horizontalSpacing: DesignTokens.Space.section, verticalSpacing: DesignTokens.Space.row) {
                            ForEach(fields.indices, id: \.self) { index in
                                metadata(fields[index].key, fields[index].value)
                            }
                            if case .skill(let identity) = selection.node {
                                metadata("来源", identity.sourceKey.displayString)
                                metadata("仓内路径", identity.repositoryRelativePath.isEmpty ? "仓库根目录" : identity.repositoryRelativePath)
                                ForEach(model.readModel.checkoutCards(for: identity.sourceKey)) { card in
                                    metadata("Git", gitSummary(card))
                                }
                            }
                        }
                        Divider()
                    }
                    if let contents, let selected {
                        if ["md", "markdown"].contains((selected.name as NSString).pathExtension.lowercased()) {
                            MarkdownBody(source: contents)
                        } else {
                            Text(verbatim: contents).font(DesignTokens.Fonts.markdown)
                        }
                    } else {
                        Text("无法读取文件。请检查上游目录和文件权限。").foregroundStyle(.secondary)
                    }
                    DisclosureGroup("安装位置与维护详情") {
                        details.padding(.vertical, DesignTokens.Space.block)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, DesignTokens.Space.block)
            }
            Divider()
            if let selected {
                HStack {
                    Text(verbatim: selected.canonicalPath)
                        .font(DesignTokens.Fonts.evidence).textSelection(.enabled)
                    Spacer()
                    Button(copied ? "已复制" : "复制路径", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(selected.canonicalPath, forType: .string)
                    }
                    Button("在 Finder 中显示", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: selected.canonicalPath)])
                    }
                }.controlSize(.small)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(maxWidth: DesignTokens.Size.readerWidth, maxHeight: DesignTokens.Size.readerHeight)
        .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            files = model.skillFiles(for: selection.node)
            if let first = files.first { select(first) }
        }
        .onDisappear {
            model.feedback.dismissAll(in: .skillReader)
        }
    }

    private func metadata(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: key).foregroundStyle(.secondary)
            Text(verbatim: value)
        }.font(DesignTokens.Fonts.caption)
    }

    private func gitSummary(_ card: CheckoutCardReadModel) -> String {
        let head: String
        switch card.facts.head {
        case .branch(let name, _): head = name
        case .detached(let sha): head = sha
        case nil: head = "HEAD 未知"
        }
        return "\(card.id) · \(head) · \(card.summary)"
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            switch selection.node {
            case .skill(let id):
                if let collision = model.readModel.nameCollision(for: id) { NameCollisionBlock(collision: collision) }
                if let entry = model.readModel.skillEntry(for: id) {
                    InstallationsBlock(installations: entry.installations, deleteMapping: deleteMapping)
                    ForEach(model.readModel.checkoutCards(for: id.sourceKey)) { card in
                        let containsSkill = model.readModel.sourceItem(for: id.sourceKey)?
                            .skills(atCheckoutCanonicalPath: card.id).contains { $0.id == id } == true
                        CheckoutCard(checkout: card, canStartUpdate: model.canStartUpdateRun && containsSkill,
                                     updateDisabledReason: containsSkill ? model.updateRunDisabledReason : "此检出不包含该技能。",
                                     isPreparingUpdate: model.activeRun == .updatePreparing,
                                     startUpdate: { _ in update(entry, card.id) })
                    }
                }
            case .unattributedInstallation(let id):
                if let collision = model.readModel.nameCollision(forUnattributedInstallationID: id) { NameCollisionBlock(collision: collision) }
                if let item = model.readModel.unattributedItem(for: id) { InstallationsBlock(installations: item.installations) }
            case .source, .invalidMapping:
                EmptyView()
            }
        }
    }

    private func deleteMapping(_ path: String) async {
        _ = await model.deleteSourceMapping(
            installationCanonicalPath: path,
            feedbackScope: .skillReader,
            retry: {
                Task {
                    await deleteMapping(path)
                }
            }
        )
    }

    private func select(_ file: SkillFileReadModel) {
        selected = file
        copied = false
        contents = model.readSkillFile(named: file.name, for: selection.node)
        if file.name == "SKILL.md" {
            fields = []
            guard let contents else { return }
            let lines = contents.components(separatedBy: .newlines)
            guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return }
            for line in lines[1..<end] {
                if line.first?.isWhitespace == false, let colon = line.firstIndex(of: ":") {
                    fields.append((String(line[..<colon]), String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
                } else if !fields.isEmpty {
                    fields[fields.count - 1].value += "\n" + line
                }
            }
            self.contents = lines.dropFirst(end + 1).joined(separator: "\n")
        }
    }
}

private struct MarkdownBody: View {
    let source: String

    var body: some View {
        if let formatted = try? AttributedString(markdown: source) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                ForEach(Array(formatted.runs[\.presentationIntent].enumerated()), id: \.offset) { _, run in
                    let (intent, range) = run
                    let kinds = intent?.components.map(\.kind) ?? []
                    let text = Text(AttributedString(formatted[range]))
                    if case .header(let level) = kinds.first {
                        text.font(level == 1 ? DesignTokens.Fonts.panelTitle : DesignTokens.Fonts.heading)
                    } else if case .codeBlock = kinds.first {
                        text.font(DesignTokens.Fonts.markdown).padding(DesignTokens.Space.block)
                            .reefwardNestedSurface(.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
                    } else if let ordinal = kinds.compactMap({ kind -> Int? in
                        if case .listItem(let number) = kind { return number }
                        return nil
                    }).first {
                        HStack(alignment: .firstTextBaseline) {
                            Text(kinds.contains(.orderedList) ? "\(ordinal)." : "•")
                            text
                        }
                    } else {
                        text
                    }
                }
            }
        } else {
            Text(verbatim: source)
        }
    }
}
