import 'dart:convert';

import 'model_client.dart';

/// The longest reason kept beside an error code.
const failureDetailLength = 240;

/// What actually went wrong, in a line a person can read and pass on: the
/// HTTP status, the provider's own error code and message, its request id,
/// or the text of an unexpected exception. Null for a plain [AgentFailure],
/// whose code already says everything that is known.
String? failureDetail(Object failure) {
  if (failure is ModelRequestFailure) {
    final (code, message) = providerError(failure.body);
    final parts = [
      if (failure.status != null) 'HTTP ${failure.status}',
      if (code != null && code != failure.code) code,
      ?message,
      if (failure.requestId case final id? when id.isNotEmpty) 'request $id',
    ];
    return parts.isEmpty ? null : _clip(parts.join(' · '));
  }
  if (failure is AgentFailure) return null;
  final text = '$failure'.trim();
  return _clip(
    text.isEmpty || text == 'Instance of \'${failure.runtimeType}\''
        ? '${failure.runtimeType}'
        : text,
  );
}

/// The provider's error code and message from a failed response [body]:
/// OpenAI-style `{"error": {"code", "type", "message"}}`, DashScope-style
/// top-level `code` and `message`, or a short plain-text body.
(String?, String?) providerError(String? body) {
  final text = body?.trim() ?? '';
  if (text.isEmpty) return (null, null);
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    // An HTML error page says nothing a person could act on.
    return text.startsWith('<') ? (null, null) : (null, _line(text));
  }
  if (decoded is! Map) return (null, null);
  final response = decoded['response'];
  final error = response is Map && response['error'] is Map
      ? response['error'] as Map
      : decoded['error'] is Map
      ? decoded['error'] as Map
      : decoded;
  String? field(Object? value) =>
      value is String && value.trim().isNotEmpty ? _line(value) : null;
  final code = field(error['code']) ?? field(error['type']);
  final message =
      field(error['message']) ??
      (decoded['error'] is String ? field(decoded['error']) : null);
  return (code, message);
}

/// The provider said the account is out of money or quota (not a busy
/// moment): a top-up or another model is the only way on.
bool isQuotaFailure(String code, String? detail) {
  if (code == 'model_http_402') return true;
  final text = '$code ${detail ?? ''}';
  return RegExp(
    r'insufficient_quota|insufficient[_ ]balance|arrearage|overdue|billing|'
    r'quota[_ ]?exceeded|exceeded your current quota|credit|欠费|余额不足|额度',
    caseSensitive: false,
  ).hasMatch(text);
}

String _line(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

String _clip(String text) {
  final line = _line(text);
  return line.length <= failureDetailLength
      ? line
      : '${line.substring(0, failureDetailLength - 1)}…';
}
