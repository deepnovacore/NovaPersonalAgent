import 'package:flutter/foundation.dart';

import 'model_client.dart';

/// Counts model replies that are streaming to the user right now, so
/// background work can stay out of their way.
class ModelActivity {
  static final streaming = ValueNotifier<int>(0);
  static bool get busy => streaming.value > 0;

  /// A client whose streams count as activity while they run.
  static ModelClient track(ModelClient inner) => _TrackedModelClient(inner);
}

class _TrackedModelClient extends ModelClient {
  _TrackedModelClient(this.inner);
  final ModelClient inner;

  @override
  String get sessionId => inner.sessionId;

  @override
  CompletedModelUsage? get completedUsage => inner.completedUsage;
  @override
  set completedUsage(CompletedModelUsage? value) =>
      inner.completedUsage = value;

  @override
  void cancel() => inner.cancel();

  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    ModelActivity.streaming.value++;
    try {
      yield* inner.stream(configuration, messages, tools: tools);
    } finally {
      ModelActivity.streaming.value--;
    }
  }
}
