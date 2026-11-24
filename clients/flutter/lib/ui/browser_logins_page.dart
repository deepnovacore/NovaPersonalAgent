import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/cupertino.dart';
import '../browser/browser_port.dart';
import 'components.dart';
import 'theme.dart';

/// Sites the agent browser holds sign-ins for, with per-site and full sign-out.
class BrowserLoginsPage extends StatefulWidget {
  const BrowserLoginsPage({
    super.key,
    required this.port,
    this.language = 'zh',
  });
  final BrowserPort port;
  final String language;

  @override
  State<BrowserLoginsPage> createState() => _BrowserLoginsPageState();
}

class _BrowserLoginsPageState extends State<BrowserLoginsPage> {
  List<String>? sites;
  bool failed = false;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<String> next;
    var error = false;
    try {
      next = await widget.port.sites();
    } catch (_) {
      (next, error) = (const [], true);
    }
    if (!mounted) return;
    setState(() {
      sites = next;
      failed = error;
    });
  }

  Future<void> _clear(String? host) async {
    try {
      await widget.port.clearSite(host);
    } catch (_) {
      if (mounted) setState(() => failed = true);
      return;
    }
    await _load();
  }

  Future<void> _clearAll() async {
    final choice = await showNovaActions(
      context,
      language: widget.language,
      title: t(
        '退出所有网站？Nova 下次需要你重新登录。',
        'Sign out of every site? Nova will need you to sign in again.',
      ),
      actions: [
        (value: 'clear', label: t('全部清除', 'Clear all'), destructive: true),
      ],
    );
    if (choice == 'clear') await _clear(null);
  }

  @override
  Widget build(BuildContext context) {
    final list = sites;
    final footnote = t(
      '登录信息只保存在这台设备上。',
      'Sign-ins are stored on this device only.',
    );
    return NovaPage(
      title: t('网站登录', 'Website sign-ins'),
      body: list == null
          ? const Center(child: CupertinoActivityIndicator())
          : ListView(
              padding: const EdgeInsets.only(top: 8, bottom: 32),
              children: [
                if (failed)
                  NovaNotice(
                    t(
                      '没能读取或清除登录信息，请重试。',
                      'Couldn’t update sign-ins. Try again.',
                    ),
                  ),
                if (list.isEmpty) ...[
                  EmptyNote(
                    t('还没有登录过网站。', 'No sites signed in yet.'),
                    icon: LucideIcons.globe,
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Text(
                      footnote,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Nova.secondary, fontSize: 13),
                    ),
                  ),
                ] else ...[
                  NovaSection(
                    header: t('已登录的网站', 'Signed-in sites'),
                    footer: footnote,
                    children: [
                      for (final host in list)
                        NovaTile(
                          key: ValueKey('browser-site-$host'),
                          title: host,
                          titleLines: 1,
                          leading: Icon(
                            LucideIcons.globe,
                            size: 20,
                            color: Nova.secondary,
                          ),
                          trailing: CupertinoButton(
                            key: ValueKey('browser-sign-out-$host'),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            minimumSize: const Size(44, 44),
                            onPressed: () => _clear(host),
                            child: Text(
                              t('退出', 'Sign out'),
                              style: TextStyle(
                                color: Nova.accent,
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  NovaSection(
                    children: [
                      CupertinoListTile(
                        key: const ValueKey('browser-clear-all'),
                        backgroundColor: Nova.cell,
                        backgroundColorActivated: Nova.cellPressed,
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          16,
                          13,
                          16,
                          13,
                        ),
                        onTap: _clearAll,
                        title: Center(
                          child: Text(
                            t('全部清除', 'Clear all'),
                            style: TextStyle(color: Nova.red, fontSize: 16),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
    );
  }
}
