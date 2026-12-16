// Lighter Ops client for iOS (Swift 5.7+, async/await). Drop this file into your app.
//
//   let chat = LighterOpsClient(baseURL: URL(string: "https://acme.lighterops.com")!, agentKey: "pk_...")
//   try await chat.start(userToken: token)   // verified identity: a short-lived JWT signed by your backend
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
    /// True when the conversation's customer came from a valid userToken.
    public private(set) var verified = false
    /// The conversation's language when the agent serves several (pass `language:` to start()).
    public private(set) var language: String?
    /// The AI notice in the conversation's language: show it above the chat.
    public private(set) var aiNotice = ""

    public init(baseURL: URL, agentKey: String, session: ChatSession? = nil) {
        self.baseURL = baseURL
        self.agentKey = agentKey
        self.session = session
    }

    private struct StartResponse: Decodable {
        let conversation_id: String; let token: String; let identity_verified: Bool?; let language: String?
        let ai_notice: String?; let messages: [ChatMessage]
    }
    private struct IdentityResponse: Decodable { let identity_verified: Bool }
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

    /// Starts a conversation. `userToken`: a short-lived JWT your backend signs for the logged-in user (verified
    /// identity, see the docs); an invalid token is ignored. customerId/customerEmail alone are unverified.
    @discardableResult
    public func start(userToken: String? = nil, customerId: String? = nil, customerEmail: String? = nil,
                      language: String? = nil) async throws -> [ChatMessage] {
        var body: [String: Any] = ["channel": "mobile"]
        if let l = language { body["language"] = l }
        if let t = userToken { body["user_token"] = t }
        if let c = customerId { body["customer_id"] = c }
        if let e = customerEmail { body["customer_email"] = e }
        let r: StartResponse = try await request("POST", "/conversations", body: body)
        session = ChatSession(conversationId: r.conversation_id, token: r.token, lastId: 0)
        verified = r.identity_verified ?? false
        self.language = r.language
        aiNotice = r.ai_notice ?? ""
        return track(r.messages)
    }

    /// Verifies the open conversation (e.g. the user logged in mid-chat). Throws if the token is invalid or the
    /// conversation belongs to another user: then call reset() and start() again.
    public func identify(userToken: String) async throws {
        guard let s = session else { throw URLError(.cancelled) }
        let r: IdentityResponse = try await request("POST", "/conversations/\(s.conversationId)/identity",
                                                    body: ["user_token": userToken])
        verified = r.identity_verified
    }

    /// Forgets the conversation (call it when the user logs out).
    public func reset() {
        session = nil
        verified = false
        language = nil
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
