import Foundation
import Darwin

/// Paths are relative to the owning root, including an empty path for a whole
/// root. Consumers can refresh these subtrees after committed metadata batches.
public struct IndexChange: Sendable {
    public var rootID: String
    public var relativePaths: [String]
    public var fullRescan: Bool
    public init(rootID: String, relativePaths: [String], fullRescan: Bool) {
        self.rootID=rootID; self.relativePaths=relativePaths; self.fullRescan=fullRescan
    }
}

enum IndexRelativePath {
    static func validated(_ path: String) -> Bool {
        if path.isEmpty { return true }
        // A slash is a filesystem separator even before a combining mark.
        // Reject empty, "." and ".." components without allocating a split array.
        var length = 0
        var dotsOnly = true
        for byte in path.utf8 {
            switch byte {
            case 0: return false
            case 47:
                guard !dotsOnly || length > 2 else { return false }
                length = 0
                dotsOnly = true
            default:
                length += 1
                if byte != 46 { dotsOnly = false }
            }
        }
        return !dotsOnly || length > 2
    }
    static func from(_ path: String, root: String) -> String? {
        from(canonical: IndexPathFilter.canonicalPath(path), canonicalRoot: IndexPathFilter.canonicalPath(root))
    }
    static func from(canonical candidate: String, canonicalRoot base: String) -> String? {
        if candidate == base { return "" }
        let prefix=base == "/" ? "/" : base + "/"
        guard candidate.hasPrefix(prefix) else { return nil }
        let relative=String(candidate.dropFirst(prefix.count))
        return validated(relative) ? relative : nil
    }
    static func contains(_ parent: String, _ child: String) -> Bool {
        parent.isEmpty || parent == child || child.hasPrefix(parent + "/")
    }
    // All callers operate on validated relative paths. Walk slash bytes once,
    // retaining Swift's Unicode-aware String equality for set lookups.
    private static func visitParents(_ path: String, minimumDepth: Int = 0,
                                     _ visit: (String) -> Bool) {
        let bytes = path.utf8
        var depth = 0
        for index in bytes.indices where bytes[index] == 47 {
            depth += 1
            guard depth >= minimumDepth else { continue }
            let parent = String(decoding: bytes[..<index], as: UTF8.self)
            if !visit(parent) { return }
        }
    }
    static func coalescing(_ paths: [String]) -> [String] {
        let unique = Set(paths.filter(validated))
        if unique.contains("") { return [""] }
        return unique.filter { !hasParent($0, in: unique) }.sorted()
    }
    private static func hasParent(_ path: String, in paths: Set<String>, minimumDepth: Int = 0) -> Bool {
        var covered = false
        visitParents(path, minimumDepth: minimumDepth) { parent in
            covered = paths.contains(parent)
            return !covered
        }
        return covered
    }
    /// Under pressure widen only to affected subdirectories, never to the
    /// watched root merely because a numeric queue limit was crossed. Keep
    /// Miji's first-level parents eligible: each separate scope requires its
    /// own scan and durable checkpoint. Direct root files can exceed the limit.
    static func compacting(_ paths: [String], limit: Int = 2_048, minimumDepth: Int = 1) -> [String] {
        let paths = coalescing(paths)
        guard paths.count > limit else { return paths }
        var counts: [String: Int] = [:]
        for path in paths {
            visitParents(path, minimumDepth: minimumDepth) { parent in
                counts[parent, default: 0] += 1
                return true
            }
        }
        // Only shared parents can reduce the queue. Compute Character depth
        // once per candidate to preserve Wumi's combining-mark behavior.
        var candidates: [(path: String, count: Int, depth: Int)] = []
        for (parent, count) in counts where count > 1 {
            let depth = parent.split(separator: "/").count
            if depth >= minimumDepth { candidates.append((parent, count, depth)) }
        }
        candidates.sort {
            if $0.depth != $1.depth { return $0.depth > $1.depth }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.path < $1.path
        }
        guard !candidates.isEmpty else { return paths }
        var selected = Set<String>(), reductions: [String: Int] = [:], remaining = paths.count
        for (parent, count, _) in candidates {
            guard remaining > limit else { break }
            // Carry each reduction to eligible ancestors exactly once.
            let covered = count - (reductions[parent] ?? 0)
            guard covered > 1 else { continue }
            remaining -= covered - 1
            selected.insert(parent)
            visitParents(parent, minimumDepth: minimumDepth) { ancestor in
                reductions[ancestor, default: 0] += covered - 1
                return true
            }
        }
        // The input is already validated and disjoint. Only newly selected
        // parents can cover it, including a selection made at a deeper level.
        return (paths + selected).filter { !hasParent($0, in: selected, minimumDepth: minimumDepth) }.sorted()
    }
    /// Package children contribute to the package signature, not separate rows.
    static func packageScope(_ relative: String) -> String {
        var parts:[String]=[]
        for part in relative.split(separator:"/") {
            parts.append(String(part))
            if ["app","pages","numbers","key","keynote","rtfd","bundle","framework"].contains((String(part) as NSString).pathExtension.lowercased()) { break }
        }
        return parts.joined(separator:"/")
    }
}

/// A durable inbox: advancing an event cursor and recording its paths is one
/// atomic write. Paths remain here until a complete scan commits. A crash during
/// enumeration therefore replays work without losing deletions or new files.
struct IncrementalIndexState: Codable, Equatable {
    struct Root: Codable, Equatable {
        var path: String
        var cursor: UInt64
        var pending: [String]
        var inFlight: [String] = []
        var scan: FileScanCheckpoint? = nil
        var interleaved: String? = nil
        var deferredRetry: [String]? = nil
    }
    var roots: [String:Root] = [:]
    static func read(_ url: URL) -> IncrementalIndexState {
        (try? JSONDecoder().decode(Self.self,from:Data(contentsOf:url))) ?? Self()
    }
    func write(_ url: URL) throws {
        // A predictable sibling is excluded from events and enumeration too.
        // Foundation's .atomic uses random temporary names, which can otherwise
        // turn the index's own journal writes into an endless event feedback loop.
        let staging=url.appendingPathExtension("tmp")
        try JSONEncoder().encode(self).write(to:staging)
        guard rename(staging.path,url.path) == 0 else {
            let code=errno
            try? FileManager.default.removeItem(at:staging)
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(code))
        }
    }
    mutating func enqueue(_ paths: [String], rootID: String) {
        guard var root=roots[rootID] else { return }
        root.pending=IndexRelativePath.compacting(root.pending + paths)
        roots[rootID]=root
    }
}
