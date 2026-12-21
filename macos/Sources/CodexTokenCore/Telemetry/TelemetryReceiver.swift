import Compression
import Foundation
import Network

// Port of TelemetryReceiver (ModelRateTelemetry.cs): loopback-only OTLP/HTTP JSON endpoint living inside the overlay
// process. Nothing is written to disk. Windows used HttpListener; this is Network.framework plus the HTTP/1.1 subset
// the exporters use (Content-Length or chunked bodies, keep-alive, Expect: 100-continue, Content-Encoding: gzip).
public final class TelemetryReceiver: @unchecked Sendable {
    public static let defaultPort = 43189
    static let maxBodyBytes = 32 * 1024 * 1024
    static let maxHeaderBytes = 64 * 1024

    public static func endpoint(for port: Int) -> String { "http://127.0.0.1:\(port)" }
    /// http://127.0.0.1:43189 — what both apps are pointed at.
    public static var defaultEndpoint: String { endpoint(for: defaultPort) }

    private static let queueKey = DispatchSpecificKey<UInt8>()
    private let store: TelemetryStore
    private let port: Int
    private let queue = DispatchQueue(label: "TokenOverlay.TelemetryReceiver")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: TelemetryHTTPConnection] = [:]
    private var acceptedCount = 0
    private var startError: String?
    private var stopped = false

    public init(store: TelemetryStore, port: Int = TelemetryReceiver.defaultPort) {
        self.store = store
        self.port = port
        queue.setSpecific(key: Self.queueKey, value: 1)
    }

    deinit { stop() }

    /// Why the port could not be opened ("계측 수신 포트를 열 수 없음: …").
    public var error: String? { lock.lock(); defer { lock.unlock() }; return startError }
    /// Bodies taken into the store.
    public var accepted: Int { lock.lock(); defer { lock.unlock() }; return acceptedCount }

    /// Opens 127.0.0.1:port. Never falls back to another port: the apps are configured for this one.
    @discardableResult
    public func start() -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0, port <= 65535 else {
            return fail("bad port \(port)")
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = false
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            return fail(String(describing: error))
        }
        let settled = DispatchSemaphore(value: 0)
        let outcome = StartOutcome()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                outcome.set(nil); settled.signal()
            case .failed(let error), .waiting(let error):
                outcome.set(String(describing: error)); settled.signal()
            case .cancelled:
                outcome.set("cancelled"); settled.signal()
            default:
                break
            }
        }
        lock.withLock { stopped = false }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        if settled.wait(timeout: .now() + 5) == .timedOut { outcome.set("timed out") }
        if let problem = outcome.value {
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
            return fail(problem)
        }
        listener.stateUpdateHandler = nil
        lock.lock(); self.listener = listener; startError = nil; lock.unlock()
        return true
    }

    private func fail(_ message: String) -> Bool {
        lock.lock(); startError = "계측 수신 포트를 열 수 없음: " + message; lock.unlock()
        return false
    }

    private func runOnQueueSync(_ work: () -> Void) {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            work()
        } else {
            queue.sync(execute: work)
        }
    }

    public func stop() {
        runOnQueueSync {
            let current: NWListener? = lock.withLock {
                stopped = true
                let active = listener
                listener = nil
                return active
            }
            current?.stateUpdateHandler = nil
            current?.newConnectionHandler = nil
            current?.cancel()
        }
        let open: [TelemetryHTTPConnection] = lock.withLock {
            let values = Array(connections.values)
            connections.removeAll()
            return values
        }
        for connection in open { connection.closeSync() }
    }

    private func accept(_ connection: NWConnection) {
        let handler = TelemetryHTTPConnection(connection: connection, receiver: self)
        let active: Bool = lock.withLock {
            guard !stopped else { return false }
            connections[ObjectIdentifier(handler)] = handler
            return true
        }
        guard active else {
            connection.cancel()
            return
        }
        handler.start()
    }

    fileprivate func finished(_ handler: TelemetryHTTPConnection) {
        lock.lock(); connections[ObjectIdentifier(handler)] = nil; lock.unlock()
    }

    /// Status for one complete request (path, headers already checked): 200 when the body reached the store.
    fileprivate func handleBody(_ body: Data, gzip: Bool) -> Int {
        var data = body
        if gzip {
            do {
                data = try TelemetryGzip.decompress(body, limit: Self.maxBodyBytes)
            } catch TelemetryGzip.Failure.tooLarge {
                return 413
            } catch {
                return 400
            }
        }
        do {
            try store.ingest(data)
        } catch {
            return 400
        }
        lock.lock(); acceptedCount += 1; lock.unlock()
        return 200
    }

    /// application/json only: a web page can send text/plain to 127.0.0.1 without asking, but not JSON.
    public static func isJSON(_ contentType: String?) -> Bool {
        guard let contentType else { return false }
        let main = contentType.split(separator: ";", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return main.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("application/json") == .orderedSame
    }

    private final class StartOutcome: @unchecked Sendable {
        private let lock = NSLock()
        private var settled = false
        private var problem: String?
        func set(_ value: String?) {
            lock.lock(); defer { lock.unlock() }
            if !settled { settled = true; problem = value }
        }
        var value: String? { lock.lock(); defer { lock.unlock() }; return settled ? problem : "timed out" }
    }
}

