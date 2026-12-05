import Foundation
import Network

enum TransferError: Error, LocalizedError, Equatable {
    case closed
    case timeout
    case protocolViolation(String)
    case peer(String)
    case declined(String)

    var errorDescription: String? {
        switch self {
        case .closed: return "connection closed"
        case .timeout: return "timed out"
        case .protocolViolation(let m): return "protocol error: \(m)"
        case .peer(let m): return "peer error: \(m)"
        case .declined(let m): return "declined: \(m)"
        }
    }
}

/// A value guarded by a lock, for state shared between tasks and Network.framework callbacks.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    @discardableResult
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }
    var current: Value { withLock { $0 } }
}

/// One duplex byte stream the frame protocol runs over. The engine never looks past it,
/// so tests and later transports (Android interop, USB) plug in without engine changes.
protocol Link: AnyObject, Sendable {
    /// Exactly `count` bytes; nil on a clean end of stream before the first byte.
    func read(exactly count: Int) async throws -> Data?
    func write(_ data: Data) async throws
    /// Queues bytes without waiting for them to leave (keeps order with later writes).
    func enqueue(_ data: Data)
    /// Sends end-of-stream after everything already written, and waits until it is queued.
    func finishWriting() async
    func close()
    var remote: String { get }
}

/// [Link] over an NWConnection (TCP + TLS, peer-to-peer Wi-Fi allowed).
final class NWLink: Link, @unchecked Sendable {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "app.twinkle.link", qos: .userInitiated)

    init(connection: NWConnection) {
        self.connection = connection
    }

    var remote: String { "\(connection.endpoint)" }

    /// Starts the connection (outgoing or accepted) and waits until TLS is up.
    func start(timeout: TimeInterval = 15) async throws {
        let once = Locked(false)
        let lastState = Locked("setup")
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let finish: @Sendable (Result<Void, Error>) -> Void = { result in
                let first = once.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if first { cont.resume(with: result) }
            }
            connection.stateUpdateHandler = { [connection] state in
                lastState.withLock { $0 = "\(state)" }
                switch state {
                case .ready:
                    finish(.success(()))
                case .failed(let error):
                    finish(.failure(error))
                case .waiting(let error):
                    // Refused means nobody listens, and a TLS error (a wrong key gives "bad MAC") will not fix
                    // itself on retry: fail now. Network.framework reports both as a wait, not a failure.
                    // Other waits (route not up yet) get the timeout.
                    var fatal = false
                    if case .posix(let code) = error, code == .ECONNREFUSED { fatal = true }
                    if case .tls = error { fatal = true }
                    if fatal {
                        finish(.failure(error))
                        connection.cancel()
                    }
                case .cancelled:
                    finish(.failure(TransferError.closed))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [connection] in
                if !once.current {
                    // Which step never finished (TCP, TLS, a wait for a route) is the useful part of a timeout.
                    NSLog("Twinkle: link to %@ timed out after %.0fs in state %@",
                          "\(connection.endpoint)", timeout, lastState.current)
                }
                finish(.failure(TransferError.timeout))
                if connection.state != .ready { connection.cancel() }
            }
        }
    }

    func read(exactly count: Int) async throws -> Data? {
        if count == 0 { return Data() }
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let remaining = count - buffer.count
            let (chunk, complete) = try await receive(remaining)
            if let chunk { buffer.append(chunk) }
            if buffer.count < count && complete {
                if buffer.isEmpty { return nil }
                throw TransferError.closed
            }
        }
        return buffer
    }

    /// Whatever has arrived, up to `max` bytes; empty at end of stream.
    func readSome(max: Int) async throws -> Data {
        let (chunk, _) = try await receive(min: 1, max: max)
        return chunk ?? Data()
    }

    private func receive(_ count: Int) async throws -> (Data?, Bool) {
        try await receive(min: count, max: count)
    }

    private func receive(min: Int, max: Int) async throws -> (Data?, Bool) {
        try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: min, maximumLength: max) { data, _, isComplete, error in
                if let error, data?.isEmpty ?? true {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: (data, isComplete))
                }
            }
        }
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    func enqueue(_ data: Data) {
        connection.send(content: data, completion: .idempotent)
    }

    func finishWriting() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                cont.resume()
            })
        }
    }

    func close() {
        connection.cancel()
    }
}

// MARK: - Frames

let wireEncoder = JSONEncoder()
let wireDecoder = JSONDecoder()

extension Link {
    func writeFrame(_ type: WireProtocol.FrameType, flags: UInt8 = 0, fileId: Int32 = 0, offset: Int64 = 0, payload: Data) async throws {
        let header = FrameHeader(type: type.rawValue, flags: flags, fileId: fileId, offset: offset, length: Int32(payload.count))
        enqueue(header.encoded())
        try await write(payload)
    }

    func writeJSON<T: Encodable>(_ type: WireProtocol.FrameType, _ value: T) async throws {
        try await writeFrame(type, payload: try wireEncoder.encode(value))
    }

    /// The Android peer sends ERROR with a bare string payload.
    func writeError(_ message: String) async throws {
        try await writeFrame(.error, payload: Data(message.utf8))
    }

    /// nil on a clean end of stream.
    func readHeader() async throws -> FrameHeader? {
        guard let bytes = try await read(exactly: FrameHeader.byteCount) else { return nil }
        return FrameHeader.decode(bytes)
    }

    func readJSON<T: Decodable>(_ expected: WireProtocol.FrameType, as: T.Type) async throws -> T {
        guard let header = try await readHeader() else { throw TransferError.closed }
        guard header.length >= 0, Int(header.length) <= WireProtocol.maxControlFrame else {
            throw TransferError.protocolViolation("control frame too large: \(header.length)")
        }
        let payload = try await read(exactly: Int(header.length)) ?? Data()
        if header.type == WireProtocol.FrameType.error.rawValue {
            throw TransferError.peer(String(decoding: payload, as: UTF8.self))
        }
        guard header.type == expected.rawValue else {
            throw TransferError.protocolViolation("expected frame \(expected.rawValue), got \(header.type)")
        }
        do {
            return try wireDecoder.decode(T.self, from: payload)
        } catch {
            throw TransferError.protocolViolation("bad \(T.self): \(error.localizedDescription)")
        }
    }
}

/// Runs `body`, and after `seconds` calls `onTimeout` (which must make `body` fail, e.g. by closing its link).
func withDeadline<T>(_ seconds: TimeInterval, onTimeout: @escaping @Sendable () -> Void, _ body: () async throws -> T) async throws -> T {
    let timer = Task {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        onTimeout()
    }
    defer { timer.cancel() }
    return try await body()
}
