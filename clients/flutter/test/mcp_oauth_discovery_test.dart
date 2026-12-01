import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/oauth.dart';
import 'package:nova_mobile/voice/tts_failure_copy.dart';

McpOAuth _oauth(
  Map<String, Object?> meta, {
  bool native = false,
  Object? servers,
}) {
  final endpoint = Uri.parse('https://mcp.notion.com/mcp');
  return McpOAuth(
    endpoint: endpoint,
    clientName: 'test',
    checkNativeAllowlist: native,
    http: (method, uri, {headers = const {}, json, form}) async {
      if (uri.path.startsWith('/.well-known/oauth-protected-resource')) {
        return (
          status: 200,
          body: {
            'resource': 'https://mcp.notion.com',
            'authorization_servers': servers ?? ['https://mcp.notion.com'],
          },
          headers: null,
        );
      }
      return (status: 200, body: meta, headers: null);
    },
  );
}

Map<String, Object?> _meta({
  String authorize = 'https://mcp.notion.com/authorize',
  String token = 'https://mcp.notion.com/token',
  String register = 'https://mcp.notion.com/register',
}) => {
  'authorization_endpoint': authorize,
  'token_endpoint': token,
  'registration_endpoint': register,
  'code_challenge_methods_supported': ['S256'],
};

void main() {
  test('Notion discovery on its own host is accepted', () async {
    final server = await _oauth(_meta(), native: true).discover();
    expect(server.authorize.path, '/authorize');
  });

  test('endpoints off the server host, or not https, are refused', () async {
    for (final meta in [
      _meta(token: 'https://evil.example/token'),
      _meta(register: 'http://mcp.notion.com/register'),
      _meta(authorize: 'https://evil.example/authorize'),
    ]) {
      await expectLater(
        _oauth(meta).discover(),
        throwsA(
          isA<ConnectorFailure>().having(
            (e) => e.code,
            'code',
            'oauth_metadata_untrusted',
          ),
        ),
      );
    }
    await expectLater(
      _oauth(_meta(), servers: ['https://evil.example']).discover(),
      throwsA(isA<ConnectorFailure>()),
    );
  });

  test('an authorize URL iOS would not open fails early', () async {
    await expectLater(
      _oauth(
        _meta(authorize: 'https://api.notion.com/v1/oauth/authorize'),
        native: true,
      ).discover(),
      throwsA(
        isA<ConnectorFailure>().having(
          (e) => e.code,
          'code',
          'oauth_authorize_unsupported',
        ),
      ),
    );
  });

  test('tts_timeout has its own copy', () {
    expect(ttsFailureText('tts_timeout', (zh, en) => en), isNotNull);
  });
}
