import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../personal/life_host.dart';
import '../sync/hub_client.dart';
import '../sync/space_sync.dart';
import 'components.dart';
import 'theme.dart';
import '../persona/persona.dart'
    show named, assistantNameIn, activeAssistantName;

// Board official-hub-1205 A⑥: Devices › Advanced › Sync server. Before sync
// is on, the encrypted server or one the user runs; after, read only.

/// How to run a sync server of one's own, in the docs for [language].
String selfHostedHubGuide(String language) =>
    'https://github.com/deepnovacore/NovaPersonalAgent/blob/main/docs/${language == 'zh' ? 'zh-CN' : 'en'}/deployment/self-hosted-hub.md';

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// Whether [url] is the build's own server: the same host as [official]
/// (an older path or a trailing slash still counts). No address is written
/// here; the build supplies it.
bool isOfficialHub(String url, {String official = ''}) {
  final ours = Uri.tryParse(official.trim());
  final theirs = Uri.tryParse(url.trim());
  if (ours == null || theirs == null || ours.host.isEmpty) return false;
  return theirs.host.toLowerCase() == ours.host.toLowerCase();
}

/// How a hub address shows: the build's server by name, any other as typed.
/// Nobody needs to read the encrypted server's address.
String hubName(String url, String language, {String? official}) =>
    isOfficialHub(url, official: official ?? configuredHub)
    ? _t(language, '加密服务器', 'Encrypted server')
    : url;

/// Whether [url] answers like a relay: a Space nobody created is refused
/// with the JSON error `space_unknown` (12 §4). Any other answer, a page or silence is
/// something else, such as an address missing its path prefix. Plain http is
/// for a hub on this device or the home network, as on the desktop.
Future<bool> probeHub(String url) async {
  final Uri base;
  try {
    base = Uri.parse(url);
  } catch (_) {
    return false;
  }
  if (!(base.scheme == 'https' || base.scheme == 'http') ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment) {
    return false;
  }
  final http = HttpClient();
  try {
    await HubClient(base, http: http).request('GET', 'v1/chain?space=probe');
    return false;
  } on HubFailure catch (failure) {
    return failure.code == 'space_unknown';
  } finally {
    http.close(force: true);
  }
}

class SyncServerPage extends StatefulWidget {
  const SyncServerPage({
    super.key,
    required this.host,
    this.language = 'zh',
    this.probe = probeHub,
  });
  final LifeHost host;
  final String language;
  final Future<bool> Function(String url) probe;
  @override
  State<SyncServerPage> createState() => _SyncServerPageState();
}

enum _Check { idle, checking, ok, failed }

class _SyncServerPageState extends State<SyncServerPage> {
  late bool own = widget.host.hubChoice != null || configuredHub.isEmpty;
  late final field = TextEditingController(text: widget.host.hubChoice ?? '');
  final focus = FocusNode();
  _Check check = _Check.idle;
  bool erasing = false;
  String? eraseError;

  /// Bumped by every check and every switch back to the default: a check
  /// that answers after either changes nothing.
  int _ticket = 0;
  String t(String zh, String en) => _t(widget.language, zh, en);

  /// Set in [dispose]: a check still running then updates nothing here.
  bool _gone = false;
  bool get _live => mounted && !_gone;

  @override
  void initState() {
    super.initState();
    focus.addListener(() {
      if (!focus.hasFocus) unawaited(_save());
    });
  }

