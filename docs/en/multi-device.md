# Multiple devices: one Space, several devices

Phones and computers run on their own by default. To use one Space on several devices, tap **Add device** in **Settings › Devices**; the other device scans the code or pastes the invitation link. Every device then keeps the whole Space (memory, to-dos, diary, chats, settings), works as usual offline, and catches up once online.

A Space with a single device does not sync and uploads nothing.

## How data is kept

- Content is encrypted on the device before it is uploaded. The sync server (the hub) stores only ciphertext and the devices' public keys. It cannot read the content or join the Space as a device.
- Which devices belong to the Space is recorded in a member chain signed by member devices. Removing a device rotates the keys, so it cannot read anything written later.
- The sync server runs no model and handles no conversation.
- Model keys, ChatGPT accounts and connector grants also sync, encrypted, so a new device does not need them entered again.
- When the Space has a computer, the phone syncs, encrypted, what you said in chats, calendar events and reminders, and the daily photo summaries (text only) from the last 30 days. The computer that does the background work processes them with its own model, and the results sync back to the phone. Syncing is the consent: the computer need not use the phone's model. The server therefore sees two more kinds of log: sources and derived results.

## The sync server

Release builds come with the **Encrypted server** we run. There is no address to enter: tap **Add device** and it is used. Background sync and notifications work only on the encrypted server.

You can use your own server instead:

1. Deploy one with the [self-hosted hub guide](deployment/self-hosted-hub.md) (or the [hub reference](../../relay/README.md)). The address must be HTTPS (plain HTTP is accepted for this device or your home network while testing).
2. **Switch the server first, then add a device**: open **Settings › Devices › Sync server**, choose **Your own server** and enter the address. It is kept only once it shows **✓ Reachable**.
3. Back in **Settings › Devices**, tap **Add device**. Sync turns on, on your server.

A Space that already syncs can’t switch servers. To switch, delete the data on the server from the **Sync server** page (see below), then start again in the order above. Builds from source have no built-in server; set your own before adding a device.

## Adding a second device

1. On a device that has the Space, open **Settings › Devices** and tap **Add device**. A QR code appears, valid for 10 minutes. A device without a camera can use **Copy invitation link** and send the link to itself.
2. On the new device:
   - A freshly installed phone: tap **Scan to join** on the start page.
   - A phone already in use that syncs with nothing yet: **Settings › Devices › Scan to connect a computer**; the scan page also offers **Paste invitation link**.
   - A computer: **Settings › Devices › Join an existing Space…**, then paste the invitation link.
3. Both devices show the same six digits. If they match, tap **Same, let it join** on the existing device. If not, tap **Different** and the invitation is void.
4. If the new device already has content, it reads the Space once after joining and lists every place where the two sides differ. You choose for each: **All from the Space**, **All from this phone**, or keep both. Nothing is preselected, and nothing merges until every item is chosen. You can **Stop joining** at any point; this device is left as it was. Memories the model inferred are not compared; they are rebuilt after joining.
5. If there is too much to bring over in one merge, you are told. Cancel and this device stays as it was; or start a new Space, or invite again from another device.

If something fails: an expired code needs a new invitation; without a connection, scan again once online; if the other device did not approve, add the device again.

## Recovery code

After sync first turns on, a **Save your recovery code** card sits at the top of the Devices page. Open it to see the code (24 characters in 6 groups), keep it in a password manager or on paper, then tap **Saved**. The card stays until you do; once saved, the device keeps no copy.

If every device is lost, the recovery code brings the Space back on a new device. As long as one device remains, losing the code changes nothing.

## Removing a device

In **Settings › Devices**, swipe the device left (or tap it) and tap **Remove**. Removal rotates the keys at once and cannot be undone. The removed device had your model keys and connector grants, so the page then offers **Replace keys**.

A removed phone leaves sync by itself, keeps all its content, and tells you which device removed it. To sync again, tap **Join again**; the other device still has to confirm the digits.

To take a computer out of a Space from the computer itself, use **Leave this Space** in **Settings › Devices**.

## Deleting the data on the server

When this is the only device left in the Space, **Settings › Devices › Sync server** offers **Delete data on the server**: the Space’s encrypted content on the server is deleted, which can’t be undone. Content on this device stays, and sync turns off. With other devices still in the Space, remove them first.

After that, the recovery code restores membership but no content.

## Who does background work

Memory upkeep, the diary, scheduled tasks, news and profile upkeep run on one device only, so nothing is done twice. The **Background work** section of **Settings › Devices** sets two choices:

- **Memories handled by**: sorts memories from your chats. A device without local memory models can’t be picked.
- **Scheduled tasks handled by**: scheduled tasks, the diary and news.

Both default to **Automatic**: an always-on computer first, otherwise a phone. When the chosen device goes offline, another online device takes over: memories after 30 minutes, the rest after 2 days. A device that cannot reach the sync server never takes work over.

## Choosing a device for a job

- **New task** asks where to run it: **Automatic**, **This device**, or another device in the Space. The task list can be filtered by device.
- Typing **@** in a chat lists the Space’s devices and whether they are online; pick one to hand that message to it.
- When a task on another device needs your approval (writing files, running commands), the approval card shows on every device. Answer on any of them; the first answer counts. A high-risk operation can’t be approved on the device that asked; confirm it on another device with Face ID, Touch ID or the passcode.
- Task progress stays on the device doing the work and is fetched when you expand the task card. If that device is offline, the card says so.

## Notifications and wake-ups

On the encrypted server:

- When another device writes something new, the phone is woken in the background to sync, without waiting for you to open the app.
- Scheduled-task results, approvals waiting for you and proactive messages are pushed to the phone. The content is encrypted for the device; neither the server nor the push service can read it. In **Settings › Notifications** on the phone you can turn off **Show content in notifications** (notifications then only say there is something new) and set **Quiet hours**.

A server of your own gets none of these pushes; see [Self-hosted hub › Limitations](deployment/self-hosted-hub.md#limitations).

## Desktop

The desktop app does all of the above in **Settings › Devices**; its memory syncs with phones through the ledger. While the computer is alone, the page points you to **Scan to join** on the phone.

A headless host (npm package `nova-personal-agent-server`, command `nearside-server`) has no settings page and no built-in server. With the service running, in a second interactive terminal:

- `nearside-server space create [HUB_URL]` turns on sync. Without an address it uses `NOVA_HUB_URL`; with neither it asks you to give one. The recovery code is shown once in the terminal.
- `nearside-server space invite` shows the QR and asks whether the phone shows the same six digits.
- `nearside-server space status` and `nearside-server space remove DEVICE`.

A headless host only creates a Space and admits devices; it does not join another device’s Space. Its configuration lives in `~/.nearside-server`; see [NearSide server](../../server-cli/README.md).

## Isolated data space (optional)

`NOVA_SPACE_HOST_CONFIG` points at a private config that gives this computer's runtime its own data directory and model routes. It only affects this machine and is unrelated to multi-device sync. See [Configuration](configuration.md).
