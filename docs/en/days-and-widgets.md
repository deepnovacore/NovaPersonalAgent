# Days and home-screen widgets

**Days** is the leftmost tab on the phone. It lays out your plans and the timeline NearSide keeps, one day at a time. The home-screen widgets put the same things on your home screen, so you can see what's on without opening the app.

## The Days page

- **The header** shows the date and how many plans and morning briefs today has. Once NearSide has written the day's opening line, that line replaces the section name.
- **Timeline cards** are grouped by day under a date heading. NearSide writes them from your conversations and the sources you have authorized.
- **Your to-dos** sit among the cards with their due dates; overdue ones say **Past due**. A to-do with a reminder shows a bell and its time (see [Reminders](reminders.md)).
- On a to-do you can tap **Done**, or **Discuss in chat** to bring it into your conversation with NearSide.
- When today is still empty, NearSide asks about your plans and adds them to the timeline.

In a Space shared by several devices, Days stays in step on all of them (see [Multiple devices](multi-device.md)).

## Home-screen widgets

iOS and Android each have two widgets:

| Widget | Sizes | Shows |
|---|---|---|
| **Days** | iOS: small, medium, large, and a rectangular Lock Screen widget; Android: freely resizable | Open to-dos (up to 8, soonest first), the morning opening line, and the latest timeline briefs (up to 6, today's first); a to-do with a reminder today shows its time |
| **Ask NearSide** | small | One tap to start talking |

Add them like any other widget: on iOS, touch and hold an empty spot on the Home Screen, tap **+** and search for NearSide; on Android, touch and hold the home screen, choose **Widgets** and find NearSide.

**Settings.** A widget works as soon as it is added; change it only if you want to. On iOS, touch and hold the widget and tap **Edit Widget**. On Android 12 and later, touch and hold and tap **Settings** (before Android 12 the page opens once when you add it; leaving it as it is keeps the defaults). Changes apply at once.

| Setting | Widget | Choices | Default |
|---|---|---|---|
| **Show** | Days | Auto · To-dos · Briefs | Auto: briefs first in the morning (5–11), to-dos first the rest of the day |
| **Space** | both | Follow current · a Space | Follow current |
| **Tap to** | Ask, small iOS | Type · Talk | Type |
| **Background opacity** | both, Android only | 0–100% | 100% |

A widget pinned to a Space shows what the app last wrote for that Space, so open the Space now and then to refresh it. If that Space is removed, the widget follows the open Space instead.

**When today is empty.** With no to-dos and no briefs for today, the Days widget shows the first of these that it has, so it is never blank:

1. The latest earlier day's briefs, marked "Yesterday" or with their date.
2. The next scheduled task and when it runs.
3. Goals under way: steps done of all, and the next step.
4. The top news, as ranked on the News page.

With none of them, it asks you to tell NearSide about your day, as before.

**Where a tap goes:**

- A card or a to-do: the Days page. So do earlier briefs, a scheduled task and goals shown when today is empty; news opens the News page.
- The input pill: your conversation with NearSide, ready to type.
- The microphone: a voice conversation.
- The small iOS Days widget is a single tap target: it opens Days when there is something next, and the chat when there is not.
- A tap opens the Space the widget shows. If another Space is open, the app switches to it first; if that Space is gone, the tap stays in the open one.

**Where the data comes from:**

- A widget shows the last snapshot the app wrote and never goes online itself. It refreshes whenever your to-dos, timeline, goals, scheduled tasks or news change in the app.
- Every item keeps its own date, so after midnight the widget moves to the new day without opening the app.
- When no Space is open (for example after the Space was deleted, or this phone was removed from it), the widgets are cleared.

## Limits

- A widget shows the open Space unless you pin it to one in its settings.
- Calls and memories are not shown; news only when there is nothing else.
- Up to 8 to-dos are shown, overdue ones first; open Days to see all of them.

[Reminders](reminders.md) · [Proactive messages](proactive-messages.md) · [Mobile guide](iphone.md) · [Multiple devices](multi-device.md)
