# Public and internal development

- `v1.0.0dev` and release branches are public. Company pilots belong only on `internal`; never merge or cherry-pick pilot integrations into a public branch.
- Never push `internal` or private recovery refs/bundles to the public remote. Public fixes may flow into `internal`, not the reverse.
- Public clients may expose a generic, deployment-configured Feishu login module. Do not embed organization domains, employee data, tenant identifiers, internal endpoints, deployment files, work-record/weekly-report pages, or pilot service integrations.
- Before removing or rewriting history, preserve complete private recovery data and verify it. Audit both the final tree and all history reachable from the public refs before publishing.
- Character/IP assets require publication review separately from generic character-system code. New or unreviewed characters and derived media are confidential by default; only explicitly approved public assets may appear in public source, defaults, examples, documentation, screenshots or packages.
- Do not publish internal character catalogues or identifiers. Removing a card from the UI or deleting a file in the latest commit does not remove it from Git history. Start public changes from public ancestry and audit the exact outgoing commits before pushing.
- Keep approved public asset versions and review evidence recorded; an approval does not automatically extend to new outfits, animations, references or other derivatives. See `docs/ASSET_PUBLICATION.md` for the release checklist.

# Build isolation

- Place build outputs and compiler caches on local internal storage, namespaced per worktree.
- Namespace output directories by canonical worktree path and chat ID. Concurrent chats in the same checkout must not share mutable build outputs.
- Clean only the current chat's output directory. Avoid build commands that clean shared `runtime/dist` or desktop build directories while other chats are using them.

# Provider failures never block startup

- No external provider failure may fail app or server startup, or stop a running process. That includes arrears, rate limits, rejected or revoked keys, network outages and unreachable services. Only the affected feature degrades: it reports "unavailable" with a reason code and retries.
- Startup may fail only for genuine local problems: malformed configuration, filesystem permissions, or a store that is locked or corrupt.
- Connectivity belongs to the feature, not to process liveness. Example: the desktop voice service (`RealtimeService`, `providerRecovery: 'retry'`) keeps the runtime serving and records `voice_unavailable code=…` when its provider fails. Per-conversation voice graphs use `'stop'`, because their owner notifies the user.

# Tests

- Full runtime runs can ignore the mem0/native-sqlite tests when the shared `node_modules` lacks a `better-sqlite3` binding for the current Node. These are `mem0-store`, `memory-engine-composition`, `memory-engine-style-consumption` and `memory-recall-projection`. They fail with `STORE_READ_FAILED` / `personal_memory_error`. That is an environment problem, not a regression; `npm rebuild better-sqlite3` restores them. Do not delete or skip them in code.
