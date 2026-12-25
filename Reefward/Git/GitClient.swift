import Darwin
import Foundation
import os

// L3 COORD: Reefward/Git/GitClient.swift
// POS: Git 模块（ADR-0009 §4）。owns Git 子进程 seam 与正交 Checkout Git Fact。
//      does not own Checkout Git State 与 Eligible Update 裁决。
// TEST: repo://ReefwardTests/GitEligibilityTests.swift（真实 scratch Git 与非交互失败）。

enum GitInspectionFailure: Equatable, Sendable {
    case notAWorkTree
    case launchFailed
    case timedOut
    case commandFailed(exitCode: Int32, stderr: String)
}

enum GitHead: Equatable, Sendable {
    case branch(name: String, sha: String)
    case detached(sha: String)

    var branchName: String? {
        if case .branch(let name, _) = self { return name }
        return nil
    }

    var sha: String {
        switch self {
        case .branch(_, let sha), .detached(let sha): return sha
        }
    }
}

struct GitUpstream: Equatable, Sendable {
    let ref: String
    let remoteName: String
    let remoteURL: String?
    let sha: String?

    init(ref: String, remoteName: String, remoteURL: String?, sha: String? = nil) {
        self.ref = ref
        self.remoteName = remoteName
        self.remoteURL = remoteURL
        self.sha = sha
    }
}

enum GitOperation: String, Hashable, Sendable {
    case merge
    case rebase
    case cherryPick
}

struct GitDirtyFacts: Equatable, Sendable {
    let staged: Bool
    let unstaged: Bool
    let untracked: Bool
    let unmerged: Bool
    let submodule: Bool
    let operations: Set<GitOperation>

    static let clean = GitDirtyFacts()

    init(
        staged: Bool = false,
        unstaged: Bool = false,
        untracked: Bool = false,
        unmerged: Bool = false,
        submodule: Bool = false,
        operations: Set<GitOperation> = []
    ) {
        self.staged = staged
        self.unstaged = unstaged
        self.untracked = untracked
        self.unmerged = unmerged
        self.submodule = submodule
        self.operations = operations
    }

    var isDirty: Bool {
        staged || unstaged || untracked || unmerged || submodule || !operations.isEmpty
    }
}

enum GitRelativePosition: Equatable, Sendable {
    case unknown
    case upToDate
    case aheadOnly(Int)
    case behindOnly(Int)
    case diverged(ahead: Int, behind: Int)
}

struct GitWorktree: Equatable, Sendable {
    let path: String
    let branch: String?
}

struct CheckoutGitFacts: Equatable, Sendable {
    let checkoutPath: String
    let gitCommonDirectory: String?
    let head: GitHead?
    let originRemoteURL: String?
    let upstream: GitUpstream?
    let dirty: GitDirtyFacts
    let relativePosition: GitRelativePosition
    let worktrees: [GitWorktree]
    let siblingBranchConflict: Bool
    let inspectionFailure: GitInspectionFailure?

    func withRelativePosition(_ relativePosition: GitRelativePosition) -> CheckoutGitFacts {
        CheckoutGitFacts(
            checkoutPath: checkoutPath,
            gitCommonDirectory: gitCommonDirectory,
            head: head,
            originRemoteURL: originRemoteURL,
            upstream: upstream,
            dirty: dirty,
            relativePosition: relativePosition,
            worktrees: worktrees,
            siblingBranchConflict: siblingBranchConflict,
            inspectionFailure: inspectionFailure
        )
    }
}

enum GitInspectionScope: Sendable {
    case localOnly
    case afterSuccessfulCheck
}

struct GitCommitEntry: Equatable, Sendable {
    let shortHash: String
    let subject: String
    let authorDate: String
}

struct GitChangedFileStat: Equatable, Sendable {
    let path: String
    let insertions: Int?
    let deletions: Int?
    let status: String
}

struct GitChangeSummary: Equatable, Sendable {
    let commits: [GitCommitEntry]
    let changedFiles: [GitChangedFileStat]
}

protocol GitInspecting: Sendable {
    func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts
    func inspectChanges(
        at checkoutPath: String,
        currentHeadSHA: String,
        targetSHA: String,
        maxCommits: Int
    ) async throws -> GitChangeSummary
    func commonGitDir(at path: String) async -> String?
}

extension GitInspecting {
    func inspectChanges(
        at checkoutPath: String,
        currentHeadSHA: String,
        targetSHA: String,
        maxCommits: Int = 20
    ) async throws -> GitChangeSummary {
        GitChangeSummary(commits: [], changedFiles: [])
    }

    func commonGitDir(at path: String) async -> String? { nil }
}

// L4 IN: fetch 接收同一 upstream 的 remote/ref；fastForward 接收 Git 返回的完整精确 SHA。
// OUT: fetch 只移动单个 remote-tracking ref；fastForward 只对目标工作树执行 ff-only；
//      terminateInFlight 尽力终止本进程登记的在途 Git 子进程。
// INVARIANT: 全部命令非交互并屏蔽 hooks；不改 Git 配置，不 reset/force/stash/checkout。
// FAIL: 非交互失败抛 GitCommandError；caller 决定恢复语义。
// TEST: repo://ReefwardTests/GitEligibilityTests.swift（单分支 fetch、精确 SHA ff、hook 屏蔽）。
protocol GitExecuting: Sendable {
    func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws
    func fastForward(to targetSHA: String, at checkoutPath: String) async throws
    func terminateInFlight()
    func stagePublicRepository(_ address: PublicGitAddress, at directory: URL) async throws -> StagedCheckout
}

extension GitExecuting {
    func terminateInFlight() {}
    func stagePublicRepository(_ address: PublicGitAddress, at directory: URL) async throws -> StagedCheckout {
        throw PublicCheckoutError.unreachable
    }
}

enum RemoteTransport: Equatable, Sendable {
    case https
    case ssh
}

enum RemoteCredentialMode: Equatable, Sendable {
    case anonymous
    case httpsSystemCredentials
    case sshSystemCredentials
}

struct PublicGitAddress: Equatable, Sendable {
    let url: URL
    let cloneTarget: String
    let transport: RemoteTransport
    let sourceKey: SkillSourceKey
    let branch: String?
    let subpath: String?

