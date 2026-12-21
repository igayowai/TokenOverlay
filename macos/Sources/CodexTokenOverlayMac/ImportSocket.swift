import Foundation
import Darwin
import CodexTokenCore

/// Hands an OpenCode Go key to the running app, which saves it in the keychain from the logged-in (GUI) session.
/// Needed because an ssh session may not use the login keychain (errSecInteractionNotAllowed, -25308, seen
/// 2026-12-05 when the Windows PC sent its key over ssh). The key travels only through a Unix socket in a folder only
/// this user can open, and the app accepts connections from this same user only; nothing is written to disk.
/// Protocol: one line "name<TAB>key\n" in, one line "<OSStatus>\n" out.
final class ImportSocket {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TokenOverlay", isDirectory: true)
    }
    static var path: String { folder.appendingPathComponent("import.sock").path }

    private let queue = DispatchQueue(label: "TokenOverlay.importSocket", qos: .utility)
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var socketPath: String?
    private var ownsSocketFile = false

    deinit { stop() }

    // MARK: server (inside the running app)

    @discardableResult
    static func startServer(onSaved: @escaping () -> Void) -> ImportSocket {
        let server = ImportSocket()
        server.start(onSaved: onSaved)
        return server
    }

    func start(onSaved: @escaping () -> Void) {
        stop()
        let currentPath = Self.path
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        chmod(Self.folder.path, 0o700)
        unlink(currentPath)

        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { return }
        guard var address = Self.makeAddress(path: currentPath) else {
            close(listener)
            return
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(listener)
            return
        }
        chmod(currentPath, 0o600)
        guard listen(listener, 4) == 0 else {
            close(listener)
            unlink(currentPath)
            return
        }
        let flags = fcntl(listener, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(listener, F_SETFL, flags | O_NONBLOCK) }

        let readSource = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        readSource.setEventHandler {
            while true {
                let connection = accept(listener, nil, nil)
                if connection < 0 { break }
                let connFlags = fcntl(connection, F_GETFL, 0)
                if connFlags >= 0 { _ = fcntl(connection, F_SETFL, connFlags & ~O_NONBLOCK) }
                var noSigPipe: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
                if Self.handle(connection) { DispatchQueue.main.async(execute: onSaved) }
                close(connection)
            }
        }
        readSource.setCancelHandler {
            close(listener)
        }
        lock.withLock {
            source = readSource
            socketPath = currentPath
            ownsSocketFile = true
        }
        readSource.resume()
    }

    func stop() {
        let (activeSource, pathToRemove): (DispatchSourceRead?, String?) = lock.withLock {
            let currentSource = source
            source = nil
            let currentPath = ownsSocketFile ? socketPath : nil
            socketPath = nil
            ownsSocketFile = false
            return (currentSource, currentPath)
        }
        activeSource?.cancel()
        if let pathToRemove {
            unlink(pathToRemove)
        }
    }

    private static func handle(_ connection: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(connection, &uid, &gid) == 0, uid == getuid() else { return false }
        setTimeout(connection)
        guard let line = readLine(connection) else { return false }
        let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
        var status: OSStatus = errSecParam
        if parts.count == 2, parts[0].hasPrefix("OpenCode Go"), GoKeys.looksLikeKey(parts[1]) {
            status = GoKeys.saveStatus(parts[0], key: parts[1])
        }
        _ = "\(status)\n".withCString { write(connection, $0, strlen($0)) }
        return status == errSecSuccess
    }

    // MARK: client (the --import-go-key command)

    /// The app's answer, or nil when no running app is listening.
    static func send(name: String, key: String) -> OSStatus? {
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        guard client >= 0 else { return nil }
        defer { close(client) }
        guard var address = makeAddress(path: path) else { return nil }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return nil }
        setTimeout(client)
        let message = name + "\t" + key + "\n"
        let sent = message.withCString { write(client, $0, strlen($0)) }
        guard sent > 0, let answer = readLine(client) else { return nil }
        return OSStatus(answer.trimmingCharacters(in: .whitespaces))
    }

    // MARK: helpers

    private static func makeAddress(path: String = path) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        return address
    }

    private static func setTimeout(_ fd: Int32) {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Reads up to the first newline (at most 4 KB).
    private static func readLine(_ fd: Int32) -> String? {
        var data = Data()
        var byte: UInt8 = 0
        while data.count < 4096 {
            let count = read(fd, &byte, 1)
            if count <= 0 { break }
            if byte == 0x0A { return String(data: data, encoding: .utf8) }
            data.append(byte)
        }
        return data.isEmpty ? nil : String(data: data, encoding: .utf8)
    }
}
