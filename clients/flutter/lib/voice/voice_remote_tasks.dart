import 'package:flutter/foundation.dart';

import '../sync/device_targets.dart';
import '../sync/space_task_runner.dart';
import '../sync/space_tasks.dart';

/// Another of the user's devices a call can hand a task to.
typedef VoiceRemoteDevice = ({String name, bool online});

/// What a voice call needs of the Space's task hand-over (15 §P4): the front
/// brain hands a task straight to another device, without the phone's own
/// task lane, and hears how it goes while the call lasts. Hung up, results
/// arrive in the conversation as they do for any handed-over task.
abstract interface class VoiceRemoteTasks {
  /// The devices a task can go to now; empty when none can (no Space, or
  /// this phone is running a task handed to it).
  List<VoiceRemoteDevice> devices();

  /// Hands [goal] to the device named [device], its result to come back to
  /// [conversation]. The `space.delegate` result: `status`, `task`, `device`
  /// or `code`.
  Future<Map<String, dynamic>> handOver({
    required String goal,
    required String device,
    required String conversation,
    String? title,
  });

  /// Asks the executor to stop [task]; false when this phone cannot.
  bool cancel(String task);

  /// The task's state and latest steps, asked of its device now.
  Future<Map<String, dynamic>> progress(String task, String conversation);

  /// The Space's task cards, and when they change.
  List<TaskCard> cards();
  Listenable get changes;

  /// What the user calls the device [id].
  String deviceName(String id);

  /// The device the task in [conversation] runs on, by name; null when it
  /// runs on this phone.
  String? deviceFor(String conversation);

  /// The names of the user's other devices, whether or not a task can go to
  /// them right now.
  List<String> members();

  /// The goal [task] was handed over with.
  String? goalOf(String task);
}

/// [VoiceRemoteTasks] over the app's `space.delegate` source and the Space's
/// tasks.
class SpaceVoiceRemoteTasks implements VoiceRemoteTasks {
  SpaceVoiceRemoteTasks({
    required this.source,
    required this.tasks,
    required this.spaceDevices,
    required this.taskDevice,
  });
  final SpaceDelegateSource source;
  final SpaceTasks tasks;
  final List<SpaceDevice> Function() spaceDevices;
  final String? Function(String conversation) taskDevice;

  @override
  List<VoiceRemoteDevice> devices() {
    // The tool is offered exactly when `space.delegate` is.
    if (source.definitions.isEmpty) return const [];
    final all = spaceDevices();
    return [
      for (final t in source.targets())
        if (all.where((d) => d.device == t.device).firstOrNull case final d?)
          (name: t.name, online: deviceOnline(d)),
    ];
  }

  @override
  Future<Map<String, dynamic>> handOver({
    required String goal,
    required String device,
    required String conversation,
    String? title,
  }) => source.execute(SpaceDelegateSource.name, {
    'goal': goal,
    'device': device,
    'title': ?title,
  }, conversationOverride: conversation);

  @override
  bool cancel(String task) => tasks.cancel(task);

  @override
  Future<Map<String, dynamic>> progress(String task, String conversation) =>
      source.execute(SpaceDelegateSource.progressName, {
        'task': task,
      }, conversationOverride: conversation);

  @override
  List<TaskCard> cards() => tasks.cards();

  @override
  Listenable get changes => tasks;

  @override
  String deviceName(String id) =>
      source.targets().where((t) => t.device == id).firstOrNull?.name ?? id;

  @override
  String? deviceFor(String conversation) => taskDevice(conversation);

  @override
  List<String> members() => [for (final t in source.targets()) t.name];

  @override
  String? goalOf(String task) => tasks.specOf(task)?.goal;
}
