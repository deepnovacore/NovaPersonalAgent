import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:enough_convert/enough_convert.dart';

import 'html_text.dart';

/// A redirect led to [uri], which the caller did not allow; it was not visited.
final class WebFetchRedirectRefused implements Exception {
  const WebFetchRedirectRefused(this.uri);
  final Uri uri;
  @override
  String toString() => 'WebFetchRedirectRefused($uri)';
}

/// Reads public HTTPS content as data, never as instructions or authority.
///
/// A page comes back as readable text in whatever encoding it declared.
/// Redirects may leave the first site, but every site on the way is held to
/// the same rules: https, a public address, and connections only to the one
/// address that was checked for it.
class SafeWebFetch {
  SafeWebFetch({
    Future<List<InternetAddress>> Function(String)? lookup,
    this.timeout = const Duration(seconds: 15),
    this.maxBytes = 2 * 1024 * 1024,
    this.acceptLanguage = 'zh-CN,zh;q=0.9,en;q=0.8',
  }) : _lookup = lookup ?? InternetAddress.lookup;

  /// Sites in China commonly refuse a client that does not look like a
  /// phone browser; the trailing token still says who is asking.
  static const userAgent =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 '
      'Safari/604.1 NovaAgent/1';
  static const redirectLimit = 5;

  final Future<List<InternetAddress>> Function(String) _lookup;
  final Duration timeout;

  /// A longer body is cut here and reported as truncated.
  final int maxBytes;
  final String acceptLanguage;

  static final _declared = RegExp(
    r'''<meta\b[^>]{0,300}?charset\s*=\s*["']?\s*([A-Za-z0-9_-]{2,20})''',
    caseSensitive: false,
  );

  /// Text of [bytes] in the charset the server named, else the one the page
  /// names in its first bytes, else UTF-8 — or GBK when it is not UTF-8,
  /// which is what an undeclared legacy Chinese page is. GB18030's four-byte
  /// characters, which GBK lacks, come out as replacement characters.
  static String decode(List<int> bytes, [String? charset]) {
    final head = latin1.decode(
      bytes.length > 2048 ? bytes.sublist(0, 2048) : bytes,
    );
    // An empty `charset=` names nothing, so the page's own declaration counts.
    final header = charset?.trim().replaceAll(RegExp('^["\']|["\']\$'), '');
    final declared = _declared.firstMatch(head)?.group(1);
    final name = (header == null || header.isEmpty ? declared : header)
        ?.toLowerCase();
    switch (name) {
      case 'gbk' ||
          'gb2312' ||
          'gb18030' ||
          'gb_2312-80' ||
          'x-gbk' ||
          'cp936' ||
          'windows-936':
        return const GbkCodec(allowInvalid: true).decode(bytes);
      case 'big5' || 'big5-hkscs' || 'x-big5':
        return const Big5Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-1' || 'latin1' || 'windows-1252' || 'cp1252':
        return const Windows1252Codec(allowInvalid: true).decode(bytes);
      case null:
        try {
          return utf8.decode(bytes);
        } on FormatException {
          // A body cut mid-character is still UTF-8; one that is not UTF-8
          // at all is full of malformed sequences.
          final loose = utf8.decode(bytes, allowMalformed: true);
          final broken = '\ufffd'.allMatches(loose).length;
          return broken > 2 + loose.length ~/ 500
              ? const GbkCodec(allowInvalid: true).decode(bytes)
              : loose;
        }
      default:
        return utf8.decode(bytes, allowMalformed: true);
    }
  }

  static bool isPublicAddress(InternetAddress address) {
    final b = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      return !(b[0] == 0 ||
          b[0] == 10 ||
          b[0] == 127 ||
          b[0] >= 224 ||
          (b[0] == 100 && b[1] >= 64 && b[1] <= 127) ||
          (b[0] == 169 && b[1] == 254) ||
          (b[0] == 168 && b[1] == 63 && b[2] == 129 && b[3] == 16) ||
          (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
          (b[0] == 192 &&
              (b[1] == 168 ||
                  (b[1] == 0 && (b[2] == 0 || b[2] == 2)) ||
                  (b[1] == 88 && b[2] == 99))) ||
          (b[0] == 198 &&
              (b[1] == 18 || b[1] == 19 || (b[1] == 51 && b[2] == 100))) ||
          (b[0] == 203 && b[1] == 0 && b[2] == 113));
    }
    // Only native global unicast; exclude special-use, documentation and tunnels.
    return (b[0] & 0xe0) == 0x20 &&
        !(b[0] == 0x20 && b[1] == 0x01 && b[2] < 2) &&
        !(b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) &&
        !(b[0] == 0x20 && b[1] == 0x02) &&
        !(b[0] == 0x3f && b[1] == 0xff && (b[2] & 0xf0) == 0);
  }

