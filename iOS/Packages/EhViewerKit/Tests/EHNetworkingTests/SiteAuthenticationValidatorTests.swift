import Domain
import Foundation
import XCTest
@testable import EHNetworking

final class SiteAuthenticationValidatorTests: XCTestCase {
    override func setUp() {
        super.setUp()
        AuthenticationURLProtocol.state.reset()
    }

    override func tearDown() {
        AuthenticationURLProtocol.state.reset()
        super.tearDown()
    }

    func testValidatorDistinguishesLoginPageUnavailableEXAndAuthenticatedPage() async throws {
        let client = makeClient()
        let validator = EHSiteAuthenticationValidator(client: client)

        AuthenticationURLProtocol.state.enqueue(
            statusCode: 200,
            data: Data("<p>This page requires you to log on.</p>".utf8)
        )
        let requiresLogin = try await validator.validateAuthentication(on: .eHentai)
        XCTAssertEqual(requiresLogin.status, .requiresLogin)

        AuthenticationURLProtocol.state.enqueue(statusCode: 200, data: Data())
        let unavailable = try await validator.validateAuthentication(on: .exHentai)
        XCTAssertEqual(unavailable.status, .unavailable)

        AuthenticationURLProtocol.state.enqueue(
            statusCode: 200,
            data: Data("<html><div class=\"fp\">Favorites</div></html>".utf8)
        )
        let authenticated = try await validator.validateAuthentication(on: .eHentai)
        XCTAssertEqual(authenticated.status, .authenticated)
        XCTAssertEqual(
            AuthenticationURLProtocol.state.requests.map { $0.url?.host },
            ["e-hentai.org", "exhentai.org", "e-hentai.org"]
        )
    }

    func testUnauthorizedStatusMapsToSiteSpecificAuthenticationStateAndActivation() async throws {
        let client = makeClient()
        let validator = EHSiteAuthenticationValidator(client: client)

        AuthenticationURLProtocol.state.enqueue(statusCode: 403)
        let eHentai = try await validator.validateAuthentication(on: .eHentai)
        XCTAssertEqual(eHentai.status, .requiresLogin)
        AuthenticationURLProtocol.state.enqueue(statusCode: 403)
        let exHentai = try await validator.validateAuthentication(on: .exHentai)
        XCTAssertEqual(exHentai.status, .unavailable)

        await validator.activate(site: .exHentai)
        let site = await client.selectedSite()
        XCTAssertEqual(site, .exHentai)
    }

    private func makeClient() -> EhAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuthenticationURLProtocol.self]
        let cookieStorage = HTTPCookieStorage.sharedCookieStorage(
            forGroupContainerIdentifier: "ehviewer-site-auth-tests-\(UUID().uuidString)"
        )
        return EhAPIClient(
            configuration: NetworkConfiguration(
                waitsForConnectivity: false,
                retryPolicy: RetryPolicy(maximumAttempts: 1)
            ),
            cookieStore: CookieStore(storage: cookieStorage),
            sessionConfiguration: configuration,
            urlCache: URLCache(memoryCapacity: 1_024, diskCapacity: 0)
        )
    }
}

private final class AuthenticationURLProtocolState: @unchecked Sendable {
    struct Result: Sendable {
        let statusCode: Int
        let data: Data
    }

    private let lock = NSLock()
    private var results: [Result] = []
    private var recordedRequests: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { recordedRequests }
    }

    func enqueue(statusCode: Int, data: Data = Data()) {
        lock.withLock { results.append(Result(statusCode: statusCode, data: data)) }
    }

    func next(for request: URLRequest) -> Result {
        lock.withLock {
            recordedRequests.append(request)
            guard !results.isEmpty else { return Result(statusCode: 500, data: Data()) }
            return results.removeFirst()
        }
    }

    func reset() {
        lock.withLock {
            results.removeAll()
            recordedRequests.removeAll()
        }
    }
}

private final class AuthenticationURLProtocol: URLProtocol {
    static let state = AuthenticationURLProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let result = Self.state.next(for: request)
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: result.statusCode,
                  httpVersion: "HTTP/1.1",
                  headerFields: nil
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
