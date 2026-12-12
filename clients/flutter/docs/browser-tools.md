# Agent browser contract

The agent browser is one in-app WebView that the on-device agent drives with the user's own sign-ins. This file is the contract between its parts. User-facing limits are at the end.

```
model → ToolRegistry (browser.*) → BrowserSession ─┬─ BrowserPolicy   (pure Dart)
                                                   ├─ PageSnapshot    (pure Dart)
                                                   └─ BrowserPort ──→ nova/browser/v1 (+ nova/browser/frames)
                                                                        ├─ ios/Runner/BrowserWebHost.swift
                                                                        └─ android …/BrowserWebHost.kt
UI listens to BrowserViewState (lib/browser/browser_view_state.dart).
```

## 1. Native channel `nova/browser/v1`

`MethodChannel`; arguments and results are standard-codec maps. Method names and results match `BrowserPort` (`lib/browser/browser_port.dart`) exactly.

| Method | Arguments | Result |
|---|---|---|
| `open` | `{page_script: String, allow_loopback?: bool}` | null |
| `close` | none | null |
| `navigate` | `{url}` | `{url, title, loaded, http_status?, error?, loading?}`; answers when the load finishes or 6 s after the page committed (`loading: true`), 20 s at most |
| `back` | none | same as `navigate` |
| `state` | none | `{url, title, loading, can_go_back}` |
| `page` | `{function, args_json}` | JSON string of the result |
| `tap` | `{x, y}` | null |
| `insert_text` | `{text}` | null |
| `key` | `{name}` (`enter`/`backspace`/`tab`) | null |
| `scroll` | `{x, y, dx, dy}` | null |
| `cancel_input` | none | null; a gesture in flight ends without completing and its call fails with `cancelled` |
| `set_takeover` | `{active}` | null |
| `sites` | none | `List<String>` |
| `clear_site` | `{host?}` | null |

Errors are `FlutterError`/`PlatformException` whose `code` is one of: `not_open`, `invalid_argument`, `script_unavailable`, `script_error`, `script_timeout`, `result_too_large`, `renderer_gone`, `busy`, `cancelled`, `unsupported`. Dart maps them to `BrowserPortException`.

`EventChannel nova/browser/frames` emits `{jpeg: bytes, width, height}` 2–4 times a second while it has a listener, the app is in the foreground and takeover is off. JPEG quality about 60, long edge at most 720 px.

Platform view type `nova/browser/view` shows the same WebView while takeover is on.

### Host rules (both platforms)

- One WebView, one tab. `window.open` and `target=_blank` load in the same view when the user gesture rule allows, otherwise they are refused.
- Storage: a dedicated persistent store named `nova-browser`, separate from the artifact preview. Third-party cookies off. No form-data or password saving. On Android `open` fails with `unsupported` on a WebView without `MULTI_PROFILE`, so the browser never shares or clears the app's default WebView storage.
- Clearing one site on Android removes its storage and the cookies visible at the site root; `CookieManager` cannot list cookies scoped to a deeper path, so those stay until "Clear all".
- Nothing loads from this device or the local network: `localhost`, `.local` names, private, loopback and link-local IPv4 literals, every IPv6 literal and numeric host spellings other than dotted decimal are cancelled in every frame, redirects included, before the request is made. Android also answers such subresource requests with 403. The check reads the host name only; a public name that resolves to a private address is not caught. `allow_loopback` (tests only) lets `localhost` and 127.0.0.0/8 through.
- A navigation that reaches its 20 s cap is stopped, so its late callbacks cannot be taken for the next one.
- Only `http` and `https` top-level navigations. `intent:`, custom schemes, store links, `file:`, `content:` and `data:` top-level loads are cancelled. Plain `http` is never upgraded silently; the result reports the final URL. The app declares no cleartext exception, so Android fails a plain `http` load (`load_failed:-1`); debug builds allow it for `127.0.0.1` and `localhost` only, for the integration test.
- Downloads are cancelled. File choosers are cancelled. Camera, microphone, location and notification requests are denied. TLS errors always cancel the load.
- JavaScript dialogs (`alert`/`confirm`/`prompt`/`beforeunload`) are dismissed with the default negative answer.
- The user agent is the platform WebView's own. No identity patching.
- The WebView is laid out at the size of the app window and stays in the window hierarchy (so timers and lazy loading run) but is not visible or touchable unless takeover is on.
- `tap` on Android: `MotionEvent` down/up with tool type finger through `dispatchTouchEvent`. On iOS: the page script's `dispatchTap(x, y)` (untrusted events).
- `insert_text` on Android: `InputConnection.commitText` on the WebView. On iOS: the page script's `insertText(text)` (`document.execCommand('insertText')`, with a native-setter plus `input` event fallback).
- `scroll` on Android: a native swipe of the matching distance. On iOS: the page script's `scrollBy(x, y, dx, dy)`.
- The page script is injected at document start in the top frame and in frames same-origin with it. iOS uses an isolated `WKContentWorld`. Android has no isolated world, so the script captures the built-ins it needs before any page code runs, exposes one frozen bridge function keyed by a per-open random secret, and parses arguments and serialises results itself; `open` fails with `unsupported` on a WebView without `DOCUMENT_START_SCRIPT`.

