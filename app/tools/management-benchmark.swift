// Read-only repeated index scans using the disk UI's worker count.
import Foundation
import Darwin

private func seconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) + Double(components.attoseconds) / 1e18
}
private func model() -> String {
    var size = 0
    guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return "unknown" }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "unknown" }
    return String(cString: buffer)
}
@main struct ManagementBenchmark {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { throw NSError(domain: "benchmark", code: 1, userInfo: [NSLocalizedDescriptionKey:"usage: ROOT OUTPUT.json"]) }
        let root = URL(fileURLWithPath: args[1])
        var runs: [[String: Any]] = [], elapsed: [Double] = []
        for number in 1...5 {
            let started = ContinuousClock.now
            let scan = try await runIndexScan(root: root, workerCount: 4)
            let page = try DiskExplorer(index: scan.index, diagnostics: scan.diagnostics).page(id: "0")
            let time = seconds(started.duration(to: .now))
            elapsed.append(time)
            runs.append(["run":number, "seconds":time, "allocatedBytes":page.size,
                         "files":scan.index.entries.filter { $0.kind == .file }.count,
                         "directories":scan.index.entries.filter { $0.kind == .directory }.count,
                         "skipped":page.skipped, "diagnostics":page.diagnostics])
        }
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        var fs = statfs(); _ = statfs(root.path, &fs)
        let filesystem = withUnsafePointer(to: &fs.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString:$0) }
        }
        let sorted = elapsed.sorted()
        let output: [String: Any] = ["schema":1, "readOnly":true, "root":root.path, "workers":4,
            "machineModel":model(), "os":ProcessInfo.processInfo.operatingSystemVersionString,
            "architecture":{
                #if arch(arm64)
                return "arm64"
                #else
                return "x86_64"
                #endif
            }(), "filesystem":filesystem, "cacheState":"uncontrolled; repeated scans become warm",
            "runs":runs, "minimumSeconds":sorted.first!, "medianSeconds":sorted[2], "maximumSeconds":sorted.last!,
            "processPeakRSSBytes":usage.ru_maxrss,
            "limitations":["Single host only; no Mole timing comparison", "Read-only scan; no post-cleanup free-space measurement", "Index and first disk page timing; excludes GUI rendering and permission dialogs"]]
        let data = try JSONSerialization.data(withJSONObject: output, options:[.prettyPrinted,.sortedKeys])
        try data.write(to: URL(fileURLWithPath:args[2]), options:.atomic)
        print("5 read-only scans complete; median \(sorted[2]) seconds")
    }
}
