import 'dart:io' show Platform;

import 'space_sync.dart';
import 'space_task_runner.dart' show DelegateTarget;

// The Space's devices as every picker shows them (board cross-device-1206):
// this device first, then the others with whether the hub heard from them
// lately. One list for the devices page, the new-task sheet, the task filter
// and "@" in the chat.

/// A member device. [here] is this device; [seen] is when the hub last heard
/// from it (null before the first round, or never).
typedef SpaceDevice = ({
  String device,
  String name,
  String kind,
  bool here,
  DateTime? seen,
});

/// Seen by the hub within this long counts as online (the 我的 card's rule).
const onlineWithin = Duration(minutes: 5);

String _short(String device) =>
    (device.length > 4 ? device.substring(0, 4) : device).toUpperCase();

/// The shortest upper-cased id prefix, four characters at least, that tells
/// [devices] apart; the whole ids if none does.
Map<String, String> shortIds(List<String> devices) {
  final longest = devices.fold(0, (n, d) => d.length > n ? d.length : n);
  for (var k = 4; k <= longest; k++) {
    final ids = [
      for (final d in devices)
        (d.length > k ? d.substring(0, k) : d).toUpperCase(),
    ];
    if (ids.toSet().length == ids.length) {
      return {for (var i = 0; i < devices.length; i++) devices[i]: ids[i]};
    }
  }
  return {for (final d in devices) d: d};
}

final _phoneModel = RegExp('iphone|ipad|android|phone', caseSensitive: false);

/// The Space's members, this device first, the rest by name. A member whose
/// name has not arrived yet is shown by a short id.
List<SpaceDevice> spaceDevices({
  required String self,
  required String selfKind,
  required Iterable<String> members,
  required Map<String, String> names,
  Map<String, String> models = const {},
  Map<String, String> kinds = const {},
  Map<String, ({DateTime at, String? kind})> seen = const {},
}) {
  SpaceDevice of(String d) {
    final given = names[d] ?? '';
    final name = given.isEmpty ? _short(d) : given;
    return (
      device: d,
      name: name,
      kind: d == self
          ? selfKind
          : kinds[d] ??
                seen[d]?.kind ??
                (_phoneModel.hasMatch(models[d] ?? '') ? 'phone' : 'desktop'),
      here: d == self,
      seen: seen[d]?.at,
    );
  }

  final all = [
    for (final d in members)
      if (d != self) of(d),
  ];
  // Two devices with one name ("iPhone"): each gets a short id after it, so
  // "@" and the pickers can tell them apart; ids that share their first four
  // characters get as many more as it takes (device-mention.ts
  // `distinctNames`).
  final groups = <String, List<String>>{};
  for (final d in all) {
    (groups[d.name.toLowerCase()] ??= []).add(d.device);
  }
  final ids = <String, String>{
    for (final group in groups.values)
      if (group.length > 1) ...shortIds(group),
  };
  final others = [
    for (final d in all)
      if (ids[d.device] case final id?)
        (
          device: d.device,
          name: '${d.name} ($id)',
          kind: d.kind,
          here: d.here,
          seen: d.seen,
        )
      else
        d,
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return [if (members.contains(self)) of(self), ...others];
}

/// This device's kind, as it tells the hub.
String get thisDeviceKind =>
    Platform.isIOS || Platform.isAndroid ? 'phone' : 'desktop';

/// [spaceDevices] of a synced Space as [sync] knows it; empty when there is
/// none (or this device was removed).
List<SpaceDevice> devicesOf(
  SpaceSync? sync, {
  Map<String, String> kinds = const {},
  Map<String, String> models = const {},
}) {
  if (sync == null || sync.removed) return const [];
  return spaceDevices(
    self: sync.device,
    selfKind: thisDeviceKind,
    members: sync.chain.members.keys,
    names: sync.deviceNames,
    models: models,
    kinds: kinds,
    seen: sync.seenDevices,
  );
}

/// Whether [d] counts as reachable now: this device always does.
bool deviceOnline(SpaceDevice d, {DateTime? now}) =>
    d.here ||
    (d.seen != null &&
        (now ?? DateTime.now()).difference(d.seen!) <= onlineWithin);

/// The other devices, as `space.delegate` and the task cards take them.
/// The automatic pick ([autoTarget]) comes first, so the model's default
/// (the first computer) is the same device the new-task sheet names.
List<DelegateTarget> delegateTargets(List<SpaceDevice> devices) {
  final auto = autoTarget(devices);
  return [
    for (final d in [?auto, ...devices.where((d) => d != auto)])
      if (!d.here) (device: d.device, name: d.name, kind: d.kind),
  ];
}

/// Whether there is more than this device: the cross-device entries show only
/// then.
bool hasOtherDevices(List<SpaceDevice> devices) => devices.any((d) => !d.here);

/// Where "Automatic" sends a new task: an online computer, else any computer,
/// else the first other device (as `space.delegate` without a device named).
SpaceDevice? autoTarget(List<SpaceDevice> devices, {DateTime? now}) {
  final others = [
    for (final d in devices)
      if (!d.here) d,
  ];
  return others
          .where((d) => d.kind == 'desktop' && deviceOnline(d, now: now))
          .firstOrNull ??
      others.where((d) => d.kind == 'desktop').firstOrNull ??
      others.firstOrNull;
}