/// One TCP connection: reads requests one after another (keep-alive) and answers each with `{}`.
private final class TelemetryHTTPConnection: @unchecked Sendable {
    private struct Head {
        var method: String
        var path: String
        var version: String
        var headers: [String: String]
        func header(_ name: String) -> String? { headers[name.lowercased()] }
    }

    private enum Phase {
        case head
        case fixedBody(Head, status: Int, length: Int)
        case chunkedBody(Head, status: Int, decoder: TelemetryChunkedDecoder)
    }

    private static let queueKey = DispatchSpecificKey<UInt8>()
    private let connection: NWConnection
    private weak var receiver: TelemetryReceiver?
    private let queue = DispatchQueue(label: "TokenOverlay.TelemetryReceiver.connection")
    private var buffer = TelemetryBuffer()
    private var phase = Phase.head
    private var closed = false
    private var closing = false

    init(connection: NWConnection, receiver: TelemetryReceiver) {
        self.connection = connection
        self.receiver = receiver
        queue.setSpecific(key: Self.queueKey, value: 1)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.queue.async { self?.close() }
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    func closeSync() {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            close()
        } else {
            queue.sync { self.close() }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        phase = .head
        buffer.clear()
        connection.cancel()
        receiver?.finished(self)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.buffer.append(data) }
            self.process()
            if self.closed || self.closing { return }
            if complete || error != nil { self.close(); return }
            self.receive()
        }
    }

    private func process() {
        while !closed && !closing {
            switch phase {
            case .head:
                guard let end = buffer.data.range(of: Data("\r\n\r\n".utf8)) else {
                    if buffer.count > TelemetryReceiver.maxHeaderBytes { respond(400, keepAlive: false) }
                    return
                }
                let headText = String(decoding: buffer.data[buffer.data.startIndex..<end.lowerBound], as: UTF8.self)
                buffer.removePrefix(end.upperBound - buffer.data.startIndex)
                guard let head = Self.parseHead(headText) else { respond(400, keepAlive: false); return }
                startBody(head)
            case .fixedBody(let head, let status, let length):
                guard buffer.count >= length else { return }
                let body = Data(buffer.data.prefix(length))
                buffer.removePrefix(length)
                phase = .head
                finishBody(head, status: status, body: body)
            case .chunkedBody(let head, let status, var decoder):
                switch decoder.consume(from: &buffer) {
                case .incomplete:
                    phase = .chunkedBody(head, status: status, decoder: decoder)
                    return
                case .malformed: respond(400, keepAlive: false); return
                case .tooLarge: respond(413, keepAlive: false); return
                case .complete(let body):
                    phase = .head
                    finishBody(head, status: status, body: body)
                }
            }
        }
    }

    private func finishBody(_ head: Head, status: Int, body: Data) {
        if status != 200 {
            respond(status, keepAlive: false)
            return
        }
        let gzip = head.header("content-encoding")?.caseInsensitiveCompare("gzip") == .orderedSame
        let result = receiver?.handleBody(body, gzip: gzip) ?? 503
        respond(result, keepAlive: result == 200 && Self.keepsAlive(head))
    }

    private func startBody(_ head: Head) {
        var status = 200
        if head.method != "POST" || (head.path != "/v1/traces" && head.path != "/v1/logs") {
            status = 404
        } else if !TelemetryReceiver.isJSON(head.header("content-type")) {
            status = 415
        }
        let chunked = head.header("transfer-encoding")?.lowercased().contains("chunked") ?? false
        var length: Int?
        if !chunked {
            if let text = head.header("content-length") {
                guard let value = Int(text.trimmingCharacters(in: .whitespaces)), value >= 0 else {
                    respond(400, keepAlive: false); return
                }
                length = value
            } else if head.method == "POST" || head.method == "PUT" {
                respond(status == 200 ? 411 : status, keepAlive: false); return
            } else {
                length = 0
            }
        }
        if status == 200, let length, length > TelemetryReceiver.maxBodyBytes { status = 413 }
        let expectsContinue = head.header("expect")?.caseInsensitiveCompare("100-continue") == .orderedSame
        if status != 200 {
            // Read a small refused body to the end so the client sees the answer, not a reset; otherwise answer now.
            if let length, length <= TelemetryReceiver.maxBodyBytes, !expectsContinue {
                phase = .fixedBody(head, status: status, length: length)
            } else {
                respond(status, keepAlive: false)
            }
            return
        }
        if expectsContinue { send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), then: nil) }
        if let length {
            phase = .fixedBody(head, status: 200, length: length)
        } else {
            phase = .chunkedBody(head, status: 200, decoder: TelemetryChunkedDecoder(bodyLimit: TelemetryReceiver.maxBodyBytes))
        }
    }

    private func respond(_ status: Int, keepAlive: Bool) {
        let reply = "{}"
        var text = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        text += "Content-Type: application/json\r\nContent-Length: \(reply.utf8.count)\r\n"
        if !keepAlive { text += "Connection: close\r\n" }
        text += "\r\n" + reply
        if keepAlive {
            send(Data(text.utf8), then: nil)
        } else {
            // No further requests are read on this connection; it closes once the answer is out.
            closing = true
            phase = .head
            buffer.clear()
            send(Data(text.utf8)) { [weak self] in
                guard let self else { return }
                self.queue.async { self.close() }
            }
        }
    }

    private func send(_ data: Data, then: (() -> Void)?) {
        connection.send(content: data, completion: .contentProcessed { _ in then?() })
    }

    private static func keepsAlive(_ head: Head) -> Bool {
        let connection = head.header("connection")?.lowercased() ?? ""
        if head.version == "HTTP/1.0" { return connection.contains("keep-alive") }
        return !connection.contains("close")
    }

    private static func parseHead(_ text: String) -> Head? {
        let lines = text.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "content-length", let known = headers[name], known != value { return nil }
            headers[name] = value
        }
        var target = String(parts[1])
        if let scheme = target.range(of: "://") {
            let rest = target[scheme.upperBound...]
            target = rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? "/"
        }
        if let cut = target.firstIndex(where: { $0 == "?" || $0 == "#" }) { target = String(target[..<cut]) }
        return Head(method: String(parts[0]), path: target, version: String(parts[2]), headers: headers)
    }

    enum Dechunked {
        case incomplete, malformed, tooLarge
        case complete(Data, consumed: Int)
    }

    /// Transfer-Encoding: chunked, read from the start of `data`.
    static func dechunk(_ data: Data, limit: Int, framingLimit: Int = TelemetryReceiver.maxHeaderBytes) -> Dechunked {
        var buffer = TelemetryBuffer()
        buffer.append(data)
        let initialCount = buffer.count
        var decoder = TelemetryChunkedDecoder(bodyLimit: limit, framingLimit: framingLimit)
        switch decoder.consume(from: &buffer) {
        case .incomplete: return .incomplete
        case .malformed: return .malformed
        case .tooLarge: return .tooLarge
        case .complete(let body): return .complete(body, consumed: initialCount - buffer.count)
        }
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 411: return "Length Required"
        case 413: return "Request Entity Too Large"
        case 415: return "Unsupported Media Type"
        default: return "Service Unavailable"
        }
    }
}

