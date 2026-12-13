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
        novaRoute(
          (_) => FeishuDirectPage(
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
      novaRoute(
        (_) => ListenableBuilder(
          listenable: Listenable.merge([
            ?connector,
            ?profileGeneration,
            _permissions,
            // Bumped by a Photos index opened or changed after this route
            // was built (a retried open, say).
            _photoChanges,
            ?_weather,
            ?_location,
            ..._apple.values,
            AlarmBook.shared,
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
              location: _location,
              onConnectLocation: () => unawaited(_connectLocation()),
              apple: _apple,
              onConnectApple: (kind) {
                final connector = _apple[kind];
                if (connector != null) unawaited(_connectApple(connector));
              },
              alarms: AlarmBook.shared,
              onOpenAlarms: _openAlarms,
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

  /// 我的 → Tencent Docs / DiDi → 连接 (or 重新连接): the key form.
  Future<void> _enterServiceKey(KeyedService service) async {
    final rows = McpServerRows(_mcp, language: language);
    try {
      await rows.enterServiceKey(context, service);
    } finally {
      rows.dispose();
    }
  }

  /// Connectors → GitHub / Notion → Connect (or 重新登录).
  Future<void> _connectAccount(AccountConnector account) async {
    try {
      if (account is GitHubConnector) {
        await showGitHubConnect(context, account, language: language);
      } else if (account is NotionConnector) {
        // False: the person backed out of the browser or declined there.
        // Still `connecting` means a newer sign-in took over; say nothing.
        if (await account.signIn() ||
            account.state == AccountState.connecting ||
            !mounted) {
          return;
        }
        NovaFloatingNotice.show(
          context,
          title: _t('已取消授权，未连接。', 'Sign-in cancelled. Not connected.'),
          tone: NovaNoticeTone.info,
        );
      }
    } catch (error) {
      debugPrint('connector ${account.id}: could not connect: $error');
      if (!mounted) return;
      final code = connectorErrorCode(error);
      NovaFloatingNotice.show(
        context,
        title: _t(
          '没连上，请稍后再试（错误码 $code）。',
          'Could not connect. Try again later (error $code).',
        ),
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

  /// Connect on the Location row, or under a reply that needed it. It
  /// shares Weather's permission; already refused, the tap goes to Settings.
  Future<bool> _connectLocation() async {
    final location = _location;
    if (location == null) return false;
    final status = location.location;
    if (location.wanted &&
        (status == PermissionStatus.denied ||
            status == PermissionStatus.restricted)) {
      unawaited(openAppSystemSettings());
      return false;
    }
    return await location.connect() == PermissionStatus.granted;
  }

  /// The Location connector of this Space, opened with Weather.
  void _openLocation() {
    if (_location != null) return;
    _location = LocationConnector(permissions: _permissions)
      ..addListener(_weatherChanged);
    unawaited(_location!.load());
  }

  /// The Weather connector of this Space (iOS standalone only), made inside
  /// the setState that adopts the chat. Reading the saved choice never asks
  /// for anything.
  void _openWeather() {
    if (_weather != null) return;
    _weather = WeatherConnector(permissions: _permissions)
      ..addListener(_weatherChanged);
    // The morning brief rides on the connector: nothing until it connects.
    _weatherBrief = WeatherBrief(
      weather: _weather!,
      language: () => language,
      conversations: () => agentCore?.store,
    );
    unawaited(_weather!.load());
    _bindReminders();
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
    AlarmBook.shared.attach(_apple[AppleConnectorKind.alarms]);
  }

  /// Connectors → 闹钟, once connected: every alarm still to ring.
  void _openAlarms() {
    final connector = _apple[AppleConnectorKind.alarms];
    unawaited(
      Navigator.of(context).push<void>(
        novaRoute(
          (_) => AlarmsPage(
            language: language,
            onDisconnect: connector == null
                ? null
                : () => unawaited(connector.disconnect()),
          ),
        ),
      ),
    );
  }

  /// A connector's tool runner for the chat. It always exists on this
  /// phone and answers `not_connected` itself while the connector is off;
  /// whether the tools are defined at all is decided by [_connectorStates],
  /// read for every request, because the registry outlives a connect.
  Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)
  _appleTool(AppleConnectorKind kind) => (tool, args) async {
    Future<Map<String, dynamic>> run() async =>
        await _apple[kind]?.call(tool, args) ??
        {'available': false, 'reason': '${kind.name}_not_connected'};
    // Opening a place goes to the map app the cards open, not always Maps.
    final reply = kind == AppleConnectorKind.maps && tool == 'open'
        ? await runMapsOpen(args, run)
        : await run();
    // The chat set, moved or cancelled one: 朝暮 and the cards follow.
    if (kind == AppleConnectorKind.alarms && tool != 'list') {
      unawaited(AlarmBook.shared.refresh());
    }
    return reply;
  };

  /// The connectors that exist on this phone and whether each is connected:
  /// the Apple ones that this iOS supports (Alarms needs iOS 26), GitHub
  /// and Notion. Connector skills follow this.
  Map<String, bool> _connectorStates() => {
    if (_location case final location?) 'location': location.connected,
    for (final entry in _apple.entries)
      if (entry.value.supported) entry.key.name: entry.value.connected,
    for (final account in _accounts)
      account.id: account.state == AccountState.on,
    ..._mcp.connectorStates,
  };

  /// Connect under a reply whose skill needed it. True once the connector
  /// is connected.
  Future<bool> _connectForSkill(String id) async {
    if (id == 'location') return _connectLocation();
    final apple = AppleConnectorKind.values.where((k) => k.name == id);
    if (apple.isNotEmpty) {
      final connector = _apple[apple.first];
      if (connector == null) return false;
      if (!connector.connected) await _connectApple(connector);
      return connector.connected;
    }
    final account = _accounts.where((a) => a.id == id).firstOrNull;
    if (account == null) return false;
    if (account.state != AccountState.on) await _connectAccount(account);
    return account.state == AccountState.on;
  }

  /// What Settings › Skills reads: the chat's skills with their access,
  /// MCP server names, and Connect in place.
  SkillSources get _skillSources => SkillSources(
    skills: () => agentCore?.tools?.registry.phoneSkills,
    mcpServer: (id) {
      final server = _mcp.sources
          .where((e) => e.server.id == id)
          .firstOrNull
          ?.server;
      if (server == null) return null;
      final zh = language == 'zh';
      return (
        name: switch (id) {
          'search' when server.builtin => zh ? '联网搜索' : 'Web search',
          'qqdocs' when server.builtin => zh ? '腾讯文档' : 'Tencent Docs',
          'didi' when server.builtin => zh ? '滴滴出行' : 'DiDi',
          _ => server.name,
        },
        builtin: server.builtin,
      );
    },
    connect: _connectForSkill,
    changes: Listenable.merge([..._apple.values, ..._accounts, _mcp]),
  );

  /// Which connectors a reply can offer a Connect button for: one on this
  /// phone that is not connected yet.
  /// A keyed service (Tencent Docs, DiDi) is connected with a key under
  /// Connectors, not from a reply.
  bool _canConnectForSkill(String id) =>
      _connectorStates()[id] == false && !_mcp.connectorStates.containsKey(id);

  /// Connect on a Maps, Music or Alarms row, or under a reply that needed
  /// it. [AppleConnector.connect] asks iOS right away (Music: MusicKit), so
  /// the first play never stalls on a permission dialog; a permission iOS
  /// already refused cannot be asked again, so the tap goes to Settings.
  Future<void> _connectApple(AppleConnector connector) async {
    final refused = connector.permission == PermissionStatus.denied;
    await connector.connect();
    if (refused) unawaited(openAppSystemSettings());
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
        novaRoute(
          (_) => PhotoSettingsPage(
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
