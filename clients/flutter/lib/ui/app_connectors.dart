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
        NovaFloatingNotice.show(
          context,
          title: _t(
            '无法打开安全存储，请解锁手机后重试。',
            'Unlock the phone and retry secure storage.',
          ),
          tone: NovaNoticeTone.error,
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
            // Bumped by a Photos index opened or changed after this route
            // was built (a retried open, say).
            _photoChanges,
            ?_weather,
            ..._accounts,
          ]),
          builder: (context, _) => ConnectorsPage(
            language: language,
            feishuStatus: _feishuConnectorStatus(),
            onOpenFeishu: () => unawaited(_openFeishu()),
            systemServices: systemConnectorItems(
              _permissions,
              language: language,
              onOpenSettings: () => unawaited(openAppSystemSettings()),
              // Photos and Weather run on this phone wherever Weather does.
              photosSupported:
                  _weather != null &&
                  nativePhotosSupported(defaultTargetPlatform),
              photos: _photos,
              onConnectPhotos: () => unawaited(_connectPhotos()),
              onOpenPhotos: _openPhotoSettings,
              weather: _weather,
              onConnectWeather: () => unawaited(_connectWeather()),
            ),
            mcpHub: _mcp,
            onAddBailianKey: _addBailianKey,
            accounts: _accounts,
            onConnectAccount: (account) => unawaited(_connectAccount(account)),
          ),
        ),
      ),
    );
  }

  /// Connectors → GitHub / Notion → Connect (or 重新登录).
  Future<void> _connectAccount(AccountConnector account) async {
    try {
      if (account is GitHubConnector) {
        await showGitHubConnect(context, account, language: language);
      } else if (account is NotionConnector) {
        await account.signIn();
      }
    } catch (error) {
      debugPrint('connector ${account.id}: could not connect: $error');
      if (!mounted) return;
      NovaFloatingNotice.show(
        context,
        title: _t('没连上，请稍后再试。', 'Could not connect. Try again later.'),
        tone: NovaNoticeTone.error,
      );
    }
  }

  /// Connectors → Photos → Connect: the one place Photos access is asked
  /// for. The index opens here if it could not at launch, so a failed open
  /// is retried by tapping again.
  Future<void> _connectPhotos() async {
    try {
      final status = await _permissions.request(SystemPermission.photos);
      await _openPhotos();
      if (status == PermissionStatus.granted) await _photos?.enable();
    } catch (error) {
      debugPrint('photos: could not connect: $error');
    }
  }

  /// Connect on the Weather row, or under a reply that needed it. Location
  /// is asked for only now; already refused, the tap goes to Settings.
  Future<bool> _connectWeather() async {
    final weather = _weather;
    if (weather == null) return false;
    final location = weather.location;
    if (weather.wanted &&
        (location == PermissionStatus.denied ||
            location == PermissionStatus.restricted)) {
      unawaited(openAppSystemSettings());
      return false;
    }
    return await weather.connect() == PermissionStatus.granted;
  }

  /// The Weather connector of this Space (iOS standalone only), made inside
  /// the setState that adopts the chat. Reading the saved choice never asks
  /// for anything.
  void _openWeather() {
    if (_weather != null) return;
    _weather = WeatherConnector(permissions: _permissions)
      ..addListener(_weatherChanged);
    unawaited(_weather!.load());
  }

  /// The Apple Maps, Music and Alarms connectors of this Space (iOS
  /// standalone only). Reading the saved choice never asks for anything.
  void _openApple() {
    if (_apple.isNotEmpty) return;
    for (final kind in AppleConnectorKind.values) {
      final connector = AppleConnector(kind: kind, permissions: _permissions)
        ..addListener(_weatherChanged);
      _apple[kind] = connector;
      unawaited(connector.load());
    }
  }

  /// A connector's tool runner for the chat, or null while it is off, so the
  /// model is only offered tools that can answer. The registry is built for
  /// each request and sees the choice at that moment.
  Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)?
  _appleTool(AppleConnectorKind kind) {
    final connector = _apple[kind];
    return connector == null || !connector.connected ? null : connector.call;
  }

  void _weatherChanged() {
    if (mounted) _update(() {});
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
    if (connector == null || !connector.restored) {
      return (
        label: _t('正在读取…', 'Reading…'),
        tone: NovaTone.neutral,
        connect: false,
      );
    }
    if (!connector.auth.configured) {
      return (
        label: _t('未连接', 'Not connected'),
        tone: NovaTone.neutral,
        connect: true,
      );
    }
    if (!connector.auth.authorized) {
      return (
        label: _t('等待授权', 'Waiting for authorization'),
        tone: NovaTone.warning,
        connect: false,
      );
    }
    if (connector.collection.running) {
      return (
        label: _t('正在同步', 'Syncing'),
        tone: NovaTone.active,
        connect: false,
      );
    }
    return (
      label: _t('已连接', 'Connected'),
      tone: NovaTone.success,
      connect: false,
    );
  }
}
