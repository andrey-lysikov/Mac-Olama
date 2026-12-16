# AGENTS.md

Guidance for coding agents working on **Mac-Olama** — a macOS app for local (MLX/Ollama-style) and cloud LLM chats, with a chat window, a quick panel, a menu-bar status item, and an OpenAI-compatible local API server.

## Build & verify

- Xcode project: `MacOlama.xcodeproj`, scheme **`MacOlama`** (note: the scheme has no dash, the app product is `Mac-Olama.app`).
- Build check used throughout development:

  ```sh
  xcodebuild -scheme MacOlama -configuration Debug build
  ```

- Unit tests live in `MacOlamaTests/`, UI tests in `MacOlamaUITests/`.
- Do not launch UI tests autonomously. UI tests run only when the user explicitly asks (manually) or through the GitHub Actions test/release workflows; building test targets is still allowed for verification.
- Swift Package dependencies are resolved automatically (MLX, swift-markdown, SwiftSoup, swift-crypto, etc.). `swift-collections` is available as a transitive dependency but is **not imported anywhere** — don't rely on `isSorted(by:)` and friends without adding the import.

## Project layout

| Path | What lives there |
|---|---|
| `AppContainer*.swift` | The shared app state (one per app): engines, chat store, settings, unread/attention tracking, tools, downloads, API server. Split into `+Models`, `+Tools`, `+Downloads`, `+Drafters`, `+API` extensions. |
| `Chat/` | Chat window (`ChatsWindow.swift`), quick panel (`QuickPanel*.swift`), conversation engine (`Conversation.swift`, `ConversationStream.swift`), persistence (`SwiftDataChatStore.swift`, `Chat.swift`), transcript rendering, shared controls. |
| `Engine/` | Generation engines: `MLXEngine` (local), `RemoteEngine`, `GigaChatEngine`, `OpenAIResponses`, plus the local OpenAI-compatible HTTP server. |
| `Models/` | Model catalog, downloads, cloud providers (`CloudProvider.swift`, `CloudStore.swift`, `CloudClient.swift`), download window. |
| `Models-plugins/` | Tool providers the models can call (files, browser, calendar/reminders/notes, coding/git, web search, weather). `PluginSupport.swift` defines `ToolConfirmation`, `ToolApprovalRequest`, `ApprovedToolProvider`. |
| `System/` | Settings UI and sections, `Updates.swift` (also hosts `NotificationService` — tool approvals!), window management, Spotlight, hotkeys. |
| `StatusItem.swift` | Menu-bar status item; blinks when there are unread chats. |

## Key architecture facts (learned the hard way)

### Generation lifecycle
- `Engine/Engine.swift` tracks `localGenerating` / `activeLocalGeneration`. A "model is busy" check in `ensureLoaded` must use `activeLocalGeneration != nil`, **not** `localGenerating` — the flag is set by the *same* new request before `ensureLoaded` runs, and using it caused a false "busy" error when switching local models (fixed in `5a2722e`).

### Chat list (sidebar) — incremental updates, do not regress
- `ChatsViewModel.chats` is loaded **once** via `reload()` when the window opens, plus one final full pass when generation ends. Everything in between is patched in place by `apply(_ change: ChatStoreChange)`:
  - `chatInserted`/`chatUpdated` → `upsertChat()` re-reads **one** chat and moves it to its sorted position in a **single** `withAnimation` mutation (replace + separate resort made the `List` visibly jump — do not split these again).
  - `chatDeleted` → `removeChat()`.
  - `chatUnreadChanged` → flips the flag on one element.
- Store events come through `ConversationStreamCoordinator.observeChatChanges(_:)` (detailed `ChatStoreChange`). The older `observeStoreChanges(onChats:onUnreadChanged:onMessages:onChatDeleted:)` still exists and is used by `QuickPanel` — the panel tracks only the one open chat, not a list.
- Sidebar previews (the second row under a chat title) come from `answerStarts`. `answerStartsLoadedAt` is **optional and starts as `nil`** so the very first load always runs; afterwards previews refresh at most once a minute. Initializing it to `.now` caused previews to be missing for a minute after launch.
- Row layout: `sidebar` is `VStack(spacing: 0) { chatList; modelsEntry }`. The chat `List` must **not** use `safeAreaInset(edge: .bottom)` for the footer — AppKit would draw rows beneath the transparent footer (see commit `a5814ee`).

### Unread & attention marks
- The row **background is never tinted** for unread chats (a `Color.black.opacity(0.14)` fill was tried and rejected). Instead the chat icon in `ChatActivityIcon` is rendered **bold** (`.fontWeight(.bold)`).
- "Needs attention" = `AppContainer.attentionChatIDs` = `unreadChatIDs ∪ approvalChatIDs`.
  - `unreadChatIDs` is persisted (via `Chat.isUnread` in the store) and set when an answer finishes in a chat that isn't visible.
  - `approvalChatIDs` is **in-memory only**: set by `NotificationService.approval(...)` when a tool asks the user for confirmation, cleared in `resolveApproval` once the chat has no more pending approvals, and cleared when the chat becomes visible (`markChatReadIfVisible`).