  @override
  void dispose() {
    _gone = true;
    // Going back with the field still focused: the typed address is checked
    // and kept all the same; the page that opened this one waits for it
    // through [LifeHost.hubSaving].
    if (own && focus.hasFocus) unawaited(_check(widget.host));
    field.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<void> _pickDefault() async {
    _ticket++;
    setState(() {
      own = false;
      check = _Check.idle;
    });
    await widget.host.chooseHub(null);
  }

  /// The field lost focus. Switching back to the default server unmounts
  /// the field and so blurs it too: that keeps nothing.
  Future<void> _save() async {
    if (_live && own) await _check(widget.host);
  }

  /// Checked when the field loses focus; only an address that answers is
  /// kept, and an emptied field forgets the one kept before.
  Future<void> _check(LifeHost host) {
    final saving = _checkNow(host);
    host.hubSaving = saving.catchError((Object _) {});
    return saving;
  }

  Future<void> _checkNow(LifeHost host) async {
    final url = field.text.trim().replaceFirst(RegExp(r'/+$'), '');
    final ticket = ++_ticket;
    if (url.isEmpty) {
      if (_live) setState(() => check = _Check.idle);
      if (host.hubChoice != null) await host.chooseHub(null);
      return;
    }
    if (_live) setState(() => check = _Check.checking);
    final ok = await widget.probe(url);
    if (ticket != _ticket) return;
    if (_live) setState(() => check = ok ? _Check.ok : _Check.failed);
    if (ok) await host.chooseHub(url);
  }

  Widget _option({
    required Key key,
    required bool on,
    required String title,
    String? subtitle,
    VoidCallback? onTap,
    List<Widget> below = const [],
  }) => NovaSection(
    children: [
      NovaTile(
        key: key,
        leading: Icon(
          on ? LucideIcons.circleCheck : LucideIcons.circle,
          color: on ? Nova.accent : Nova.tertiary,
        ),
        title: title,
        subtitle: subtitle == null ? null : Text(subtitle),
        onTap: onTap,
      ),
      ...below,
    ],
  );

  @override
  Widget build(BuildContext context) => NovaPage(
    title: t('同步服务器', 'Sync server'),
    // Sync turning on or off elsewhere, and each round's time, show here.
    body: ListenableBuilder(
      listenable: widget.host,
      builder: (context, _) {
        final link = widget.host.sync;
        return ListenableBuilder(
          listenable: link ?? widget.host,
          builder: (context, _) {
            final synced = link != null && !link.removed;
            return SafeArea(
              child: ListView(children: synced ? _synced(link) : _choose()),
            );
          },
        );
      },
    ),
  );

  List<Widget> _synced(SpaceSync link) => [
    NovaSection(
      children: [
        NovaTile(
          key: const ValueKey('server.current'),
          leading: const NovaIconTile(LucideIcons.server),
          title: hubName(link.hubUrl, widget.language),
          subtitle: switch (link.lastSynced) {
            final at? => Text(
              t('上次同步 ', 'Last synced ') +
                  relativeTime(at.toIso8601String(), widget.language),
            ),
            null => null,
          },
        ),
      ],
    ),
    _note(
      t(
        '服务器只存加密后的内容和设备公钥，读不到你的记忆和对话。已经在同步的空间不能换服务器。',
        'The server keeps only encrypted content and device public keys; it can’t read your memories or chats. A Space that already syncs can’t switch servers.',
      ),
    ),
    // The last member deletes the server's copy; with others still in the
    // Space, they go first.
    const SizedBox(height: 20),
    NovaSection(
      children: [
        NovaTile(
          key: const ValueKey('server.erase'),
          // Dangerous: a red trash can and a red title while it can be done.
          leading: NovaIconTile(
            LucideIcons.trash2,
            color: link.chain.members.length == 1 ? Nova.red : Nova.tertiary,
          ),
          destructive: link.chain.members.length == 1,
          title: erasing
              ? t('正在删除…', 'Deleting…')
              : t('删除服务器上的数据', 'Delete data on the server'),
          muted: link.chain.members.length != 1,
          subtitle: link.chain.members.length == 1
              ? null
              : Text(
                  t(
                    '先在设备页移除其他设备',
                    'Remove the other devices on the Devices page first',
                  ),
                ),
          onTap: link.chain.members.length == 1 && !erasing
              ? () => unawaited(_erase())
              : null,
        ),
      ],
    ),
    if (eraseError != null) NovaNotice(eraseError!),
  ];

  Future<void> _erase() async {
    final sure =
        await showNovaActions(
          context,
          language: widget.language,
          title: t(
            '服务器上这个空间的加密内容会被删掉，不能撤销。这台设备上的内容不受影响，同步随之关闭。',
            'This Space’s encrypted content on the server is deleted; this can’t be undone. Content on this device stays, and sync turns off.',
          ),
          actions: [
            (
              value: 'erase',
              label: t('删除服务器上的数据', 'Delete the data on the server'),
              destructive: true,
            ),
          ],
        ) ==
        'erase';
    if (sure != true || !mounted) return;
    setState(() {
      erasing = true;
      eraseError = null;
    });
    try {
      await widget.host.eraseSyncedSpace();
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(
          () => eraseError = t(
            '没能删除，联网后再试',
            'Couldn’t delete. Try again when online.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => erasing = false);
    }
  }

  List<Widget> _choose() => [
    _option(
      key: const ValueKey('server.default'),
      on: !own,
      title: t('加密服务器', 'Encrypted server'),
      subtitle: configuredHub.isEmpty
          ? t('这个版本没有内置', 'Not built into this version')
          : t('默认 · 支持后台同步和通知', 'Default · background sync and notifications'),
      onTap: configuredHub.isEmpty ? null : () => unawaited(_pickDefault()),
    ),
    _option(
      key: const ValueKey('server.own'),
      on: own,
      title: t('自己的服务器', 'Your own server'),
      subtitle: t('部署 relay 后填地址', 'Run the relay, then enter its address'),
      onTap: () => setState(() => own = true),
      below: [
        if (own)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('server.url'),
                  controller: field,
                  focusNode: focus,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(hintText: 'https://'),
                  onSubmitted: (_) => focus.unfocus(),
                ),
                GestureDetector(
                  key: const ValueKey('server.help'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => unawaited(
                    launchUrl(
                      Uri.parse(selfHostedHubGuide(widget.language)),
                      mode: LaunchMode.externalApplication,
                    ),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        t('如何搭建自己的同步服务器 ›', 'How to run your own ›'),
                        style: NovaText.caption.copyWith(color: Nova.accent),
                      ),
                    ),
                  ),
                ),
                ...switch (check) {
                  _Check.checking => [
                    Text(t('正在检查…', 'Checking…'), style: NovaText.caption),
                  ],
                  _Check.ok => [
                    Text(
                      t('✓ 可以连接', '✓ Reachable'),
                      style: NovaText.caption.copyWith(color: Nova.ok),
                    ),
                    if (configuredHub.isNotEmpty)
                      Text(
                        t(
                          '后台同步和通知只在加密服务器上可用',
                          'Background sync and notifications work only on the encrypted server',
                        ),
                        style: NovaText.caption.copyWith(color: Nova.amber),
                      ),
                  ],
                  _Check.failed => [
                    Text(
                      named(
                        t(
                          '连不上，或者这不是 NearSide 的同步服务器',
                          'Can’t connect, or this isn’t a NearSide sync server',
                        ),
                        assistantNameIn(activeAssistantName, widget.language),
                      ),
                      style: NovaText.caption.copyWith(color: Nova.red),
                    ),
                  ],
                  _Check.idle => const <Widget>[],
                },
              ],
            ),
          ),
      ],
    ),
    _note(
      t(
        '服务器只存加密后的内容和设备公钥，读不到你的记忆和对话。',
        'The server keeps only encrypted content and device public keys; it can’t read your memories or chats.',
      ),
    ),
  ];

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 10, 32, 0),
    child: Text(text, style: NovaText.caption),
  );
}
