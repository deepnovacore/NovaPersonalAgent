import 'scheduled_agent_runner.dart';
import 'tool_registry.dart' show ToolDefinition;

/// What a schedule is told to hand back when the user did not say.
const scheduleDefaultAcceptance = '直接交付要做的内容本身，如实说明依据和没做到的部分。';

final _time = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');
final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// The chat's tools for this phone's schedules. Creating and deleting are
/// confirmed on screen every time; a chat can never grant `auto`, the
/// permission that runs writes unasked, which only the manual form offers.
const scheduleToolDefinitions = [
  ToolDefinition('schedule.list', 'read', false, {
    'type': 'object',
    'properties': {},
    'required': [],
    'additionalProperties': false,
  }),
  ToolDefinition('schedule.create', 'write', false, {
    'type': 'object',
    'properties': {
      'title': {'type': 'string', 'maxLength': 80},
      'goal': {'type': 'string', 'maxLength': 2000},
      'kind': {
        'type': 'string',
        'enum': ['once', 'daily', 'weekly'],
      },
      'time': {'type': 'string', 'maxLength': 5},
      'date': {'type': 'string', 'maxLength': 10},
      'weekdays': {
        'type': 'array',
        'maxItems': 7,
        'items': {'type': 'integer'},
      },
      'life': {'type': 'boolean'},
      'web': {'type': 'boolean'},
      'workspace': {'type': 'boolean'},
      'permission': {
        'type': 'string',
        'enum': ['read_only', 'confirm'],
      },
    },
    'required': ['title', 'goal', 'kind', 'time'],
    'additionalProperties': false,
  }, alwaysConfirm: true),
  ToolDefinition('schedule.set_enabled', 'write', false, {
    'type': 'object',
    'properties': {
      'id': {'type': 'string', 'maxLength': 80},
      'enabled': {'type': 'boolean'},
    },
    'required': ['id', 'enabled'],
    'additionalProperties': false,
  }),
  ToolDefinition('schedule.delete', 'write', false, {
    'type': 'object',
    'properties': {
      'id': {'type': 'string', 'maxLength': 80},
    },
    'required': ['id'],
    'additionalProperties': false,
  }, alwaysConfirm: true),
];

const scheduleToolDescriptions = {
  'schedule.list':
      'List the scheduled tasks this phone runs on its own (id, title, when, enabled). Use before pausing or deleting one.',
  'schedule.create':
      'Create a task this phone runs on its own at a set time, for requests such as 每天早上 8 点告诉我天气 or 每周五下午整理这周做了什么. title is a short name of at most 12 Chinese characters or 4 English words, with no bracketed details (e.g. 每天 7:30 的英语小课, not 每天 7:30 的英语小课（3 个地道表达 + 1 道小测）); details go in goal; goal is what to do each time, in the user\'s words, as one instruction to an agent that will run without the user. kind is once (needs date YYYY-MM-DD), daily, or weekly (needs weekdays, 1 = Monday ... 7 = Sunday); time is HH:mm in the phone\'s own time zone. Set life when it needs the user\'s NearSide items, web when it needs to read web pages, workspace when it needs workspace files or commands. permission read_only (default) changes nothing; confirm may change things but asks first each time. If the time or day is unclear, ask in chat first. The user confirms the details on screen before it is saved, so do not ask for confirmation in chat.',
  'schedule.set_enabled':
      'Pause (enabled false) or resume (enabled true) one scheduled task by its id from schedule_list. The user confirms a resume on screen.',
  'schedule.delete':
      'Delete one scheduled task and its run history, by its id from schedule_list. The user confirms on screen, seeing that rule\'s own title, time and task.',
};

/// When a schedule runs, in words, from the chat tool's arguments or a
/// saved rule; the phone's own time zone is implied.
String scheduleWhen(Map rule, String language) {
  final zh = language == 'zh';
  final time = '${rule['time'] ?? ''}';
  const zhDays = ['一', '二', '三', '四', '五', '六', '日'];
  const enDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final days = [
    for (final day in (rule['weekdays'] as List? ?? const []))
      if (day is int && day >= 1 && day <= 7) day,
  ]..sort();
  return switch (rule['kind']) {
    'once' => '${rule['date'] ?? ''} $time',
    'weekly' =>
      zh
          ? '每周${days.map((d) => zhDays[d - 1]).join('、')} $time'
          : 'Every ${days.map((d) => enDays[d - 1]).join(', ')} at $time',
    _ => zh ? '每天 $time' : 'Every day at $time',
  };
}

