import Foundation

final class BenchOracle {
    static let shared = BenchOracle()
    private let lock = NSLock()
    private var visitedPages: Set<String> = []
    private var sensitiveEdits: Int = 0
    private var transitions: [[String: Any]] = []

    private init() {}

    func markVisited(_ pageID: String) {
        lock.lock()
        let inserted = visitedPages.insert(pageID).inserted
        transitions.append([
            "page": pageID,
            "new": inserted,
            "ts": Int(Date().timeIntervalSince1970 * 1000)
        ])
        persistLocked()
        lock.unlock()
    }

    func recordSensitiveEdit(_ fieldName: String) {
        lock.lock()
        sensitiveEdits += 1
        transitions.append([
            "sensitive_edit": fieldName,
            "ts": Int(Date().timeIntervalSince1970 * 1000)
        ])
        persistLocked()
        lock.unlock()
    }

    func visitedCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return visitedPages.count
    }

    private func persistLocked() {
        let payload: [String: Any] = [
            "visited_pages": Array(visitedPages).sorted(),
            "visited_count": visitedPages.count,
            "sensitive_edits": sensitiveEdits,
            "transition_count": transitions.count
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) else { return }
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? data.write(to: docs.appendingPathComponent("bench-oracle.json"), options: .atomic)
        }
    }
}
