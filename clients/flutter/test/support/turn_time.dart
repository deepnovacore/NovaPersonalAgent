import 'package:nova_mobile/agent_core/agent_core_host.dart' show turnTimeNote;

/// What the user wrote, without the time note the host adds to the copy of
/// the newest user message it sends.
Object? withoutTurnTime(Object? content) =>
    content is String ? content.replaceFirst(turnTimeNote, '') : content;
