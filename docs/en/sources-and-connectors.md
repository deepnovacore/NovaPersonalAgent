# Sources and connectors

NearSide only reads what you explicitly connect — local folders, mail and calendars, Feishu chats, and GitHub issues and pull requests that involve you — and only lets a model process that content once you separately consent to it.

## Connect, consent, pause, disconnect, delete

| Action | What it does |
|---|---|
| Connect | Grants access to a source: a folder, an account, or a set of chats |
| Consent to processing | A separate switch letting the configured model service read the content; a source can be connected without it |
| Pause | Keeps the connection and everything already collected; just stops new reads |
| Disconnect | Stops local collection but keeps already-collected data (and, for Feishu, your app configuration). For services connected through Composio it does not revoke the OAuth grant you gave; revoke that separately in Composio or the service itself if you need to |
| Delete history / local data | Removes what was already collected, as a separate step from disconnecting |

## Local files

In settings, under local files, the consent checkbox has to be checked before "choose folder" or "authorize all accessible local files" can be used. Each sync pass reads at most 1 to 200 files and up to 20 MB per source; anything beyond that is deferred to later passes, so this is a per-pass budget, not a lifetime cap. Supported types: text, Markdown, JSON, YAML, CSV, common source-code extensions, PDF and Word (`.docx`).

Version-control, build, dependency and cache directories, and browser profile folders, are excluded automatically. Hidden files and folders are skipped unless you pick them by name; anything your project already ignores in Git is skipped too. Whole-computer access also excludes system and application directories, still respects OS file permissions, processes in batches, and stops reading as soon as you pause it.

## Mail and calendar

| Source | Window | Checked per round | Kept for |
|---|---|---|---|
| macOS Mail | up to 180 days back | up to 500 messages | 180 days after receipt |
| macOS Calendar | — | up to 200 events per page | 30 days after the event ends |
| Composio Gmail | since the last sync, or a fresh snapshot the first time | up to 200 pending changes, 8 message bodies per page | 30 days after the message time |
| Composio Calendar | a configured window of past and future days | — | 30 days after the event ends |

macOS Mail and Calendar use the apps already on your Mac. Composio connects Google Mail and Calendar on any platform through its own OAuth flow, and caps how many source connections one host can hold open at once, at 20. Long message bodies are truncated (around 99,000 characters), with a note pointing back to the original for the rest.

## Feishu

Feishu access goes through your own Feishu app via `lark-cli` — there is no bundled app or shared credential. The connector requires `lark-cli` 1.0.69 or newer and refuses older versions outright.

1. **Connect an app** — create one on Feishu's own developer site, or bind one you already have with its App ID and secret. The secret is only ever piped in, never passed as a command-line argument, and an existing binding is never silently replaced.
2. **Sign in** your account through an OAuth device-code flow.
3. **Choose chats** — pick the real chats you want synced by name; there are no preset categories.

Required scopes cover reading your chat list, reading messages, reading message reactions, plus offline access for the OAuth token. The first sync covers the most recent 7 days, then resumes from where it left off. Text and rich-text messages are stored; attachments are not downloaded, and show a plain notice instead. Only messages from real people are recorded — the bot's own messages are never re-ingested. Message content is kept for 30 days.

Two consents are kept apart. Choosing chats asks you to allow NearSide to read them and keep the messages on this computer. A second switch, which lets the model service in Settings process Feishu content, decides whether those messages may be sent to your configured model to build memory. It is off until you turn it on, belongs to the signed-in account, and is cleared when you switch account, when the sign-in expires or when the model service changes. Without it, NearSide does not use the messages for memory.

With both in place, a message in a chat you selected that @mentions you directly becomes input to the Timeline briefing and the daily briefs, showing where it came from. It is not turned into a Todo. Only mentions from the later of the moment you selected the chat and the moment you gave processing consent are used this way, so older history does not feed the briefing.

If your Feishu sign-in expires, NearSide pauses sync and bot reminders and offers a re-authorize button on the Feishu card. Your app binding, chat selection and local history are kept; you do not need to bind the app again.

Bot reminders are opt-in and delivered only to your own private chat with the bot, never a group. A reminder card can be opened, snoozed or ignored; opening it only navigates to NearSide, it does not authorize anything. Credentials are stored in their own directory, isolated from any other app's login.