/// Rolling byte buffer over Foundation.Data. `Data.removeFirst`/`removeSubrange` only advances `startIndex` without
/// reclaiming the consumed prefix, so a long-lived keep-alive connection would otherwise grow its backing allocation
/// unboundedly. Resetting when empty and rebasing once the dead prefix passes 64 KiB keeps memory bounded.
struct TelemetryBuffer {
    static let compactThreshold = 64 * 1024
    private(set) var data = Data()

    var count: Int { data.count }
    var isEmpty: Bool { data.isEmpty }
    var startIndex: Int { data.startIndex }

    mutating func append(_ chunk: Data) {
        if data.isEmpty {
            data = chunk.startIndex == 0 ? chunk : Data(chunk)
        } else {
            data.append(chunk)
        }
    }

    mutating func removePrefix(_ count: Int) {
        guard count > 0 else { return }
        if count >= data.count {
            data = Data()
            return
        }
        data.removeFirst(count)
        if data.startIndex >= Self.compactThreshold {
            data = Data(data)
        }
    }

    mutating func clear() {
        data = Data()
    }
}

/// Incremental HTTP/1.1 Transfer-Encoding: chunked decoder.
/// Tracks parsing state across TCP reads without copying/re-parsing earlier bytes, prevents integer overflow on chunk
/// sizes, and caps both payload size (`bodyLimit`) and cumulative framing/extension/trailer bytes (`framingLimit`).
struct TelemetryChunkedDecoder {
    enum StepResult: Equatable {
        case incomplete
        case malformed
        case tooLarge
        case complete(Data)
    }

