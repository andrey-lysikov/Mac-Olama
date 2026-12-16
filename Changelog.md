# Changelog
## 2.1

- Bug fixes
- Updated dependencies
## 2.0

- Improved token usage statistics: cache column shown only for cloud models, numbers aligned to the right
- Expanded unit conversion in Spotlight mode: mass, duration, pressure, energy, power, speed, area, volume, data, time
- Physical keyboard shortcuts for Command+V, Ctrl+S, Command+N, Command+K regardless of layout
- Chat row context menu restored for Stop, Export and Delete on macOS
- Fixed double terminal window when running commands from the quick panel
- Release workflow now requires a successful Tests run on the tagged commit
- Russian localization improvements
- Bug fixes
## 1.9

- Token usage statistics for local and API models, with cached tokens counted from the local KV cache
- Chat list updates are faster and smoother
- Send the first queued question now with Ctrl+S and hint it in the queue label
- Fix empty text content in remote requests
- Bug fixes
## 1.8

- Run terminal commands from the quick panel with inline output
- Send the first queued question immediately with Command-S in chats and the panel
- Keep coding and Shortcuts tools available to the model
- Fix quick panel command output races
- Bug fixes
## 1.7

- Skills: SKILL.md instruction packs the model can search and read; manage them in Settings
- Remote skills are fetched over https only after your approval, with an option to save them locally
- Export a chat from its context menu, with icons for Stop, Export and Delete
- Undo (Cmd+Z) works in the message composer
- Bug fixes
## 1.6

- Chat list updates in place with smooth animations instead of rebuilding on every change
- Chat window no longer reopens stretched to the screen after being closed in full screen
- Transcript keeps its scroll position when the window regains focus
- Sidebar previews of the last answer appear right after launch
- Bug fixes
## 1.5

- More reliable generation lifecycle: stopping an answer keeps its partial text, and interrupted runs no longer leave chats thinking
- Separate message drafts and attachments for each chat; send a queued question now
- Model picker and context limit fixes, including protection against switching a local model during generation
- Create reminders in a chosen list, events in a chosen calendar, and notes in a chosen folder
- Unread chats and pending approvals are marked with a bold icon in the chat list
- Redesigned About page with release notes
- Usage stats in cloud models
- Unit and UI  auto tests
- Bug fixes
## 1.3

- Retry on cloud models
- Global Approve Tool Provider
- Add GigaChat cloud
- Bugfix
## 1.2

- Bugfix
- Glass support for all componets
## 1.1

- Spotlight mode with simple tools
- Apperance support, with auto change
- Settings regroup
- bugfix
## 1.0

- Introducing cloud models! Browser sign-in (OAuth), a live model catalog, per-model context and thinking effort
- Cloud models appear in every model list and in the app's API, with tool support
- Dedicated DeepSeek, Alibaba Cloud and OpenAI tabs; DeepSeek balance, Coding Plan limits and ChatGPT quota bars
- Coding agent: per-chat projects, AGENTS.md and skills, reviewed edits and patches, scripts and commands, Git and PR/MR
- LSP navigation and diagnostics, persistent coding snapshots/tasks, and mandatory build/test verification after edits
- Hour and monthly quota bars, remaining quota, a profile with an avatar, and a subscription management link
- Update dependencies (swift-transformers 1.4.0, SwiftSoup 2.14.4)
- Bug fixes

## 0.8

- Remove toolbar in chats
- Optimise menu
- Remove comments
- Add model descriptions and links in search

## 0.7

- Mail plugin: search and read emails and the text of their attachments
- Video transcripts for YouTube, VK Video and Rutube
- Chat export to PDF, Markdown and HTML
- Update dependencies
- Chat behavior update
- Bug fixes


## 0.6

- Behavior fixes in chats
- Update dependencies
- About page
- Maps navigator plugin


## 0.5

- Model search lists only MLX builds for Apple Silicon
- Connect by API speaks only the OpenAI-compatible API
- API: reasoning comes apart from the answer (`thinking`, `reasoning_content`)
- API: pull and delete are refused, models are managed in the app
- Multiple fixes

## 0.4

- Enable arrow for chat scroll position.
- Update icon for new chat in panel.
- Contexts are shown in the panel search input; move them to the bottom.
- Get Location plugin.
- Maps plugin for LLM.
- Safari browser control plugin for LLM.
- Calendar plugin control.
- Screen control plugin.
- Timer and Time plugin.

## 0.3

- Rewrite chat windows
- Add MTP support
- Increase size under messages
- Add model temperature control
- Dynamic t/s format
- Toggle for showing LLM thinking
- New settings page


## 0.2

- HTML and Markdown reader
- The panel now floats above other windows
- Allow adding models via API
- Check models and the application for updates
- Update app icon
- Remove Ollama and add ModelScope as models hub
- Remove system keychain usage

## 0.1

- First release: menu bar app, quick panel, chat window, Spotlight action
- MLX inference for text and vision models
- Model library: Hugging Face, Ollama and links; download queue with pause and resume
- Ollama and OpenAI compatible API on localhost
- Web search, file reading and Shortcuts as optional features for the model
- Safari toolbar button and pasted/dropped links attach the page text for the model
- English and Russian interface