Disconnecting clears the login but keeps app configuration and history; deleting history clears the collected messages and the memory built from them, and reconnecting later starts a fresh collection.

With processing consent, Profile may also draw on your own Feishu messages and the Gmail messages you sent. It works from a bounded sample, so it may not cover your whole history, and you can edit the result.

## GitHub

GitHub works in two ways that share one credential. Both are read-only.

| | Sync | On-demand lookup (MCP) |
|---|---|---|
| Turn on | Settings → Connectors → GitHub | Settings → MCP → Add GitHub (read-only) |
| Content | Issues and pull requests that involve you | Repositories, issues and pull requests looked up during a conversation |
| Kept on this computer | Yes: searchable, and can feed the Timeline and daily brief | Not in memory or the Timeline; as part of a conversation, results are stored locally with its history |

Use either an access token entered under API keys or your local `gh` login. A fine-grained token with read-only Issues and Pull requests is recommended. A `gh` token usually carries write access; NearSide only calls read endpoints, reads the token at launch, and keeps it in memory, never on disk. It reads `gh`'s own login and ignores `GH_TOKEN` and `GITHUB_TOKEN` in the environment. A sign-in method changed in Settings applies once the background restarts by itself; switching accounts in `gh` alone goes unnoticed, so choose **Restart Backend** from the tray menu.

Sync covers issues and pull requests updated in the last 1 to 30 days that involve you: those you opened, took part in, were assigned, were @mentioned in, or were asked to review. You can limit it to up to 20 repositories. Each item keeps its title, state, author, assignees and body; open items that need you also carry up to 20 recent comments. Code, diffs, inline review comments and notifications are not read. Bodies are truncated (around 8,000 characters, 20,000 for the whole item). Sync runs about 5 minutes after the previous scan ends and reads up to 990 items per query, newest created first; when there are more, or results change during a scan, NearSide says so and does not withdraw items it did not reach. An item that no longer involves you is withdrawn only after two complete scans in a row miss it. GitHub search silently skips a selected repository that was renamed, deleted or is no longer readable, so its items are withdrawn the same way; choose the repository again after a rename. Saving the selection again withdraws the local copy and reads it afresh. Content is kept for 30 days after the last update.

Processing consent is off by default. With it, open items where someone else requested your review, assigned you or @mentioned you become input to the Timeline and daily brief when they were updated after you consented; once closed or merged they leave at the next sync. Assignments, review requests and mentions you made yourself do not count. When GitHub's records do not show who asked, the item's author is taken to have asked. Also with consent, synced items can be recalled in conversation, and those you wrote or that need you can be used for Profile; none ever propose Workbench items or are extracted into ordinary memory or Todos.

A connection is bound to the numeric GitHub account. If the credential changes to another account, sync pauses rather than mixing data, and repositories cannot be listed or sync resumed. Deleting local data also clears the repository choice and processing consent, so reconnecting starts over. GitHub Enterprise, phones and any write operation are not supported.

## Getting your own keys (Volcengine speech, Amap)

**Volcengine speech (recommended recognition for Chinese)**: in the Volcengine Doubao speech console, enable the streaming speech recognition 2.0 and speech synthesis 2.0 models, plus the [big-model recording-file recognition flash edition](https://www.volcengine.com/docs/6561/1631584) if you want more accurate dictation, then create a key under API Key management. Recognition, synthesis and flash dictation all use that one key (`DOUBAO_BIGMODEL_API_KEY` on desktop; on the phone pick Volcengine in voice settings and paste it). Without the flash edition, dictation simply streams.

**Amap (the phone's Connectors → Amap with your own key)**:

1. Sign in to the [Amap console](https://console.amap.com/dev/key/app) and choose Create App under My Apps; any name and type.
2. On that app, choose Add Key.
3. Switch the platform to **Web Service**. The form starts on Android. Don't pick Web (JS API) next to it either: it sounds alike but is a key for web maps and does not work here (Android and iOS also ask for a SHA1 or Bundle ID). In the key list, the bound service should read Web服务 (Web Service); Web端 means the wrong platform.
4. Name the key, leave the IP allowlist empty, accept the terms, submit, and paste the key into the app. The app tries it once before saving, and tells you if you pasted a key for another platform by mistake.

[Workbench](workbench.md) · [Tasks](tasks.md) · [Personal memory](personal-memory.md) · [Core configuration](configuration.md)
