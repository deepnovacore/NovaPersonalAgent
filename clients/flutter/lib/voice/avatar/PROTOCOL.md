# Avatar relay protocol (WebSocket)

The phone keeps its own voice provider. The avatar service only turns the
assistant's speech into video frames; it never sees credentials of the voice
provider.

## Session

1. `GET  /novacore/beta/avatar/characters` (experience token, scope `avatar`)
   returns `{"characters":[{"id","display_name":{"zh","en"},"portrait_url"}]}`.
2. `POST /novacore/beta/avatar/lease?character=<id>` returns
   `{"id":"<32 hex>","expires_at":<ms>}`; errors carry `{"error":{"code"}}`
   (`avatar_busy`, `avatar_capacity`, `avatar_quota_exceeded`, ...).
3. WebSocket `/novacore/beta/avatar/<lease>/stream`, `Authorization: Bearer`.
4. `POST /novacore/beta/avatar/<lease>/release` when the call ends (204).

## Framing

Control messages are JSON text frames. Media is one binary frame:

    bytes 0-3   magic 'N','A','V','T'
    bytes 4-5   header length N, uint16 big-endian
    bytes 6..   N bytes UTF-8 JSON header
    rest        payload

Reject: bad magic, header over 1024 bytes, payload over 1 MiB, malformed JSON,
missing fields. Decoding never throws anything other than `FormatException`.

## Client to relay

- text `{"type":"hello","token":"<lease>","character":"<id>","sample_rate":24000}` first.
- binary, header `{"type":"audio","epoch":E,"offset_ms":O,"rate":24000}`, payload PCM16 LE mono.
- text `{"type":"interrupt","epoch":E}`: E is the new epoch; drop all older work.
- text `{"type":"avatar","enabled":true|false}`: stop or resume rendering.
- text `{"type":"played","epoch":E,"sequence":S}`: latest displayed frame.

## Relay to client

- text `{"type":"ready"}`, optionally with `continuous`, `alpha`, `character`.
- binary, header `{"type":"frame","epoch":E,"t_ms":T,"w":W,"h":H}`, payload JPEG.
- text `{"type":"degraded","reason":"..."}`; text `{"type":"closed","reason":"..."}`.

## Audio timeline and alignment

- Per epoch, the timeline counts milliseconds of assistant audio sent so far.
  `offset_ms` is where a chunk starts; a frame's `t_ms` is the audio position it
  depicts. Silence between responses does not advance it.
- Epoch rises on every barge-in or cancel. Frames with an older epoch are
  dropped on arrival.
- Avatar on: each audio chunk is held until a frame with `t_ms >= offset_ms`
  has arrived, or the hold reaches the delay cap (initial 700 ms, adaptive, at
  most 1200 ms). Hitting the cap twice in a row switches the call to
  voice-only.
- Avatar off: audio passes straight through and nothing is sent to the relay.
- Display: the frame shown is the newest with `t_ms <= playhead`. A frame
  later than 120 ms behind the playhead is dropped and never replayed.
- Transcript text is released together with the audio it belongs to.
- Barge-in: clear held audio and frames, bump the epoch, send `interrupt`.

## Continuous sessions

A client advertises `continuous:true` in hello; `ready` with `continuous:true`
confirms a renderer that also produces idle frames. Without that confirmation
within 10 seconds the call degrades to voice-only. Continuous frames carry
`media_ms`, `sequence`, `mode` (`listening` or `speaking`) and optionally
`audio_end_ms`. Assistant PCM is split into chunks of at most 400 ms.

## Optional transparent foreground

`alpha:true` in hello is a capability only. An alpha frame has `rgb_bytes` and
`alpha_bytes` whose sum equals the payload: a foreground JPEG followed by a
white PNG whose alpha channel holds the matte, both the size in the header.
