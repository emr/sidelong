import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// HTTPS requests that carry someone's login. They go to the host they're made for and nowhere else: redirects aren't
/// followed, and no cookies, caches or credentials are kept.
enum PrivateRequest {
    struct Response {
        let status: Int
        let json: JSONObject?
        let retryAfter: TimeInterval?
    }

    static func get(_ url: URL, headers: [String: String]) async throws -> Response {
        try await send(URLRequest(url: url, timeoutInterval: 30), headers)
    }

    static func post(_ url: URL, headers: [String: String], json: JSONObject) async throws -> Response {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        return try await send(request, headers.merging(["Content-Type": "application/json"]) { a, _ in a })
    }

    private static func send(_ request: URLRequest, _ headers: [String: String]) async throws -> Response {
        var request = request
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("sidelong/1.0", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        return Response(status: http?.statusCode ?? 0, json: JSONFile.object(data),
                        retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
