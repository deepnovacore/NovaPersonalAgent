import 'dart:async';
import '../persona/persona.dart' show named;

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../connectors/account_connector.dart';
import '../connectors/github/github_connector.dart';
import 'components.dart';
import 'connector_row.dart';
import 'theme.dart';

/// The icon of an account connector's row.
Widget accountIcon(String id, {double size = 30}) => switch (id) {
  'github' => AppIconTile.asset('assets/connectors/github.png', size: size),
  'notion' => AppIconTile.asset('assets/connectors/notion.png', size: size),
  _ => AppIconTile.mcp(size: size),
};

String accountTitle(String id) => switch (id) {
  'github' => 'GitHub',
  'notion' => 'Notion',
  _ => id,
};

/// One row on the Connectors page: Connect, connecting, the account in
/// grey, or an amber 「重新登录」.
ConnectorEnd accountEnd(
  AccountConnector connector,
  String language,
  VoidCallback onConnect,
) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return switch (connector.state) {
    AccountState.off => ConnectorConnect(onConnect),
    AccountState.connecting => ConnectorState(t('连接中', 'Connecting')),
    AccountState.on => ConnectorState(
      connector.account ?? t('已连接', 'Connected'),
    ),
    AccountState.broken => ConnectorFix(t('重新登录', 'Sign in again'), onConnect),
  };
}

/// GitHub's device flow as a sheet: the code (already copied), a button to
/// github.com, and a wait that closes the sheet by itself once confirmed.
Future<bool> showGitHubConnect(
  BuildContext context,
  GitHubConnector github, {
  required String language,
  Future<bool> Function(Uri)? openLink,
}) async {
  final code = await github.begin();
  await Clipboard.setData(ClipboardData(text: code.userCode));
  if (!context.mounted) {
    github.cancel();
    return false;
  }
  final done = github.finish(code);
  Object? failure;
  final navigator = Navigator.of(context);
  var open = true;
  // Registered once, outside the builder: a rebuild must not pop twice.
  unawaited(
    done
        .then<bool>(
          (ok) => ok,
          onError: (Object error) {
            failure = error;
            return false;
          },
        )
        .then((ok) {
          if (open) navigator.pop(ok);
        }),
  );
  final result = await showCupertinoModalPopup<bool>(
    context: context,
    builder: (sheet) => _GitHubCodeSheet(
      code: code,
      language: language,
      openLink:
          openLink ??
          (uri) => launchUrl(uri, mode: LaunchMode.inAppBrowserView),
    ),
  );
  open = false;
  if (result != true) github.cancel();
  // A lost network while waiting is told to the user, not left spinning.
  if (failure != null) throw failure!;
  return result == true;
}

class _GitHubCodeSheet extends StatelessWidget {
  const _GitHubCodeSheet({
    required this.code,
    required this.language,
    required this.openLink,
  });
  final GitHubDeviceCode code;
  final String language;
  final Future<bool> Function(Uri) openLink;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final secondary = Nova.secondary;
    // A popup has no text style of its own; without one every line shows
    // Flutter's yellow "missing style" underline.
    return DefaultTextStyle(
      style: CupertinoTheme.of(context).textTheme.textStyle,
      child: Container(
        decoration: BoxDecoration(
          color: Nova.sheetCell,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
        ),
        padding: EdgeInsets.fromLTRB(
          24,
          28,
          24,
          24 + MediaQuery.of(context).padding.bottom,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              accountIcon('github', size: 48),
              const SizedBox(height: 16),
              Text(
                t('在 GitHub 输入这串码', 'Enter this code on GitHub'),
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: Nova.text,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                code.userCode,
                key: const ValueKey('github.user_code'),
                style: TextStyle(
                  fontFamily: 'Menlo',
                  fontSize: 36,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 4,
                  color: Nova.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                t('已复制', 'Copied'),
                style: TextStyle(fontSize: 15, color: secondary),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: CupertinoButton.filled(
                  key: const ValueKey('github.open'),
                  onPressed: () => unawaited(openLink(code.verificationUri)),
                  child: Text(t('打开 GitHub', 'Open GitHub')),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                t(
                  named(
                    'GitHub 会授权读写你的仓库（含私有仓库）；Nova 只用来搜索、读文件、建 issue 和评论，每次写入都会先问你。',
                  ),
                  named(
                    'GitHub grants read and write access to your repositories, private ones included. Nova only uses it to search, read files, open issues and comment, and asks before every write.',
                  ),
                ),
                key: const ValueKey('github.scope_note'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: secondary),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CupertinoActivityIndicator(radius: 8),
                  const SizedBox(width: 8),
                  Text(
                    t('等你在 GitHub 确认', 'Waiting for you on GitHub'),
                    style: TextStyle(fontSize: 15, color: secondary),
                  ),
                ],
              ),
              CupertinoButton(
                key: const ValueKey('github.cancel'),
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(t('取消', 'Cancel')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
