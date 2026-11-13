import Foundation
import Network
import Synchronization

/// Byte stream under an RFB session. `NetworkTransport` in the app; an in-memory pipe in tests.
public protocol RFBTransport: Sendable {
    func open() async throws
    /// Returns at least one byte, or throws when the stream ends.
    func receive(atMost maxLength: Int) async throws -> Data
    /// Queues bytes in call order. Write errors surface on the next `receive`.
    func send(_ data: Data)
    func close()
}

public final class NetworkTransport: RFBTransport {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "RFBKit.NetworkTransport", qos: .userInitiated)

    public convenience init(_ endpoint: RFBConfiguration.Endpoint) {
        switch endpoint {
        case let .host(host, port):
            self.init(endpoint: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 5900))
        case let .service(name, type, domain):
            self.init(endpoint: .service(name: name, type: type, domain: domain, interface: nil))
        }
    }

    public init(endpoint: NWEndpoint) {
        let tcp = NWProtocolTCP.Options()
        // Pointer and key events are tiny; Nagle would hold them back.
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        connection = NWConnection(to: endpoint, using: parameters)
    }

    public func open() async throws {
        let once = ResumeOnce()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case .failed(let error):
                    once.run { continuation.resume(throwing: RFBError.connectionFailed(Self.describe(error))) }
                case .waiting(let error):
                    // `.waiting` also covers the local network permission prompt, so only
                    // give up early when the host actively refused.
                    if case .posix(let code) = error, code == .ECONNREFUSED || code == .EHOSTUNREACH {
                        once.run { continuation.resume(throwing: RFBError.connectionFailed(Self.describe(error))) }
                    }
                case .cancelled:
                    once.run { continuation.resume(throwing: RFBError.connectionClosed) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func receive(atMost maxLength: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { data, _, _, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: RFBError.connectionFailed(Self.describe(error)))
                } else {
                    continuation.resume(throwing: RFBError.connectionClosed)
                }
            }
        }
    }

    public func send(_ data: Data) {
        connection.send(content: data, completion: .idempotent)
    }

    public func close() {
        connection.cancel()
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            String(cString: strerror(code.rawValue))
        case .dns(let code):
            "DNS error \(code)"
        default:
            error.localizedDescription
        }
    }
}

final class ResumeOnce: Sendable {
    private let done = Atomic<Bool>(false)

    func run(_ body: () -> Void) {
        if done.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged {
            body()
        }
    }
}
