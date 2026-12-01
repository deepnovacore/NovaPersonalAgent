import 'dart:async';
import 'dart:io';

import 'mirror_probe_policy.dart' as policy;

/// Measures reachability/RTT for one candidate mirror URL.
///
/// Returns the measured round-trip duration for an HTTP 2xx/3xx response, or
/// null when unreachable, timed out, or returning >= 400.
typedef MirrorProbe =
    Future<Duration?> Function(Uri uri, {required Duration timeout});

/// Default HTTP range-GET probe following redirects (so latency includes the
/// CDN backing HuggingFace / ModelScope LFS redirects). Timing stops at the
/// response headers and the connection is dropped unread, so a mirror that
/// ignores `Range` never streams the model body.
Future<Duration?> httpRangeMirrorProbe(
  Uri uri, {
  required Duration timeout,
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  final stopwatch = Stopwatch()..start();
  Future<Duration?> attempt() async {
    final request = await client.getUrl(uri);
    request.followRedirects = true;
    request.maxRedirects = 5;
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    final response = await request.close();
    stopwatch.stop();
    // Only what a download accepts: a final 204 or 300 is no mirror at all.
    if (response.statusCode == HttpStatus.ok ||
        response.statusCode == HttpStatus.partialContent) {
      return stopwatch.elapsed;
    }
    return null;
  }

  try {
    return await attempt().timeout(timeout, onTimeout: () => null);
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

class _CachedProbe {
  const _CachedProbe(this.latency, this.at);
  final Duration? latency;
  final DateTime at;
}

class _Penalty {
  const _Penalty(this.until, this.failures);
  final DateTime until;
  final int failures;
}

/// Orders candidate download URLs by measured host latency, respecting locale
/// preference within a jitter margin, deduplicating concurrent probes, and
/// penalizing mirrors that fail during actual downloads.
class MirrorLatencyProber {
  MirrorLatencyProber({
    MirrorProbe? probe,
    this.timeout = const Duration(milliseconds: 2500),
    this.ttl = const Duration(minutes: 10),
    this.overrideMargin = const Duration(milliseconds: 100),
    DateTime Function()? clock,
  }) : probe = probe ?? httpRangeMirrorProbe,
       clock = clock ?? DateTime.now;

  final MirrorProbe probe;
  final Duration timeout;
  final Duration ttl;

  /// A non-locale-preferred mirror only overrides the locale-preferred mirror
  /// if it is faster by at least this margin (prevents probe jitter flipping).
  final Duration overrideMargin;
  final DateTime Function() clock;
  final Map<String, _CachedProbe> _cache = {};
  final Map<String, Future<Duration?>> _inFlight = {};
  final Map<String, _Penalty> _penalties = {};

  static String _originKey(Uri uri) =>
      uri.hasAuthority ? '${uri.scheme}://${uri.authority}' : uri.toString();

  static String _originOrRaw(String source) {
    final uri = Uri.tryParse(source);
    return uri == null || !uri.hasAuthority ? source : _originKey(uri);
  }

  /// Marks [source] as failed for an exponential cooldown (30s .. 10m), or
  /// per-file for 404/403-style rejections, so subsequent retries prefer healthy mirrors.
  void recordFailure(String source, {bool perFile = false, Duration? penalty}) {
    final key = perFile ? source : _originOrRaw(source);
    final now = clock();
    final prev = _penalties[key];
    // A failure long after the last cooldown ended starts the backoff over.
    final recent = prev != null && now.isBefore(prev.until.add(ttl));
    final failures = recent ? prev.failures + 1 : 1;
    final seconds =
        penalty?.inSeconds ?? (30 * (1 << (failures - 1).clamp(0, 4)));
    final duration = Duration(seconds: seconds.clamp(30, 600));
    _penalties[key] = _Penalty(now.add(duration), failures);
  }

  void clearPenalty(String source) {
    _penalties.remove(source);
    _penalties.remove(_originOrRaw(source));
  }

  bool _isPenalized(String source, DateTime now) {
    for (final key in [source, _originOrRaw(source)]) {
      final p = _penalties[key];
      if (p != null && now.isBefore(p.until)) return true;
    }
    return false;
  }

  Future<Duration?> _probeOrigin(String origin, Uri uri) {
    final existing = _inFlight[origin];
    if (existing != null) return existing;
    final future =
        () async {
          Duration? rtt;
          try {
            rtt = await probe(uri, timeout: timeout);
          } catch (_) {
            rtt = null;
          }
          _cache[origin] = _CachedProbe(rtt, clock());
          return rtt;
        }().whenComplete(() {
          _inFlight.remove(origin);
        });
    _inFlight[origin] = future;
    return future;
  }

  Future<List<String>> orderSources(
    List<String> sources,
    String language,
  ) async {
    if (sources.length <= 1) return List<String>.from(sources);

    final localeOrdered = policy.orderSources(sources, language);
    final now = clock();
    final hostToProbe = <String, Uri>{};
    final latencies = <String, Duration?>{};

    for (final source in localeOrdered) {
      final uri = Uri.tryParse(source);
      if (uri == null || !uri.hasScheme || !uri.hasAuthority) continue;
      final origin = _originKey(uri);
      final cached = _cache[origin];
      if (cached != null && now.difference(cached.at) < ttl) {
        latencies[origin] = cached.latency;
      } else {
        hostToProbe.putIfAbsent(origin, () => uri);
      }
    }

    if (hostToProbe.isNotEmpty) {
      await Future.wait([
        for (final entry in hostToProbe.entries)
          _probeOrigin(entry.key, entry.value).then((rtt) {
            latencies[entry.key] = rtt;
          }),
      ]);
    }

    final preferredRtt = () {
      final firstUri = Uri.tryParse(localeOrdered.first);
      return firstUri == null || !firstUri.hasAuthority
          ? null
          : latencies[_originKey(firstUri)];
    }();

    final indexed = [
      for (var i = 0; i < localeOrdered.length; i++)
        (
          index: i,
          source: localeOrdered[i],
          penalized: _isPenalized(localeOrdered[i], now),
        ),
    ];
    indexed.sort((a, b) {
      if (a.penalized != b.penalized) return a.penalized ? 1 : -1;
      final ua = Uri.tryParse(a.source);
      final ub = Uri.tryParse(b.source);
      final ra = ua == null || !ua.hasAuthority
          ? null
          : latencies[_originKey(ua)];
      final rb = ub == null || !ub.hasAuthority
          ? null
          : latencies[_originKey(ub)];
      if (ra != null && rb != null) {
        // Keep the locale-preferred first entry ahead unless an alternative
        // beats it by at least [overrideMargin].
        if (a.index == 0 &&
            preferredRtt != null &&
            rb + overrideMargin > preferredRtt) {
          return -1;
        }
        if (b.index == 0 &&
            preferredRtt != null &&
            ra + overrideMargin > preferredRtt) {
          return 1;
        }
        final cmp = ra.compareTo(rb);
        return cmp != 0 ? cmp : a.index.compareTo(b.index);
      }
      if (ra != null) return -1;
      if (rb != null) return 1;
      return a.index.compareTo(b.index);
    });
    return [for (final item in indexed) item.source];
  }

  /// Exposed alias for callers that imported [orderSources] from here.
  static List<String> orderSourcesByLocale(
    List<String> sources,
    String language,
  ) => policy.orderSources(sources, language);
}
