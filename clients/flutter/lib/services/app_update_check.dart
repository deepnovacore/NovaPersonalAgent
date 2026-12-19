import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_version.dart';

/// Where sideloaded Android builds learn of a newer release: the public
/// repository's latest (non-prerelease) GitHub release. iOS updates through
/// TestFlight and never checks.
const latestReleaseUrl =
    'https://api.github.com/repos/deepnovacore/NovaPersonalAgent/releases/latest';

/// A newer release that carries an Android APK.
@immutable
class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.apkUrl,
    required this.pageUrl,
    this.notes = '',
    this.publishedAt,
    this.sizeBytes,
  });

  /// `1.3.0`, without the tag's `v`.
  final String version;

  /// The APK itself; opened in the browser, which downloads it.
  final String apkUrl;

  /// The release's page, for the full notes.
  final String pageUrl;

  /// The notes' opening paragraph as plain text.
  final String notes;
  final DateTime? publishedAt;
  final int? sizeBytes;

  /// The notes' first sentence, for the one-line home strip.
  String get summary {
    final end = RegExp(r'[.。!！?？](\s|$)').firstMatch(notes);
    return end == null ? notes : notes.substring(0, end.start + 1);
  }

  Map<String, Object?> toJson() => {
    'version': version,
    'apk': apkUrl,
    'page': pageUrl,
    'notes': notes,
    'published': publishedAt?.toIso8601String(),
    'size': sizeBytes,
  };

  static AppUpdate? fromJson(Object? json) {
    if (json is! Map) return null;
    final version = json['version'], apk = json['apk'], page = json['page'];
    if (version is! String || apk is! String || page is! String) return null;
    final published = json['published'];
    final size = json['size'];
    return AppUpdate(
      version: version,
      apkUrl: apk,
      pageUrl: page,
      notes: json['notes'] is String ? json['notes'] as String : '',
      publishedAt: published is String ? DateTime.tryParse(published) : null,
      sizeBytes: size is int ? size : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppUpdate &&
      other.version == version &&
      other.apkUrl == apkUrl &&
      other.pageUrl == pageUrl &&
      other.notes == notes &&
      other.publishedAt == publishedAt &&
      other.sizeBytes == sizeBytes;

  @override
  int get hashCode =>
      Object.hash(version, apkUrl, pageUrl, notes, publishedAt, sizeBytes);
}

/// What one check found.
sealed class UpdateCheckResult {
  const UpdateCheckResult();
}

final class UpdateAvailable extends UpdateCheckResult {
  const UpdateAvailable(this.update);
  final AppUpdate update;
}

final class UpToDate extends UpdateCheckResult {
  const UpToDate();
}

/// The check could not be made (offline, rate-limited, a reply that does not
/// parse). [reason] is a short code for logs, never shown.
final class UpdateUnavailable extends UpdateCheckResult {
  const UpdateUnavailable(this.reason);
  final String reason;
}

/// Compares dotted versions (`v1.10.0` > `1.9.2`); a leading `v` and any
/// `-suffix` or `+build` are ignored. Null when either does not parse.
int? compareVersions(String a, String b) {
  List<int>? parts(String v) {
    final core = v
        .trim()
        .replaceFirst(RegExp('^[vV]'), '')
        .split(RegExp('[-+]'))[0];
    final out = <int>[];
    for (final p in core.split('.')) {
      final n = int.tryParse(p);
      if (n == null || n < 0) return null;
      out.add(n);
    }
    return out.isEmpty ? null : out;
  }

  final x = parts(a), y = parts(b);
  if (x == null || y == null) return null;
  for (var i = 0; i < x.length || i < y.length; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d.sign;
  }
  return 0;
}

/// The notes' opening paragraph, without Markdown: the text after the title,
/// before the first list or heading.
String releaseNotesLead(String body) {
  final lines = <String>[];
  for (final raw in const LineSplitter().convert(body)) {
    final line = raw.trim();
    if (line.startsWith('#')) {
      if (lines.isNotEmpty) break;
      continue;
    }
    if (line.isEmpty || line.startsWith('- ') || line.startsWith('* ')) {
      if (lines.isNotEmpty) break;
      continue;
    }
    lines.add(line);
  }
  return lines
      .join(' ')
      .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
      .replaceAll(RegExp(r'\*\*|__|`'), '')
      .trim();
}

/// The update in a `releases/latest` reply, or null when it is not newer
/// than [current] or carries no Android APK (a desktop-only release).
AppUpdate? updateFromRelease(Map<String, Object?> release, String current) {
  final tag = release['tag_name'];
  if (tag is! String) return null;
  if (release['draft'] == true || release['prerelease'] == true) return null;
  if ((compareVersions(tag, current) ?? 0) <= 0) return null;
  final assets = release['assets'];
  if (assets is! List) return null;
  for (final asset in assets) {
    if (asset is! Map) continue;
    final name = asset['name'], url = asset['browser_download_url'];
    if (name is String &&
        url is String &&
        name.endsWith('-android-arm64.apk')) {
      final published = release['published_at'];
      final page = release['html_url'];
      final body = release['body'];
      final size = asset['size'];
      return AppUpdate(
        version: tag.replaceFirst(RegExp('^[vV]'), ''),
        apkUrl: url,
        pageUrl: page is String ? page : url,
        notes: body is String ? releaseNotesLead(body) : '',
        publishedAt: published is String ? DateTime.tryParse(published) : null,
        sizeBytes: size is int ? size : null,
      );
    }
  }
  return null;
}

/// Fetches the latest release as JSON; throws on any failure.
typedef ReleaseFetch = Future<Map<String, Object?>> Function();

Future<Map<String, Object?>> fetchLatestRelease() async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client
        .getUrl(Uri.parse(latestReleaseUrl))
        .timeout(const Duration(seconds: 10));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
      ..set(HttpHeaders.userAgentHeader, 'NearSide/$appVersion');
    final response = await request.close().timeout(const Duration(seconds: 15));
    final text = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw HttpException('http_${response.statusCode}');
    }
    final json = jsonDecode(text);
    if (json is! Map<String, Object?>) throw const FormatException('shape');
    return json;
  } finally {
    client.close(force: true);
  }
}

