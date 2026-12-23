import XCTest
import MijiCore
@testable import MijiApp

/// Opt-in, isolated local experiment. Never write a phrase or path to the test report.
final class LocalLookupEvaluationTests: XCTestCase {
    @MainActor func testSnapshotThroughSearchFieldModel() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MIJI_LOCAL_LOOKUP_COPY"], env["MIJI_NO_AUTOSTART"] == "1",
              env["MIJI_DATA_DIR"] == path else { throw XCTSkip("Requires a private copy of a closed catalog") }
        let dir = URL(fileURLWithPath:path).standardizedFileURL
        guard FileManager.default.fileExists(atPath:dir.appendingPathComponent(".lookup-fixture").path),
              FileManager.default.fileExists(atPath:dir.appendingPathComponent("index.sqlite").path)
        else { throw CocoaError(.fileReadNoSuchFile) }
        let jobs = try JSONDecoder().decode([[String:String]].self,from:Data(contentsOf:dir.appendingPathComponent("alljobs.json")))
        let model = AppModel()
        model.service?.stop()
        model.previewMode = .hidden
        model.setSearchVisible(true)
        defer { model.setSearchVisible(false) }
        var metrics = [[String:Any]]()
        for (i,job) in jobs.enumerated() {
            guard let target = job["path"], let query = job["q"] else { continue }
            model.query = ""
            let start = ProcessInfo.processInfo.systemUptime
            model.query = query
            var triggered = false
            for _ in 0..<3000 {
                if model.lookupStatus != nil { triggered = true }
                if model.searchPhase == .failed || model.searchPhase == .complete && model.lookupStatus == nil { break }
                try await Task.sleep(nanoseconds:10_000_000)
            }
            XCTAssertEqual(model.searchPhase,.complete)
            XCTAssertNil(model.lookupStatus)
            let hit = model.hits.first { $0.path == target }
            metrics.append(["id":i,"triggered":triggered,"indexed":(hit?.id ?? 0)>0,
                            "extra":(hit?.id ?? 0)<0,"count":model.hits.count,
                            "ms":(ProcessInfo.processInfo.systemUptime-start)*1000])
        }
        try JSONSerialization.data(withJSONObject:metrics,options:[.sortedKeys]).write(to:dir.appendingPathComponent("app-results.json"))
    }
}
