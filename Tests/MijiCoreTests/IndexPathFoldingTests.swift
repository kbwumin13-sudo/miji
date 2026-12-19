import XCTest
@testable import MijiCore

final class IndexPathFoldingTests: XCTestCase {
    func testPreservesUnicodeAndWholeComponents() {
        let paths = ["a/b", "a/b/x", "a/bc", "a/bc", "a/../d", "/abc", "café", "cafe\u{301}/d", "目录/文件"]
        XCTAssertEqual(IndexRelativePath.coalescing(paths), ["a/b", "a/bc", "café", "目录/文件"].sorted())
        XCTAssertEqual(IndexRelativePath.coalescing(paths + [""]), [""])
        XCTAssertFalse(IndexRelativePath.validated("/\u{301}absolute"))
    }

    func testDepthAndReductionOrder() {
        let combining = ["a/\u{301}b/x", "a/\u{301}b/y"]
        XCTAssertEqual(IndexRelativePath.compacting(combining, limit: 1, minimumDepth: 2), combining)
        let paths = ["a/b/c/x", "a/b/c/y", "a/b/d/x", "a/b/d/y", "e/f/x", "e/f/y"]
        XCTAssertEqual(IndexRelativePath.compacting(paths, limit: 5, minimumDepth: 2),
                       ["a/b/c", "a/b/d/x", "a/b/d/y", "e/f/x", "e/f/y"])
        XCTAssertEqual(IndexRelativePath.compacting(paths, limit: 2, minimumDepth: 2), ["a/b", "e/f"])
    }

    func testValidationUsesFilesystemSeparators() {
        for path in ["/x", "a/", "a//b", "a/.", "..", "a/../x", "a\0b", "a/../\u{301}b", "a//\u{301}b"] {
            XCTAssertFalse(IndexRelativePath.validated(path), path)
        }
        for path in ["", "a/b", ".x", "a/.../x", "..x", "文档/\u{301}b"] {
            XCTAssertTrue(IndexRelativePath.validated(path), path)
        }
    }

    func testStormPreservesStandaloneScopeAndSupportsDeeperFoldingLimit() {
        let scattered = (0..<3_000).map { "Users/me/Library/c\($0)/f" }
        XCTAssertEqual(IndexRelativePath.compacting(scattered), ["Users/me/Library"])
        XCTAssertEqual(IndexRelativePath.compacting(scattered, minimumDepth: 4), scattered.sorted())
        let concentrated = scattered.flatMap { [$0, $0 + "2", $0 + "3"] }
        let parents = (0..<3_000).map { "Users/me/Library/c\($0)" }.sorted()
        XCTAssertEqual(IndexRelativePath.compacting(concentrated), ["Users/me/Library"])
        XCTAssertEqual(IndexRelativePath.compacting(concentrated, minimumDepth: 4), parents)
        let aligned = IndexRelativePath.compacting(concentrated, limit: 8_192, minimumDepth: 4)
        XCTAssertEqual(aligned.count, 8_192)
        XCTAssertEqual(aligned.filter { $0.split(separator: "/").count == 4 }, Array(parents.prefix(404)))
        XCTAssertEqual(IndexRelativePath.compacting(concentrated + ["Users/me"]), ["Users/me"])
    }
}
