import Network
import Observation

/// Finds computers that advertise screen sharing (`_rfb._tcp`), which is what macOS Screen
/// Sharing and most VNC servers publish.
@Observable
final class LocalNetworkBrowser {
    struct Service: Identifiable, Hashable {
        var name: String
        var id: String { name }
    }

    private(set) var services: [Service] = []
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_rfb._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return name
            }
            MainActor.assumeIsolated {
                self?.services = Set(names).sorted().map { Service(name: $0) }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}
