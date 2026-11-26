part of 'app.dart';

/// Settings sections of the standalone shell and where each row leads.
extension _SettingsRoutes on _WorkbenchShellState {
  Future<void> _settings() async {
    if (!mounted) return;
    await showSettingsPage(
      context,
      language: () => language,
      sections: _settingsSections,
      onOpen: _openSetting,
      changes: Listenable.merge([?agentCore, ?callController]),
    );
  }

  List<SettingsSection> _settingsSections() {
    final busy = agentCore?.busy == true;
    final locked = {
      if (busy) ...{'chat_model', 'experience_code', 'credentials'},
    };
    return [
      if (_canUseExperience)
        SettingsSection(
          _t('体验与额度', 'Trial access'),
          [
            (
              'experience_code',
              _t('体验码', 'Experience code'),
              LucideIcons.ticket,
            ),
          ],
          subtitles: {
            'experience_code': _t(
              '没有自己的模型密钥时使用；兑换后本机所有 Space 共用',
              'Use it until you add your own model key; shared by every Space on this device',
            ),
          },
          disabled: locked,
        ),
      SettingsSection(_t('模型与密钥', 'Models and keys'), [
        if (_canUseExperience)
          (
            'chat_model',
            _t('对话模型', 'Conversation model'),
            LucideIcons.botMessageSquare,
          ),
        ('model_services', _t('模型服务', 'Model services'), LucideIcons.server),
        ('credentials', _t('配置密钥', 'Configure keys'), LucideIcons.lock),
        ('mcp', _t('联网工具', 'Online tools'), LucideIcons.plug),
      ], disabled: locked),
      SettingsSection(_t('对话', 'Conversation'), [
        (
          'message_display',
          _t('消息显示', 'Message display'),
          LucideIcons.messageSquareText,
        ),
        if (_diary != null)
          ('diary', _t('每日日记', 'Daily diary'), LucideIcons.notebookPen),
        ('language', _t('语言', 'Language'), LucideIcons.globe),
        (
          'pet_avatar',
          _ownPersona != null
              ? _t('头像与人设', 'Avatar & persona')
              : _t('头像', 'Avatar'),
          LucideIcons.circleUserRound,
        ),
      ]),
      SettingsSection(_t('手机与设备', 'Phone and devices'), [
        ...phoneControlSettingsRows(language, available: phoneChannel != null),
        if (browser != null)
          (
            'browser_logins',
            _t('网站登录', 'Website sign-ins'),
            LucideIcons.keyRound,
          ),
        if (defaultTargetPlatform == TargetPlatform.iOS)
          (
            'quick_entry',
            _t('更快交给 Nova', 'Send to Nova faster'),
            LucideIcons.zap,
          ),
        ('devices', _t('设备', 'Devices'), LucideIcons.monitor),
      ]),
      SettingsSection(_t('数据', 'Data'), [
        ('sync', _t('本机事项', 'Local data'), LucideIcons.refreshCw),
      ]),
    ];
  }

