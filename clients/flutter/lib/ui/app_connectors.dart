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

  /// Settings → Connectors and drawer → Abilities → Connectors: one page.
  Future<void> _openConnectors() async {
    final connector = feishu;
    unawaited(_permissions.refresh());
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: Listenable.merge([
            ?connector,
            ?profileGeneration,
            _permissions,
            ?_photos,
          ]),
          builder: (context, _) => ConnectorsPage(
            language: language,
            feishuStatus: _feishuConnectorStatus(),
            onOpenFeishu: () => unawaited(_openFeishu()),
            systemServices: systemConnectorItems(
              _permissions,
              language: language,
              onOpenSettings: () => unawaited(openAppSystemSettings()),
              photos: _photos,
              onOpenPhotos: _openPhotoSettings,
            ),
            mcpHub: _mcp,
            onAddBailianKey: _addBailianKey,
          ),
        ),
      ),
    );
  }

  /// Connectors → Photos.
  void _openPhotoSettings() {
    final photos = _photos;
    if (photos == null) return;
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => PhotoSettingsPage(
            photos: photos,
            language: language,
            onOpenSettings: () => unawaited(openAppSystemSettings()),
          ),
        ),
      ),
    );
  }

  /// The key field opened at Bailian, the key web search and Amap ride on.
  Future<void> _addBailianKey() async {
    final settings = agentCore?.settings ?? ModelSettings();
    await showProviderCredentials(
      context,
      settings.credentials,
      endpoint: McpHub.bailianEndpoint,
      modelSettings: settings,
      language: language,
      onChanged: settings.refreshApiKeyProjection,
    );
    await _mcp.reload();
    if (mounted) _update(() => _modelRevision++);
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
}