    init(_ input: String) throws {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw PublicCheckoutError.invalidAddress }
        if !raw.contains("://") {
            if raw.contains(":") {
                let first = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard first.count == 2 else { throw PublicCheckoutError.invalidAddress }
                let target = String(first[0])
                let rawPath = String(first[1])
                guard !rawPath.isEmpty,
                      !rawPath.hasPrefix(":"),
                      !rawPath.hasPrefix("-"),
                      !rawPath.contains("?"),
                      !rawPath.contains("#"),
                      !rawPath.contains(where: \.isWhitespace) else {
                    throw PublicCheckoutError.invalidAddress
                }
                let pathSegments = rawPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                guard !pathSegments.isEmpty,
                      !pathSegments.contains("."),
                      !pathSegments.contains("..") else {
                    throw PublicCheckoutError.invalidAddress
                }
                let userHost = target.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
                guard userHost.count == 2 else { throw PublicCheckoutError.invalidAddress }
                let user = String(userHost[0])
                let host = String(userHost[1])
                guard !user.isEmpty, !host.isEmpty,
                      !user.hasPrefix("-"), !host.hasPrefix("-"),
                      !user.contains("/"), !host.contains("/"), !host.contains("@"),
                      !user.contains(where: \.isWhitespace),
                      !host.contains(where: \.isWhitespace) else {
                    throw PublicCheckoutError.invalidAddress
                }
                var components = URLComponents()
                components.scheme = "ssh"
                components.user = user
                components.host = host
                components.path = rawPath.hasPrefix("/") ? rawPath : "/" + rawPath
                guard let url = components.url,
                      let key = SkillSourceKey.normalize(remoteURL: raw) else {
                    throw PublicCheckoutError.invalidAddress
                }
                self.url = url
                self.cloneTarget = raw
                self.transport = .ssh
                self.sourceKey = key
                self.branch = nil
                self.subpath = nil
                return
            }
            let segments = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard segments.count == 2, Self.isValidGitHubOwner(segments[0]) else {
                throw PublicCheckoutError.invalidAddress
            }
            var repo = segments[1]
            if repo.lowercased().hasSuffix(".git") { repo.removeLast(4) }
            guard Self.isValidGitHubRepo(repo),
                  let url = URL(string: "https://github.com/\(segments[0])/\(repo).git"),
                  let key = SkillSourceKey.normalize(remoteURL: url.absoluteString) else {
                throw PublicCheckoutError.invalidAddress
            }
            self.url = url
            self.cloneTarget = url.absoluteString
            self.transport = .https
            self.sourceKey = key
            self.branch = nil
            self.subpath = nil
            return
        }
        guard let parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host, !host.isEmpty, !host.hasPrefix("-"),
              parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              let url = parts.url else {
            throw PublicCheckoutError.invalidAddress
        }
        if scheme == "ssh" {
            if let user = parts.user {
                guard !user.isEmpty, !user.hasPrefix("-"),
                      !user.contains(where: \.isWhitespace) else {
                    throw PublicCheckoutError.invalidAddress
                }
            }
            let pathSegments = parts.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard !pathSegments.isEmpty,
                  !pathSegments.contains("."),
                  !pathSegments.contains(".."),
                  let key = SkillSourceKey.normalize(remoteURL: url.absoluteString) else {
                throw PublicCheckoutError.invalidAddress
            }
            self.url = url
            self.cloneTarget = url.absoluteString
            self.transport = .ssh
            self.sourceKey = key
            self.branch = nil
            self.subpath = nil
            return
        }
        guard scheme == "https", parts.user == nil else {
            throw PublicCheckoutError.invalidAddress
        }
        let pathSegments = parts.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if host.lowercased() == "github.com", parts.port == nil, pathSegments.count >= 3, pathSegments[2] == "tree" {
            guard pathSegments.count >= 4, Self.isValidGitHubOwner(pathSegments[0]) else {
                throw PublicCheckoutError.invalidAddress
            }
            var repo = pathSegments[1]
            if repo.lowercased().hasSuffix(".git") { repo.removeLast(4) }
            let parsedBranch = pathSegments[3]
            let remaining = Array(pathSegments.dropFirst(4))
            guard Self.isValidGitHubRepo(repo), !parsedBranch.isEmpty, !parsedBranch.hasPrefix("-"),
                  parsedBranch != ".", parsedBranch != "..",
                  !remaining.contains("."), !remaining.contains(".."),
                  let cloneURL = URL(string: "https://github.com/\(pathSegments[0])/\(repo).git"),
                  let key = SkillSourceKey.normalize(remoteURL: cloneURL.absoluteString) else {
                throw PublicCheckoutError.invalidAddress
            }
            self.url = cloneURL
            self.cloneTarget = cloneURL.absoluteString
            self.transport = .https
            self.sourceKey = key
            self.branch = parsedBranch
            self.subpath = remaining.isEmpty ? nil : remaining.joined(separator: "/")
            return
        }
        guard let key = SkillSourceKey.normalize(remoteURL: url.absoluteString) else {
            throw PublicCheckoutError.invalidAddress
        }
        self.url = url
        self.cloneTarget = url.absoluteString
        self.transport = .https
        self.sourceKey = key
        self.branch = nil
        self.subpath = nil
    }

    private static func isValidGitHubOwner(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix("-") && !value.hasSuffix("-") && value.unicodeScalars.allSatisfy {
            ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90) ||
                ($0.value >= 97 && $0.value <= 122) || $0.value == 45
        }
    }

    private static func isValidGitHubRepo(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.hasPrefix("-") && value.unicodeScalars.allSatisfy {
            ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90) ||
                ($0.value >= 97 && $0.value <= 122) || $0.value == 45 || $0.value == 46 || $0.value == 95
        }
    }
}

enum PublicCheckoutError: LocalizedError, Equatable, Sendable {
    case invalidAddress
    case httpsAuthenticationRequired
    case sshAuthenticationFailed
    case sshHostKeyVerificationFailed(host: String?)
    case unreachable
    case empty
    case landing(String)
    case branchNotFound(String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            "请输入不含凭据的 HTTPS / SSH Git 仓库地址或 GitHub owner/repo 简写。"
        case .httpsAuthenticationRequired:
            "该 HTTPS 仓库需要身份认证，本机 Git 凭据助手未能提供有效凭据。"
        case .sshAuthenticationFailed:
            "SSH 密钥认证失败，无法读取该仓库。"
        case .sshHostKeyVerificationFailed(let host):
            if let host, !host.isEmpty {
                "SSH 主机密钥未验证（\(host)），已拒绝非交互连接。"
            } else {
                "SSH 主机密钥未验证，已拒绝非交互连接。"
            }
        case .unreachable:
            "无法匿名读取或连接仓库。请检查地址、网络连接和仓库访问权限后重试。"
        case .empty:
            "仓库没有提交。请使用包含 Skill 的仓库。"
        case .landing(let path):
            "无法保留检出。请核对位置是否可写或已被占用：\(path)"
        case .branchNotFound(let branch):
            "无法在远程仓库找到分支「\(branch)」。请核对分支名（含斜杠的分支名请改用仓库根地址）后重试。"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .httpsAuthenticationRequired:
            "请先在终端完成系统 Git 凭据登录（如运行 `gh auth login` 或配置 macOS 钥匙串凭据助手），或改用 SSH 地址后重试。"
        case .sshAuthenticationFailed:
            "请确认 SSH 密钥已加入 ssh-agent（如运行 `ssh-add --apple-use-keychain ~/.ssh/id_ed25519`），并使用 `ssh -T git@github.com` 确认仓库访问权限后重试。"
        case .sshHostKeyVerificationFailed(let host):
            if let host, !host.isEmpty {
                "请先在终端将主机指纹写入 `~/.ssh/known_hosts`（如运行 `ssh-keyscan \(host) >> ~/.ssh/known_hosts` 或手动执行一次 `ssh -T git@\(host)` 确认指纹）后重试。"
            } else {
                "请先在终端连接一次目标主机并将公钥指纹写入 `~/.ssh/known_hosts` 后重试。"
            }
        default:
            nil
        }
    }
}

