import Foundation

enum DeveloperTools {
    static let requirement = "添加和更新技能，需要先安装 Apple 的命令行工具。"

    static func isInstalled() async -> Bool {
        await withCheckedContinuation { continuation in
            let process = xcodeSelect("-p")
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }

    static func requestInstall() throws {
        try xcodeSelect("--install").run()
    }

    private static func xcodeSelect(_ argument: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = [argument]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}
