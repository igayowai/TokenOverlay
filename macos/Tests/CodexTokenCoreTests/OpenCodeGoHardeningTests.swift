import Foundation
import Security
import Testing
@testable import CodexTokenCore

private final class MockGoURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> (HTTPURLResponse?, Data, Error?))?

    static func setHandler(_ block: ((URLRequest) -> (HTTPURLResponse?, Data, Error?))?) {
        lock.withLock { handler = block }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let block = Self.lock.withLock { Self.handler }
        guard let block else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let (response, data, error) = block(request)
        if let error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct OpenCodeGoHardeningTests {
    @Test func usageReadingRetryAfterCompatibilityAndMerge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let baseline = UsageReading(windows: [LimitWindow(name: "월간", percent: 25, resetsAt: nil)], readAt: now)
        #expect(baseline.retryAfter == nil)

        let rateLimited = UsageReading(problem: "요청 제한 (HTTP 429)", retryAfter: 180)
        let merged = baseline.merged(with: rateLimited)
        #expect(merged.windows == baseline.windows)
        #expect(merged.problem == "요청 제한 (HTTP 429)")
        #expect(merged.readAt == now)
        #expect(merged.retryAfter == 180)

        let recovered = UsageReading(windows: [LimitWindow(name: "월간", percent: 30, resetsAt: nil)], readAt: now.addingTimeInterval(200))
        let afterRecovery = merged.merged(with: recovered)
        #expect(afterRecovery.windows.first?.percent == 30 && afterRecovery.problem == nil && afterRecovery.retryAfter == nil)
        #expect(UsageReading(problem: "x", retryAfter: 60) != UsageReading(problem: "x", retryAfter: 120))
    }

    @Test func keychainNamesDeduplicatePreservingOrder() {
        let raw = ["OpenCode Go", "OpenCode Go 2", "OpenCode Go", "OpenCode Go 3", "OpenCode Go 2", "OpenCode Go"]
        #expect(GoKeys.deduplicatedNames(raw) == ["OpenCode Go", "OpenCode Go 2", "OpenCode Go 3"])
        #expect(GoKeys.deduplicatedNames(["B", "A", "B"]) == ["B", "A"])
        #expect(GoKeys.deduplicatedNames([]).isEmpty)
    }

    @Test func saveStatusUsesUpdateFlagAndPreservesExistingKeyOnFailure() {
        var storedKey: String? = "sk-old-existing-key-12345"
        var invokedCommands: [String] = []

        // Failed update (e.g. locked keychain / interaction denied) must never delete the existing key.
        let denied = GoKeys.saveStatus(
            "OpenCode Go",
            key: "sk-new-replacement-key-999",
            runSecurity: { args, input in
                #expect(args == ["-i"])
                let cmd = input ?? ""
                invokedCommands.append(cmd)
                #expect(cmd.hasPrefix("add-generic-password -U "))
                #expect(!cmd.contains("delete-generic-password"))
                return (36, "", "User interaction is not allowed.")
            },
            readBack: { _ in storedKey }
        )
        #expect(denied == errSecInteractionNotAllowed)
        #expect(storedKey == "sk-old-existing-key-12345", "existing key stays intact when update fails")
        #expect(invokedCommands.count == 1)

        // Non-zero exit code returns IO error even if readBack somehow returned something.
        let ioFailed = GoKeys.saveStatus(
            "OpenCode Go",
            key: "sk-old-existing-key-12345",
            runSecurity: { _, _ in (44, "", "write failed") },
            readBack: { _ in storedKey }
        )
        #expect(ioFailed == errSecIO)

        // Successful `-U` update replaces in place without a prior delete.
        let updated = GoKeys.saveStatus(
            "OpenCode Go",
            key: "sk-new-replacement-key-999",
            runSecurity: { _, input in
                let cmd = input ?? ""
                #expect(cmd.contains("add-generic-password -U "))
                storedKey = "sk-new-replacement-key-999"
                return (0, "", "")
            },
            readBack: { _ in storedKey }
        )
        #expect(updated == errSecSuccess)
        #expect(storedKey == "sk-new-replacement-key-999")

        // Invalid key never calls security.
        var called = false
        let bad = GoKeys.saveStatus("OpenCode Go", key: "short", runSecurity: { _, _ in called = true; return (0, "", "") }, readBack: { _ in nil })
        #expect(bad == errSecParam && !called)
    }

    @Test func namesResultDistinguishesEmptyFromKeychainFailure() {
        let items: [[String: Any]] = [
            [kSecAttrAccount as String: "OpenCode Go 2"],
            [kSecAttrAccount as String: "OpenCode Go"],
            [kSecAttrAccount as String: "OpenCode Go 2"],
        ]
        let ok = GoKeys.namesResult { _ in (errSecSuccess, items as CFTypeRef) }
        #expect(ok == .success(["OpenCode Go", "OpenCode Go 2"]))

        let empty = GoKeys.namesResult { _ in (errSecItemNotFound, nil) }
        #expect(empty == .success([]))

        let locked = GoKeys.namesResult { _ in (errSecInteractionNotAllowed, nil) }
        #expect(locked == .failure(errSecInteractionNotAllowed))

        let authFailed = GoKeys.namesResult { _ in (errSecAuthFailed, nil) }
        #expect(authFailed == .failure(errSecAuthFailed))
    }

    @Test func addStatusUsesNoUpdateFlagAndRefusesToOverwriteExistingKey() {
        var stored: [String: String] = ["OpenCode Go": "sk-existing-secret-12345"]
        var commands: [String] = []

        // Existing name fails with errSecDuplicateItem and never passes -U or alters the existing key.
        let duplicate = GoKeys.addStatus(
            "OpenCode Go",
            key: "sk-new-secret-99999",
            runSecurity: { args, input in
                #expect(args == ["-i"])
                let cmd = input ?? ""
                commands.append(cmd)
                #expect(cmd.hasPrefix("add-generic-password -s "))
                #expect(!cmd.contains(" -U "))
                return (45, "", "security: SecKeychainItemCreateFromContent: The specified item already exists in the keychain.")
            },
            readBack: { stored[$0] }
        )
        #expect(duplicate == errSecDuplicateItem)
        #expect(stored["OpenCode Go"] == "sk-existing-secret-12345")
        #expect(commands.count == 1)

        // Brand-new name succeeds without -U.
        let added = GoKeys.addStatus(
            "OpenCode Go 2",
            key: "sk-second-secret-99999",
            runSecurity: { _, input in
                let cmd = input ?? ""
                #expect(cmd.hasPrefix("add-generic-password -s ") && !cmd.contains(" -U "))
                stored["OpenCode Go 2"] = "sk-second-secret-99999"
                return (0, "", "")
            },
            readBack: { stored[$0] }
        )
        #expect(added == errSecSuccess && stored["OpenCode Go 2"] == "sk-second-secret-99999")

        // Interaction denied & invalid params report accurate statuses.
        let denied = GoKeys.addStatus(
            "OpenCode Go 3",
            key: "sk-third-secret-99999",
            runSecurity: { _, _ in (36, "", "User interaction is not allowed.") },
            readBack: { _ in nil }
        )
        #expect(denied == errSecInteractionNotAllowed)
        #expect(GoKeys.addStatus("OpenCode Go 3", key: "bad", runSecurity: { _, _ in (0, "", "") }, readBack: { _ in nil }) == errSecParam)
    }

    @Test func rateLimitBackoffParsesSecondsAndHttpDatesWithClamping() {
        let now = ISO8601DateFormatter().date(from: "2026-12-14T04:00:00Z")!

        // Missing or invalid headers → default 300 s.
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: nil, now: now) == 300)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "", now: now) == 300)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "   ", now: now) == 300)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "soon", now: now) == 300)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "-10", now: now) == 300)

        // Integer seconds with 60...900 clamping.
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "0", now: now) == 60)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "15", now: now) == 60)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "60", now: now) == 60)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: " 180 ", now: now) == 180)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "900", now: now) == 900)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "3600", now: now) == 900)

        // IMF-fixdate (RFC 7231).
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "Mon, 14 Dec 2026 04:03:00 GMT", now: now) == 180)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "Mon, 14 Dec 2026 04:00:10 GMT", now: now) == 60)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "Mon, 14 Dec 2026 03:55:00 GMT", now: now) == 60)
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "Mon, 14 Dec 2026 05:00:00 GMT", now: now) == 900)

        // Obsolete RFC 850 and ANSI C asctime (with double space before single-digit day).
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "Monday, 14-Dec-26 04:04:00 GMT", now: now) == 240)
        let nov6 = ISO8601DateFormatter().date(from: "1994-11-06T08:45:00Z")!
        #expect(OpenCodeGo.rateLimitBackoff(retryAfterHeader: "Sun Nov  6 08:49:00 1994", now: nov6) == 240)
    }

    @Test func fetchHandles429RetryAfterThroughURLSession() {
        let now = ISO8601DateFormatter().date(from: "2026-12-14T04:00:00Z")!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGoURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            MockGoURLProtocol.setHandler(nil)
            session.invalidateAndCancel()
        }

        // 429 with integer Retry-After.
        MockGoURLProtocol.setHandler { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1",
                                           headerFields: ["Retry-After": "125"])
            return (response, Data(), nil)
        }
        let intLimited = OpenCodeGo.fetch(key: "sk-test-key-12345", now: now, session: session)
        #expect(intLimited.problem == "요청 제한 (HTTP 429)" && intLimited.retryAfter == 125 && intLimited.windows.isEmpty)

        // 429 with IMF-fixdate Retry-After.
        MockGoURLProtocol.setHandler { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1",
                                           headerFields: ["retry-after": "Mon, 14 Dec 2026 04:05:00 GMT"])
            return (response, Data(), nil)
        }
        let dateLimited = OpenCodeGo.fetch(key: "sk-test-key-12345", now: now, session: session)
        #expect(dateLimited.problem == "요청 제한 (HTTP 429)" && dateLimited.retryAfter == 300)

        // 429 with missing Retry-After defaults to 300 s.
        MockGoURLProtocol.setHandler { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: nil)
            return (response, Data(), nil)
        }
        let defaultLimited = OpenCodeGo.fetch(key: "sk-test-key-12345", now: now, session: session)
        #expect(defaultLimited.problem == "요청 제한 (HTTP 429)" && defaultLimited.retryAfter == 300)

        // 200 OK returns windows with nil retryAfter.
        MockGoURLProtocol.setHandler { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
            let body = Data(#"{"usage":{"monthly":{"status":"ok","percent":42.4,"resetsAt":"2026-12-31T00:00:00Z"}}}"#.utf8)
            return (response, body, nil)
        }
        let ok = OpenCodeGo.fetch(key: "sk-test-key-12345", now: now, session: session)
        #expect(ok.problem == nil && ok.retryAfter == nil && ok.window("월간")?.percent == 42)
    }
}
