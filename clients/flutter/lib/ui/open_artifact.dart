import 'package:flutter/material.dart';
import '../agent_core/agent_workspace.dart';

/// Opens an artifact from chat or the gallery, with one shared failure notice.
Future<void> openArtifact(
  BuildContext context,
  AgentWorkspace? workspace,
  String pathOrId,
  String language,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await workspace!.openFile(pathOrId);
  } catch (_) {
    if (!messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          language == 'zh'
              ? '暂时无法打开作品，请重试'
              : 'Could not open this artifact. Try again.',
        ),
      ),
    );
  }
}
