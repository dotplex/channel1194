// Changes of the network path, from Network.framework. The import session asks for its
// address again after each one; tests stand in for the path with an observer of their own.

import Foundation
import Network

/// Reports changes of the network path until it is cancelled.
@MainActor
protocol PathObserving: AnyObject {
    func cancel()
}

/// The observer on NWPathMonitor. It reports every update, the first one included, on the
/// main actor; the session decides whether anything changed.
@MainActor
final class NetworkPathObserver: PathObserving {
    private let monitor = NWPathMonitor()

    init(onChange: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { _ in
            Task { @MainActor in onChange() }
        }
        monitor.start(queue: DispatchQueue(label: "import-path"))
    }

    func cancel() {
        monitor.pathUpdateHandler = nil
        monitor.cancel()
    }
}