/// Knows whether a newer Android release exists, checks at most once a day
/// on its own, and remembers what the home strip was told (later / skip).
///
/// The newest found update is kept across launches, so Settings shows it
/// without a fresh check; it clears once this build is that version or newer.
class AppUpdateChecker extends ChangeNotifier {
  AppUpdateChecker({
    required this.enabled,
    ReleaseFetch? fetch,
    DateTime Function()? now,
    Future<SharedPreferences> Function()? storage,
    this.current = appVersion,
  }) : _fetch = fetch ?? fetchLatestRelease,
       _now = now ?? DateTime.now,
       _storage = storage ?? SharedPreferences.getInstance;

  /// The app's one checker: on for Android builds only. The real host,
  /// not [defaultTargetPlatform]: widget tests (Android by default) never
  /// reach the network for it.
  static final shared = AppUpdateChecker(
    enabled: !kIsWeb && Platform.isAndroid,
  );

  /// How often [autoCheck] looks, and how long 「稍后」 hides the strip.
  static const interval = Duration(hours: 24);

  static const _latestKey = 'app_update.latest';
  static const _checkedKey = 'app_update.checked_at';
  static const _skippedKey = 'app_update.skipped';
  static const _laterKey = 'app_update.later_until';

  final bool enabled;
  final String current;
  final ReleaseFetch _fetch;
  final DateTime Function() _now;
  final Future<SharedPreferences> Function() _storage;

  bool _loaded = false;
  AppUpdate? _update;
  String? _skipped;
  DateTime? _laterUntil;
  Future<UpdateCheckResult>? _running;

  /// The newer release last found, if any.
  AppUpdate? get update => _update;

  /// Whether the home strip shows: an update not skipped and not put off.
  bool get showsStrip {
    final update = _update;
    if (update == null || update.version == _skipped) return false;
    final later = _laterUntil;
    return later == null || !_now().isBefore(later);
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await _storage();
      final saved = prefs.getString(_latestKey);
      final update = saved == null ? null : AppUpdate.fromJson(_decode(saved));
      // Installed meanwhile (or never parsed): forget it.
      if (update != null &&
          (compareVersions(update.version, current) ?? 0) > 0) {
        _update = update;
      } else if (saved != null) {
        await prefs.remove(_latestKey);
      }
      _skipped = prefs.getString(_skippedKey);
      final later = prefs.getInt(_laterKey);
      _laterUntil = later == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(later);
    } catch (_) {
      // Storage unreadable: start from nothing; checks still work.
    }
    notifyListeners();
  }

  static Object? _decode(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  /// Checks when the last check is a day old or more; quiet on failure.
  Future<void> autoCheck() async {
    if (!enabled) return;
    await _load();
    try {
      final prefs = await _storage();
      final last = prefs.getInt(_checkedKey);
      if (last != null &&
          _now().difference(DateTime.fromMillisecondsSinceEpoch(last)) <
              interval) {
        return;
      }
    } catch (_) {
      // Unknown: check.
    }
    await checkNow();
  }

  /// Checks now. A check already under way is joined, not repeated.
  Future<UpdateCheckResult> checkNow() async {
    if (!enabled) return const UpToDate();
    return _running ??= _check().whenComplete(() => _running = null);
  }

  Future<UpdateCheckResult> _check() async {
    await _load();
    final UpdateCheckResult result;
    try {
      final found = updateFromRelease(await _fetch(), current);
      result = found == null ? const UpToDate() : UpdateAvailable(found);
    } on HttpException catch (e) {
      return UpdateUnavailable(e.message);
    } on TimeoutException {
      return const UpdateUnavailable('timeout');
    } on SocketException {
      return const UpdateUnavailable('offline');
    } catch (_) {
      return const UpdateUnavailable('unreadable');
    }
    // Only a check that got an answer counts toward the daily one.
    final found = result is UpdateAvailable ? result.update : null;
    try {
      final prefs = await _storage();
      await prefs.setInt(_checkedKey, _now().millisecondsSinceEpoch);
      if (found == null) {
        await prefs.remove(_latestKey);
      } else {
        await prefs.setString(_latestKey, jsonEncode(found.toJson()));
      }
    } catch (_) {
      // Kept in memory for this run.
    }
    if (found != _update) {
      _update = found;
      notifyListeners();
    }
    return result;
  }

  /// 「稍后」: the strip hides until the next daily check.
  Future<void> later() async {
    _laterUntil = _now().add(interval);
    notifyListeners();
    try {
      await (await _storage()).setInt(
        _laterKey,
        _laterUntil!.millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  /// 「跳过此版本」: the strip stays hidden for this version; a newer one
  /// shows again. Settings still offers it.
  Future<void> skip() async {
    final version = _update?.version;
    if (version == null) return;
    _skipped = version;
    notifyListeners();
    try {
      await (await _storage()).setString(_skippedKey, version);
    } catch (_) {}
  }
}