  /// Opens one Settings or drawer destination by its row id.
  Future<void> _openSetting(String choice) async {
    if (!mounted) return;
    switch (choice) {
      case 'local_schedules':
        final runner = localSchedules;
        if (runner == null) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              content: Text(
                _t(
                  '定时任务还没准备好，稍等一下再来。',
                  'Schedules aren’t ready yet. Try again in a moment.',
                ),
              ),
            ),
          );
        } else {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => LocalSchedulesPage(runner: runner),
            ),
          );
        }
      case 'connectors':
        await _openConnectors();
      case 'browser_logins':
        final port = browser?.port;
        if (port != null) {
          await Navigator.of(context).push<void>(
            CupertinoPageRoute(
              builder: (_) => BrowserLoginsPage(port: port, language: language),
            ),
          );
        }
      case 'credentials':
        final settings = agentCore?.settings ?? ModelSettings();
        await showProviderCredentials(
          context,
          settings.credentials,
          modelSettings: settings,
          language: language,
          onChanged: settings.refreshApiKeyProjection,
        );
        unawaited(_mcp.reload());
        if (mounted) _update(() => _modelRevision++);
      case 'quick_entry':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => QuickEntryPage(language: language),
          ),
        );
      case 'mcp':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => McpPage(
              hub: _mcp,
              language: language,
              onAddBailianKey: () async {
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
              },
            ),
          ),
        );
      case 'experience_code':
        await _openExperienceCode();
      case 'chat_model':
        await _chooseConversationModel();
      case 'model_services':
        await _modelServices();
      case 'devices':
        await _devices();
      case 'pet_avatar':
        await showPetAvatarSettings(
          context,
          petAvatarStore,
          language: language,
          persona: _ownPersona,
        );
      case 'phone_control':
        final channel = phoneChannel;
        if (channel != null && mounted) {
          await openPhoneControlPage(context, channel, language: language);
        }
      case 'diary':
        await _diarySettings();
      case 'message_display':
        await _messageDisplaySettings();
      case 'language':
        await _languageSettings();
      case 'calls':
        final calls = callController;
        if (calls != null) await _openCalls(calls);
      case 'tasks':
        if (!mounted) return;
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) =>
                LocalTasksPage(life: lifeHost.repo, language: language),
          ),
        );
        if (mounted) _update(() => _modelRevision++);
      case 'sync':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => Scaffold(
              backgroundColor: Nova.sheet,
              appBar: AppBar(title: Text(_t('本机事项', 'Local data'))),
              body: SingleChildScrollView(child: LifeControls(host: lifeHost)),
            ),
          ),
        );
    }
  }

  Future<void> _openExperienceCode() async {
    if (!_canUseExperience || agentCore?.busy == true) return;
    final redeemed = await showExperienceCodeDialog(
      context,
      session: _experienceSession,
      language: language,
    );
    if (mounted && redeemed) {
      _update(() {
        if (agentCore?.error?.startsWith('experience_') == true) {
          agentCore?.error = null;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _t(
              '已兑换，这台设备上的 Space 都可以使用。',
              'Code redeemed for all Spaces on this device.',
            ),
          ),
        ),
      );
    }
  }

  Future<void> _devices() => Navigator.of(context).push<void>(
    CupertinoPageRoute(
      builder: (_) => DevicesPage(host: lifeHost, language: language),
    ),
  );

  Future<void> _messageDisplaySettings() async {
    final selected = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 16),
            _settingGroup(
              context,
              _t('消息显示', 'Message display'),
              [
                ('full', _t('完整过程', 'Full process'), LucideIcons.listChecks),
                ('concise', _t('简洁', 'Concise'), LucideIcons.messageSquareText),
              ],
              subtitles: {
                'full': _t(
                  '显示回复、思考和工具执行过程',
                  'Show replies, thinking and tool activity',
                ),
                'concise': _t('只显示最终回复', 'Show final replies only'),
              },
              selected: showProcess ? 'full' : 'concise',
              onSelected: (choice) => Navigator.pop(context, choice == 'full'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || selected == showProcess) return;
    try {
      final saved =
          preferences ?? Preferences(await SharedPreferences.getInstance());
      await saved.saveShowProcess(selected);
      if (mounted) _update(() => showProcess = selected);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '无法保存消息显示设置，请重试。',
                'Could not save message display settings. Please retry.',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _languageSettings() async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 16),
            NovaSection(
              surface: Nova.sheetCell,
              children: [
                for (final entry in [('zh', '简体中文'), ('en', 'English')])
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: entry.$2,
                    trailing: language == entry.$1
                        ? Icon(LucideIcons.check, size: 18, color: Nova.accent)
                        : null,
                    onTap: () => Navigator.pop(context, entry.$1),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (selected == null) return;
    try {
      final saved =
          preferences ?? Preferences(await SharedPreferences.getInstance());
      await saved.saveLanguage(selected);
      if (mounted) _update(() => language = selected);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t('无法保存语言设置，请重试。', 'Could not save language. Please retry.'),
            ),
          ),
        );
      }
    }
  }

  Widget _settingGroup(
    BuildContext context,
    String title,
    List<(String, String, IconData)> rows, {
    Map<String, String> subtitles = const {},
    ValueChanged<String>? onSelected,
    String? selected,
  }) => SettingsGroup(
    title: title,
    rows: rows,
    subtitles: subtitles,
    selected: selected,
    onSelected: onSelected,
    disabled: {
      if (agentCore?.busy == true) ...{
        'chat_model',
        'experience_code',
        'credentials',
      },
    },
  );
}
