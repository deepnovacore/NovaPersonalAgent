# Proactive messages

Besides answering you, NearSide speaks up on its own when it's worth it: the day's plans in the morning, something about to fall due, news that bears on a goal, or the result of a scheduled task. These messages land in your main conversation; the ones that aren't low-urgency also notify your phone.

## Who sends them

Proactive messages are put together and sent by a **computer** in the Space: the desktop app, or the headless `nearside-server`. Phones that joined the Space receive them and show notifications (see [Multiple devices](multi-device.md)).

**A phone used on its own, with no computer, does not run any of this.** The phone's own scheduled tasks still run, and their results arrive as proactive messages in the chat. A scheduled task such as "Morning brief" can stand in.

## When NearSide speaks

NearSide first decides when each matter should be said:

- **Now**: what really matters, or a cadence you set yourself (such as goal check-ins).
- **At the next slot**: most things, news included.
- **Feed only**: kept in the feed without interrupting you.

There are three slots a day:

| Slot | Default time | Led by |
|---|---|---|
| Morning | 08:30 | Morning brief (on by default) |
| Midday | 13:30 (fixed) | — |
| Evening | 18:30 | Evening brief (off by default) |

- The morning and evening slots follow the brief times; by default briefs go out Monday to Friday.
- What waited for a slot goes out as separate messages in one group, at most 5 matters; the group notifies once and counts once against the daily allowance.
- A group not sent 3 hours after its slot is given up, and its matters wait for the next slot.
- A slot that falls in quiet hours (22:00–08:00 by default) is skipped.
- By default NearSide sends at most 5 proactive messages a day (adjustable from 1 to 10). News has its own allowance, and results of tasks you started yourself don't count.

NearSide does not interrupt you: while you are typing to it (a message in the last 2 minutes) or on a voice call, a "now" message waits, for up to 10 minutes.

Once a matter has been said (delivered, or dismissed by you), it is not said again in other words for 24 hours. Before each message goes out, NearSide checks again that what it rests on still holds.

## On the phone

- Proactive messages share the conversation with ordinary replies. Each is labelled with its source, such as **Schedule**, **Calendar**, **News** or **Due**, with one quiet line saying why now.
- Messages of one group sit together; long ones fold, and **Show more** opens them.
- **Touch and hold** a proactive message to choose **Helpful** or **Not helpful**. After 3 "Not helpful" in a row for one kind of message, NearSide moves that kind down a tier: "now" becomes "at the next slot", and "at the next slot" becomes "feed only". Feedback older than two weeks no longer counts.
- Low-urgency messages stay in the conversation without a notification, and a group notifies only through its first message. Tapping a notification opens that conversation at that message.

Under **Settings › General › Notifications** you can:

- Turn off **Show content in notifications**, so notifications only say there is something new. Content is decrypted on the phone; neither the server nor the push service can read it.
- Set **Quiet hours**: notifications in those hours arrive silently, in Notification Center only.

## Changing the rules on the computer

The rules live in the desktop app's settings and apply to the whole Space:

- **Settings › Briefings › Daily briefs**: the morning and evening briefs, their times and days, and quiet hours.
- **Settings › General › Proactive discovery**: how often NearSide looks for something worth saying. Turning it off stops suggestions, goal proposals and goal check-ins; you can still hand over tasks yourself.
- **Settings › General › Daily proactive message cap**.
- **Settings › General › Spoken proactive messages**: some proactive messages arrive as voice bubbles; their text is sent to your speech synthesis service.

On the desktop, messages of one group read as one turn, and low-urgency messages show no banner.

## Sending them to Feishu

The desktop app can deliver proactive messages to Feishu instead of NearSide's own conversation. See [Proactive notification channels](../proactive-notification-channels.md).

## Limits

- A self-hosted sync server has no push, so a phone sees new messages only when you open the app (see [Self-hosted sync server](deployment/self-hosted-hub.md)).
- A snoozed matter comes back at its snooze time instead of waiting for a slot.
- A group can occasionally notify twice, once in each of two conversations.

[Reminders](reminders.md) · [Days and widgets](days-and-widgets.md) · [Multiple devices](multi-device.md) · [Privacy policy](../../PRIVACY.md)