- In `ChatActivityIcon`, a pending approval **outranks the spinner** (`isAnswering && !awaitsApproval`): generation is paused on the user's decision, so the row shows the bold icon instead. Two separate inputs are passed (`isAttention` for boldness, `awaitsApproval` from `container.approvalChatIDs`) — an unread-but-actively-generating chat must keep its spinner.

### Tool registration — critical invariant
- `AppContainer.updateTools()` is the single assembly point for the model's tool list. An enabled setting is not enough: every provider must be appended there, including `CodingToolProvider` for the enabled `PluginGroup.coding` features and `ShortcutToolProvider` when shortcuts are enabled. Coding cases intentionally skip the ordinary `ExtraTool` switch and are registered together after it.
- Always publish the same final provider graph to both consumers: set `toolSpecs = tools.specs` for the UI/prompt and `conversation.setTools(tools)` for generation. Wrap the composite in `ApprovedToolProvider` so per-chat approval/permission modes are honored.
- Compaction must never reduce capabilities: the next request still uses the current `conversation` tools and the coding provider retains its projects/snapshots/tasks stores. If tools disappear after compaction, first check this registration path and stale provider replacement rather than resetting the chat's mode.
- Regression coverage: enable all coding features and shortcuts, call `updateTools()`, and assert `toolSpecs` contains project/read/edit/shell/git/index and shortcut tools. Missing coding tools block the application's core workflow and are a release blocker.

### Tool approvals
- `NotificationService` (in `System/Updates.swift`, despite the filename) implements `ToolConfirmation`. Tools call `confirm(...)`/`confirmDiff(...)`; the request is stored in `approvalRequests` and resolved from the chat UI or a system notification (`resolveApproval(id:allowed:)`).

### Skills (SKILL.md packs)
- `Models-plugins/Skills.swift`: `SkillStore` (actor) + `SkillToolProvider` with `search_skills`, `read_installed_skill`, `request_skill`. Registered **unconditionally** in `updateTools()` (read-only instructions).
- Design rule (maintainer's explicit concern): **lazy, context-cheap**. No skill catalog in the system prompt; search returns ≤5 short matches; the full text is read once on demand, capped at 20k chars. Do not add "all skills" listings to prompts.
- Sources: user folder `AppPaths.skills` (Application Support/Mac-Olama/skills, one dir per skill), project skills (`list_skills`/`read_skill` in Coding.swift are separate and project-scoped), remote https-only via `request_skill` → `ToolConfirmation` approval → per-chat in-memory allowlist (`chatRemote`, not persisted).
- Remote install in Settings uses `installRemote(url:)` directly (the user explicitly adds it); in-chat `request_skill` always confirms first.
- A skill never grants permissions and never executes scripts; supporting files limited to md/txt/json/csv on local installs. Text is wrapped with `ToolOutput.wrap` as untrusted content.
- Settings → Skills section: list, add by https URL, add local file/folder, delete.
- When adding a new file to `Models-plugins/`, also add it to the `membershipExceptions` list in `project.pbxproj` (synchronized folder) or it won't compile into the target.

### Cloud token usage stats
- `System/CloudSectionView.swift`, `tokenUsageCard`. A `.glassCard(radius: 22)` card pinned at the bottom edge **above** the connected models card (the earlier plain-text look was replaced on request).
- Row order is smallest period → largest: 5-hour window, Today, This week, This month, **All time last**. The interval order comes from `CloudUsageInterval`'s `CaseIterable` declaration order in `Models/CloudProvider.swift`.

## UI conventions observed in this codebase

- The sidebar keeps its transparency; prefer constraining layout over adding opaque backgrounds.
- Animations on list mutations: wrap in `withAnimation(.easeInOut(duration: 0.2))`, one mutation per visual change.
- Dates in the chat list are plain formatted strings, not ticking relative times.
- Buttons in toolbars/panels commonly use `.buttonStyle(.glass)`; cards use a custom `.glassCard(radius:)` — but see the token-stats exception above.
- **Code comments are one line**: terse, substantive, in English. Do not wrap the same thought across 2–4 lines. The only exception is the file header (license block); all other comments — including doc comments on types/views — are single-line `//`.

## Workflow agreements with the maintainer

- Reply in Russian.
- Commit only when explicitly asked; never push without being asked.
- Keep commit messages to one concise line unless asked otherwise.
- `Changelog.md` is written in English, newest version on top (`## 1.4`, `## 1.3`, …), bullet points, terse phrasing. **Every app version bump must include the matching `## <version>` section in the same commit**; the release workflow fails without it. Ordinary code fixes may update it separately when asked.
- Version numbers use exactly two numeric components (e.g. `1.4`, `2.0`, `2.1`). Patch versions like `2.0.1` are not used.
- For a versioned release, commit the version bump and changelog and push `main`, then wait for a successful `Tests` run on that exact commit. Create the numeric tag on the tested commit and push only the tag with `git push origin <tag>`. The tag-triggered release workflow first verifies that successful test run and stops if it is missing; otherwise it builds the app and publishes the release.
- Always verify with a build (`xcodebuild -scheme MacOlama -configuration Debug build`) after edits.
