import Foundation

@main
struct CheckScanBudget {
    static func main() throws {
        guard CommandLine.arguments.count > 1 else {
            throw NSError(domain: "budget", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "usage: check-scan-budget RESULT.json ..."])
        }
        var hardFailure = false
        for path in CommandLine.arguments.dropFirst() {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let object = try JSONSerialization.jsonObject(with: data)
            let payloads: [(String, Any)]
            if let wrapper = object as? [String: Any], let median = wrapper["median"],
               let runs = wrapper["runs"] as? [Any] {
                payloads = [("median", median)] + runs.enumerated().map { ("run \($0.offset + 1)", $0.element) }
            } else { payloads = [("result", object)] }
            for (label, payload) in payloads {
                let resultData = try JSONSerialization.data(withJSONObject: payload)
                let result = try JSONDecoder().decode(ScanBenchmarkResult.self, from: resultData)
                try result.validate()
                let evaluation = BenchmarkBudgetEvaluator().evaluate(result)
                let evidence = "first=\(result.firstUsefulCandidatePath) · " +
                    "\(result.firstUsefulObservedBytes) bytes · \(result.firstUsefulState.rawValue)"
                let context = "\(label) · \(result.machineModel) · \(result.filesystem) · " +
                    "\(result.fileCount) files · \(result.rootIdentifier) · \(evidence)"
                for line in evaluation.lines where label == "median" || line.level == .failure {
                    print("[\(line.level.rawValue.uppercased())] \(line.metric): \(line.measured) (\(line.target)) · \(context)")
                }
                hardFailure = hardFailure || evaluation.hasHardFailure
            }
        }
        if hardFailure { exit(1) }
    }
}
