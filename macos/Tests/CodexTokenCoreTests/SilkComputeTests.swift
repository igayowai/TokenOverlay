import Foundation
import Security
import Testing
@testable import CodexTokenCore

private final class MockSilkURLProtocol: URLProtocol, @unchecked Sendable {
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

private func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("TokenOverlaySilkTests-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite(.serialized) struct SilkComputeTests {
    @Test func formatBalanceRules() {
        #expect(SilkCompute.formatBalance(nil) == "—")
        #expect(SilkCompute.formatBalance(.nan) == "—")
        #expect(SilkCompute.formatBalance(.infinity) == "—")
        #expect(SilkCompute.formatBalance(-.infinity) == "—")

        #expect(SilkCompute.formatBalance(9.99109) == "$9.99")
        #expect(SilkCompute.formatBalance(0.0) == "$0.00")
        #expect(SilkCompute.formatBalance(-0.0) == "$0.00")
        #expect(SilkCompute.formatBalance(-0.001) == "$0.00")
        #expect(SilkCompute.formatBalance(-0.005) == "-$0.01")
        #expect(SilkCompute.formatBalance(1.125) == "$1.13")
        #expect(SilkCompute.formatBalance(125.4) == "$125.40")
        #expect(SilkCompute.formatBalance(-0.12) == "-$0.12")
        #expect(SilkCompute.formatBalance(7.933496) == "$7.93")
        #expect(SilkCompute.formatBalance(999.99) == "$999.99")
        #expect(SilkCompute.formatBalance(999.994) == "$999.99")
        #expect(SilkCompute.formatBalance(999.995) == "$1000")
        #expect(SilkCompute.formatBalance(-999.995) == "-$1000")

        #expect(SilkCompute.formatBalance(1000.0) == "$1000")
        #expect(SilkCompute.formatBalance(1234.5) == "$1235")
        #expect(SilkCompute.formatBalance(1234.6) == "$1235")
        #expect(SilkCompute.formatBalance(-1234.5) == "-$1235")
        #expect(SilkCompute.formatBalance(-1234.6) == "-$1235")
    }

    @Test func formatResetDateUsesKoreaTimezone() {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let sameDay = iso.date(from: "2027-01-14T14:57:13.000Z")!
        let nextDayKST = iso.date(from: "2027-01-14T16:00:00.000Z")!
        #expect(SilkCompute.formatResetDate(sameDay) == "01/14")
        #expect(SilkCompute.formatResetDate(nextDayKST) == "01/15")
    }

    @Test func parseLiveShapeAndEdgeCases() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fullJSON = """
        {"object":"balance","currency":"usd","balance":9.99109,"plan":{"remaining":7.933496,"resets_at":"2027-01-14T14:57:13.000Z"}}
        """
        let full = try #require(SilkCompute.parse(fullJSON, readAt: now))
        #expect(abs((full.balance ?? 0) - 9.99109) < 1e-9)
        #expect(full.currency == "usd")
        #expect(abs((full.planRemaining ?? 0) - 7.933496) < 1e-9)
        #expect(full.planResetsAt != nil)
        #expect(full.readAt == now && full.problem == nil)

        // plan: null and plan omitted are both valid; missing currency defaults to "usd".
        let nullPlan = try #require(SilkCompute.parse(#"{"balance":0,"plan":null}"#))
        #expect(nullPlan.balance == 0 && nullPlan.currency == "usd" && nullPlan.planRemaining == nil && nullPlan.planResetsAt == nil)

        let noPlan = try #require(SilkCompute.parse(#"{"balance":42.5}"#))
        #expect(noPlan.balance == 42.5 && noPlan.currency == "usd" && noPlan.planRemaining == nil)

        // Missing / non-numeric / bool balance or invalid JSON → nil.
        #expect(SilkCompute.parse(#"{"object":"balance","currency":"usd"}"#) == nil)
        #expect(SilkCompute.parse(#"{"balance":"9.99"}"#) == nil)
        #expect(SilkCompute.parse(#"{"balance":true}"#) == nil)
        #expect(SilkCompute.parse(#"{"balance":null}"#) == nil)
        #expect(SilkCompute.parse("{broken") == nil)
    }

