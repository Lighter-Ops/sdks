/**
 * Lighter Ops client for React Native, Expo, or any JS/TS app.
 *
 *   // baseUrl = the client's environment URL, e.g. https://acme.lighterops.com
 *   const chat = new LighterOpsClient({ baseUrl: "https://acme.lighterops.com", agentKey: "pk_..." });
 *   await chat.start({ userToken });   // verified identity: a short-lived JWT signed by your backend
 *   const replies = await chat.sendAndWait("Where is my order?");  // waits for the AI reply
 *   chat.onMessages(msgs => render(msgs));   // polls for later replies (e.g. human teammates)
 *
 * Persist `chat.session` (conversationId + token) to resume the conversation later.
 */
export type ChatMessage = {
  id: number;
  role: "customer" | "ai" | "human";
  author: string | null;
  text: string;
  created_at: string;
  /** Images/PDFs; `url` is a signed, time-limited path on baseUrl. */
  attachments: FileRef[];
  /** Spoken version of the reply (voice mode). */
  audio: FileRef | null;
};
export type FileRef = { id: string; filename: string; media_type: string; size: number; url: string };
export type Session = { conversationId: string; token: string; lastId: number };

export class LighterOpsClient {
  session: Session | null;
  private timer: ReturnType<typeof setInterval> | null = null;

  constructor(private opts: { baseUrl: string; agentKey: string; session?: Session }) {
    this.session = opts.session ?? null;
  }

  private async req<T>(method: string, path: string, body?: unknown): Promise<T> {
    const headers: Record<string, string> = {
      "Content-Type": "application/json",
      "X-Agent-Key": this.opts.agentKey,
    };
    if (this.session) headers["X-Conversation-Token"] = this.session.token;
    const r = await fetch(`${this.opts.baseUrl}/api/v1/public${path}`, {
      method,
      headers,
      body: body ? JSON.stringify(body) : undefined,
    });
    if (!r.ok) throw new Error(`Lighter Ops ${r.status}: ${await r.text()}`);
    return r.json() as Promise<T>;
  }

  private track(msgs: ChatMessage[]): ChatMessage[] {
    if (this.session) for (const m of msgs) this.session.lastId = Math.max(this.session.lastId, m.id);
    return msgs;
  }

  /** Starts a conversation. `userToken`: a short-lived JWT your backend signs for the logged-in user (verified
   * identity, see the docs). An invalid token is ignored. customerId/customerEmail alone are unverified. */
  async start(p: { userToken?: string; customerId?: string; customerEmail?: string; language?: string;
                  metadata?: Record<string, unknown> } = {}) {
    const r = await this.req<{ conversation_id: string; token: string; identity_verified: boolean; language: string | null;
                              ai_notice: string; messages: ChatMessage[] }>(
      "POST", "/conversations",
      { channel: "mobile", user_token: p.userToken, customer_id: p.customerId, customer_email: p.customerEmail,
        language: p.language, metadata: p.metadata ?? {} },
    );
    this.session = { conversationId: r.conversation_id, token: r.token, lastId: 0 };
    this.verified = r.identity_verified;
    this.language = r.language;
    this.aiNotice = r.ai_notice;
    return this.track(r.messages);
  }

  /** True when the conversation's customer came from a valid userToken. */
  verified = false;
  /** The conversation's language when the agent serves several (pass `language` to start(), e.g. the phone's language). */
  language: string | null = null;
  /** The AI notice in the conversation's language: show it above the chat. */
  aiNotice = "";

  /** Verifies the open conversation (e.g. the user logged in mid-chat). Throws on an invalid token (422) or if
   * the conversation belongs to another user (409): then call reset() and start() again. */
  async identify(userToken: string): Promise<void> {
    if (!this.session) throw new Error("Lighter Ops: start a conversation first, or pass userToken to start()");
    await this.req("POST", `/conversations/${this.session.conversationId}/identity`, { user_token: userToken });
    this.verified = true;
  }

  /** Forgets the conversation (call it when the user logs out). */
  reset(): void {
    this.stop();
    this.session = null;
    this.verified = false;
    this.language = null;
  }

  /** Sends a customer message (optionally with uploaded files). The reply arrives later (fetchNew/onMessages). */
  async send(text: string, attachmentIds: string[] = []): Promise<ChatMessage[]> {
    if (!this.session) await this.start();
    const r = await this.req<{ messages: ChatMessage[] }>(
      "POST", `/conversations/${this.session!.conversationId}/messages`, { text, attachment_ids: attachmentIds });
    return this.track(r.messages);
  }

  /** Uploads an image (PNG/JPEG/WebP/GIF, 5 MB) or PDF (10 MB); pass the returned id to send(). */
  async uploadFile(file: Blob, filename: string): Promise<FileRef> {
    if (!this.session) await this.start();
    const form = new FormData();
    form.append("file", file, filename);
    const r = await fetch(`${this.opts.baseUrl}/api/v1/public/conversations/${this.session!.conversationId}/files`, {
      method: "POST",
      headers: { "X-Agent-Key": this.opts.agentKey, "X-Conversation-Token": this.session!.token },
      body: form,
    });
    if (!r.ok) throw new Error(`Lighter Ops ${r.status}: ${await r.text()}`);
    const f = (await r.json()) as FileRef;
    return { ...f, url: this.opts.baseUrl + f.url };
  }

  /** Absolute URL for an attachment or audio returned in a message. */
  fileUrl(f: FileRef): string {
    return f.url.startsWith("http") ? f.url : this.opts.baseUrl + f.url;
  }

  /** Sends a message and waits (polling) until a reply from the AI or a teammate arrives. */
  async sendAndWait(text: string, timeoutMs = 90_000, intervalMs = 1500): Promise<ChatMessage[]> {
    const sent = await this.send(text);
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, intervalMs));
      const fresh = await this.fetchNew();
      sent.push(...fresh);
      if (fresh.some((m) => m.role !== "customer")) break;
    }
    return sent;
  }

  async fetchNew(): Promise<ChatMessage[]> {
    if (!this.session) return [];
    const r = await this.req<{ messages: ChatMessage[] }>(
      "GET", `/conversations/${this.session.conversationId}/messages?after=${this.session.lastId}`);
    return this.track(r.messages);
  }

  /** Polls every `ms` for new messages (e.g. replies from a human teammate). */
  onMessages(cb: (msgs: ChatMessage[]) => void, ms = 3000) {
    this.stop();
    this.timer = setInterval(async () => {
      try {
        const m = await this.fetchNew();
        if (m.length) cb(m);
      } catch { /* retry on next tick */ }
    }, ms);
  }

  stop() {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }
}