struct StagedCheckout: Equatable, Sendable {
    let temporary: URL
    let destination: URL
    let identity: DiskDirectoryIdentity
    let credentialMode: RemoteCredentialMode

    init(temporary: URL, destination: URL, credentialMode: RemoteCredentialMode = .anonymous) throws {
        let parent = temporary.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard Discovery.resolveCanonical(parent.path) == parent.path else { throw PublicCheckoutError.unreachable }
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        guard let identity = DiskDirectoryIdentity(temporary.path) else { throw PublicCheckoutError.unreachable }
        self.temporary = temporary
        self.destination = destination
        self.identity = identity
        self.credentialMode = credentialMode
    }

    private init(
        temporary: URL,
        destination: URL,
        identity: DiskDirectoryIdentity,
        credentialMode: RemoteCredentialMode
    ) {
        self.temporary = temporary
        self.destination = destination
        self.identity = identity
        self.credentialMode = credentialMode
    }

    func withCredentialMode(_ mode: RemoteCredentialMode) -> StagedCheckout {
        StagedCheckout(
            temporary: temporary,
            destination: destination,
            identity: identity,
            credentialMode: mode
        )
    }

    var stillOwnsTemporary: Bool { DiskDirectoryIdentity(temporary.path) == identity }

    func retain() throws {
        do {
            let parent = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            guard stillOwnsTemporary, Discovery.resolveCanonical(parent.path) == parent.path,
                  renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw PublicCheckoutError.landing(destination.path)
            }
        } catch {
            throw PublicCheckoutError.landing(destination.path)
        }
    }

    func discard() {
        if stillOwnsTemporary { try? FileManager.default.removeItem(at: temporary) }
    }
}

struct GitCommandOutput: Equatable, Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

enum GitCommandError: Error, Equatable, Sendable {
    case launchFailed(String)
    case timedOut(seconds: Double)
    case commandFailed(exitCode: Int32, stderr: String)

    /// Git 在固定 C locale 下报告 index/ref 锁冲突的协议级归一化。
    /// Runs 只消费此事实，不解析原始 stderr，也不把原始输出写入审计。
    var indicatesLockBusy: Bool {
        guard case .commandFailed(_, let stderr) = self else { return false }
        let message = stderr.lowercased()
        return message.contains(".lock") && (
            message.contains("file exists") ||
                message.contains("unable to create") ||
                message.contains("cannot lock ref") ||
                message.contains("could not lock")
        )
    }
}

private final class GitProcessRegistry: Sendable {
    static let shared = GitProcessRegistry()

    private let processes = OSAllocatedUnfairLock(initialState: [UUID: Process]())

    func insert(_ process: Process, id: UUID) {
        processes.withLock { $0[id] = process }
    }

    func remove(id: UUID) {
        processes.withLock { $0[id] = nil }
    }

    func terminateAll() {
        let running = processes.withLock { Array($0.values) }
        for process in running where process.isRunning {
            process.terminate()
        }
    }
}

struct GitClient: GitInspecting, GitExecuting, Sendable {
    static let defaultAllowedProtocols: Set<String> = ["https", "ssh"]

    static let defaultLocalTimeoutSeconds: Double = 3
    static let defaultNetworkTimeoutSeconds: Double = 30

    let timeoutSeconds: Double
    let networkTimeoutSeconds: Double
    let allowedProtocols: Set<String>

    init(
        timeoutSeconds: Double = Self.defaultLocalTimeoutSeconds,
        networkTimeoutSeconds: Double? = nil,
        allowedProtocols: Set<String> = Self.defaultAllowedProtocols
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.networkTimeoutSeconds = networkTimeoutSeconds
            ?? (timeoutSeconds == Self.defaultLocalTimeoutSeconds ? Self.defaultNetworkTimeoutSeconds : timeoutSeconds)
        self.allowedProtocols = allowedProtocols
    }

    func terminateInFlight() {
        GitProcessRegistry.shared.terminateAll()
    }

    func stagePublicRepository(_ address: PublicGitAddress, at directory: URL) async throws -> StagedCheckout {
        let localTimeout = timeoutSeconds
        let remoteTimeout = networkTimeoutSeconds
        return try await Task.detached {
            try Self.stagePublicRepository(
                address,
                at: directory,
                timeoutSeconds: localTimeout,
                networkTimeoutSeconds: remoteTimeout
            ) { arguments, path, timeout, anonymous, allowedProtocols in
                try Self.runGit(
                    arguments,
                    at: path,
                    timeoutSeconds: timeout,
                    anonymous: anonymous,
                    allowedProtocols: allowedProtocols
                )
            }
        }.value
    }

    static func stagePublicRepository(
        _ address: PublicGitAddress,
        at directory: URL,
        timeoutSeconds: Double,
        networkTimeoutSeconds: Double,
        runner: @Sendable ([String], String, Double, Bool, Set<String>) throws -> GitCommandOutput
    ) throws -> StagedCheckout {
        let name = UUID().uuidString
        let previews = directory.appendingPathComponent("SourcePreviews")
        let checkout: StagedCheckout
        do {
            checkout = try StagedCheckout(
                temporary: previews.appendingPathComponent(name),
                destination: directory.appendingPathComponent("Sources").appendingPathComponent(name)
            )
        } catch {
            throw PublicCheckoutError.landing(previews.path)
        }
        do {
            let credentialMode: RemoteCredentialMode
            switch address.transport {
            case .ssh:
                let cloneArguments = Self.cloneArguments(
                    for: address,
                    destinationPath: checkout.temporary.path,
                    anonymous: false
                )
                _ = try runner(cloneArguments, previews.path, networkTimeoutSeconds, false, ["ssh"])
                credentialMode = .sshSystemCredentials
            case .https:
                let anonymousArguments = Self.cloneArguments(
                    for: address,
                    destinationPath: checkout.temporary.path,
                    anonymous: true
                )
                do {
                    _ = try runner(anonymousArguments, previews.path, networkTimeoutSeconds, true, ["https"])
                    credentialMode = .anonymous
                } catch let error as GitCommandError {
                    guard case .commandFailed(_, let stderr) = error,
                          Self.shouldRetryHTTPSWithCredentials(stderr: stderr) else {
                        throw error
                    }
                    try Self.clearDirectoryContents(at: checkout.temporary)
                    let authenticatedArguments = Self.cloneArguments(
                        for: address,
                        destinationPath: checkout.temporary.path,
                        anonymous: false
                    )
                    _ = try runner(authenticatedArguments, previews.path, networkTimeoutSeconds, false, ["https"])
                    credentialMode = .httpsSystemCredentials
                }
            }
            do {
                _ = try runner(
                    ["rev-parse", "--verify", "HEAD"],
                    checkout.temporary.path,
                    timeoutSeconds,
                    true,
                    defaultAllowedProtocols
                )
            } catch {
                throw PublicCheckoutError.empty
            }
            return checkout.withCredentialMode(credentialMode)
        } catch let error as PublicCheckoutError {
            checkout.discard()
            throw error
        } catch let error as GitCommandError {
            checkout.discard()
            throw Self.classifyCheckoutError(error, address: address)
        } catch {
            checkout.discard()
            throw PublicCheckoutError.unreachable
        }
    }