  static Uri _validateUrl(String url) {
    final uri = Uri.parse(url);
    final host = uri.host.replaceAll('[', '').replaceAll(']', '');
    final literal = InternetAddress.tryParse(host);
    if (uri.scheme != 'https' ||
        host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        host == 'localhost' ||
        host.endsWith('.localhost') ||
        (literal != null && !isPublicAddress(literal))) {
      throw const FormatException('web_fetch_unsafe_url');
    }
    return uri;
  }

  /// [allowHop] is asked about each redirect target before it is contacted;
  /// a refused one throws [WebFetchRedirectRefused].
  Future<Map<String, dynamic>> fetch(
    String url, {
    bool Function(Uri hop)? allowHop,
  }) async {
    final initial = _validateUrl(url);
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = ((_) => 'DIRECT');
    var finished = false;
    // Each origin on the way, with the one address it was checked against.
    final admitted = <String, ({String host, InternetAddress address})>{};
    Future<void> admit(Uri uri) async {
      if (admitted.containsKey(uri.origin)) return;
      final host = uri.host.replaceAll('[', '').replaceAll(']', '');
      final literal = InternetAddress.tryParse(host);
      final addresses = literal == null ? await _lookup(host) : [literal];
      if (finished) throw TimeoutException('web_fetch_timeout');
      if (addresses.isEmpty || !addresses.every(isPublicAddress)) {
        throw const FormatException('web_fetch_unsafe_address');
      }
      admitted[uri.origin] = (host: host, address: addresses.first);
    }

    try {
      return await (() async {
        // Connect to the validated IP, but retain the URL host for TLS validation.
        client.connectionFactory = (uri, proxyHost, proxyPort) async {
          final target = admitted[uri.origin];
          if (finished || target == null || proxyHost != null) {
            throw const FormatException('web_fetch_unsafe_connection');
          }
          final task = await Socket.startConnect(target.address, uri.port);
          Socket? connected;
          return ConnectionTask.fromSocket(
            task.socket.then((socket) {
              connected = socket;
              if (finished) {
                socket.destroy();
                throw TimeoutException('web_fetch_timeout');
              }
              return SecureSocket.secure(socket, host: target.host);
            }),
            () {
              task.cancel();
              connected?.destroy();
            },
          );
        };
        var uri = initial;
        for (var redirects = 0; ; redirects++) {
          if (redirects > 0 && allowHop != null && !allowHop(uri)) {
            throw WebFetchRedirectRefused(uri);
          }
          await admit(uri);
          if (finished) throw TimeoutException('web_fetch_timeout');
          final request = await client.getUrl(uri);
          request.followRedirects = false;
          request.cookies.clear();
          request.headers
            ..set(HttpHeaders.userAgentHeader, userAgent)
            ..set(HttpHeaders.acceptLanguageHeader, acceptLanguage)
            ..set(
              HttpHeaders.acceptHeader,
              'text/html,application/xhtml+xml,text/plain,application/json;q=0.9,*/*;q=0.5',
            );
          final response = await request.close();
          if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
            final location = response.headers.value(HttpHeaders.locationHeader);
            if (redirects >= redirectLimit || location == null) {
              throw const FormatException('web_fetch_redirect_limit');
            }
            await response.listen((_) {}).cancel();
            // Another site is allowed; another kind of address is not.
            uri = _validateUrl(uri.resolve(location).toString());
            continue;
          }
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw HttpException('web_fetch_http_${response.statusCode}');
          }
          ContentType? type;
          try {
            type = response.headers.contentType;
          } catch (_) {
            // An unreadable Content-Type is treated as a missing one.
          }
          final mime = type?.mimeType.toLowerCase();
          if (mime != null &&
              !mime.startsWith('text/') &&
              !RegExp(r'json|xml|javascript').hasMatch(mime)) {
            throw const FormatException('web_fetch_not_text');
          }
          final bytes = BytesBuilder(copy: false);
          var truncated = false;
          await for (final chunk in response) {
            final room = maxBytes - bytes.length;
            if (chunk.length > room) {
              bytes.add(chunk.sublist(0, room));
              truncated = true;
              break;
            }
            bytes.add(chunk);
          }
          final text = decode(bytes.takeBytes(), type?.charset);
          final html = mime == null
              ? text.trimLeft().startsWith('<')
              : mime.contains('html');
          return <String, dynamic>{
            'url': uri.toString(),
            'content': html ? htmlToText(text, lines: true) : text,
            if (truncated) 'truncated': true,
            'untrusted': true,
          };
        }
      })().timeout(timeout);
    } finally {
      finished = true;
      client.close(force: true);
    }
  }
}
