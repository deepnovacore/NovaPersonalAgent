import 'dart:convert';

/// Asks a model for one short reply to [messages].
typedef ScheduleIntentModel =
    Future<String> Function(List<Map<String, dynamic>> messages);

const _prompt =
    'You sort the first message of a new task the user typed. Answer '
    'schedule when it asks for something to happen at a set time later or '
    'again and again (every day, every Friday, tomorrow at 7:30, each '
    'evening): it should become a scheduled task. Answer task when it is '
    'work to do now, even if it mentions times or dates as content (for '
    'example "summarize yesterday\'s 3pm meeting"). Reply with JSON only: '
    '{"schedule": true} or {"schedule": false}.';

/// Whether [text], the first words of a new task, asks for a schedule
/// rather than one piece of work now. Only a clear yes counts: a failed,
/// slow or unclear answer is no, and the task goes where it would have.
Future<bool> isScheduleRequest(String text, ScheduleIntentModel model) async {
  if (text.trim().isEmpty) return false;
  try {
    return scheduleIntentFrom(
      await model([
        {'role': 'system', 'content': _prompt},
        {'role': 'user', 'content': text.trim()},
      ]),
    );
  } catch (_) {
    return false;
  }
}

/// The model's reply read as yes only for `{"schedule": true}`.
bool scheduleIntentFrom(String reply) {
  final start = reply.indexOf('{'), end = reply.lastIndexOf('}');
  if (start < 0 || end <= start) return false;
  try {
    final data = jsonDecode(reply.substring(start, end + 1));
    return data is Map && data['schedule'] == true;
  } on FormatException {
    return false;
  }
}