    static func cloneArguments(
        for address: PublicGitAddress,
        destinationPath: String,
        anonymous: Bool
    ) -> [String] {
        var arguments: [String]
        switch address.transport {
        case .ssh:
            arguments = [
                "-c", "protocol.allow=never",
                "-c", "protocol.ssh.allow=always",
                "clone", "--template=", "--no-recurse-submodules"
            ]
        case .https:
            arguments = [
                "-c", "protocol.allow=never",
                "-c", "protocol.https.allow=always"
            ]
            if anonymous {
                arguments += ["-c", "credential.helper="]
            }
            arguments += [
                "-c", "http.followRedirects=initial",
                "clone", "--template=", "--no-recurse-submodules"
            ]
        }
        if let branch = address.branch {
            arguments += ["--branch", branch]
        }
        arguments += ["--", address.cloneTarget, destinationPath]
        return arguments
    }

    static func shouldRetryHTTPSWithCredentials(stderr: String) -> Bool {
        let message = stderr.lowercased()
        return indicatesHTTPSAuthenticationError(message) || message.contains("repository not found")
    }

    static func classifyCheckoutError(_ error: GitCommandError, address: PublicGitAddress) -> PublicCheckoutError {
        guard case .commandFailed(_, let stderr) = error else {
            return .unreachable
        }
        let message = stderr.lowercased()
        if let branch = address.branch,
           message.contains("remote branch") && message.contains("not found") {
            return .branchNotFound(branch)
        }
        switch address.transport {
        case .ssh:
            if indicatesSSHHostKeyFailure(message) {
                return .sshHostKeyVerificationFailed(host: address.url.host)
            }
            if indicatesSSHAuthenticationFailure(message) {
                return .sshAuthenticationFailed
            }
            return .unreachable
        case .https:
            if indicatesHTTPSAuthenticationError(message) {
                return .httpsAuthenticationRequired
            }
            return .unreachable
        }
    }

    private static func indicatesHTTPSAuthenticationError(_ lowercasedStderr: String) -> Bool {
        let indicators = [
            "could not read username",
            "could not read password",
            "terminal prompts disabled",
            "authentication failed",
            "http basic: access denied",
            "returned error: 401",
            "returned error: 403",
            "401 unauthorized",
            "403 forbidden",
            "authorization failed"
        ]
        return indicators.contains { lowercasedStderr.contains($0) }
    }

    private static func indicatesSSHHostKeyFailure(_ lowercasedStderr: String) -> Bool {
        if lowercasedStderr.contains("host key verification failed")
            || lowercasedStderr.contains("remote host identification has changed")
            || lowercasedStderr.contains("are you sure you want to continue connecting")
            || lowercasedStderr.contains("host key is known") {
            return true
        }
        return lowercasedStderr.contains("offending") && lowercasedStderr.contains("key in")
    }

    private static func indicatesSSHAuthenticationFailure(_ lowercasedStderr: String) -> Bool {
        let indicators = [
            "permission denied (publickey",
            "permission denied (",
            "no more authentication methods to try",
            "too many authentication failures",
            "please make sure you have the correct access rights",
            "access denied",
            "authentication failed"
        ]
        if indicators.contains(where: { lowercasedStderr.contains($0) }) {
            return true
        }
        return lowercasedStderr.contains("publickey") && lowercasedStderr.contains("denied")
    }

    private static func clearDirectoryContents(at directory: URL) throws {
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        for entry in entries {
            try FileManager.default.removeItem(at: entry)
        }
    }

    func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
        await Task.detached {
            GitClient.inspect(
                checkoutPath: checkoutPath,
                scope: scope,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
        }.value
    }

    func commonGitDir(at path: String) async -> String? {
        await Task.detached {
            guard let output = try? Self.runGit(
                ["rev-parse", "--path-format=absolute", "--git-common-dir"],
                at: path,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            ) else { return nil }
            let trimmed = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.hasPrefix("/") {
                return URL(fileURLWithPath: trimmed).standardizedFileURL.path
            }
            return URL(fileURLWithPath: path).appendingPathComponent(trimmed).standardizedFileURL.path
        }.value
    }

