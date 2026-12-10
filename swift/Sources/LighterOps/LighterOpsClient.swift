// Lighter Ops client for iOS (Swift 5.7+, async/await). Drop this file into your app.
//
//   let chat = LighterOpsClient(baseURL: URL(string: "https://acme.lighterops.com")!, agentKey: "pk_...")
//   try await chat.start(customerId: user.id, customerEmail: user.email)
//   let replies = try await chat.sendAndWait("Where is my order?")  // waits for the AI reply
//   let newOnes = try await chat.fetchNew()   // call on a timer for later replies (human teammates)
//
// Save `chat.session` (Codable) to resume the conversation after app restart.
import Foundation

public struct ChatMessage: Codable, Identifiable {
    public let id: Int
    public let role: String      // "customer" | "ai" | "human"
    public let author: String?
    public let text: String
    public let created_at: String
}

public struct ChatSession: Codable {
    public var conversationId: String
    public var token: String
    public var lastId: Int
}

public final class LighterOpsClient {
    private let baseURL: URL
    private let agentKey: String
    public var session: ChatSession?

    public init(baseURL: URL, agentKey: String, session: ChatSession? = nil) {
        self.baseURL = baseURL
        self.agentKey = agentKey
        self.session = session
    }

    private struct StartResponse: Decodable { let conversation_id: String; let token: String; let messages: [ChatMessage] }
    private struct MessagesResponse: Decodable { let messages: [ChatMessage] }

    private func request<T: Decodable>(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> T {
        // String concatenation keeps the "?after=" query intact (appendingPathComponent would escape it).
        guard let url = URL(string: baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            + "/api/v1/public" + path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(agentKey, forHTTPHeaderField: "X-Agent-Key")
        if let s = session { req.setValue(s.token, forHTTPHeaderField: "X-Conversation-Token") }
        if let body = body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func track(_ msgs: [ChatMessage]) -> [ChatMessage] {
        if let maxId = msgs.map(\.id).max(), session != nil { session!.lastId = max(session!.lastId, maxId) }
        return msgs
    }

    @discardableResult
    public func start(customerId: String? = nil, customerEmail: String? = nil) async throws -> [ChatMessage] {
        var body: [String: Any] = ["channel": "mobile"]
        if let c = customerId { body["customer_id"] = c }
        if let e = customerEmail { body["customer_email"] = e }
        let r: StartResponse = try await request("POST", "/conversations", body: body)
        session = ChatSession(conversationId: r.conversation_id, token: r.token, lastId: 0)
        return track(r.messages)
    }

    public func send(_ text: String) async throws -> [ChatMessage] {
        if session == nil { try await start() }
        let r: MessagesResponse = try await request("POST", "/conversations/\(session!.conversationId)/messages",
                                                    body: ["text": text])
        return track(r.messages)
    }

    /// Sends a message and polls until a reply from the AI or a teammate arrives (or timeout).
    public func sendAndWait(_ text: String, timeout: TimeInterval = 90, interval: TimeInterval = 1.5) async throws -> [ChatMessage] {
        var all = try await send(text)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            let fresh = try await fetchNew()
            all += fresh
            if fresh.contains(where: { $0.role != "customer" }) { break }
        }
        return all
    }

    public func fetchNew() async throws -> [ChatMessage] {
        guard let s = session else { return [] }
        let r: MessagesResponse = try await request("GET", "/conversations/\(s.conversationId)/messages?after=\(s.lastId)")
        return track(r.messages)
    }
}
