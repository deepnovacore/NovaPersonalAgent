import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/local_news.dart';

void main() {
  test('a feed may move within its own site, never off it', () {
    bool same(String a, String b) => sameNewsSite(Uri.parse(a), Uri.parse(b));
    expect(same('http://example.com/rss', 'https://example.com/feed'), isTrue);
    expect(
      same('https://example.com/rss', 'https://www.example.com/rss'),
      isTrue,
    );
    expect(
      same('https://www.example.com/rss', 'https://example.com/rss'),
      isTrue,
    );
    expect(same('https://example.com/rss', 'http://example.com/rss'), isFalse);
    expect(
      same('https://example.com/rss', 'https://evil.example/rss'),
      isFalse,
    );
    expect(
      same('https://example.com/rss', 'https://cdn.example.com/rss'),
      isFalse,
    );
  });

  test('a redirect keeps the port, and hosts compare in lower case', () {
    bool same(String a, String b) => sameNewsSite(Uri.parse(a), Uri.parse(b));
    // Another port on the same host is another service.
    expect(
      same('https://example.com/rss', 'https://example.com:8443/rss'),
      isFalse,
    );
    expect(
      same('https://example.com:8443/rss', 'https://example.com/rss'),
      isFalse,
    );
    expect(
      same('http://example.com/rss', 'http://example.com:8080/rss'),
      isFalse,
    );
    // Spelling the default port out changes nothing.
    expect(
      same('https://example.com/rss', 'https://example.com:443/rss'),
      isTrue,
    );
    expect(same('http://example.com:80/rss', 'http://example.com/rss'), isTrue);
    expect(
      same('http://example.com:8080/rss', 'https://example.com/rss'),
      isFalse,
    );
    expect(
      same('http://example.com/rss', 'https://example.com:8443/rss'),
      isFalse,
    );
    expect(
      same('https://WWW.Example.com/rss', 'https://example.COM/rss'),
      isTrue,
    );
  });

  test(
    'generated publicNewsSources exactly matches the shared runtime JSON',
    () {
      final shared = jsonDecode(
        File('../../runtime/src/news/sources.json').readAsStringSync(),
      );
      expect(
        publicNewsSources
            .map(
              (s) => {
                'id': s.id,
                'name': s.name,
                'url': s.url,
                'language': s.language,
              },
            )
            .toList(),
        shared,
      );
      expect(
        publicNewsSources.map((s) => s.id).toSet().length,
        publicNewsSources.length,
      );
    },
  );
}