## 2. Page script API (`assets/browser/page.js`)

Adapted from Mika (Apache-2.0). The file is one function expression `(function (NAME, SECRET) {…})`; the host calls it with a random name and secret, after which `window[NAME](SECRET)` returns the API object and any other key returns `undefined`. `BrowserPort.page(function, args)` calls these. All are synchronous and return JSON-serialisable values.

| Function | Returns |
|---|---|
| `tree()` | The snapshot below. |
| `resolve(snapshot, index)` | `{status, x, y, sensitive, editable, submit}`. `status`: `hit`, `obscured`, `offscreen`, `gone`, `expired`. `x`,`y` are the centre of the element. |
| `reveal(snapshot, index)` | Scrolls the element into view; returns the same map as `resolve`. |
| `focus(snapshot, index)` | Focuses an editable element; `{ok, sensitive}`. |
| `clear(snapshot, index)` | Empties an editable element as typed input; `{ok}`. Refuses sensitive fields with `{ok:false, reason:'sensitive'}`. |
| `value(snapshot, index)` | `{length}` and, for non-sensitive fields only, `value`. |
| `read(maxChars, offset)` | `{text, total, next_offset}`; main text of the page, `next_offset` null at the end. Sensitive values never appear. |
| `blur()` | Removes focus from the focused field; `{ok}`. Called after typing so no keyboard session stays open. |
| `mark()` | `{url, mutations, hash}`: cheap fingerprint to tell whether an action changed anything. |
| `barrier()` | `{frames: [host…], sample}`: hosts of embedded frames and the first 600 chars of visible text, for block-page detection. |
| `dispatchTap(x, y)`, `insertText(text)`, `key(name)`, `scrollBy(x, y, dx, dy)` | `{ok}`; used by the iOS host only. |

Snapshot:

```json
{
  "snapshot": "s7",
  "url": "https://example.com/search?q=…",
  "title": "…",
  "viewport": {"w": 390, "h": 760},
  "scroll": {"y": 0, "max": 2400},
  "truncated": false,
  "items": [
    {"i": 1, "role": "link", "name": "Orders", "x": 16, "y": 120, "w": 80, "h": 24,
     "href": "https://example.com/orders"},
    {"i": 2, "role": "searchbox", "name": "Search", "x": 16, "y": 60, "w": 300, "h": 36,
     "value": "shoes", "in_form": true, "form": 1},
    {"i": 3, "role": "textbox", "name": "Password", "x": 16, "y": 200, "w": 300, "h": 36,
     "sensitive": true, "length": 0, "in_form": true, "form": 2},
    {"i": 4, "role": "button", "name": "Place order", "x": 16, "y": 300, "w": 120, "h": 44,
     "submit": true, "in_form": true, "form": 2},
    {"i": 5, "role": "frame", "name": "pay.example.net", "x": 0, "y": 400, "w": 390, "h": 200,
     "cross_origin": true}
  ]
}
```

- Items are visible, inside the viewport and not covered. At most 400; `truncated` says so.
- `role` is one of `link`, `button`, `textbox`, `searchbox`, `checkbox`, `radio`, `select`, `option`, `tab`, `menuitem`, `switch`, `frame`, `other`.
- `sensitive` is true for password fields and for text fields, selects and editable regions whose type, `autocomplete`, name or label marks a card number, security code, expiry or one-time code. Their `value` is never emitted; `length` is.
- `submit` is true for `button[type=submit]`, `input[type=submit|image]` and a button with no type inside a form. `in_form` is true when a `<form>` ancestor exists; `form` numbers the forms within one snapshot so items of the same form can be grouped.
- Optional keys: `value`, `href`, `checked`, `selected`, `disabled`, `expanded`. Names are clipped to 120 chars.
- The script keeps the last 6 snapshots' element tables as weak references; an older `snapshot` id answers `expired`.

`PageSnapshot` (`lib/browser/page_snapshot.dart`) parses this map and renders the model-facing text, one line per item, for example `@e4 button "Place order" [submit]`.

## 3. Policy (`lib/browser/browser_policy.dart`, pure Dart)

