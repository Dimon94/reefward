import SwiftUI
import UniformTypeIdentifiers

struct MagpieExportPanel: View {
    @ObservedObject var model: AppModel
    let row: MigrationRow
    let close: () -> Void

    @State private var choosingFolder = false
    @State private var folderAccess: MagpieLibraryAccess?
    @State private var prepared: MagpieExport?
    @State private var errorText: String?
    @State private var reviewingHost: AgentHost?

    private var receipt: MagpieExportReceipt? {
        guard let receipt = model.exportedMagpieOriginal, receipt.export.recordID == row.id else { return nil }
        return receipt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            if let receipt {
                result(receipt)
            } else {
                preview
            }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(DesignTokens.Status.warning)
            }
        }
        .font(DesignTokens.Fonts.caption)
        .padding(DesignTokens.Space.block)
        .frame(maxWidth: .infinity, alignment: .leading)
        .reefwardTintedSurface(DesignTokens.Brand.accent, in: Rectangle())
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder):
                Task { await prepare(in: folder) }
            case .failure(let error):
                prepared = nil
                model.cancelMagpieExport()
                errorText = error.localizedDescription
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            Text("迁出原件").font(DesignTokens.Fonts.rowTitle.weight(.medium))
            if let original = row.record.originalEvidence.legacyDirectory {
                path("旧库原件", original)
            }
            if let prepared {
                path("新位置", prepared.destination)
                DisclosureGroup("查看迁出内容") {
                    ForEach(prepared.manifest.keys.sorted(), id: \.self) { file in
                        Text(file).textSelection(.enabled)
                    }
                }
            }
            Text("旧库原件和现有宿主入口会保留。").foregroundStyle(.secondary)
            HStack {
                Button("选择文件夹…") { choosingFolder = true }
                Spacer()
                Button("取消", action: close)
                Button("迁出原件") {
                    guard let prepared else { return }
                    Task {
                        errorText = nil
                        do {
                            try await model.confirmMagpieExport(prepared)
                        } catch {
                            self.prepared = nil
                            errorText = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(prepared == nil || model.activeRun != nil)
            }
            .disabled(model.activeRun != nil)
        }
    }

    private func result(_ receipt: MagpieExportReceipt) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            Text(receipt.registered ? "已迁出原件" : "原件已迁出，登记未完成")
                .font(DesignTokens.Fonts.rowTitle.weight(.medium))
            path("新位置", receipt.export.destination)
            if let problem = receipt.registrationProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
            }
            if let reviewingHost,
               model.readModel.managedSkill(for: receipt.identity)?.levelsByHost[reviewingHost] != nil {
                Label("\(reviewingHost.displayName) 已接管", systemImage: "checkmark.circle")
            } else if let handoff = model.magpieHandoff, reviewingHost != nil {
                Text(handoff.state.message)
                if !handoff.entries.isEmpty {
                    DisclosureGroup("查看旧入口与读者") {
                        ForEach(handoff.entries, id: \.self) { entry in
                            Text(entry).textSelection(.enabled)
                        }
                    }
                }
                CompatibleReadersDisclosure(model: model, handoff: handoff)
                if handoff.registrationRetry != nil, !handoff.state.canRecheckStop {
                    Button("重试接管登记") { Task { await model.confirmTakeover() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canConfirmTakeover)
                } else if handoff.state.canRecheckStop {
                    Button("复核停发") { Task { await model.recheckMagpieStop() } }
                        .disabled(model.activeRun != nil)
                }
                if case .stopped = handoff.state, handoff.registrationRetry == nil {
                    Button("确认接管") { Task { await model.confirmTakeover() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canConfirmTakeover)
                }
            }
            HStack {
                Button("打开原件") { NSWorkspace.shared.open(receipt.export.destination) }
                if receipt.registered {
                    Menu("核对宿主接管…") {
                        ForEach(AgentHost.allCases, id: \.self) { host in
                            Button(host.displayName) {
                                reviewingHost = host
                                Task { await model.reviewExportedMagpieHandoff(for: host) }
                            }
                            .disabled(model.readModel.managedSkill(for: receipt.identity) != nil ||
                                      model.magpieHandoff?.registrationRetry != nil)
                        }
                    }
                } else {
                    Button("重试登记") { Task { await model.retryMagpieExportRegistration() } }
                }
                Spacer()
                Button("关闭", action: close)
            }
            .disabled(model.activeRun != nil)
        }
    }

    private func path(_ name: String, _ url: URL) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Text(name).foregroundStyle(.secondary)
            Text(url.path).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
        }
    }

    private func prepare(in folder: URL) async {
        errorText = nil
        prepared = nil
        folderAccess = MagpieLibraryAccess(folder)
        do {
            prepared = try await model.prepareMagpieExport(row.id, in: folder)
        } catch {
            errorText = error.localizedDescription
        }
    }
}
