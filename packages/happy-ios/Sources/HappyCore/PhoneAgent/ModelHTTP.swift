import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How a provider reaches its service: one whole answer, or an answer read
/// as it is written. Tests script it; the app uses `URLSessionModelHTTP`.
public protocol ModelHTTP: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    /// The head, then the body as it arrives. Ending the iteration, or
    /// cancelling the task reading it, closes the connection.
    func stream(_ request: HTTPRequest) async throws -> ModelHTTPStream
}

public struct ModelHTTPStream: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: AsyncThrowingStream<Data, Error>

    public init(status: Int, headers: [String: String] = [:], body: AsyncThrowingStream<Data, Error>) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

extension ModelHTTPStream {
    /// The whole body of an answer that isn't a stream after all (an error),
    /// up to `limit` bytes.
    func collected(limit: Int = 64 * 1024) async -> Data {
        var data = Data()
        do {
            for try await piece in body {
                data.append(piece)
                if data.count >= limit { break }
            }
        } catch {}
        return data
    }
}

/// URLSession with nothing of the app's attached: no cookies, no shared
/// cache, no stored credentials. A request carries only the headers its
/// provider set.
public final class URLSessionModelHTTP: NSObject, ModelHTTP, URLSessionDataDelegate, @unchecked Sendable {
    private final class Reading {
        var head: CheckedContinuation<ModelHTTPStream, Error>?
        let body: AsyncThrowingStream<Data, Error>
        let continuation: AsyncThrowingStream<Data, Error>.Continuation

        init(head: CheckedContinuation<ModelHTTPStream, Error>) {
            self.head = head
            (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        }
    }

    private final class TaskBox: @unchecked Sendable {
        let task: URLSessionDataTask
        init(_ task: URLSessionDataTask) { self.task = task }
    }

    private let lock = NSLock()
    private var readings: [Int: Reading] = [:]
    // Set once in init; the session keeps its delegate (this) while it lives.
    private var session: URLSession!

    public init(requestTimeout: TimeInterval = 120) {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Between two pieces of an answer, not for the whole of it.
        configuration.timeoutIntervalForRequest = requestTimeout
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: Self.urlRequest(request))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return HTTPResponse(status: http.statusCode, body: data, headers: Self.headers(http))
    }

    public func stream(_ request: HTTPRequest) async throws -> ModelHTTPStream {
        let task = TaskBox(session.dataTask(with: Self.urlRequest(request)))
        let id = task.task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (head: CheckedContinuation<ModelHTTPStream, Error>) in
                let reading = Reading(head: head)
                // Whoever stops reading the body closes the connection.
                reading.continuation.onTermination = { _ in task.task.cancel() }
                lock.withLock { readings[id] = reading }
                task.task.resume()
            }
        } onCancel: {
            task.task.cancel()
        }
    }

    /// A redirect is never followed: the request's headers hold the key,
    /// and another host must not be sent it. The 3xx is the answer.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let reading = lock.withLock { readings[dataTask.taskIdentifier] }
        guard let reading, let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        let head = lock.withLock { () -> CheckedContinuation<ModelHTTPStream, Error>? in
            defer { reading.head = nil }
            return reading.head
        }
        head?.resume(returning: ModelHTTPStream(status: http.statusCode, headers: Self.headers(http), body: reading.body))
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { readings[dataTask.taskIdentifier] }?.continuation.yield(data)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let reading = lock.withLock { readings.removeValue(forKey: task.taskIdentifier) }
        guard let reading else { return }
        let head = lock.withLock { () -> CheckedContinuation<ModelHTTPStream, Error>? in
            defer { reading.head = nil }
            return reading.head
        }
        // Failed before any answer came: the request's own error.
        if let head { head.resume(throwing: error ?? URLError(.badServerResponse)) }
        if let error { reading.continuation.finish(throwing: error) } else { reading.continuation.finish() }
    }

    private static func urlRequest(_ request: HTTPRequest) -> URLRequest {
        var value = URLRequest(url: request.url)
        value.httpMethod = request.method
        value.httpBody = request.body
        for (name, header) in request.headers { value.setValue(header, forHTTPHeaderField: name) }
        return value
    }

    private static func headers(_ response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return headers
    }
}