    private enum State {
        case sizeLine
        case data(remaining: Int)
        case dataCRLF
        case trailers
    }

    private let bodyLimit: Int
    private let framingLimit: Int
    private var state = State.sizeLine
    private var body = Data()
    private var framingBytes = 0

    init(bodyLimit: Int, framingLimit: Int = TelemetryReceiver.maxHeaderBytes) {
        self.bodyLimit = bodyLimit
        self.framingLimit = framingLimit
    }

    mutating func consume(from buffer: inout TelemetryBuffer) -> StepResult {
        while true {
            switch state {
            case .sizeLine:
                guard let line = popLine(from: &buffer) else {
                    if buffer.count > framingLimit - framingBytes { return .tooLarge }
                    return .incomplete
                }
                guard let line else { return .tooLarge }
                let sizeText = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                let trimmed = sizeText.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty,
                      trimmed.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                      let size = Int(trimmed, radix: 16), size >= 0 else { return .malformed }
                if size == 0 {
                    state = .trailers
                } else {
                    guard size <= bodyLimit - body.count else { return .tooLarge }
                    state = .data(remaining: size)
                }
            case .data(let remaining):
                guard !buffer.isEmpty else { return .incomplete }
                let take = min(remaining, buffer.count)
                body.append(buffer.data.prefix(take))
                buffer.removePrefix(take)
                let left = remaining - take
                if left > 0 {
                    state = .data(remaining: left)
                    return .incomplete
                }
                state = .dataCRLF
            case .dataCRLF:
                guard buffer.count >= 2 else { return .incomplete }
                let start = buffer.data.startIndex
                let cr = buffer.data[start]
                let lf = buffer.data[buffer.data.index(after: start)]
                guard cr == 0x0D, lf == 0x0A else { return .malformed }
                guard 2 <= framingLimit - framingBytes else { return .tooLarge }
                framingBytes += 2
                buffer.removePrefix(2)
                state = .sizeLine
            case .trailers:
                guard let line = popLine(from: &buffer) else {
                    if buffer.count > framingLimit - framingBytes { return .tooLarge }
                    return .incomplete
                }
                guard let line else { return .tooLarge }
                if line.isEmpty {
                    let completed = body
                    body = Data()
                    return .complete(completed)
                }
            }
        }
    }

