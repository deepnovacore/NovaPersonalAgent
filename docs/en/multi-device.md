# Multiple devices: one Space, several devices

Phones and computers run on their own by default, with no server. To use one Space on several devices, connect them through a sync server (the hub). Every connected device then keeps the whole Space (memory, to-dos, diary, chats, settings), works as usual offline, and catches up once online.

## How data is kept

- Content is encrypted on the device before it is uploaded. The hub stores only ciphertext and the devices' public keys. It cannot read the content or join the Space as a device.
- Which devices belong to the Space is recorded in a member chain signed by member devices. Removing a device rotates the keys, so it cannot read anything written later.
- The hub runs no model and handles no conversation.

## The sync server

The public build has no built-in sync server. Deploy one with the [hub guide](../../relay/README.md) and set `"openSpaceCreation": true` in its deployment config so phones can create Spaces. Devices must connect over HTTPS (loopback HTTP is allowed for local development). To run one on your own NAS, old computer or VPS over Tailscale, follow the [self-hosted hub guide](deployment/self-hosted-hub.md).

## Adding a second device

1. On a device that has the Space, open **Settings › Devices › Add device**.
   - The first time, you enter the sync server address. Sync turns on and the **recovery code** is shown once (see below).
2. A QR code appears, valid for 10 minutes. A device without a camera can use **Copy invitation link**.
3. On the new device:
   - Freshly installed: tap **Scan to join** on the start page.
   - Already in use: open **Settings › Devices › Join a Space from another device**. Its chats, diary, to-dos and what you asked it to remember come along; memories the model inferred are rebuilt there.
4. Both devices show the same six digits. If they match, tap **Same, let it join** on the existing device. If not, tap **Different** and the invitation is void.

If something fails: an expired code needs a new invitation; without a connection, scan again once online; if the other device did not approve, add the device again.

## Recovery code

When sync turns on, a recovery code (24 characters in 6 groups) is shown once. If every device is lost, it brings the Space back on a new device. It is not kept on the device; store it in a password manager or on paper. As long as one device remains, losing the code changes nothing.

## Removing a device

In **Settings › Devices**, swipe the device left and tap **Remove**. Removal rotates the keys at once and cannot be undone. The removed device had your model keys and connector grants, so consider replacing them. To leave from a device itself, delete the Space on that device.

## Who does background work

Memory upkeep, the diary, scheduled tasks, news and profile upkeep run on one device only, so nothing is done twice:

- Automatic by default: an always-on computer first, otherwise a phone.
- When that device has been away for about 30 minutes, another device takes over memory upkeep; after about 2 days, the rest moves too.
- A device that cannot reach the sync server never takes work over.

**Settings › Devices** shows which device handles it now.

## Desktop

The desktop app does all of the above in **Settings › Devices**; its memory syncs with phones through the ledger.

A headless host (`nova-personal-agent-server`) has no settings page. With the service running, in a second interactive terminal with the same environment:

- `novapersonal-server space create [HUB_URL]` turns on sync (default `NOVA_HUB_URL`) and shows the recovery code once.
- `novapersonal-server space invite` shows the QR and asks whether the phone shows the same six digits.
- `novapersonal-server space status` and `space remove DEVICE`.

A headless host only creates a Space and admits devices; it does not join another device's Space.

## Isolated data space (optional)

`NOVA_SPACE_HOST_CONFIG` points at a private config that gives this computer's runtime its own data directory and model routes. It only affects this machine and is unrelated to multi-device sync. See [Configuration](configuration.md).
