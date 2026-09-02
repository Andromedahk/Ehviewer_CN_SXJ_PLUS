import Domain
import Foundation
import XCTest
@testable import EHNetworking

final class EHNetworkingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        URLProtocolStub.state.reset()
    }

    override func tearDown() {
        URLProtocolStub.state.reset()
        super.tearDown()
    }

    func testDefaultNetworkConfigurationMatchesAndroidSessionBaseline() {
        let configuration = NetworkConfiguration()

        XCTAssertEqual(configuration.requestTimeoutSeconds, 30)
        XCTAssertEqual(configuration.cacheDiskCapacityBytes, 50 * 1_024 * 1_024)
        XCTAssertEqual(configuration.retryPolicy.maximumAttempts, 3)
        XCTAssertEqual(configuration.defaultHeaders["User-Agent"], EHRequestHeaders.userAgent)
        XCTAssertEqual(EHNetworkingModule.name, "EHNetworking")
    }

    func testDefaultAndPerRequestHeadersCookiesAndResponseCookies() async throws {
        let cookieStore = makeCookieStore()
        XCTAssertTrue(cookieStore.setCookie(NetworkCookie(
            name: "ipb_member_id",
            value: "42",
            domain: "example.test"
        )))
        URLProtocolStub.state.enqueue(StubbedResult(
            statusCode: 200,
            headers: ["Set-Cookie": "igneous=abc; Path=/; Secure; HttpOnly"],
            data: Data("ok".utf8)
        ))

        let client = makeClient(cookieStore: cookieStore)
        let response = try await client.execute(NetworkRequest(
            url: testURL,
            headers: ["Accept-Language": "en-US"]
        ))

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.data, Data("ok".utf8))
        let request = try XCTUnwrap(URLProtocolStub.state.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), EHRequestHeaders.userAgent)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en-US")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Cookie")?.contains("ipb_member_id=42") == true)
        XCTAssertEqual(cookieStore.cookies(for: testURL).first(where: { $0.name == "igneous" })?.value, "abc")
    }

    func testRequestsAdoptWebViewUserAgentWithoutRebuildingClient() async throws {
        let userAgentStore = RequestUserAgentStore(initialValue: "Initial Browser")
        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 200))
        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 200))
        let client = makeClient(userAgentProvider: { userAgentStore.value })

        _ = try await client.execute(NetworkRequest(url: testURL))
        XCTAssertTrue(userAgentStore.update("  WKWebView Browser  "))
        XCTAssertFalse(userAgentStore.update("   "))
        _ = try await client.execute(NetworkRequest(url: testURL))

        let requests = URLProtocolStub.state.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "User-Agent"), "Initial Browser")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "User-Agent"), "WKWebView Browser")
    }

    func testIdempotentRequestRetries408429And5xxWithinBudget() async throws {
        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 500))
        URLProtocolStub.state.enqueue(StubbedResult(
            statusCode: 429,
            headers: ["Retry-After": "0"]
        ))
        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 200, data: Data("done".utf8)))
        let policy = RetryPolicy(
            maximumAttempts: 3,
            initialDelaySeconds: 0,
            maximumDelaySeconds: 0,
            jitterRatio: 0
        )
        let client = makeClient(retryPolicy: policy)

        let response = try await client.execute(NetworkRequest(url: testURL))

        XCTAssertEqual(response.attemptCount, 3)
        XCTAssertEqual(response.data, Data("done".utf8))
        XCTAssertEqual(URLProtocolStub.state.requests.count, 3)
    }

    func testReliabilityWeakNetworkRetriesConnectionLossAndTimeoutThenCompletes() async throws {
        URLProtocolStub.state.enqueue(StubbedResult(error: URLError(.networkConnectionLost)))
        URLProtocolStub.state.enqueue(StubbedResult(error: URLError(.timedOut)))
        URLProtocolStub.state.enqueue(StubbedResult(
            statusCode: 200,
            data: Data("recovered".utf8)
        ))
        let client = makeClient(retryPolicy: RetryPolicy(
            maximumAttempts: 3,
            initialDelaySeconds: 0,
            maximumDelaySeconds: 0,
            jitterRatio: 0
        ))

        let response = try await client.execute(NetworkRequest(url: testURL))

        XCTAssertEqual(response.attemptCount, 3)
        XCTAssertEqual(response.data, Data("recovered".utf8))
        XCTAssertEqual(URLProtocolStub.state.requests.count, 3)
    }

    func testNonIdempotentRequestDoesNotRetryWithoutExplicitOptIn() async {
        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 500))
        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 200))
        let policy = RetryPolicy(
            maximumAttempts: 3,
            initialDelaySeconds: 0,
            maximumDelaySeconds: 0,
            jitterRatio: 0
        )
        let client = makeClient(retryPolicy: policy)

        await assertAppError(.network(.badResponse)) {
            try await client.execute(NetworkRequest(url: testURL, method: .post))
        }
        XCTAssertEqual(URLProtocolStub.state.requests.count, 1)
    }

    func testTimeoutAndOfflineErrorsMapToDomainErrors() async {
        URLProtocolStub.state.enqueue(StubbedResult(error: URLError(.timedOut)))
        let client = makeClient(
            requestTimeoutSeconds: 17,
            retryPolicy: RetryPolicy(maximumAttempts: 1)
        )

        await assertAppError(.network(.timeout)) {
            try await client.execute(NetworkRequest(
                url: testURL,
                cachePolicy: .reloadIgnoringLocalCache
            ))
        }
        XCTAssertEqual(URLProtocolStub.state.requests.first?.timeoutInterval, 17)
        XCTAssertEqual(
            URLProtocolStub.state.requests.first?.cachePolicy,
            URLRequest.CachePolicy.reloadIgnoringLocalCacheData
        )

        XCTAssertEqual(
            NetworkErrorMapper.map(URLError(.notConnectedToInternet)),
            .network(.offline)
        )
        XCTAssertEqual(
            NetworkErrorMapper.map(URLError(.networkConnectionLost)),
            .network(.connectionLost)
        )
    }

    func testRateLimitAnd509HaveDistinctMappingsAnd509NeverRetries() async {
        XCTAssertEqual(NetworkErrorMapper.map(statusCode: 401), .network(.unauthorized))
        XCTAssertEqual(NetworkErrorMapper.map(statusCode: 403), .network(.unauthorized))
        XCTAssertEqual(NetworkErrorMapper.map(statusCode: 408), .network(.timeout))
        XCTAssertEqual(NetworkErrorMapper.map(statusCode: 429), .network(.rateLimited))
        XCTAssertEqual(NetworkErrorMapper.map(statusCode: 509), .quotaExceeded)

        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 509))
        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 200))
        let client = makeClient(retryPolicy: RetryPolicy(
            maximumAttempts: 3,
            initialDelaySeconds: 0,
            maximumDelaySeconds: 0,
            jitterRatio: 0
        ))

        await assertAppError(.quotaExceeded) {
            try await client.execute(NetworkRequest(url: testURL))
        }
        XCTAssertEqual(URLProtocolStub.state.requests.count, 1)
    }

    func testCancellingCallerCancelsInFlightURLSessionTask() async {
        URLProtocolStub.state.enqueue(.hanging)
        let client = makeClient(retryPolicy: RetryPolicy(maximumAttempts: 1))
        let url = testURL
        let operation = Task {
            try await client.execute(NetworkRequest(url: url))
        }

        for _ in 0..<100 where URLProtocolStub.state.requests.isEmpty {
            await Task.yield()
        }
        operation.cancel()

        do {
            _ = try await operation.value
            XCTFail("Expected cancellation")
        } catch let error as AppError {
            XCTAssertEqual(error, .cancelled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testRedirectPolicyLimitsHopsAndStripsCrossOriginCredentials() throws {
        let delegate = RequestSessionDelegate(
            policy: .follow(maximum: 1),
            cookieStore: makeCookieStore()
        )
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: testURL)
        let firstResponse = try XCTUnwrap(HTTPURLResponse(
            url: testURL,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": "https://other.test/next"]
        ))
        var firstRequest = URLRequest(url: URL(string: "https://other.test/next")!)
        firstRequest.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        firstRequest.setValue("session=secret", forHTTPHeaderField: "Cookie")
        let firstResult = LockedValue<URLRequest?>(nil)

        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: firstResponse,
            newRequest: firstRequest
        ) { firstResult.set($0) }

        let followed = try XCTUnwrap(firstResult.value)
        XCTAssertNil(followed.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(followed.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(delegate.snapshot().chain, [URL(string: "https://other.test/next")!])

        let secondResult = LockedValue<URLRequest?>(firstRequest)
        let secondResponse = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://other.test/next")!,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": "https://other.test/final"]
        ))
        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: secondResponse,
            newRequest: URLRequest(url: URL(string: "https://other.test/final")!)
        ) { secondResult.set($0) }

        XCTAssertNil(secondResult.value)
        XCTAssertTrue(delegate.snapshot().exceededMaximum)
        session.invalidateAndCancel()
    }

    func testSameOriginPolicyRejectsCrossOriginRedirectWithoutMarkingLimitExceeded() throws {
        let delegate = RequestSessionDelegate(
            policy: .sameOrigin(maximum: 3),
            cookieStore: makeCookieStore()
        )
        let response = try XCTUnwrap(HTTPURLResponse(
            url: testURL,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        ))
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: testURL)
        let result = LockedValue<URLRequest?>(URLRequest(url: testURL))

        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: URL(string: "https://other.test/")!)
        ) { result.set($0) }

        XCTAssertNil(result.value)
        XCTAssertFalse(delegate.snapshot().exceededMaximum)
        XCTAssertTrue(delegate.snapshot().chain.isEmpty)
        session.invalidateAndCancel()
    }

    func testCacheCanBeInspectedAndCleared() async {
        let client = makeClient()

        let usage = await client.cacheUsage()

        XCTAssertEqual(usage.memoryCapacityBytes, 16 * 1_024 * 1_024)
        XCTAssertEqual(usage.diskCapacityBytes, 0)
        await client.removeAllCachedResponses()
    }

    func testProtocolCacheServesFreshResponseWithoutAnotherNetworkLoad() async throws {
        let memoryCache = URLCache(memoryCapacity: 1_024 * 1_024, diskCapacity: 0)
        var cachedRequest = URLRequest(url: testURL)
        cachedRequest.timeoutInterval = 30
        for (name, value) in EHRequestHeaders.defaults {
            cachedRequest.setValue(value, forHTTPHeaderField: name)
        }
        let cachedResponse = try XCTUnwrap(HTTPURLResponse(
            url: testURL,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Cache-Control": "public, max-age=3600"]
        ))
        memoryCache.storeCachedResponse(
            CachedURLResponse(
                response: cachedResponse,
                data: Data("cached".utf8),
                storagePolicy: .allowedInMemoryOnly
            ),
            for: cachedRequest
        )
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        let client = EhAPIClient(
            configuration: NetworkConfiguration(
                waitsForConnectivity: false,
                retryPolicy: RetryPolicy(maximumAttempts: 1)
            ),
            cookieStore: makeCookieStore(),
            sessionConfiguration: sessionConfiguration,
            urlCache: memoryCache
        )

        let response = try await client.execute(NetworkRequest(
            url: testURL,
            cachePolicy: .returnCacheOnly
        ))

        XCTAssertEqual(response.data, Data("cached".utf8))
        XCTAssertTrue(URLProtocolStub.state.requests.isEmpty)
    }

    func testCookieStoreSupportsConcurrentSessionUpdates() {
        let store = makeCookieStore()

        DispatchQueue.concurrentPerform(iterations: 100) { index in
            XCTAssertTrue(store.setCookie(NetworkCookie(
                name: "cookie_\(index)",
                value: "value_\(index)",
                domain: "example.test"
            )))
        }

        XCTAssertEqual(store.cookies(for: testURL).count, 100)
        store.removeAllCookies()
        XCTAssertTrue(store.cookies(for: testURL).isEmpty)
    }

    func testSiteRouterSwitchesEverySiteScopedEndpointForTheNextRequest() async throws {
        let router = SiteRouter(site: .eHentai)
        let initialRoot = try await router.url(for: .root)
        let initialGallery = try await router.url(for: .gallery(gid: 42, token: "abcdef"))

        XCTAssertEqual(initialRoot.host, "e-hentai.org")
        XCTAssertEqual(initialGallery.absoluteString, "https://e-hentai.org/g/42/abcdef/")

        await router.switchSite(to: .exHentai)
        let selectedSite = await router.selectedSite()
        let api = try await router.url(for: .api)
        let popular = try await router.url(for: .popular)
        let imageSearch = try await router.url(for: .imageSearch)
        let home = try await router.url(for: .home)
        let news = try await router.url(for: .news)
        let topList = try await router.url(for: .topList)

        XCTAssertEqual(selectedSite, .exHentai)
        XCTAssertEqual(api.host, "exhentai.org")
        XCTAssertEqual(popular.host, "exhentai.org")
        XCTAssertEqual(imageSearch.host, "upld.exhentai.org")
        XCTAssertEqual(home.host, "e-hentai.org")
        XCTAssertEqual(news.host, "e-hentai.org")
        XCTAssertEqual(topList.host, "e-hentai.org")
    }

    func testSiteEndpointValidationRejectsUnsafeTokensAndPageIndexes() async {
        let router = SiteRouter()

        do {
            _ = try await router.url(for: .gallery(gid: 1, token: "token/escape"))
            XCTFail("Expected invalid token")
        } catch let error as SiteRouteError {
            XCTAssertEqual(error, .invalidToken)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await router.url(for: .galleryPage(
                gid: 1,
                pageToken: "abc123",
                pageIndex: -1
            ))
            XCTFail("Expected invalid page index")
        } catch let error as SiteRouteError {
            XCTAssertEqual(error, .invalidPageIndex)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSiteRouterMatchesAndroidGlobalAndUtilityRoutes() throws {
        let apiSignIn = try SiteRouter.url(for: .apiSignIn, site: .exHentai)
        let signIn = try SiteRouter.url(for: .signIn, site: .exHentai)
        let register = try SiteRouter.url(for: .register, site: .exHentai)
        let archive = try SiteRouter.url(
            for: .archive(gid: 42, token: "abcdef", option: "org"),
            site: .exHentai
        )
        let wiki = try SiteRouter.url(for: .wiki(tag: "female:big breasts"), site: .eHentai)
        let snapshot = SiteRouter.snapshot(for: .exHentai)

        XCTAssertEqual(
            apiSignIn.absoluteString,
            "https://forums.e-hentai.org/index.php?act=Login&CODE=01"
        )
        XCTAssertEqual(signIn.absoluteString, "https://forums.e-hentai.org/index.php?act=Login")
        XCTAssertEqual(
            register.absoluteString,
            "https://forums.e-hentai.org/index.php?act=Reg&CODE=00"
        )
        XCTAssertEqual(
            archive.absoluteString,
            "https://exhentai.org/archiver.php?gid=42&token=abcdef&or=org"
        )
        XCTAssertEqual(
            wiki.absoluteString,
            "https://ehwiki.org/wiki/female:big_breasts"
        )
        XCTAssertEqual(snapshot.origin, "https://exhentai.org")
        XCTAssertEqual(snapshot.referer, "https://exhentai.org")
    }

    func testProxyModesValidateAndApplyNativeURLSessionConfiguration() throws {
        XCTAssertThrowsError(try NetworkProxyEndpoint(host: "proxy.test", port: 0))
        XCTAssertThrowsError(try NetworkProxyEndpoint(host: "bad host", port: 8080))
        XCTAssertThrowsError(try NetworkProxyCredentials(username: "", password: "secret"))

        let endpoint = try NetworkProxyEndpoint(host: "Proxy.Test", port: 1080)
        XCTAssertEqual(endpoint.host, "proxy.test")

        let httpConfiguration = URLSessionConfiguration.ephemeral
        NetworkProxyConfiguration.httpConnect(endpoint: endpoint).apply(to: httpConfiguration)
        XCTAssertEqual(httpConfiguration.proxyConfigurations.count, 1)

        let socksConfiguration = URLSessionConfiguration.ephemeral
        NetworkProxyConfiguration.socks5(endpoint: endpoint).apply(to: socksConfiguration)
        XCTAssertEqual(socksConfiguration.proxyConfigurations.count, 1)

        let directConfiguration = URLSessionConfiguration.ephemeral
        NetworkProxyConfiguration.direct.apply(to: directConfiguration)
        XCTAssertTrue(directConfiguration.proxyConfigurations.isEmpty)
        XCTAssertEqual(
            directConfiguration.connectionProxyDictionary?["HTTPEnable"] as? Bool,
            false
        )
    }

    func testHostResolverUsesCustomBuiltInDoHThenSystemPrecedence() async throws {
        let customAddress = try XCTUnwrap(IPAddress(rawValue: "192.0.2.1"))
        let dohAddress = try XCTUnwrap(IPAddress(rawValue: "192.0.2.2"))
        let rule = try HostRule(host: "e-hentai.org", address: customAddress)
        let dohConfiguration = try DoHConfiguration()
        let configuration = try HostResolutionConfiguration(
            customRules: [rule],
            usesBuiltInEHentaiHosts: true,
            usesBuiltInExHentaiHosts: true,
            dnsOverHTTPS: dohConfiguration,
            shufflesAddresses: false
        )
        let resolver = HostResolver(
            configuration: configuration,
            dnsOverHTTPSResolver: StubDoHResolver(addresses: [dohAddress])
        )

        let custom = try await resolver.resolve(host: "E-HENTAI.ORG.")
        XCTAssertEqual(custom.source, .customHosts)
        XCTAssertEqual(custom.addresses, [customAddress])

        let builtIn = try await resolver.resolve(host: "exhentai.org")
        XCTAssertEqual(builtIn.source, .builtInHosts)
        XCTAssertTrue(builtIn.addresses.contains {
            $0.rawValue == "178.175.128.251"
        })

        let doh = try await resolver.resolve(host: "example.test")
        XCTAssertEqual(doh.source, .dnsOverHTTPS)
        XCTAssertEqual(doh.addresses, [dohAddress])

        let fallbackConfiguration = try HostResolutionConfiguration(
            customRules: [],
            usesBuiltInEHentaiHosts: false,
            usesBuiltInExHentaiHosts: false,
            dnsOverHTTPS: dohConfiguration,
            shufflesAddresses: false
        )
        let fallbackResolver = HostResolver(
            configuration: fallbackConfiguration,
            dnsOverHTTPSResolver: StubDoHResolver(shouldFail: true)
        )
        let fallback = try await fallbackResolver.resolve(host: "example.test")
        XCTAssertEqual(fallback.source, .systemDNS)
        XCTAssertEqual(fallback.fallback, .dnsOverHTTPSFailed)
        XCTAssertTrue(fallback.isManagedByURLSession)
    }

    func testHostRulesRejectDuplicatesAndInvalidAddresses() throws {
        XCTAssertNil(IPAddress(rawValue: "999.1.1.1"))
        let first = try HostRule(
            host: "example.test",
            address: XCTUnwrap(IPAddress(rawValue: "192.0.2.1"))
        )
        let duplicate = try HostRule(
            host: "EXAMPLE.TEST.",
            address: XCTUnwrap(IPAddress(rawValue: "192.0.2.2"))
        )

        XCTAssertThrowsError(try HostResolutionConfiguration(
            customRules: [first, duplicate],
            usesBuiltInEHentaiHosts: false,
            usesBuiltInExHentaiHosts: false,
            dnsOverHTTPS: nil
        )) { error in
            XCTAssertEqual(error as? NetworkAddressValidationError, .duplicateHost)
        }
    }

    func testDNSMessageCodecEncodesQuestionsAndParsesIPv4AndIPv6Answers() throws {
        let transactionID: UInt16 = 0x1234
        let query = try DNSMessageCodec.makeQuery(
            host: "example.test",
            type: .a,
            transactionID: transactionID
        )
        XCTAssertEqual(Array(query.prefix(2)), [0x12, 0x34])
        XCTAssertEqual(Array(query.suffix(4)), [0x00, 0x01, 0x00, 0x01])

        var response = Data([0x12, 0x34, 0x81, 0x80, 0x00, 0x01, 0x00, 0x02,
                             0x00, 0x00, 0x00, 0x00])
        response.append(query.dropFirst(12))
        response.append(contentsOf: [
            0xc0, 0x0c, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3c, 0x00, 0x04,
            192, 0, 2, 10,
            0xc0, 0x0c, 0x00, 0x1c, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3c, 0x00, 0x10,
            0x20, 0x01, 0x0d, 0xb8, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01
        ])

        let addresses = try DNSMessageCodec.parseResponse(
            response,
            expectedTransactionID: transactionID
        )
        XCTAssertEqual(
            Set(addresses.map(\.rawValue)),
            Set(["192.0.2.10", "2001:db8:0:0:0:0:0:1"])
        )
        XCTAssertThrowsError(try DNSMessageCodec.parseResponse(
            response,
            expectedTransactionID: 0xffff
        )) { error in
            XCTAssertEqual(error as? DoHResolutionError, .transactionMismatch)
        }
    }

    func testDomainFrontingFallsBackWithoutRewritingHTTPSHost() async throws {
        URLProtocolStub.state.enqueue(StubbedResult(statusCode: 200))
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [URLProtocolStub.self]
        let client = EhAPIClient(
            configuration: NetworkConfiguration(
                waitsForConnectivity: false,
                retryPolicy: RetryPolicy(maximumAttempts: 1)
            ),
            advancedConfiguration: AdvancedNetworkConfiguration(domainFronting: .enabled),
            cookieStore: makeCookieStore(),
            sessionConfiguration: sessionConfiguration,
            urlCache: URLCache(memoryCapacity: 1_024, diskCapacity: 0)
        )

        await client.switchSite(to: .exHentai)
        _ = try await client.execute(.api, headers: ["Host": "front.example"])

        let request = try XCTUnwrap(URLProtocolStub.state.requests.first)
        XCTAssertEqual(request.url?.host, "exhentai.org")
        XCTAssertNotEqual(request.value(forHTTPHeaderField: "Host"), "front.example")
        let capabilities = await client.advancedCapabilities()
        XCTAssertEqual(capabilities.proxy, .supported)
        XCTAssertEqual(capabilities.customHosts, .diagnosticsOnly)
        XCTAssertEqual(capabilities.dnsOverHTTPS, .diagnosticsOnly)
        XCTAssertEqual(capabilities.domainFronting, .unsupportedFallbackToDirect)
        let disposition = await client.domainFrontingDisposition()
        XCTAssertEqual(disposition, .unsupportedFallbackToDirect)
    }

    func testAdvancedClientExposesConfiguredHostResolverForHealthChecks() async throws {
        let address = try XCTUnwrap(IPAddress(rawValue: "192.0.2.40"))
        let hostConfiguration = try HostResolutionConfiguration(
            customRules: [try HostRule(host: "e-hentai.org", address: address)],
            usesBuiltInEHentaiHosts: false,
            usesBuiltInExHentaiHosts: false,
            dnsOverHTTPS: nil,
            shufflesAddresses: false
        )
        let client = EhAPIClient(
            advancedConfiguration: AdvancedNetworkConfiguration(
                hostResolution: hostConfiguration
            ),
            cookieStore: makeCookieStore(),
            sessionConfiguration: .ephemeral,
            urlCache: URLCache(memoryCapacity: 1_024, diskCapacity: 0)
        )

        let resolution = try await client.resolveHost("e-hentai.org")

        XCTAssertEqual(resolution.source, .customHosts)
        XCTAssertEqual(resolution.addresses, [address])
    }

    private var testURL: URL {
        URL(string: "https://example.test/resource")!
    }

    private func makeCookieStore() -> CookieStore {
        let storage = HTTPCookieStorage.sharedCookieStorage(
            forGroupContainerIdentifier: "ehviewer-network-tests-\(UUID().uuidString)"
        )
        let store = CookieStore(storage: storage)
        store.removeAllCookies()
        return store
    }

    private func makeClient(
        requestTimeoutSeconds: Int? = 30,
        retryPolicy: RetryPolicy = RetryPolicy(),
        cookieStore: CookieStore? = nil,
        userAgentProvider: @escaping @Sendable () -> String = { EHRequestHeaders.userAgent }
    ) -> EhAPIClient {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [URLProtocolStub.self]
        let memoryCache = URLCache(
            memoryCapacity: 16 * 1_024 * 1_024,
            diskCapacity: 0,
            diskPath: nil
        )
        return EhAPIClient(
            configuration: NetworkConfiguration(
                requestTimeoutSeconds: requestTimeoutSeconds,
                waitsForConnectivity: false,
                retryPolicy: retryPolicy
            ),
            cookieStore: cookieStore ?? makeCookieStore(),
            sessionConfiguration: sessionConfiguration,
            urlCache: memoryCache,
            userAgentProvider: userAgentProvider
        )
    }

    private func assertAppError(
        _ expected: AppError,
        operation: () async throws -> NetworkResponse
    ) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected)")
        } catch let error as AppError {
            XCTAssertEqual(error, expected)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

private struct StubbedResult: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let data: Data
    let errorCode: URLError.Code?
    let shouldHang: Bool

    init(
        statusCode: Int = 200,
        headers: [String: String] = [:],
        data: Data = Data(),
        error: URLError? = nil,
        shouldHang: Bool = false
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
        self.errorCode = error?.code
        self.shouldHang = shouldHang
    }

    static let hanging = StubbedResult(shouldHang: true)
}