    private mutating func popLine(from buffer: inout TelemetryBuffer) -> String?? {
        let data = buffer.data
        guard let crlf = data.range(of: Self.crlf) else { return .none }
        let consumed = crlf.upperBound - data.startIndex
        guard consumed <= framingLimit - framingBytes else { return .some(nil) }
        let text = String(decoding: data[data.startIndex..<crlf.lowerBound], as: UTF8.self)
        framingBytes += consumed
        buffer.removePrefix(consumed)
        return .some(text)
    }

    private static let crlf = Data([0x0D, 0x0A])
}

/// gzip (RFC 1952) through the Compression framework's raw-deflate decoder; header, CRC-32 and length checked,
/// several members read one after another (as GZipStream does).
enum TelemetryGzip {
    enum Failure: Error { case invalid, tooLarge }

    static func decompress(_ data: Data, limit: Int) throws -> Data {
        let bytes = [UInt8](data)
        var output = Data()
        var index = 0
        if bytes.isEmpty { return output }
        while index < bytes.count {
            index = try header(bytes, from: index)
            let inflated = try inflate(bytes, from: index, limit: limit - output.count)
            // The decoder reads past the end of the deflate data, so the member's end is found by its trailer: the
            // CRC-32 and length of what it inflated, followed by the end of the body or the next member.
            let crc = crc32(inflated)
            let size = UInt32(truncatingIfNeeded: inflated.count)
            let trailer: [UInt8] = [UInt8(crc & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 24),
                                    UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)]
            var end = -1
            var at = index
            while at + 8 <= bytes.count {
                if bytes[at] == trailer[0] && bytes[at..<at + 8].elementsEqual(trailer)
                    && (at + 8 == bytes.count || (at + 10 <= bytes.count && bytes[at + 8] == 0x1F && bytes[at + 9] == 0x8B)) {
                    end = at + 8
                    break
                }
                at += 1
            }
            guard end > 0 else { throw Failure.invalid }
            output.append(inflated)
            index = end
        }
        return output
    }

    private static func header(_ bytes: [UInt8], from start: Int) throws -> Int {
        var index = start
        guard index + 10 <= bytes.count, bytes[index] == 0x1F, bytes[index + 1] == 0x8B, bytes[index + 2] == 8 else { throw Failure.invalid }
        let flags = bytes[index + 3]
        guard flags & 0xE0 == 0 else { throw Failure.invalid }
        index += 10
        if flags & 0x04 != 0 {
            guard index + 2 <= bytes.count else { throw Failure.invalid }
            index += 2 + (Int(bytes[index]) | Int(bytes[index + 1]) << 8)
        }
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {
            while index < bytes.count && bytes[index] != 0 { index += 1 }
            index += 1
        }
        if flags & 0x02 != 0 { index += 2 }
        guard index <= bytes.count else { throw Failure.invalid }
        return index
    }

    private static func inflate(_ bytes: [UInt8], from start: Int, limit: Int) throws -> Data {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure.invalid
        }
        defer { compression_stream_destroy(stream) }
        let chunk = 64 * 1024
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { destination.deallocate() }
        var output = Data()
        return try bytes.withUnsafeBufferPointer { buffer -> Data in
            stream.pointee.src_ptr = buffer.baseAddress!.advanced(by: start)
            stream.pointee.src_size = bytes.count - start
            while true {
                stream.pointee.dst_ptr = destination
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, 0)
                let produced = chunk - stream.pointee.dst_size
                if produced > 0 {
                    if output.count + produced > limit { throw Failure.tooLarge }
                    output.append(destination, count: produced)
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    return output
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && stream.pointee.src_size == 0 { throw Failure.invalid }
                default:
                    throw Failure.invalid
                }
            }
        }
    }

    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32<C: Collection>(_ data: C) -> UInt32 where C.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}