```dart
enum BrowserVerdict { allow, confirm, handToUser, refuse }

class BrowserDecision {
  final BrowserVerdict verdict;
  final String code;   // stable reason, '' for allow
  final String label;  // short text for the confirm strip, '' for allow
}

class BrowserTaskContext {
  final Set<String> visitedHosts;    // registrable hosts loaded this turn
  final Set<String> userUrls;        // URLs found in the user's messages
  final Set<String> seenHrefs;       // hrefs from snapshots this turn
}

class BrowserPolicy {
  BrowserDecision navigation(Uri target, BrowserTaskContext context);
  BrowserDecision tap(SnapshotItem item, List<SnapshotItem> items);
  BrowserDecision type(SnapshotItem item, List<SnapshotItem> items, {required bool pressEnter});
  String? barrier({int? httpStatus, required List<String> frameHosts, required String sample});
  Duration pacing({required int pagesOnHost});
}
```

- **Navigation.** Refuse (`unsafe_url`) non-http(s), credentials in the URL, `localhost`, `.local` names, and private or link-local literal addresses; a load that lands on such an address through a link or redirect is left at once and reported the same way. Allow the exact URL the user gave or a page linked to. Otherwise confirm (`new_site`) when the registrable host was not visited in this turn and does not appear in a user message; a link on a page vouches for that exact address only, never for its site. Confirm (`long_query`) when query plus fragment is longer than 200 chars or any single value is longer than 120 chars.
- **Tap.** Hand to user (`payment`) when a button's name matches the payment words (pay, pay now, 付款, 支付, 立即支付). Confirm (`submit`) when the item has `submit: true`, or its name matches the irreversible word list (submit, send, post, publish, delete, remove, buy, order, checkout, confirm, book, subscribe, transfer, sign up, and 提交/发送/发布/发表/删除/移除/购买/下单/结算/确认/预订/订阅/转账/注册). Search and filter forms are exempt: a submit control whose form's only editable items are `searchbox` items is allowed, unless its own name is on the irreversible list.
- **Type.** Hand to user (`sensitive_field`) for a sensitive item, checked again on the live element before anything is inserted. `pressEnter` on an item with `in_form` is judged like tapping that form's submit control; outside a form it is allowed only for a search box and confirmed otherwise.
- **Barrier.** Returns `access_blocked` for HTTP 403/429/503 with a short page, or a block phrase in a short page; `captcha` when a frame host belongs to a known challenge provider. Otherwise null.
- **Pacing.** Zero for the first page on a host in a turn; then 2 s, growing to 6 s after 10 pages.

The rules are heuristics. They reduce accidental and injected actions; they are not a security boundary.

## 4. Model tools

Wire names use `_` (`browser_navigate`). Every result is wrapped as untrusted data by `ToolRunner`.

| Tool | Arguments | Result `data` |
|---|---|---|
| `browser.navigate` | `url` | `{url, title, loaded, http_status?, snapshot_id, elements}` |
| `browser.observe` | none | `{url, title, snapshot_id, scroll, elements}` |
| `browser.read` | `max_chars?` (≤ 20000, default 8000), `offset?` | `{url, title, text, next_offset}` |
| `browser.tap` | `ref`, `snapshot_id` | `{changed, url, snapshot_id, elements}` |
| `browser.type` | `ref`, `snapshot_id`, `text` (≤ 2000), `press_enter?` | `{typed, changed, url, snapshot_id, elements}` |
| `browser.scroll` | `direction` (`up`/`down`), `amount?` (1–5 screens, default 1) | `{moved, snapshot_id, elements}` |
| `browser.back` | none | `{url, title, snapshot_id, elements}` |
| `browser.hand_to_user` | `reason` (≤ 200) | `{resumed: bool, url, snapshot_id, elements}` |

`elements` is the text rendering of the snapshot. Failures use `status: failed` with a `reason`: `not_open`, `ref_expired`, `obscured`, `gone`, `not_editable`, `denied_by_user`, `handed_to_user`, `access_blocked`, `captcha`, `unsafe_url`, `stopped`, `no_effect`, `app_in_background`.

## 5. Limits to state to users

- The page text the agent reads is sent to the model provider you configured. Cookies, passwords and the values of sensitive fields are not.
- NearSide does not type passwords, card details or verification codes, and does not pay. It hands the page to you.
- It cannot read cross-origin frames, images, maps, canvases or picture challenges.
- Sites that refuse embedded browsers or challenge automated visits will not work; NearSide reports that instead of working around it.
- No downloads, uploads, hover, drag or multiple tabs.
- On iPhone, controls that accept only trusted input events may not respond.
- Browsing pauses when the app leaves the foreground.
- Confirmation before submitting is a heuristic and can miss an action.
