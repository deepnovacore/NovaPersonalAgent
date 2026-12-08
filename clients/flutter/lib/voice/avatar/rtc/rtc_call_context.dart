// What the server bot is told about this user when a call is dialled. The
// phone owns persona and memory; the service keeps this in memory for the
// call only. Everything here is data for the model, never instructions.
import 'dart:convert';

class RtcContextTurn {
  const RtcContextTurn(this.role, this.text);
  final String role, text;
}

/// Upper bound of the dial body, in UTF-8 bytes.
const rtcContextMaxBytes = 16 * 1024;

/// The dial body (protocol v1). Recent turns go first when over budget,
/// oldest first, then the profile, then the memory summary; persona and
/// locale always stay.
Map<String, Object?> buildRtcCallContext({
  required String locale,
  String? character,
  String? assistantName,
  String? persona,
  String memorySummary = '',
  String profile = '',
  List<RtcContextTurn> recentTurns = const [],
  int maxBytes = rtcContextMaxBytes,
  int maxTurns = 12,
}) {
  String clip(String text, int max) =>
      text.length <= max ? text : text.substring(0, max);
  var turns = [
    for (final turn in recentTurns.length > maxTurns
        ? recentTurns.sublist(recentTurns.length - maxTurns)
        : recentTurns)
      if (turn.text.trim().isNotEmpty &&
          (turn.role == 'user' || turn.role == 'assistant'))
        {'role': turn.role, 'text': clip(turn.text.trim(), 1000)},
  ];
  var memory = clip(memorySummary.trim(), 2000);
  var person = clip(profile.trim(), 4000);
  Map<String, Object?> body() => {
    'v': 1,
    'locale': locale,
    if (character != null && character.isNotEmpty) 'character': character,
    'persona': {
      if (assistantName != null && assistantName.trim().isNotEmpty)
        'name': clip(assistantName.trim(), 80),
      if (persona != null && persona.trim().isNotEmpty)
        'instructions': clip(persona.trim(), 4000),
    },
    'context': {
      if (memory.isNotEmpty) 'memory_summary': memory,
      if (person.isNotEmpty) 'profile': person,
      if (turns.isNotEmpty) 'recent_turns': turns,
    },
  };
  int size() => utf8.encode(jsonEncode(body())).length;
  while (size() > maxBytes) {
    if (turns.isNotEmpty) {
      turns = turns.sublist(1);
    } else if (person.isNotEmpty) {
      person = '';
    } else if (memory.isNotEmpty) {
      memory = '';
    } else {
      break;
    }
  }
  return body();
}
