# Experience codes: start without your own keys

Before you have model keys of your own, an experience code lets NearSide use a service we provide. Once you configure your own service, yours is used first.

## Redeeming

Experience codes are handed out at official events, and the way to redeem one is hidden by default. **Hold one of the titles below for 5 seconds** and the redeem dialog opens; from then on the experience code shows on that device.

- **Phone:** the title of **Connect a model** when you first start, or the **Model** heading in **Settings**. Once revealed, **Experience code** leads **Settings › Model** (saying **Get trial access**) and also appears on the **Me** page. Enter the code and tap **Redeem code**. Every Space on this device can then use it; the row moves to the bottom of Settings and says **Active**.
- **Computer:** the **Connect a model** title on the welcome screen, or the **Model** heading in the Settings sidebar. Once revealed, **Experience code** appears in the sidebar; enter the code and redeem.
- A device that has already redeemed a code keeps its row; no need to hold anything.
- No code yet? In the redeem dialog, tap **No code yet? Join the waitlist** and leave an email address; we write when places open.

## What it covers

**Chat.** When you have no chat model of your own, the conversation goes through our gateway to a model provider.

**Calls, dictation and read-aloud (phone).** When the phone has no working voice service, it borrows the gateway's:

1. A working voice service you configured always comes first.
2. For dictation and read-aloud, installed offline voice comes next.
3. Only then are the gateway's realtime calls, speech recognition and speech synthesis used.

Borrowed credentials are short-lived, kept in memory and never saved to your settings. On Android, AI placing or answering phone calls for you never borrows the gateway's voice.

**Allowance.** Trial call time and read-aloud characters are counted per day; when they run out the app says so and they come back the next day. When the gateway is busy you are asked to try again shortly. If the code stops working, the app suggests setting up your own voice service.

## Avatar video calls

On a phone with an experience code, a call can become a video call with an avatar:

- Only official builds (built with the avatar service configured) offer it, and only when the gateway lists at least one look; a look button then appears at the top right of the call screen, with a one-time hint. Builds from source have no avatar.
- Tap the look button to open **Call look** and pick a look to switch to video; pick **Voice** to go back. The avatar needs a network connection and may add a little delay compared with voice.
- The picture can show whole or enlarged with the sides cropped.
- Captions show during the call, and what was said is written to the conversation as usual.

If video can't connect, the call **carries on as voice** instead of ending:

| Notice | Why |
|---|---|
| Video is in use, so this call is voice | The avatar is busy; tap the look at the top right in a while to switch back to video |
| Video time is used up, so this call is voice | The trial video time is used up; voice calls are not affected |
| Your code has expired, so this call is voice | Redeem a new code to use video again |
| Video didn't connect, so this call is voice | Any other connection problem |

## What is sent

- **Chat:** the conversation during the trial, through `api.deepnovacore.com` to a model provider.
- **Borrowed voice:** call and dictation audio, text read aloud, and call instructions with recent conversation (which may include a profile summary and tool results), through `api.deepnovacore.com` to Alibaba Cloud Model Studio. The gateway records only durations and character counts.
- **Avatar calls:** when dialling, the assistant's name and personality, your language, a memory summary and profile, and up to the last 12 turns are sent to the avatar service, 16 KB at most, for that call only; the call's audio passes through it too. The phone never uploads camera video.

See the [privacy policy](../../PRIVACY.md) for the full picture.

## Limits

- On the computer, an experience code covers text chat only: no borrowed voice and no avatar.
- The trial service has an allowance and suits trying NearSide out. For everyday use, set up your own model service (see the [support matrix](support-matrix.md)).

[Mobile guide](iphone.md) · [Multiple devices](multi-device.md) · [Privacy policy](../../PRIVACY.md)