    // L5 PAIR: upstreamRef 必须以 `remote/` 开头；不匹配时拒绝启动 Git。
    func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {
        let prefix = remote + "/"
        guard upstreamRef.hasPrefix(prefix), upstreamRef.count > prefix.count else {
            throw GitCommandError.commandFailed(exitCode: -1, stderr: "上游分支与 remote 不匹配")
        }
        let branch = upstreamRef.dropFirst(prefix.count)
        let refspec = "+refs/heads/\(branch):refs/remotes/\(upstreamRef)"
        _ = try await Task.detached {
            try GitClient.validateLocalConfig(
                at: checkoutPath,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
            try GitClient.runGit(
                ["-c", "protocol.ext.allow=never", "-c", "remote.\(remote).uploadpack=git-upload-pack",
                 "fetch", "--no-tags", "--", remote, refspec],
                at: checkoutPath,
                timeoutSeconds: networkTimeoutSeconds,
                allowedProtocols: allowedProtocols
            )
        }.value
    }

    static func isValidFullSHA(_ value: String) -> Bool {
        [40, 64].contains(value.count) && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    static func changeLogArguments(currentHeadSHA: String, targetSHA: String, maxCommits: Int) -> [String] {
        let limit = max(1, maxCommits)
        return [
            "log",
            "--no-ext-diff",
            "--no-textconv",
            "-n", "\(limit)",
            "--format=%h%x1f%s%x1f%aI%x1e",
            "\(currentHeadSHA)..\(targetSHA)",
            "--",
        ]
    }

    static func diffNumstatArguments(currentHeadSHA: String, targetSHA: String) -> [String] {
        [
            "diff",
            "--numstat",
            "--no-ext-diff",
            "--no-textconv",
            "-z",
            "\(currentHeadSHA)..\(targetSHA)",
            "--",
        ]
    }

    static func diffNameStatusArguments(currentHeadSHA: String, targetSHA: String) -> [String] {
        [
            "diff",
            "--name-status",
            "--no-ext-diff",
            "--no-textconv",
            "-z",
            "\(currentHeadSHA)..\(targetSHA)",
            "--",
        ]
    }

    func inspectChanges(
        at checkoutPath: String,
        currentHeadSHA: String,
        targetSHA: String,
        maxCommits: Int = 20
    ) async throws -> GitChangeSummary {
        guard Self.isValidFullSHA(currentHeadSHA), Self.isValidFullSHA(targetSHA) else {
            throw GitCommandError.commandFailed(exitCode: -1, stderr: "提交 SHA 不是完整 Git 对象名")
        }
        return try await Task.detached {
            try GitClient.validateLocalConfig(
                at: checkoutPath,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
            let logOutput = try GitClient.runGit(
                GitClient.changeLogArguments(
                    currentHeadSHA: currentHeadSHA,
                    targetSHA: targetSHA,
                    maxCommits: maxCommits
                ),
                at: checkoutPath,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
            let numstatOutput = try GitClient.runGit(
                GitClient.diffNumstatArguments(
                    currentHeadSHA: currentHeadSHA,
                    targetSHA: targetSHA
                ),
                at: checkoutPath,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
            let nameStatusOutput = try GitClient.runGit(
                GitClient.diffNameStatusArguments(
                    currentHeadSHA: currentHeadSHA,
                    targetSHA: targetSHA
                ),
                at: checkoutPath,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
            return GitChangeSummary(
                commits: GitClient.parseCommitLog(logOutput.stdout),
                changedFiles: GitClient.parseDiffStats(
                    numstat: numstatOutput.stdout,
                    nameStatus: nameStatusOutput.stdout
                )
            )
        }.value
    }

    static func parseCommitLog(_ output: String) -> [GitCommitEntry] {
        output.split(separator: "\u{1e}", omittingEmptySubsequences: true).compactMap { rawRecord in
            let record = rawRecord.trimmingCharacters(in: .newlines)
            guard !record.isEmpty else { return nil }
            let fields = record.split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, !fields[0].isEmpty else { return nil }
            return GitCommitEntry(shortHash: fields[0], subject: fields[1], authorDate: fields[2])
        }
    }

    static func parseDiffStats(numstat: String, nameStatus: String) -> [GitChangedFileStat] {
        var statusByPath: [String: String] = [:]
        let statusFields = nameStatus.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var statusIndex = 0
        while statusIndex < statusFields.count {
            let token = statusFields[statusIndex]
            if token.isEmpty {
                statusIndex += 1
                continue
            }
            if token.hasPrefix("R") || token.hasPrefix("C") {
                guard statusIndex + 2 < statusFields.count else { break }
                let newPath = statusFields[statusIndex + 2]
                statusByPath[newPath] = String(token.prefix(1))
                statusIndex += 3
            } else {
                guard statusIndex + 1 < statusFields.count else { break }
                let path = statusFields[statusIndex + 1]
                statusByPath[path] = token
                statusIndex += 2
            }
        }

        var result: [GitChangedFileStat] = []
        let numstatFields = numstat.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var numstatIndex = 0
        while numstatIndex < numstatFields.count {
            let entry = numstatFields[numstatIndex]
            if entry.isEmpty {
                numstatIndex += 1
                continue
            }
            let columns = entry.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard columns.count == 3 else {
                numstatIndex += 1
                continue
            }
            let insertions = Int(columns[0])
            let deletions = Int(columns[1])
            let path: String
            if columns[2].isEmpty {
                guard numstatIndex + 2 < numstatFields.count else { break }
                path = numstatFields[numstatIndex + 2]
                numstatIndex += 3
            } else {
                path = columns[2]
                numstatIndex += 1
            }
            guard !path.isEmpty else { continue }
            result.append(GitChangedFileStat(
                path: path,
                insertions: insertions,
                deletions: deletions,
                status: statusByPath[path] ?? "M"
            ))
        }
        return result
    }

    // L5 PARAM: targetSHA 只接受 40/64 位十六进制完整对象名，拒绝 ref 与类选项输入。
    func fastForward(to targetSHA: String, at checkoutPath: String) async throws {
        guard Self.isValidFullSHA(targetSHA) else {
            throw GitCommandError.commandFailed(exitCode: -1, stderr: "目标 SHA 不是完整 Git 对象名")
        }
        _ = try await Task.detached {
            try GitClient.validateLocalConfig(
                at: checkoutPath,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
            try GitClient.runGit(
                ["merge", "--ff-only", "--", targetSHA],
                at: checkoutPath,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
        }.value
    }

    private static func inspect(
        checkoutPath: String,
        scope: GitInspectionScope,
        timeoutSeconds: Double,
        allowedProtocols: Set<String>
    ) -> CheckoutGitFacts {
        let canonicalPath = canonical(checkoutPath)
        let revParseResult = OSAllocatedUnfairLock<Result<GitCommandOutput, any Error>?>(initialState: nil)
        let configResult = OSAllocatedUnfairLock<Result<[String: String], any Error>?>(initialState: nil)
        let initialGroup = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        initialGroup.enter()
        queue.async {
            let result = Result<GitCommandOutput, any Error> {
                try runGit(
                    [
                        "rev-parse",
                        "--show-toplevel",
                        "--git-common-dir",
                        "--git-path", "MERGE_HEAD",
                        "--git-path", "rebase-merge",
                        "--git-path", "rebase-apply",
                        "--git-path", "CHERRY_PICK_HEAD",
                    ],
                    at: canonicalPath,
                    timeoutSeconds: timeoutSeconds,
                    allowedProtocols: allowedProtocols
                )
            }
            revParseResult.withLock { $0 = result }
            initialGroup.leave()
        }
        initialGroup.enter()
        queue.async {
            let result = Result<[String: String], any Error> {
                try validateLocalConfig(
                    at: canonicalPath,
                    timeoutSeconds: timeoutSeconds,
                    allowedProtocols: allowedProtocols
                )
            }
            configResult.withLock { $0 = result }
            initialGroup.leave()
        }
        initialGroup.wait()

        let revParseLines: [String]
        do {
            let revParseOutput = try revParseResult.withLock { $0! }.get().stdout
            revParseLines = revParseOutput
                .trimmingCharacters(in: .newlines)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
        } catch let error as GitCommandError {
            let failure: GitInspectionFailure
            if case .commandFailed = error {
                failure = .notAWorkTree
            } else {
                failure = inspectionFailure(from: error)
            }
            return failedFacts(path: canonicalPath, failure: failure)
        } catch {
            return failedFacts(path: canonicalPath, failure: .launchFailed)
        }

        do {
            guard revParseLines.count == 6 else {
                throw GitCommandError.commandFailed(exitCode: 0, stderr: "Git 路径为空")
            }
            let topLevel = revParseLines[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !topLevel.isEmpty else {
                throw GitCommandError.commandFailed(exitCode: 0, stderr: "Git 路径为空")
            }
            let root = canonical(topLevel)
            let commonDirectory = try gitPath(revParseLines[1], relativeTo: canonicalPath)
            let operations = try readOperations(
                mergeHeadOutput: revParseLines[2],
                rebaseMergeOutput: revParseLines[3],
                rebaseApplyOutput: revParseLines[4],
                cherryPickHeadOutput: revParseLines[5],
                relativeTo: canonicalPath
            )
            let config: [String: String]
            if root == canonicalPath {
                config = try configResult.withLock { $0! }.get()
            } else {
                config = try validateLocalConfig(
                    at: root,
                    timeoutSeconds: timeoutSeconds,
                    allowedProtocols: allowedProtocols
                )
            }
            let linkedWorktrees = hasLinkedWorktrees(inCommonDirectory: commonDirectory)
            let worktreeResultLock = OSAllocatedUnfairLock<Result<GitCommandOutput, any Error>?>(initialState: nil)
            let worktreeGroup = DispatchGroup()
            if linkedWorktrees {
                worktreeGroup.enter()
                queue.async {
                    let result = Result {
                        try runGit(
                            ["worktree", "list", "--porcelain"],
                            at: root,
                            timeoutSeconds: timeoutSeconds,
                            allowedProtocols: allowedProtocols
                        )
                    }
                    worktreeResultLock.withLock { $0 = result }
                    worktreeGroup.leave()
                }
            }
            let statusResult = Result {
                try runGit(
                    ["--no-optional-locks", "-c", "core.fsmonitor=false", "status", "--porcelain=v2",
                     "--branch", "-z", "--untracked-files=all", "--ignore-submodules=none"],
                    at: root,
                    timeoutSeconds: timeoutSeconds,
                    allowedProtocols: allowedProtocols
                )
            }
            if linkedWorktrees {
                worktreeGroup.wait()
            }
            let status = try statusResult.get()
            let parsed = parseStatus(status.stdout)
            guard let head = parsed.head else {
                return failedFacts(path: root, failure: .commandFailed(exitCode: 0, stderr: "无法读取 HEAD"))
            }
            let worktrees: [GitWorktree]
            if linkedWorktrees {
                worktrees = parseWorktrees(try worktreeResultLock.withLock { $0 }!.get().stdout)
            } else {
                worktrees = [GitWorktree(path: root, branch: head.branchName)]
            }
            let origin = config["remote.origin.url"]
            let upstream = try readUpstream(
                branchName: head.branchName,
                ref: parsed.upstreamRef,
                config: config,
                commonDirectory: commonDirectory,
                at: root,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
            let siblingConflict = head.branchName.map { branch in
                worktrees.contains { $0.path != root && $0.branch == branch }
            } ?? false
            let dirty = GitDirtyFacts(
                staged: parsed.dirty.staged,
                unstaged: parsed.dirty.unstaged,
                untracked: parsed.dirty.untracked,
                unmerged: parsed.dirty.unmerged,
                submodule: parsed.dirty.submodule,
                operations: operations
            )
            let relativePosition = scope == .afterSuccessfulCheck
                ? parsed.relativePosition
                : .unknown

            return CheckoutGitFacts(
                checkoutPath: root,
                gitCommonDirectory: commonDirectory,
                head: head,
                originRemoteURL: origin,
                upstream: upstream,
                dirty: dirty,
                relativePosition: relativePosition,
                worktrees: worktrees,
                siblingBranchConflict: siblingConflict,
                inspectionFailure: nil
            )
        } catch let error as GitCommandError {
            return failedFacts(path: canonicalPath, failure: inspectionFailure(from: error))
        } catch {
            return failedFacts(path: canonicalPath, failure: .launchFailed)
        }
    }

    private struct ParsedStatus {
        let head: GitHead?
        let upstreamRef: String?
        let relativePosition: GitRelativePosition
        let dirty: GitDirtyFacts
    }

    private static func parseStatus(_ output: String) -> ParsedStatus {
        var oid: String?
        var branchName: String?
        var detached = false
        var upstreamRef: String?
        var ahead: Int?
        var behind: Int?
        var staged = false
        var unstaged = false
        var untracked = false
        var unmerged = false
        var submodule = false

        for record in output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init) {
            if record.hasPrefix("# branch.oid ") {
                oid = String(record.dropFirst("# branch.oid ".count))
            } else if record.hasPrefix("# branch.head ") {
                let value = String(record.dropFirst("# branch.head ".count))
                detached = value == "(detached)"
                branchName = detached ? nil : value
            } else if record.hasPrefix("# branch.upstream ") {
                upstreamRef = String(record.dropFirst("# branch.upstream ".count))
            } else if record.hasPrefix("# branch.ab ") {
                let values = record.dropFirst("# branch.ab ".count).split(separator: " ")
                ahead = values.first.flatMap { Int($0.dropFirst()) }
                behind = values.dropFirst().first.flatMap { Int($0.dropFirst()) }
            } else if record.hasPrefix("? ") {
                untracked = true
            } else if record.hasPrefix("u ") {
                unmerged = true
            } else if record.hasPrefix("1 ") || record.hasPrefix("2 ") {
                let fields = record.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
                guard fields.count >= 3 else { continue }
                let xy = fields[1]
                if xy.first != "." { staged = true }
                if xy.dropFirst().first != "." { unstaged = true }
                if fields[2] != "N..." { submodule = true }
            }
        }

        let head: GitHead? = oid.map {
            detached ? GitHead.detached(sha: $0) : GitHead.branch(name: branchName ?? "", sha: $0)
        }
        let position: GitRelativePosition
        switch (ahead, behind) {
        case (.some(0), .some(0)): position = .upToDate
        case (.some(let value), .some(0)) where value > 0: position = .aheadOnly(value)
        case (.some(0), .some(let value)) where value > 0: position = .behindOnly(value)
        case (.some(let local), .some(let remote)) where local > 0 && remote > 0:
            position = .diverged(ahead: local, behind: remote)
        default: position = .unknown
        }

        return ParsedStatus(
            head: head,
            upstreamRef: upstreamRef,
            relativePosition: position,
            dirty: GitDirtyFacts(
                staged: staged,
                unstaged: unstaged,
                untracked: untracked,
                unmerged: unmerged,
                submodule: submodule
            )
        )
    }

    private static func hasLinkedWorktrees(inCommonDirectory commonDirectory: String) -> Bool {
        let worktreesDir = commonDirectory == "/" ? "/worktrees" : commonDirectory + "/worktrees"
        guard let dir = opendir(worktreesDir) else { return false }
        defer { closedir(dir) }
        while let entry = readdir(dir) {
            let isDot = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { cstr in
                    cstr[0] == 0x2E && (cstr[1] == 0 || (cstr[1] == 0x2E && cstr[2] == 0))
                }
            }
            if !isDot { return true }
        }
        return false
    }

    private static func readUpstream(
        branchName: String?,
        ref: String?,
        config: [String: String],
        commonDirectory: String,
        at checkoutPath: String,
        timeoutSeconds: Double,
        allowedProtocols: Set<String>
    ) throws -> GitUpstream? {
        guard let branchName, let ref else { return nil }
        let remoteName = config["branch.\(branchName).remote"] ?? ""
        let remoteURL = remoteName.isEmpty || remoteName == "."
            ? nil
            : config["remote.\(remoteName).url"]
        let sha: String?
        if let loose = readLooseRemoteRefSHA(ref, inCommonDirectory: commonDirectory) {
            sha = loose
        } else {
            sha = try optionalRefSHA(
                ref,
                at: checkoutPath,
                timeoutSeconds: timeoutSeconds,
                allowedProtocols: allowedProtocols
            )
        }
        return GitUpstream(ref: ref, remoteName: remoteName, remoteURL: remoteURL, sha: sha)
    }

    private static func readLooseRemoteRefSHA(_ ref: String, inCommonDirectory commonDirectory: String) -> String? {
        guard !ref.isEmpty, !ref.contains(".."), !ref.hasPrefix("/") else { return nil }
        let path = commonDirectory + "/refs/remotes/" + ref
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard [40, 64].contains(trimmed.count), trimmed.allSatisfy(\.isHexDigit) else { return nil }
        return trimmed
    }

    private static func optionalRefSHA(
        _ ref: String,
        at checkoutPath: String,
        timeoutSeconds: Double,
        allowedProtocols: Set<String>
    ) throws -> String? {
        let output = try runGit(
            ["rev-parse", "--verify", "--quiet", ref],
            at: checkoutPath,
            timeoutSeconds: timeoutSeconds,
            acceptedExitCodes: [0, 1],
            allowedProtocols: allowedProtocols
        )
        guard output.exitCode == 0 else { return nil }
        let sha = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }

    private static func readOperations(
        mergeHeadOutput: String,
        rebaseMergeOutput: String,
        rebaseApplyOutput: String,
        cherryPickHeadOutput: String,
        relativeTo checkoutPath: String
    ) throws -> Set<GitOperation> {
        let fm = FileManager.default
        var operations = Set<GitOperation>()
        if fm.fileExists(atPath: try gitPath(mergeHeadOutput, relativeTo: checkoutPath)) {
            operations.insert(.merge)
        }
        let rebaseMerge = try gitPath(rebaseMergeOutput, relativeTo: checkoutPath)
        let rebaseApply = try gitPath(rebaseApplyOutput, relativeTo: checkoutPath)
        if fm.fileExists(atPath: rebaseMerge) || fm.fileExists(atPath: rebaseApply) {
            operations.insert(.rebase)
        }
        if fm.fileExists(atPath: try gitPath(cherryPickHeadOutput, relativeTo: checkoutPath)) {
            operations.insert(.cherryPick)
        }
        return operations
    }

    private static func gitPath(_ output: String, relativeTo checkoutPath: String) throws -> String {
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { throw GitCommandError.commandFailed(exitCode: 0, stderr: "Git 路径为空") }
        let url = path.hasPrefix("/")
            ? URL(fileURLWithPath: path)
            : URL(fileURLWithPath: checkoutPath).appendingPathComponent(path)
        return canonical(url.path)
    }

    private static func parseWorktrees(_ output: String) -> [GitWorktree] {
        var result: [GitWorktree] = []
        var path: String?
        var branch: String?

        func appendCurrent() {
            if let path {
                result.append(GitWorktree(path: canonical(path), branch: branch))
            }
        }

        for line in output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("worktree ") {
                appendCurrent()
                path = String(line.dropFirst("worktree ".count))
                branch = nil
            } else if line.hasPrefix("branch refs/heads/") {
                branch = String(line.dropFirst("branch refs/heads/".count))
            }
        }
        appendCurrent()
        return result
    }

    private static func failedFacts(path: String, failure: GitInspectionFailure) -> CheckoutGitFacts {
        CheckoutGitFacts(
            checkoutPath: path,
            gitCommonDirectory: nil,
            head: nil,
            originRemoteURL: nil,
            upstream: nil,
            dirty: .clean,
            relativePosition: .unknown,
            worktrees: [],
            siblingBranchConflict: false,
            inspectionFailure: failure
        )
    }

    private static func inspectionFailure(from error: GitCommandError) -> GitInspectionFailure {
        switch error {
        case .launchFailed: return .launchFailed
        case .timedOut: return .timedOut
        case .commandFailed(let exitCode, let stderr):
            return .commandFailed(exitCode: exitCode, stderr: stderr)
        }
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private enum ProcessWaitState: Sendable {
        case running
        case exited
        case timedOut
    }

    @discardableResult
    private static func validateLocalConfig(
        at checkoutPath: String,
        timeoutSeconds: Double,
        allowedProtocols: Set<String>
    ) throws -> [String: String] {
        let output = try runGit(
            ["config", "--list", "--show-scope", "--null"],
            at: checkoutPath,
            timeoutSeconds: timeoutSeconds,
            allowedProtocols: allowedProtocols
        )
        return try parseAndValidateConfig(output.stdout)
    }

    static func parseAndValidateConfig(_ stdout: String) throws -> [String: String] {
        let records = stdout.split(separator: "\0", omittingEmptySubsequences: false)
        var values: [String: String] = [:]
        var index = 0
        while index + 1 < records.count {
            let scope = records[index]
            let entry = records[index + 1]
            index += 2
            let key: String
            let value: String?
            if let newline = entry.firstIndex(of: "\n") {
                key = String(entry[..<newline])
                value = String(entry[entry.index(after: newline)...])
            } else {
                key = String(entry)
                value = nil
            }
            if (scope == "local" || scope == "worktree") && isBlockedLocalConfig(key: key, value: value) {
                throw GitCommandError.commandFailed(
                    exitCode: -1,
                    stderr: "拒绝执行包含不安全本地 Git 配置项的仓库：\(key)"
                )
            }
            guard let value, isInspectionConfigKey(key) else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                values[key] = nil
            } else {
                values[key] = trimmed
            }
        }
        return values
    }

    private static func isInspectionConfigKey(_ key: String) -> Bool {
        (key.hasPrefix("remote.") && key.hasSuffix(".url") && key.count > "remote..url".count) ||
            (key.hasPrefix("branch.") && key.hasSuffix(".remote") && key.count > "branch..remote".count)
    }

    private static func isBlockedLocalConfig(key: String, value: String?) -> Bool {
        let lower = key.lowercased()
        if lower == "core.fsmonitor" {
            guard let value else { return true }
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !normalized.isEmpty && normalized != "false" && normalized != "0" && normalized != "no"
        }
        if lower == "core.sshcommand" || lower == "core.askpass" || lower == "diff.external" ||
            lower == "credential.helper" || lower == "protocol.allow" {
            return true
        }
        if lower.hasPrefix("filter."),
           lower.hasSuffix(".clean") || lower.hasSuffix(".smudge") || lower.hasSuffix(".process") {
            return true
        }
        if lower.hasPrefix("credential."), lower.hasSuffix(".helper") {
            return true
        }
        if lower.hasPrefix("remote."),
           lower.hasSuffix(".uploadpack") || lower.hasSuffix(".receivepack") || lower.hasSuffix(".proxy") {
            return true
        }
        if lower.hasPrefix("protocol."), lower.hasSuffix(".allow") {
            return true
        }
        if lower.hasPrefix("diff."),
           lower.hasSuffix(".textconv") || lower.hasSuffix(".command") {
            return true
        }
        return false
    }

    // L6 CHAIN: 固定非交互环境 → 启动 → 秒级等待 → timeout 终止 → 单次 exit/stderr 归一化。
    static func runGit(
        _ arguments: [String],
        at checkoutPath: String,
        timeoutSeconds: Double,
        acceptedExitCodes: Set<Int32> = [0],
        anonymous: Bool = false,
        allowedProtocols: Set<String> = defaultAllowedProtocols
    ) throws -> GitCommandOutput {
        let anonymousDirectory: URL?
        if anonymous {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            anonymousDirectory = directory
        } else {
            anonymousDirectory = nil
        }
        defer {
            if let anonymousDirectory {
                try? FileManager.default.removeItem(at: anonymousDirectory)
            }
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        let sortedProtocols = allowedProtocols.sorted()
        var baseArguments = [
            "-c", "core.hooksPath=/dev/null",
            "-c", "core.fsmonitor=false",
            "-c", "core.pager=cat",
            "-c", "protocol.allow=never",
            "-c", "protocol.ext.allow=never",
        ]
        for proto in sortedProtocols {
            baseArguments.append(contentsOf: ["-c", "protocol.\(proto).allow=always"])
        }
        baseArguments.append(contentsOf: ["-C", checkoutPath])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = baseArguments + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        var environment = anonymousDirectory.map { directory in
            [
                "PATH": "/usr/bin:/bin",
                "HOME": directory.path,
                "XDG_CONFIG_HOME": directory.path,
                "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": "/dev/null"
            ]
        } ?? currentEnvironment()
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_ASKPASS"] = "/usr/bin/false"
        environment["SSH_ASKPASS"] = "/usr/bin/false"
        let connectTimeout = max(2, min(15, Int(timeoutSeconds.rounded(.down))))
        environment["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=\(connectTimeout) -o StrictHostKeyChecking=yes"
        environment["GIT_ALLOW_PROTOCOL"] = sortedProtocols.joined(separator: ":")
        environment["LC_ALL"] = "C"
        process.environment = environment

        let waitState = OSAllocatedUnfairLock(initialState: ProcessWaitState.running)
        let doneSemaphore = DispatchSemaphore(value: 0)
        let exitedSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitedSemaphore.signal()
            let shouldSignal = waitState.withLock { state -> Bool in
                guard state == .running else { return false }
                state = .exited
                return true
            }
            if shouldSignal {
                doneSemaphore.signal()
            }
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            throw GitCommandError.launchFailed(error.localizedDescription)
        }
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        let processID = UUID()
        GitProcessRegistry.shared.insert(process, id: processID)
        defer { GitProcessRegistry.shared.remove(id: processID) }

        let stdoutData = OSAllocatedUnfairLock(initialState: Data())
        let stderrData = OSAllocatedUnfairLock(initialState: Data())
        let readGroup = DispatchGroup()
        let stdoutReader = stdoutPipe.fileHandleForReading
        let stderrReader = stderrPipe.fileHandleForReading
        let workerQueue = DispatchQueue.global(qos: .userInitiated)
        readGroup.enter()
        workerQueue.async {
            let data = (try? stdoutReader.readToEnd()) ?? Data()
            stdoutData.withLock { $0 = data }
            try? stdoutReader.close()
            readGroup.leave()
        }
        readGroup.enter()
        workerQueue.async {
            let data = (try? stderrReader.readToEnd()) ?? Data()
            stderrData.withLock { $0 = data }
            try? stderrReader.close()
            readGroup.leave()
        }

        let timer = DispatchSource.makeTimerSource(queue: workerQueue)
        timer.schedule(deadline: .now() + timeoutSeconds)
        timer.setEventHandler {
            let shouldSignal = waitState.withLock { state -> Bool in
                guard state == .running else { return false }
                state = .timedOut
                return true
            }
            if shouldSignal {
                doneSemaphore.signal()
            }
        }
        timer.resume()

        doneSemaphore.wait()
        timer.cancel()

        if waitState.withLock({ $0 }) == .timedOut {
            if process.isRunning {
                process.terminate()
                if exitedSemaphore.wait(timeout: .now() + .milliseconds(100)) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            process.waitUntilExit()
            throw GitCommandError.timedOut(seconds: timeoutSeconds)
        }

        readGroup.wait()
        process.waitUntilExit()

        let stdout = String(decoding: stdoutData.withLock { $0 }, as: UTF8.self)
        let stderr = String(decoding: stderrData.withLock { $0 }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let output = GitCommandOutput(stdout: stdout, stderr: stderr, exitCode: process.terminationStatus)
        guard acceptedExitCodes.contains(output.exitCode) else {
            throw GitCommandError.commandFailed(exitCode: output.exitCode, stderr: output.stderr)
        }
        return output
    }

    private static func currentEnvironment() -> [String: String] {
        var result: [String: String] = [:]
        var cursor = environ
        while let entry = cursor.pointee {
            let value = String(cString: entry)
            if let separator = value.firstIndex(of: "=") {
                result[String(value[..<separator])] = String(value[value.index(after: separator)...])
            }
            cursor = cursor.advanced(by: 1)
        }
        return result
    }
}
