import Foundation
import Network

/// The network the device is on right now, for asking before a large download.
enum NetworkPath {
    /// Answers once on the main queue with `expensive` (cellular, a personal hotspot), `constrained` (Low Data Mode)
    /// and `satisfied`. A fresh monitor delivers its first path almost at once; without one within a second the path
    /// is reported unknown: not satisfied and not expensive.
    static func current(_ completion: @escaping ([String: Bool]) -> Void) {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "com.nova.local-ai.network-path")
        var answered = false
        func answer(_ value: [String: Bool]) {
            guard !answered else { return }
            answered = true
            monitor.cancel()
            DispatchQueue.main.async { completion(value) }
        }
        monitor.pathUpdateHandler = { path in
            answer(["expensive": path.isExpensive, "constrained": path.isConstrained, "satisfied": path.status == .satisfied])
        }
        monitor.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 1) { answer(["expensive": false, "constrained": false, "satisfied": false]) }
    }
}
