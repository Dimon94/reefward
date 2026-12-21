import SwiftUI
import UniformTypeIdentifiers

struct AntigravityRequestObserverView<ResetKey: Equatable>: View {
    enum PathDisplay {
        case full
        case fileName
    }

    private struct RequestSelection {
        let id = UUID()
        let file: URL
    }

    @ObservedObject var model: AppModel
    let feedbackScope: ActionFeedbackScope
    var title: String?
    let emptyText: String
    let loadingText: String
    var showsTimestamp: Bool
    var pathDisplay: PathDisplay
    var footerNote: String?
    let resetKey: ResetKey

    @State private var showsImporter = false
    @State private var selection: RequestSelection?
    @State private var requestResult: Result<AntigravityRequestObservation, AntigravityRequestFailure>?

    init(
        model: AppModel,
        feedbackScope: ActionFeedbackScope = .mainWindow,
        title: String? = nil,
        emptyText: String,
        loadingText: String,
        showsTimestamp: Bool = false,
        pathDisplay: PathDisplay = .full,
        footerNote: String? = nil,
        resetKey: ResetKey
    ) {
        self._model = ObservedObject(wrappedValue: model)
        self.feedbackScope = feedbackScope
        self.title = title
        self.emptyText = emptyText
        self.loadingText = loadingText
        self.showsTimestamp = showsTimestamp
        self.pathDisplay = pathDisplay
        self.footerNote = footerNote
        self.resetKey = resetKey
    }

    private var isReading: Bool { selection != nil && requestResult == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            if let title {
                Text(title).font(DesignTokens.Fonts.heading)
            }
            switch requestResult {
            case .success(let observation):
                Text(observation.rulePresent ? "个人短规则已进入请求" : "个人短规则未进入请求")
                switch observation.indexStatus {
                case .included: Text("普通索引已进入技能段")
                case .trimmed: Text("普通索引已被预算裁剪")
                case .notListed: Text("普通索引未列入技能段")
                }
                if showsTimestamp {
                    if let time = observation.requestedAt {
                        Text("请求时间 \(time.formatted(date: .abbreviated, time: .standard))")
                    } else {
                        Text("请求时间未知")
                    }
                }
                sourceLine(for: observation)
            case .failure(let failure):
                Text(failure.localizedDescription).foregroundStyle(DesignTokens.Status.error)
            case nil:
                Text(isReading ? loadingText : emptyText).foregroundStyle(.secondary)
            }
            if let footerNote {
                HStack {
                    Text(footerNote).foregroundStyle(.secondary)
                    Spacer()
                    importButton
                }
            } else {
                importButton
            }
        }
        .onChange(of: resetKey) {
            selection = nil
            requestResult = nil
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url):
                model.feedback.dismiss(
                    dedupeKey: ActionFeedbackImportContext.antigravityRequest.dedupeKey,
                    in: feedbackScope
                )
                selection = RequestSelection(file: url)
            case .failure(let error):
                model.feedback.presentFileImportError(
                    error,
                    context: .antigravityRequest,
                    scope: feedbackScope,
                    retry: { showsImporter = true }
                )
            }
        }
        .task(id: selection?.id) {
            guard let capture = selection?.file else { return }
            requestResult = nil
            let scoped = capture.startAccessingSecurityScopedResource()
            defer { if scoped { capture.stopAccessingSecurityScopedResource() } }
            let result = await model.inspectAntigravityRequestResult(at: capture)
            guard !Task.isCancelled else { return }
            requestResult = result
        }
    }

    @ViewBuilder
    private func sourceLine(for observation: AntigravityRequestObservation) -> some View {
        switch pathDisplay {
        case .full:
            Text("\(observation.source.path) · 请求 \(observation.requestIndex)")
                .textSelection(.enabled)
        case .fileName:
            Text("\(observation.source.lastPathComponent) · 请求 \(observation.requestIndex)")
        }
    }

    private var importButton: some View {
        Button("选择 Antigravity 会话记录…") { showsImporter = true }
            .disabled(isReading)
    }
}

extension AntigravityRequestObserverView where ResetKey == Int {
    init(
        model: AppModel,
        feedbackScope: ActionFeedbackScope = .mainWindow,
        title: String? = nil,
        emptyText: String,
        loadingText: String,
        showsTimestamp: Bool = false,
        pathDisplay: PathDisplay = .full,
        footerNote: String? = nil
    ) {
        self.init(
            model: model,
            feedbackScope: feedbackScope,
            title: title,
            emptyText: emptyText,
            loadingText: loadingText,
            showsTimestamp: showsTimestamp,
            pathDisplay: pathDisplay,
            footerNote: footerNote,
            resetKey: 0
        )
    }
}
