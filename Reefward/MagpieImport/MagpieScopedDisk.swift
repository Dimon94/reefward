import Foundation

extension MagpieImportReader {
    struct ScopedDisk {
        enum Failure: Error { case missing, outside, unreadable, invalid, legacyBody(String) }

        let roots: [String]
        let observe: @Sendable (URL) -> Void
        private let fm = FileManager.default

        static func path(_ raw: String) -> String {
            var components: [Substring] = []
            for component in raw.split(separator: "/") where component != "." {
                if component == ".." { _ = components.popLast() }
                else { components.append(component) }
            }
            if components.first == "var" || components.first == "tmp" { components.insert("private", at: 0) }
            return "/" + components.joined(separator: "/")
        }
        static func url(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: false) }
        static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        static func contains(_ path: String, in root: String) -> Bool {
            root == "/" || path == root || path.hasPrefix(root + "/")
        }
        static func absolute(_ path: String) -> Bool { path.hasPrefix("/") && relative(String(path.dropFirst())) }
        static func relative(_ path: String) -> Bool {
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0")
            }
        }
        static func destination(_ link: String, at path: String) -> String {
            Self.path(link.hasPrefix("/") ? link : parent(path) + "/" + link)
        }

        private func read<T>(_ path: String, _ action: () throws -> T) throws -> T {
            observe(Self.url(path))
            do { return try action() }
            catch CocoaError.fileNoSuchFile { throw Failure.missing }
            catch CocoaError.fileReadNoSuchFile { throw Failure.missing }
            catch { throw Failure.unreadable }
        }
        private func type(_ path: String) throws -> FileAttributeType {
            try read(path) { try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType ?? .typeUnknown }
        }
        func resolve(_ raw: String, within boundary: String? = nil, followLeaf: Bool = true,
                     onHop: (String) -> Void = { _ in }) throws -> String {
            let allowed = boundary.map { [$0] } ?? roots
            var path = Self.path(raw)
            var links = Set<String>()
            while allowed.contains(where: { Self.contains(path, in: $0) }) {
                var prefix = ""
                var replacement: String?
                let parts = path.split(separator: "/")
                for (index, component) in parts.enumerated() {
                    prefix += "/" + component
                    let kind = try type(prefix)
                    let leaf = index == parts.count - 1
                    if kind == .typeSymbolicLink, !leaf || followLeaf {
                        guard links.insert(prefix).inserted else { throw Failure.invalid }
                        let link = try read(prefix) { try fm.destinationOfSymbolicLink(atPath: prefix) }
                        let parent = Self.parent(prefix)
                        let target = link.hasPrefix("/") ? link : parent + "/" + link
                        let relocated = Self.path(target)
                        guard !link.split(separator: "/").drop(while: { $0 == ".." || $0 == "." }).contains("..") else {
                            throw Failure.invalid
                        }
                        replacement = Self.path(([relocated] + parts.dropFirst(index + 1).map(String.init)).joined(separator: "/"))
                        break
                    }
                    if !leaf, kind != .typeDirectory { throw Failure.invalid }
                }
                guard let replacement else { return path }
                onHop(replacement)
                path = replacement
            }
            throw Failure.outside
        }
        func link(_ path: String) throws -> String? {
            let leaf = try resolve(path, followLeaf: false)
            guard try type(leaf) == .typeSymbolicLink else { return nil }
            return try read(leaf) { try fm.destinationOfSymbolicLink(atPath: leaf) }
        }
        func bytes(_ path: String, within root: String? = nil) throws -> Data {
            let file = try resolve(path, within: root)
            guard try type(file) == .typeRegular else { throw Failure.invalid }
            return try read(file) { try Data(contentsOf: Self.url(file)) }
        }
        func names(_ path: String, within root: String? = nil) throws -> [String] {
            let directory = try resolve(path, within: root)
            guard try type(directory) == .typeDirectory else { throw Failure.invalid }
            return try read(directory) { try fm.contentsOfDirectory(atPath: directory).sorted() }
        }
        static func comparable(_ path: String) -> String {
            let path = path.lowercased(), dataVolume = "/system/volumes/data"
            guard contains(path, in: dataVolume) else { return path }
            return path == dataVolume ? "/" : String(path.dropFirst(dataVolume.count))
        }
        func linkTrail(in folder: String, home: String) throws -> Set<String> {
            let home = Self.comparable(home)
            var hops = Set<String>()
            var visited: Set<String> = [folder]
            var pending = [folder]
            while let directory = pending.popLast() {
                for name in try names(directory, within: "/") {
                    var target = directory + "/" + name
                    do {
                        var kind = try type(target)
                        if kind == .typeSymbolicLink {
                            target = try resolve(target, within: "/") { hops.insert(Self.comparable($0)) }
                            kind = try type(target)
                        }
                        guard kind == .typeDirectory, !Self.contains(home, in: Self.comparable(target)),
                              visited.insert(target).inserted else { continue }
                        pending.append(target)
                    } catch Failure.missing {
                        continue
                    }
                }
            }
            return hops
        }
        func sameContents(_ copy: String, _ original: String) throws -> Bool {
            let contents = try names(copy).filter { $0 != ".magpie-library" }
            guard try contents == names(original).filter({ $0 != ".magpie-library" }) else { return false }
            return try contents.allSatisfy { name in
                let lhs = copy + "/" + name, rhs = original + "/" + name
                let kind = try type(lhs)
                guard try kind == type(rhs) else { return false }
                switch kind {
                case .typeDirectory: return try sameContents(lhs, rhs)
                case .typeRegular: return try bytes(lhs) == bytes(rhs)
                case .typeSymbolicLink: return try link(lhs) == link(rhs)
                default: throw Failure.invalid
                }
            }
        }
        static func reason(_ error: Error, at path: String) -> MagpieImport.Reason {
            let locations = [url(path)]
            switch error as? Failure {
            case .legacyBody(let body):
                return .init(.insufficientEvidence, detail: "正文仍指回旧库。恢复独立原件后重新核实", locations: locations + [url(body)])
            case .missing: return .init(.missing, detail: "已核实路径不存在", locations: locations)
            case .outside: return .init(.outsideScope, detail: "超出扫描范围。指定目录后重新核实", locations: locations)
            case .invalid: return .init(.incomplete, detail: "路径类型或链接结构无法核实", locations: locations)
            default: return .init(.unreadable, detail: "无法读取。检查目录权限后重新核实", locations: locations)
            }
        }
    }
}
