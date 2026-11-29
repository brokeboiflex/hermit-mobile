import Foundation
import HappyWire

/// `http_fetch`: one GET or POST to a web address, its answer as text.
///
/// What it can reach: any `http` or `https` address the phone can, the
/// person's own network included. What it can't: any other scheme (no
/// `file:`, no `data:`), and nothing of the app goes with a request. The
/// connection keeps no cookies and no stored credentials, and the only
/// headers are the ones the model wrote, which go to the address it named
/// and never follow a redirect to another host. An answer is read for at
/// most `maxSeconds` and `maxBytes`, and only text is handed back.
struct FetchTool: PhoneTool {
    let http: any ModelHTTP
    var maxSeconds: Double = 20
    var maxBytes = 512 * 1024
    var maxOutputBytes = 64 * 1024
    var maxRedirects = 5

    let name = "http_fetch"
    let summary = "Fetches a web address with GET or POST and returns the answer as text (HTML is reduced to its readable text). Only http and https. The answer is cut after 512 KB and 20 seconds."
    let parameters = ToolSchema.object([
        "url": ToolSchema.string("The http or https address."),
        "method": .object(["type": .string("string"), "enum": .array([.string("GET"), .string("POST")]), "description": .string("GET unless given.")]),
        "headers": .object(["type": .string("object"), "description": .string("Request headers, each a string."), "additionalProperties": .object(["type": .string("string")])]),
        "body": ToolSchema.string("The request body, for POST."),
        "raw": ToolSchema.boolean("Return HTML as it is instead of its readable text."),
    ], required: ["url"])
    /// A POST may change something on a server.
    let changesThings = true

    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput {
        let read = ToolArguments(arguments)
        let method = (try read.optionalString("method") ?? "GET").uppercased()
        guard method == "GET" || method == "POST" else { throw PhoneToolFailure("`method` must be GET or POST.") }
        let url = try Self.address(try read.string("url"))
        var headers: [String: String] = ["Accept": "text/html,application/json,text/plain;q=0.9,*/*;q=0.5", "User-Agent": "Mozilla/5.0 (iPhone; like Mobile) AgentFetch/1.0"]
        if let given = arguments["headers"], given != .null {
            guard let object = given.objectValue else { throw PhoneToolFailure("`headers` must be an object of strings.") }
            for (name, value) in object {
                guard let value = value.stringValue else { throw PhoneToolFailure("Header `\(name)` must be a string.") }
                headers[name] = value
            }
        }
        let body = try read.optionalString("body")
        guard body == nil || method == "POST" else { throw PhoneToolFailure("`body` is only sent with POST.") }
        let raw = try read.optionalBool("raw") ?? false
        let request = HTTPRequest(method: method, url: url, headers: headers, body: body.map { Data($0.utf8) })
        let seconds = maxSeconds
        let answer: Answer = try await withThrowingTaskGroup(of: Answer?.self) { group in
            group.addTask { try await self.follow(request) }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let answer = first else {
                throw PhoneToolFailure("No answer within \(Int(seconds)) seconds.")
            }
            return answer
        }
        return PhoneToolOutput(text: ToolOutputText.bounded(Self.text(answer, raw: raw), limit: maxOutputBytes))
    }

    struct Answer: Sendable {
        var url: URL
        var status: Int
        var type: String
        var body: Data
        var cut: Bool
    }

    /// The answer after at most `maxRedirects` redirects, each checked as
    /// the first address was. A redirect to another host carries none of
    /// the model's headers, and one that changes the method drops the body.
    private func follow(_ first: HTTPRequest) async throws -> Answer {
        var request = first
        for _ in 0...maxRedirects {
            let response: ModelHTTPStream
            do { response = try await http.stream(request) }
            catch is CancellationError { throw CancellationError() }
            catch { throw PhoneToolFailure("The address could not be reached: \(error.localizedDescription)") }
            if (300..<400).contains(response.status), response.status != 304, let location = response.headers["location"] {
                guard let next = URL(string: location, relativeTo: request.url)?.absoluteURL else { throw PhoneToolFailure("The address redirected to something that is not an address.") }
                let url = try Self.address(next.absoluteString)
                var headers = request.headers
                if url.host?.lowercased() != request.url.host?.lowercased() { headers = first.headers.filter { ["accept", "user-agent"].contains($0.key.lowercased()) } }
                // 307 and 308 repeat the request; the others fetch the new address.
                let repeats = response.status == 307 || response.status == 308
                request = HTTPRequest(method: repeats ? request.method : "GET", url: url, headers: headers, body: repeats ? request.body : nil)
                continue
            }
            var body = Data()
            var cut = false
            do {
                for try await piece in response.body {
                    body.append(piece)
                    if body.count > maxBytes {
                        body = body.prefix(maxBytes)
                        cut = true
                        break
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // What came before the connection broke is still an answer.
                cut = true
            }
            return Answer(url: request.url, status: response.status, type: response.headers["content-type"] ?? "", body: body, cut: cut)
        }
        throw PhoneToolFailure("The address redirected more than \(maxRedirects) times.")
    }

    /// An `http` or `https` address with a host; anything else is refused.
    static func address(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else {
            throw PhoneToolFailure("`\(text)` is not an http or https address.")
        }
        return url
    }

    static func text(_ answer: Answer, raw: Bool) -> String {
        let type = answer.type.lowercased()
        var head = "HTTP \(answer.status) from \(answer.url.absoluteString)"
        if !type.isEmpty { head += " (\(answer.type))" }
        let binary = ["image/", "audio/", "video/", "font/", "application/octet-stream", "application/zip", "application/pdf", "application/gzip"].contains { type.hasPrefix($0) }
        guard !binary else { return head + "\n\n[\(answer.body.count) bytes of binary content not shown]" }
        var text = String(decoding: answer.body, as: UTF8.self)
        if !raw, type.contains("html") || text.prefix(512).lowercased().contains("<html") { text = HTMLText.readable(text) }
        if answer.cut { text += "\n[cut: the answer was longer]" }
        return head + "\n\n" + text
    }
}

/// A page's readable text: scripts, styles and tags out, the common
/// entities decoded, blank runs closed up. Not a parser; enough for a
/// model to read an article or an API's HTML error.
enum HTMLText {
    static func readable(_ html: String) -> String {
        var text = html
        for pattern in ["<script\\b[^>]*>[\\s\\S]*?</script>", "<style\\b[^>]*>[\\s\\S]*?</style>", "<!--[\\s\\S]*?-->", "<head\\b[^>]*>[\\s\\S]*?</head>"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        text = text.replacingOccurrences(of: "</?(p|div|br|li|tr|h[1-6]|section|article|header|footer|blockquote|pre|table|ul|ol)\\b[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.replacingOccurrences(of: "[ \\t\\r\\f]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " ?\\n ?", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
