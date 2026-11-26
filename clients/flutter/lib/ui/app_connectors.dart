part of 'app.dart';

/// Connector and ability entry points of the standalone shell.
extension _ConnectorRoutes on _WorkbenchShellState {
  /// Shared Feishu settings entry used by the settings switch and empty states.
  Future<void> _openFeishu() async {
    try {
      final connector = feishu ??= FeishuHost();
      await connector.open();
      if (!mounted) return;
      await lifeHost.open();
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => FeishuDirectPage(
            host: connector,
            language: language,
            models: agentCore?.settings ?? ModelSettings(),
            profileAgent: profileAgent,
            generation: profileGeneration,
            publication: lifeHost.publication,
            adoptTodo: (input, operation) =>
                lifeHost.mutate(input, operationId: operation),
            profilePage: _profilePage,
          ),
        ),
      );
      if (!mounted) return;
      // Reconnecting may unblock a start that failed earlier; a second failure
      // must not crash the settings flow.
      await _openProfileGeneration().catchError((Object _) {});
      if (mounted) _update(() => _profileRevision++);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '无法打开安全存储，请解锁手机后重试。',
                'Unlock the phone and retry secure storage.',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _openConnectors() async {
    final connector = feishu;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: Listenable.merge([?connector, ?profileGeneration]),
          builder: (context, _) => ConnectorsPage(
            language: language,
            feishuStatus: _feishuConnectorStatus(),
            onOpenFeishu: () => unawaited(_openFeishu()),
          ),
        ),
      ),
    );
  }

  FeishuConnectorStatus _feishuConnectorStatus() {
    final connector = feishu;
    final subtitle = _t(
      '读取你授权的飞书消息，用于近况与时间线。',
      'Read authorized Feishu messages for updates and timeline.',
    );
    if (connector == null || !connector.restored) {
      return (
        label: _t('正在读取本机资料…', 'Reading local data…'),
        subtitle: subtitle,
        tone: NovaTone.neutral,
      );
    }
    if (!connector.auth.configured) {
      return (
        label: _t('未连接', 'Not connected'),
        subtitle: subtitle,
        tone: NovaTone.neutral,
      );
    }
    if (!connector.auth.authorized) {
      return (
        label: _t('等待授权', 'Waiting for authorization'),
        subtitle: subtitle,
        tone: NovaTone.warning,
      );
    }
    if (connector.collection.running) {
      return (
        label: _t('正在同步消息', 'Syncing messages'),
        subtitle: subtitle,
        tone: NovaTone.active,
      );
    }
    return (
      label: _t('已连接', 'Connected'),
      subtitle: subtitle,
      tone: NovaTone.success,
    );
  }

  /// What Nova does for you, a step below the drawer.
  Future<void> _abilities() async {
    if (!mounted) return;
    final calls = callController;
    await showSettingsPage(
      context,
      routeName: 'abilities',
      title: () => _t('能帮你做的事', 'What I can do'),
      language: () => language,
      changes: Listenable.merge([?callController]),
      sections: () => [
        SettingsSection(
          null,
          [
            if (calls != null)
              ('calls', _t('AI 接打电话', 'AI phone calls'), LucideIcons.phoneCall),
            (
              'local_schedules',
              _t('手机定时任务', 'Phone schedules'),
              LucideIcons.calendar,
            ),
            ('connectors', _t('连接器', 'Connectors'), LucideIcons.link),
            ('tasks', _t('执行记录', 'Activity'), LucideIcons.clock),
          ],
          subtitles: {
            if (calls != null)
              'calls': !calls.answering.enabled
                  ? _t('未开启', 'Off')
                  : calls.standingBy == false
                  ? _t('还差准备', 'Setup unfinished')
                  : _t('待命中', 'Standing by'),
          },
        ),
      ],
      onOpen: _openSetting,
    );
  }
}
