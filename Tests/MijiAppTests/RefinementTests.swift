import XCTest
import MijiCore
@testable import MijiApp

final class RefinementTests: XCTestCase {
    func testHalfOpenRangesAndSavedConditions() throws {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        let now = Date(timeIntervalSince1970:86400*10+1)
        var rules = Refinements()
        rules.date = .week; rules.size = .medium; rules.directory = "资料"; rules.fold = true
        let value = rules.bounds(now:now,calendar:calendar)
        XCTAssertEqual(value.directory,"资料/")
        XCTAssertFalse(value.accepts(size:1<<20,modified:86400*4-1))
        XCTAssertTrue(value.accepts(size:1<<20,modified:86400*4))
        XCTAssertFalse(value.accepts(size:10<<20,modified:86400*4))
        let saved = SavedSearch(query:"报告",files:true,kind:.document,root:"a",scope:"all",sort:"modified",filters:rules,onlineOnly:true)
        let decoded = try JSONDecoder().decode(SavedSearch.self,from:JSONEncoder().encode(saved))
        XCTAssertEqual(saved,decoded)
        XCTAssertNotEqual(decoded.filters.bounds(now:now.addingTimeInterval(86400),calendar:calendar).since,value.since)
    }

    @MainActor
    func testAutomaticSearchAcrossRootsWithoutFolderSelectionAndCancellation() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("docs")
        let support = base.appendingPathComponent("data")
        let env = ProcessInfo.processInfo.environment
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        setenv("MIJI_DATA_DIR",support.path,1); setenv("MIJI_NO_AUTOSTART","1",1)
        defer {
            for key in ["MIJI_DATA_DIR","MIJI_NO_AUTOSTART"] {
                if let value = env[key] { setenv(key,value,1) } else { unsetenv(key) }
            }
            try? FileManager.default.removeItem(at:base)
        }
        try "首行\n临时目标".write(to:folder.appendingPathComponent("临时.log"),atomically:true,encoding:.utf8)
        let db = try SearchDatabase(url:support.appendingPathComponent("index.sqlite"))
        let other = base.appendingPathComponent("未知位置")
        try FileManager.default.createDirectory(at:other,withIntermediateDirectories:true)
        try "第二份\n临时目标".write(to:other.appendingPathComponent("意外发现.log"),atomically:true,encoding:.utf8)
        for url in [folder,other] {
            let root = try VolumeIdentity.root(for:url)
            try db.saveRoot(root)
            _ = try FileScanner(database:db).scan(root:root)
        }
        let model = AppModel()
        defer { model.service?.stop() }
        model.service?.setPaused(true)
        model.setSearchVisible(true); model.query = "临时目标"
        func settle() async throws {
            for _ in 0..<250 where model.searching || model.lookupStatus != nil { try await Task.sleep(nanoseconds:10_000_000) }
            XCTAssertFalse(model.searching)
        }
        try await settle()
        XCTAssertEqual(Set(model.hits.map(\.file.name)),["临时.log","意外发现.log"])
        XCTAssertEqual(model.hits.first?.temporaryLine,2)
        let previous = try XCTUnwrap(model.selected)
        model.scope = .name
        try await settle()
        XCTAssertTrue(model.hits.isEmpty)
        XCTAssertFalse(model.isCurrentResult(previous))
        model.scope = .all
        try await Task.sleep(nanoseconds:120_000_000)
        model.query = "另一个词"
        try await settle()
        XCTAssertNil(model.lookupStatus)
        XCTAssertTrue(model.hits.isEmpty)
        XCTAssertEqual(try model.database?.statistics().indexedContent,0)
        model.query = "临时目标"
        try await Task.sleep(nanoseconds:120_000_000)
        model.setSearchVisible(false)
        XCTAssertNil(model.lookupStatus)
    }

    @MainActor
    func testNameInputWhileAutomaticLookupIsReading() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = base.appendingPathComponent("data")
        let folder = base.appendingPathComponent("reports")
        let env = ProcessInfo.processInfo.environment
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        setenv("MIJI_DATA_DIR",support.path,1); setenv("MIJI_NO_AUTOSTART","1",1)
        defer {
            for key in ["MIJI_DATA_DIR","MIJI_NO_AUTOSTART"] {
                if let value = env[key] { setenv(key,value,1) } else { unsetenv(key) }
            }
            try? FileManager.default.removeItem(at:base)
        }
        let data = Data(repeating:65,count:1_048_576)
        for i in 0..<36 { try data.write(to:folder.appendingPathComponent("记录\(i).log")) }
        try Data().write(to:folder.appendingPathComponent("期末复习.txt"))
        let db = try SearchDatabase(url:support.appendingPathComponent("index.sqlite"))
        let root = try VolumeIdentity.root(for:folder)
        try db.saveRoot(root)
        _ = try FileScanner(database:db).scan(root:root)
        let model = AppModel()
        defer { model.service?.stop() }
        model.service?.setPaused(true)
        model.setSearchVisible(true)
        var times: [Double] = []
        for i in 0..<5 {
            model.query = "限时检查不存在的内容\(i)"
            try await Task.sleep(nanoseconds:490_000_000)
            let start = ProcessInfo.processInfo.systemUptime
            model.query = "期末复习"
            for _ in 0..<200 where model.displayedSnapshot != model.currentSnapshot || model.hits.isEmpty {
                try await Task.sleep(nanoseconds:2_000_000)
            }
            times.append((ProcessInfo.processInfo.systemUptime-start)*1000)
            XCTAssertEqual(model.hits.map(\.file.name),["期末复习.txt"])
        }
        model.setSearchVisible(false)
        try await Task.sleep(nanoseconds:200_000_000)
        XCTAssertNil(model.lookupStatus)
        XCTAssertEqual(try db.statistics().indexedContent,0)
        print("MIJI_SWITCH_TO_NAME_MS",times)
    }
}
