import '../sync/hub_client.dart';

/// The hub's `rate_limited` in words, with the wait its Retry-After asked for
/// (a minute when it gave none); null for any other failure.
String? hubWaitText(Object failure, String language) {
  if (failure is! HubFailure || failure.code != 'rate_limited') return null;
  final wait = failure.retryAfter ?? 60;
  final zh = language == 'zh';
  if (wait < 60) {
    final s = wait < 1 ? 1 : wait;
    return zh ? '操作太频繁，请 $s 秒后再试' : 'Too many tries. Try again in $s seconds.';
  }
  final m = (wait / 60).ceil();
  return zh ? '操作太频繁，请 $m 分钟后再试' : 'Too many tries. Try again in $m min.';
}