    @Test func readingMergePreservesCachedBalanceOnTransientFailure() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = t0.addingTimeInterval(86400 * 30)
        let baseline = SilkComputeReading(balance: 9.99, currency: "usd", planRemaining: 7.93, planResetsAt: reset, readAt: t0)

        let transient = SilkComputeReading(problem: "조회 실패 02:15")
        let merged = baseline.merged(with: transient)
        #expect(merged.balance == 9.99 && merged.planRemaining == 7.93 && merged.planResetsAt == reset)
        #expect(merged.readAt == t0 && merged.problem == "조회 실패 02:15")

        let rateLimited = SilkComputeReading(problem: "요청 제한 (HTTP 429)", retryAfter: 180)
        let merged429 = baseline.merged(with: rateLimited)
        #expect(merged429.balance == 9.99 && merged429.retryAfter == 180 && merged429.problem == "요청 제한 (HTTP 429)")

        let recovered = SilkComputeReading(balance: 8.50, currency: "usd", readAt: t0.addingTimeInterval(300))
        let after = merged429.merged(with: recovered)
        #expect(after.balance == 8.50 && after.problem == nil && after.retryAfter == nil && after.planRemaining == nil)
    }

    @Test func fetchHandlesHeadersStatusesAndErrors() {
        let now = ISO8601DateFormatter().date(from: "2026-12-14T17:15:00Z")! // 02:15 KST
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSilkURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            MockSilkURLProtocol.setHandler(nil)
            session.invalidateAndCancel()
        }

        // 200 OK verifies URL, method, Authorization and User-Agent headers.
        var seenRequest: URLRequest?
        MockSilkURLProtocol.setHandler { req in
            seenRequest = req
            let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
            let body = Data(#"{"object":"balance","currency":"usd","balance":9.99109,"plan":{"remaining":7.933496,"resets_at":"2027-01-14T14:57:13.000Z"}}"#.utf8)
            return (response, body, nil)
        }
        let ok = SilkCompute.fetch(key: "sk-silk-test-key-12345", now: now, session: session)
        #expect(seenRequest?.url == SilkCompute.url)
        #expect(seenRequest?.httpMethod == "GET")
        #expect(seenRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-silk-test-key-12345")
        #expect(seenRequest?.value(forHTTPHeaderField: "User-Agent") == "TokenOverlay")
        #expect(ok.balance == 9.99109 && ok.problem == nil && ok.readAt == now)

        // 401 and 403 → "키가 맞지 않음".
        for status in [401, 403] {
            MockSilkURLProtocol.setHandler { req in
                (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil), Data(), nil)
            }
            let auth = SilkCompute.fetch(key: "sk-silk-test-key-12345", now: now, session: session)
            #expect(auth.balance == nil && auth.problem == "키가 맞지 않음" && auth.isAuthFailure)
        }

        // 429 with Retry-After clamped to 60...900 and default 300.
        MockSilkURLProtocol.setHandler { req in
            (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "125"]), Data(), nil)
        }
        let limited = SilkCompute.fetch(key: "sk-silk-test-key-12345", now: now, session: session)
        #expect(limited.problem == "요청 제한 (HTTP 429)" && limited.retryAfter == 125 && limited.balance == nil)

        MockSilkURLProtocol.setHandler { req in
            (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: nil), Data(), nil)
        }
        let defaultLimited = SilkCompute.fetch(key: "sk-silk-test-key-12345", now: now, session: session)
        #expect(defaultLimited.problem == "요청 제한 (HTTP 429)" && defaultLimited.retryAfter == 300)

        // Other non-2xx → "조회 실패 (HTTP N)".
        MockSilkURLProtocol.setHandler { req in
            (HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil), Data(), nil)
        }
        let serverErr = SilkCompute.fetch(key: "sk-silk-test-key-12345", now: now, session: session)
        #expect(serverErr.problem == "조회 실패 (HTTP 503)" && serverErr.balance == nil)

        // 200 OK with bad JSON → "응답 형식이 달라짐".
        MockSilkURLProtocol.setHandler { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil), Data(#"{"balance":"bad"}"#.utf8), nil)
        }
        let badShape = SilkCompute.fetch(key: "sk-silk-test-key-12345", now: now, session: session)
        #expect(badShape.problem == "응답 형식이 달라짐" && badShape.balance == nil)

        // Network failure → "조회 실패 HH:mm".
        MockSilkURLProtocol.setHandler { _ in (nil, Data(), URLError(.timedOut)) }
        let netErr = SilkCompute.fetch(key: "sk-silk-test-key-12345", now: now, session: session)
        #expect(netErr.problem == "조회 실패 02:15" && netErr.balance == nil)
    }

    @Test func keychainHelpersUseSecurityStdinOnly() {
        var stored: String?
        let secret = "sk-silk-manual-key-987654"

        let saved = SilkComputeKeys.saveStatus(
            "  \(secret)\n",
            runSecurity: { args, input in
                #expect(args == ["-i"], "key must never be passed on CLI args")
                let cmd = input ?? ""
                #expect(cmd.hasPrefix("add-generic-password -U "))
                #expect(cmd.contains("-s \"TokenOverlay.SilkCompute\""))
                #expect(cmd.contains("-a \"Silk Compute\""))
                #expect(cmd.contains("-l \"TokenOverlay · Silk Compute\""))
                #expect(cmd.contains("-w \"\(secret)\""))
                stored = secret
                return (0, "", "")
            },
            readBack: { stored }
        )
        #expect(saved == errSecSuccess)

        let read = SilkComputeKeys.readKeychain { args, input in
            #expect(args == ["-i"])
            #expect(input == "find-generic-password -s \"TokenOverlay.SilkCompute\" -a \"Silk Compute\" -w\n")
            return (0, "\(secret)\n", "")
        }
        #expect(read == secret)

        let deleted = SilkComputeKeys.delete { args, input in
            #expect(args == ["-i"])
            #expect(input == "delete-generic-password -s \"TokenOverlay.SilkCompute\" -a \"Silk Compute\"\n")
            stored = nil
            return (0, "", "")
        }
        #expect(deleted)

        // Invalid key is rejected before invoking security.
        var called = false
        let bad = SilkComputeKeys.saveStatus("short", runSecurity: { _, _ in called = true; return (0, "", "") }, readBack: { nil })
        #expect(bad == errSecParam && !called)

        // Locked keychain reports errSecInteractionNotAllowed.
        let denied = SilkComputeKeys.saveStatus(secret, runSecurity: { _, _ in (36, "", "User interaction is not allowed.") }, readBack: { nil })
        #expect(denied == errSecInteractionNotAllowed)

        // hasKeychainKey checks attributes without reading secret.
        let found = SilkComputeKeys.hasKeychainKey { query in
            #expect(query[kSecAttrService as String] as? String == "TokenOverlay.SilkCompute")
            #expect(query[kSecAttrAccount as String] as? String == "Silk Compute")
            return errSecSuccess
        }
        #expect(found)
        #expect(!SilkComputeKeys.hasKeychainKey { _ in errSecItemNotFound })
    }

    @Test func openCodeConfigAndAuthDiscoveryAndPriority() throws {
        let dir = tempDir()
        let configDir = dir.appendingPathComponent("config", isDirectory: true)
        let authURL = dir.appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        // 1. JSON5 opencode.jsonc with comments, trailing comma, case-insensitive provider and {env:...}.
        let jsonc = """
        {
          // Silk Compute provider
          "provider": {
            "SilkCompute": {
              "options": {
                "apiKey": "{env:MY_SILK_KEY}",
              },
            },
          },
        }
        """
        try Data(jsonc.utf8).write(to: configDir.appendingPathComponent("opencode.jsonc"))
        #expect(SilkComputeKeys.readOpenCodeConfig(directory: configDir.path, environment: [:]) == nil,
                "missing env var must not return literal placeholder")
        #expect(SilkComputeKeys.readOpenCodeConfig(directory: configDir.path, environment: ["MY_SILK_KEY": "sk-silk-from-env-12345"])
                == "sk-silk-from-env-12345")

        // 1b. When opencode.json exists with unrelated providers, readOpenCodeConfig still falls through to opencode.jsonc.
        try Data(#"{"provider":{"openai":{"options":{"apiKey":"sk-openai-only-12345"}}}}"#.utf8)
            .write(to: configDir.appendingPathComponent("opencode.json"))
        #expect(SilkComputeKeys.readOpenCodeConfig(directory: configDir.path, environment: ["MY_SILK_KEY": "sk-silk-from-env-12345"])
                == "sk-silk-from-env-12345")

        // 2. opencode.json takes precedence over opencode.jsonc and matches by options.baseURL host.
        let jsonByHost = """
        {
          "provider": {
            "other": {
              "options": { "baseURL": "https://api.openai.com/v1", "apiKey": "sk-openai-ignored-12345" }
            },
            "custom-silk": {
              "options": { "baseUrl": "https://api.silkcompute.com/v1", "apiKey": "sk-silk-from-host-12345" }
            }
          }
        }
        """
        try Data(jsonByHost.utf8).write(to: configDir.appendingPathComponent("opencode.json"))
        #expect(SilkComputeKeys.readOpenCodeConfig(directory: configDir.path, environment: [:]) == "sk-silk-from-host-12345")

        // 3. Fallback auth.json supports key / apiKey / token case-insensitively.
        try Data(#"{"SilkCompute":{"token":"sk-silk-from-auth-12345"}}"#.utf8).write(to: authURL)
        #expect(SilkComputeKeys.readOpenCodeAuth(path: authURL.path) == "sk-silk-from-auth-12345")

        // 4. Priority order: Keychain > OpenCode config > OpenCode auth.
        let p1 = SilkComputeKeys.resolveKey(
            keychainRead: { "sk-silk-from-keychain-12345" },
            openCodeConfigDirectory: configDir.path,
            openCodeAuthPath: authURL.path,
            environment: [:]
        )
        #expect(p1 == .init(key: "sk-silk-from-keychain-12345", source: .keychain))
        #expect(p1?.source.label == "직접 저장")

        let p2 = SilkComputeKeys.resolveKey(
            keychainRead: { nil },
            openCodeConfigDirectory: configDir.path,
            openCodeAuthPath: authURL.path,
            environment: [:]
        )
        #expect(p2 == .init(key: "sk-silk-from-host-12345", source: .openCodeConfig))
        #expect(p2?.source.label == "OpenCode 설정")

        // Empty config dir falls back to auth.json.
        let emptyConfig = dir.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyConfig, withIntermediateDirectories: true)
        let p3 = SilkComputeKeys.resolveKey(
            keychainRead: { nil },
            openCodeConfigDirectory: emptyConfig.path,
            openCodeAuthPath: authURL.path,
            environment: [:]
        )
        #expect(p3 == .init(key: "sk-silk-from-auth-12345", source: .openCodeAuth))
        #expect(p3?.source.label == "OpenCode 설정")

        // Nothing configured → nil.
        let none = SilkComputeKeys.resolveKey(
            keychainRead: { nil },
            openCodeConfigDirectory: emptyConfig.path,
            openCodeAuthPath: dir.appendingPathComponent("missing.json").path,
            environment: [:]
        )
        #expect(none == nil)
    }
}
