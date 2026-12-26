import Charts
import SwiftUI

enum LoadTokenText {
    static func amount(_ n: Int) -> String {
        if n >= 10_000 {
            return "\(Int((Double(n) / 10_000).rounded())) 万"
        }
        return n.formatted()
    }
}

struct LoadReportRow: View {
    let report: LoadReport
    let open: () -> Void

    private var text: String {
        "近 30 天少加载约 \(LoadTokenText.amount(report.savedTokens)) token"
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "leaf")
                Text(text)
                Spacer()
                Image(systemName: "chevron.right")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityLabel(text)
        .accessibilityHint("打开少加载报表")
    }
}

struct LoadReportSheet: View {
    let report: LoadReport?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("少加载了多少")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭")
            }
            if let report, report.hasData {
                content(report)
            } else {
                Text("还没有可计算的启动记录。用 AI 开几次会话后再来看。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(width: 520)
    }

    @ViewBuilder
    private func content(_ report: LoadReport) -> some View {
        let amount = LoadTokenText.amount(report.savedTokens)
        Text("近 30 天，AI 启动时少加载约 \(amount) token")
            .font(.system(size: 15, weight: .semibold))
        Text("比全部设为「常驻自动」少 \(Int((report.ratio * 100).rounded()))%")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        Chart {
            ForEach(report.days) { day in
                BarMark(
                    x: .value("日期", day.day, unit: .day),
                    y: .value("token", day.actualTokens)
                )
                .foregroundStyle(by: .value("类型", "实际加载"))
                BarMark(
                    x: .value("日期", day.day, unit: .day),
                    y: .value("token", day.savedTokens)
                )
                .foregroundStyle(by: .value("类型", "少加载"))
            }
        }
        .chartForegroundStyleScale([
            "实际加载": Color.secondary.opacity(0.35),
            "少加载": Color.accentColor,
        ])
        .chartXAxis(.hidden)
        .frame(height: 120)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("近 30 天少加载约 \(amount) token")
        HStack {
            Text("\(report.days.count - 1) 天前")
            Spacer()
            Text("今天")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        Text("每次启动加载（全部常驻 → 现在）")
            .font(.system(size: 12, weight: .semibold))
        ForEach(report.hosts) { row in
            HStack(spacing: 8) {
                HostLogo(host: row.host)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.host.displayName)
                        .font(.system(size: 13))
                    Text(row.startups.map { "近 30 天启动 \($0) 次" } ?? "读不到启动次数，未计入合计")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Text("\(row.baselinePerStartup.formatted()) → \(row.actualPerStartup.formatted())")
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Text("只算启动时那一次加载。会话内容只在本机读取，不保存、不上传。")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
