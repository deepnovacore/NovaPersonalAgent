import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/mcp/mcp_hub.dart';
import 'package:nova_mobile/ui/provider_credentials_sheet.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('the key field for a known provider says where to get a key', (
    tester,
  ) async {
    Future<void> open(String endpoint) async {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(endpoint),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showProviderCredentials(
                  context,
                  ProviderCredentials(),
                  endpoint: endpoint,
                  language: 'zh',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    await open(McpHub.bailianEndpoint);
    expect(find.byKey(const ValueKey('credential.keyLink')), findsOneWidget);
    expect(find.text('还没有密钥？去获取'), findsOneWidget);
    await open('https://models.example.com/v1');
    expect(find.byKey(const ValueKey('credential.keyLink')), findsNothing);
  });
}
