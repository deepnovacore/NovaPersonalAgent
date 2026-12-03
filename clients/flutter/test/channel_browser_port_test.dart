import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/browser/channel_browser_port.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('navigate sends the workspace root only while there is one', () async {
    final sent = <Map?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('nova/browser/v1'), (
          call,
        ) async {
          if (call.method == 'navigate') sent.add(call.arguments as Map?);
          return <Object?, Object?>{};
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('nova/browser/v1'),
            null,
          ),
    );
    String? root = '/ws/a';
    final port = ChannelBrowserPort(workspaceRoot: () => root);
    await port.navigate('nova-file:///workspace/index.html');
    root = null;
    await port.navigate('nova-file:///workspace/index.html');
    expect(sent[0]!['workspace_root'], '/ws/a');
    expect(sent[1]!.containsKey('workspace_root'), isFalse);
  });
}
