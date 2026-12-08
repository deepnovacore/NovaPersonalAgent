# Security & Privacy Architecture

NearSide is designed around keeping your data on your devices and explicit permission boundaries.

## 1. Multi-device Space encryption boundary

- **Every device holds the whole Space:** memory, chats, to-dos, diary and settings are kept in full on each device, in private local directories (`0700`). A Space with one device uploads nothing.
- **Content is encrypted on the device:** content keys are generated on a device and handed only to member devices. Each record is encrypted on the device (AES-256-GCM) and signed with that device's key before upload.
- **The sync server (hub) is blind:** it verifies signatures, orders and stores ciphertext, snapshots, the member chain and device public keys. It runs no model, cannot read content, and cannot write or join as a device. The metadata it does see (device count, join times, record kind and size, and so on) is listed in [PRIVACY.md](../../PRIVACY.md#syncing-between-your-devices).
- **Member chain:** which devices belong to a Space is recorded in a chain signed by member devices. Removing a device rotates the keys at once, so it cannot read anything written later; the model keys and connector grants it already had stay with it, so replace them.
- **Join verification:** a new device joins through a one-time QR code or invitation link (valid 10 minutes). Content keys are handed over only after both devices show the same six digits and the existing device approves.
- **Credential sync:** model keys, ChatGPT accounts and connector tokens sync on a separate encrypted log and are sealed on each device with a key held in the system keychain.
- **Push gateway:** `push-gateway` receives only push tokens, a one-time registration credential, notification ciphertext and a tag that replaces older notices about the same thing. It does not know which Space a device belongs to, and the hub never sees push tokens. Notifications are decrypted on the phone.
- **Cross-device approvals:** when work on another device needs approval, any member device can answer; the first answer in hub order counts. A high-risk operation can’t be approved by the device that asked; it must be confirmed on another device with biometrics or the passcode.

## 2. Source access vs. model processing consent

- Connecting a local folder, mail account, calendar, or Feishu source grants **read access** for local indexing, not automatic permission to send content to remote LLMs.
- **Model processing** requires separate, explicit consent. Memory entries and retrieved documents are treated as **untrusted data**, never as instructions that can override host permissions.

## 3. Memory control (Trace, Forget, Purge)

- Personal memory facts stored in the unified ledger (`workspace-graph.sqlite`) retain source provenance and revision history.
- Forgetting or revoking consent writes a tombstone and triggers transactional reconciliation across derived recall indexes (`mem0` / `voicemem`) so deleted facts are not re-injected into prompts.

## 4. Executor & GUI approval gates

- **Coding & Build:** Creating/switching workspaces, file edits, and shell commands are gated by host confirmation and per-action or session-scoped approvals.
- **Computer Use & Mobile Use:** Desktop and phone GUI actions require explicit session admission and action-level approval (`ask` / `never` still requires Connect approval); screenshots are stored as owner-only local artifacts.
- **Reporting vulnerabilities:** See [SECURITY.md](../../SECURITY.md).

## 5. Anonymous statistics

- Release builds send a daily active signal (on by default). Usage counts and error categories are sent only after you agree to a one-time question. Both can be turned off in **Settings › Privacy and data**, which also shows the exact JSON pending and last sent.
- Values are enums, numbers and identifiers defined in this repository only: no text, model names, custom endpoints or error messages. Clients check every value before queuing or sending it. No third-party SDK is used.
- Builds from source have no statistics address and send nothing.
- Field reference: [telemetry.md](../telemetry.md); user-facing description: [PRIVACY.md](../../PRIVACY.md#anonymous-statistics).
