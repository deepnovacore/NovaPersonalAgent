# Reminders

Tell NearSide "remind me to send the report at 3 pm tomorrow" and it keeps a to-do with a reminder time. When the time comes, every device in the Space rings, even with the app closed.

## Setting one

- **In chat.** "Remind me…" becomes a NearSide to-do with a reminder time. A reminder card appears under NearSide's reply, with **Change**, **Undo** (while the to-do is brand new) or **Remove**.
- **On a to-do.** Open the to-do and pick a time on the **Reminder** row; choose **No reminder** to clear it.
- NearSide uses the system calendar only when you ask for it by name; otherwise the reminder is a NearSide to-do.

To-dos with a reminder show a bell and the time on [Days](days-and-widgets.md) and in the to-do list. Completing, cancelling, deleting or rescheduling a to-do withdraws its reminder on every device.

The app asks for notification permission when you set your first reminder, not at install.

## When it rings

**Android**

- Reminders use exact alarms and survive a restart or an app update.
- The notification has **Done** and **Snooze 10 min**; after either you can **Undo**.
- Reminders have their own notification channel, **Reminders**, which ignores NearSide's quiet hours.
- If the system does not allow exact alarms, the reminder card says **May ring a few minutes late**.
- Reminders missed while the phone was off are gathered into one notification after it starts.

**iOS**

- Reminders are local notifications and ignore NearSide's quiet hours. Tap one to open the app.

**Computer (desktop app)**

- While the desktop app runs, a due reminder shows a system notification, even when the window is in front.
- On macOS and Windows the notification has **Done** and **Snooze 10 min**.
- A reminder missed by more than 2 minutes while the computer slept or was off does not ring later.

A Done or Snooze tapped on a phone is kept on that phone until it is written to the Space, then reaches your other devices.

## When one didn't ring

The to-do says why, for example "didn’t ring · notifications are off" or "didn’t ring · phone was off". When notifications are off, the reminder card says **Notifications are off; it won’t ring** and offers **Turn on**.

## Limits

- A phone books at most 60 reminders and scheduled tasks together, the soonest first.
- A phone books a Space's reminders only after that Space has been opened on it.
- With a self-hosted sync server, a reminder set on another device is booked on this phone only after you open the app and it syncs (see [Self-hosted sync server](deployment/self-hosted-hub.md)).

[Days and widgets](days-and-widgets.md) · [Proactive messages](proactive-messages.md) · [Multiple devices](multi-device.md) · [Mobile guide](iphone.md)
