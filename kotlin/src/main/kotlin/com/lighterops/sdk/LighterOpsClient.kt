// Lighter Ops client for Android (Kotlin). Uses only java.net + org.json (built into Android).
// Call these functions from a background coroutine, e.g. withContext(Dispatchers.IO) { ... }.
//
//   val chat = LighterOpsClient("https://acme.lighterops.com", "pk_...")
//   chat.start(userToken = token)   // verified identity: a short-lived JWT signed by your backend
//   val replies = chat.sendAndWait("Where is my order?")  // waits for the AI reply
//   val newOnes = chat.fetchNew()   // call every few seconds for later replies (human teammates)
//
// Persist conversationId + token + lastId to resume after app restart.
package com.lighterops.sdk

import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

data class ChatMessage(val id: Int, val role: String, val author: String?, val text: String, val createdAt: String)

class LighterOpsClient(
    private val baseUrl: String,
    private val agentKey: String,
    var conversationId: String? = null,
    var token: String? = null,
    var lastId: Int = 0,
) {
    private fun request(method: String, path: String, body: JSONObject? = null): JSONObject {
        val conn = URL("$baseUrl/api/v1/public$path").openConnection() as HttpURLConnection
        conn.requestMethod = method
        conn.setRequestProperty("Content-Type", "application/json")
        conn.setRequestProperty("X-Agent-Key", agentKey)
        token?.let { conn.setRequestProperty("X-Conversation-Token", it) }
        conn.connectTimeout = 15_000
        conn.readTimeout = 120_000 // AI replies can take a while
        if (body != null) {
            conn.doOutput = true
            conn.outputStream.use { it.write(body.toString().toByteArray()) }
        }
        val code = conn.responseCode
        val text = (if (code < 400) conn.inputStream else conn.errorStream).bufferedReader().use { it.readText() }
        if (code >= 400) throw RuntimeException("Lighter Ops $code: $text")
        return JSONObject(text)
    }

    private fun parse(arr: JSONArray): List<ChatMessage> = (0 until arr.length()).map { i ->
        val o = arr.getJSONObject(i)
        ChatMessage(o.getInt("id"), o.getString("role"), o.optString("author").ifEmpty { null },
            o.getString("text"), o.getString("created_at"))
    }.also { msgs -> msgs.maxOfOrNull { it.id }?.let { lastId = maxOf(lastId, it) } }

    /** True when the conversation's customer came from a valid userToken. */
    var verified: Boolean = false
        private set

    /** The conversation's language when the agent serves several (pass language to start(), e.g. the phone's). */
    var language: String? = null
        private set

    /** The AI notice in the conversation's language: show it above the chat. */
    var aiNotice: String = ""
        private set

    /** Starts a conversation. userToken: a short-lived JWT your backend signs for the logged-in user (verified
     *  identity, see the docs); an invalid token is ignored. customerId/customerEmail alone are unverified. */
    fun start(userToken: String? = null, customerId: String? = null, customerEmail: String? = null,
              language: String? = null): List<ChatMessage> {
        val body = JSONObject().put("channel", "mobile")
        language?.let { body.put("language", it) }
        userToken?.let { body.put("user_token", it) }
        customerId?.let { body.put("customer_id", it) }
        customerEmail?.let { body.put("customer_email", it) }
        val r = request("POST", "/conversations", body)
        conversationId = r.getString("conversation_id")
        token = r.getString("token")
        lastId = 0
        verified = r.optBoolean("identity_verified", false)
        language = r.optString("language").ifEmpty { null }
        aiNotice = r.optString("ai_notice")
        return parse(r.getJSONArray("messages"))
    }

    /** Verifies the open conversation (e.g. the user logged in mid-chat). Throws if the token is invalid (422) or
     *  the conversation belongs to another user (409): then call reset() and start() again. */
    fun identify(userToken: String) {
        val id = conversationId ?: throw IllegalStateException("Start a conversation first, or pass userToken to start()")
        verified = request("POST", "/conversations/$id/identity", JSONObject().put("user_token", userToken))
            .optBoolean("identity_verified", false)
    }

    /** Forgets the conversation (call it when the user logs out). */
    fun reset() {
        conversationId = null
        token = null
        lastId = 0
        verified = false
        language = null
    }

    fun send(text: String): List<ChatMessage> {
        if (conversationId == null) start()
        val r = request("POST", "/conversations/$conversationId/messages", JSONObject().put("text", text))
        return parse(r.getJSONArray("messages"))
    }

    /** Sends a message and polls until a reply from the AI or a teammate arrives (or timeout). */
    fun sendAndWait(text: String, timeoutMs: Long = 90_000, intervalMs: Long = 1_500): List<ChatMessage> {
        val all = send(text).toMutableList()
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            Thread.sleep(intervalMs)
            val fresh = fetchNew()
            all += fresh
            if (fresh.any { it.role != "customer" }) break
        }
        return all
    }

    fun fetchNew(): List<ChatMessage> {
        val id = conversationId ?: return emptyList()
        return parse(request("GET", "/conversations/$id/messages?after=$lastId").getJSONArray("messages"))
    }
}
