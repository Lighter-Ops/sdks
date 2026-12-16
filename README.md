# Lighter Ops SDKs

Client libraries for [Lighter Ops](https://github.com/Lighter-Ops), the platform for AI customer-support agents.

These are **chat SDKs**: they put your customers in a conversation with your Lighter Ops AI agent, from a
mobile app or any JS app. On the web, the one-line widget (`<script src="https://<env>.<domain>/widget.js">`)
does the same with no code.

| Language | Folder | Install |
|---|---|---|
| TypeScript / JavaScript (React Native, Expo, web, Node 18+) | [`typescript/`](typescript) | `npm install @lighter-ops/chat` (not published yet; build from source meanwhile) |
| Swift (iOS 15+, macOS 12+) | [`swift/`](swift) | Swift Package Manager: `https://github.com/Lighter-Ops/sdks` |
| Kotlin (Android) | [`kotlin/`](kotlin) | Copy `LighterOpsClient.kt` into your app (Gradle package coming) |

## What you need

- Your **environment URL**, e.g. `https://acme.lighterops.com`.
- The agent's **public key** (`pk_...`), from the agent's *Channels* tab. It only allows chatting with that
  agent, so it's safe to ship in an app.

## Quick start

```ts
import { LighterOpsClient } from "@lighter-ops/chat";

const chat = new LighterOpsClient({ baseUrl: "https://acme.lighterops.com", agentKey: "pk_..." });
await chat.start({ userToken });   // or {} for an anonymous chat
const replies = await chat.sendAndWait("Where is my order?");  // waits for the AI reply
chat.onMessages((msgs) => render(msgs));                        // later replies, e.g. from human teammates
```

```swift
let chat = LighterOpsClient(baseURL: URL(string: "https://acme.lighterops.com")!, agentKey: "pk_...")
try await chat.start(userToken: token)   // or start() for an anonymous chat
let replies = try await chat.sendAndWait("Where is my order?")
```

```kotlin
// From a background coroutine: withContext(Dispatchers.IO) { ... }
val chat = LighterOpsClient("https://acme.lighterops.com", "pk_...")
chat.start(userToken = token)   // or start() for an anonymous chat
val replies = chat.sendAndWait("Where is my order?")
```

Save the session (conversation id + token) to resume the conversation after an app restart: see each
client's header comment.

## Verified identity

`userToken` is a short-lived JWT your backend signs for the logged-in user, so the AI agent knows who they are and
nobody can fake it. Set up the key under *Developers → Verified identity* in Lighter Ops; see the
[Verified identity guide](https://github.com/Lighter-Ops/docs/blob/main/guides/verified-identity.md). An invalid
token is ignored (the chat stays anonymous); `verified` tells you whether it was accepted. If the user logs in during
a chat, call `identify(userToken)`. When they log out, call `reset()`.

## Server-side API

To manage agents, read interactions or run tests from your backend or CI, use the REST API with an API key
(`lo_sk_...`) or connect an AI tool over MCP. See the [API reference and guides](https://github.com/Lighter-Ops/docs).

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