/// The repository input for a chat-created schedule: the same shape the
/// manual form saves, with the phone's [timezone].
Map<String, dynamic> scheduleInputFromTool(
  Map<String, dynamic> args,
  String timezone,
) {
  final kind = args['kind'] as String;
  final time = (args['time'] as String).trim();
  if (!_time.hasMatch(time)) throw StateError('invalid_schedule_time');
  final date = (args['date'] as String?)?.trim();
  if (kind == 'once' && (date == null || !_date.hasMatch(date))) {
    throw StateError('invalid_schedule_date');
  }
  final weekdays = <int>{
    for (final day in (args['weekdays'] as List? ?? const []))
      if (day is int && day >= 1 && day <= 7) day,
  }.toList()..sort();
  if (kind == 'weekly' && weekdays.isEmpty) {
    throw StateError('invalid_schedule_weekdays');
  }
  return {
    'title': (args['title'] as String).trim(),
    'goal': (args['goal'] as String).trim(),
    'acceptance': scheduleDefaultAcceptance,
    'context': {
      'life': args['life'] == true,
      'web': args['web'] == true,
      'workspace': args['workspace'] == true,
    },
    'permission': args['permission'] == 'confirm' ? 'confirm' : 'read_only',
    'rule': {
      'kind': kind,
      'timezone': timezone,
      'time': time,
      if (kind == 'once') 'date': date,
      if (kind == 'weekly') 'weekdays': weekdays,
    },
  };
}

/// Runs one `schedule.*` tool against [runner]; null while the phone's
/// scheduler is not open. Refusals come back as data the model explains.
/// [conversation] is the task chat it was asked in, if any (not the main
/// one): a schedule created there keeps it as its setup chat.
Future<Map<String, dynamic>> runScheduleTool(
  ScheduledAgentRunner? runner,
  String tool,
  Map<String, dynamic> args, {
  String? conversation,
}) async {
  if (runner == null) {
    return {'available': false, 'reason': 'schedules_unavailable'};
  }
  final repository = runner.repository;
  Map<String, dynamic>? item(Object? id) =>
      repository.items.where((e) => e['id'] == id).firstOrNull;
  try {
    switch (tool) {
      case 'schedule.list':
        return {
          'available': true,
          'items': [
            for (final e in repository.items)
              {
                'id': e['id'],
                'title': e['title'],
                'goal': e['goal'],
                'when': scheduleWhen(e['rule'] as Map, 'en'),
                'enabled': e['enabled'] == true,
                'permission': e['permission'],
                'next_run': e['next_slot'],
              },
          ],
        };
      case 'schedule.create':
        final model = await runner.resolveModel();
        // The on-device model answers in the foreground only; a schedule
        // runs unattended, so it binds the cloud model in use now.
        if (model == null || model.isLocal) {
          return {
            ..._refused('cloud_model_required'),
            'message':
                'Scheduled tasks need a cloud model. Ask the user to choose one in Settings › Model service.',
          };
        }
        final input = scheduleInputFromTool(
          args,
          await repository.clock.localTimezone(),
        );
        input['provider'] = '${model.endpoint}|${model.model}';
        final created = await repository.create(
          input,
          setupConversation: conversation,
        );
        return {
          'status': 'created',
          'id': created['id'],
          'next_run': created['next_slot'],
        };
      case 'schedule.set_enabled':
        final found = item(args['id']);
        if (found == null) return _refused('not_found');
        await repository.setEnabled(
          found['id'],
          found['revision'],
          args['enabled'] == true,
        );
        return {'status': 'completed', 'enabled': args['enabled'] == true};
      case 'schedule.delete':
        final found = item(args['id']);
        if (found == null) return _refused('not_found');
        await runner.deleteSchedule(found['id'], found['revision']);
        return {'status': 'deleted'};
    }
  } on StateError catch (e) {
    return _refused(e.message);
  }
  throw StateError('tool_not_allowed');
}

/// Nothing was saved or changed; the step shows as not done.
Map<String, dynamic> _refused(String reason) => {
  'status': 'failed',
  'reason': reason,
  'effects': 'none',
};
