// Turn text sent by the server bot over TRTC custom messages (protocol v1),
// so the phone can show captions and keep the call in its own conversation.
//
// One message: {"v":1,"type":"turn","turn":"<id>","role":"user|assistant",
//   "rev":<int>,"final":<bool>,"i":<chunk>,"n":<chunks>,"text":"<chunk>"}
// A revision carries the whole text of the turn so far, split into n chunks
// (a TRTC custom message holds at most 1 KB). Later revisions replace earlier
// ones; the final revision is delivered once.
import 'dart:convert';

const rtcTranscriptCmdId = 1;

class RtcTranscriptTurn {
  const RtcTranscriptTurn({
    required this.turn,
    required this.role,
    required this.text,
    required this.isFinal,
  });
  final String turn, role, text;
  final bool isFinal;
}

class RtcTranscriptAssembler {
  RtcTranscriptAssembler({this.maxTurns = 256});
  final int maxTurns;

  final _pending = <String, Map<int, List<String?>>>{};
  final _latest = <String, int>{};
  final _finished = <String>{};

  /// Returns the turn once all chunks of a newer revision are in; null for a
  /// partial, stale, duplicate or malformed message.
  RtcTranscriptTurn? accept(String message) {
    Object? json;
    try {
      json = jsonDecode(message);
    } on FormatException {
      return null;
    }
    if (json is! Map ||
        json['v'] != 1 ||
        json['type'] != 'turn' ||
        json['turn'] is! String ||
        (json['turn'] as String).isEmpty ||
        (json['turn'] as String).length > 128 ||
        !{'user', 'assistant'}.contains(json['role']) ||
        json['rev'] is! int ||
        json['i'] is! int ||
        json['n'] is! int ||
        json['text'] is! String) {
      return null;
    }
    final turn = json['turn'] as String, role = json['role'] as String;
    final rev = json['rev'] as int, i = json['i'] as int, n = json['n'] as int;
    final isFinal = json['final'] == true;
    final id = '$role:$turn';
    if (n < 1 || n > 64 || i < 0 || i >= n || rev < 0) return null;
    if (_finished.contains(id) || rev <= (_latest[id] ?? -1)) return null;
    if (!_pending.containsKey(id) && _pending.length >= maxTurns) {
      _pending.remove(_pending.keys.first);
    }
    final revisions = _pending.putIfAbsent(id, () => {});
    if (!revisions.containsKey(rev) && revisions.length >= 8) {
      revisions.remove(revisions.keys.reduce((a, b) => a < b ? a : b));
    }
    final chunks = revisions.putIfAbsent(rev, () => List.filled(n, null));
    if (chunks.length != n) return null;
    chunks[i] = json['text'] as String;
    if (chunks.contains(null)) return null;
    revisions.removeWhere((r, _) => r <= rev);
    if (revisions.isEmpty) _pending.remove(id);
    _latest[id] = rev;
    if (isFinal) _finished.add(id);
    if (_latest.length > maxTurns) {
      final oldest = _latest.keys.first;
      _latest.remove(oldest);
      _finished.remove(oldest);
      _pending.remove(oldest);
    }
    return RtcTranscriptTurn(
      turn: turn,
      role: role,
      text: chunks.join(),
      isFinal: isFinal,
    );
  }
}
