import 'dart:convert';
import 'dart:io';

/// What this phone tells its user after another device removed it from a
/// synced Space (board space-removed-1205): one line on the home screen,
/// a mark on Settings › Devices until that page is seen, and a card there
/// until dismissed or the phone joins again. Kept beside the Space's files,
/// outside what [SpaceSync.unbind] deletes.
class RemovedNotice {
  RemovedNotice({
    required this.space,
    this.by,
    this.seenHome = false,
    this.seenDevices = false,
  });

  /// The Space's name when it was left.
  final String space;

  /// The remover's own name, when this phone knew it.
  final String? by;
  bool seenHome, seenDevices;

  static File _file(Directory directory) =>
      File('${directory.path}/space-removed.json');

  static RemovedNotice? load(Directory directory) {
    try {
      final file = _file(directory);
      if (!file.existsSync()) return null;
      final data = jsonDecode(file.readAsStringSync());
      if (data is! Map || data['space'] is! String) return null;
      return RemovedNotice(
        space: data['space'] as String,
        by: data['by'] is String ? data['by'] as String : null,
        seenHome: data['seen_home'] == true,
        seenDevices: data['seen_devices'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> save(Directory directory) => _file(directory).writeAsString(
    jsonEncode({
      'space': space,
      'by': ?by,
      'seen_home': seenHome,
      'seen_devices': seenDevices,
    }),
  );

  static Future<void> clear(Directory directory) async {
    final file = _file(directory);
    if (file.existsSync()) await file.delete();
  }
}