private final class URLProtocolStubState: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [StubbedResult] = []
    private var recordedRequests: [URLRequest] = []
    private var recordedStopCount = 0

    var requests: [URLRequest] {
        lock.withLock { recordedRequests }
    }

    var stopCount: Int {
        lock.withLock { recordedStopCount }
    }

    func reset() {
        lock.withLock {
            results.removeAll()
            recordedRequests.removeAll()
            recordedStopCount = 0
        }
    }

    func enqueue(_ result: StubbedResult) {
        lock.withLock { results.append(result) }
    }

    func next(for request: URLRequest) -> StubbedResult {
        lock.withLock {
            recordedRequests.append(request)
            guard !results.isEmpty else {
                return StubbedResult(error: URLError(.badServerResponse))
            }
            return results.removeFirst()
        }
    }

    func recordStop() {
        lock.withLock { recordedStopCount += 1 }
    }
}

private final class URLProtocolStub: URLProtocol {
    static let state = URLProtocolStubState()

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let result = Self.state.next(for: request)
        if result.shouldHang {
            return
        }
        if let errorCode = result.errorCode {
            client?.urlProtocol(self, didFailWithError: URLError(errorCode))
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: result.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: result.headers
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client?.urlProtocol(self, didLoad: result.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.state.recordStop()
    }
}

private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Value

    init(_ value: Value) {
        storedValue = value
    }

    var value: Value {
        lock.withLock { storedValue }
    }

    func set(_ value: Value) {
        lock.withLock { storedValue = value }
    }
}

private struct StubDoHResolver: DNSOverHTTPSResolving {
    let addresses: [IPAddress]
    let shouldFail: Bool

    init(addresses: [IPAddress] = [], shouldFail: Bool = false) {
        self.addresses = addresses
        self.shouldFail = shouldFail
    }

    func resolve(host: String) async throws -> [IPAddress] {
        if shouldFail {
            throw DoHResolutionError.badResponse
        }
        return addresses
    }
}
