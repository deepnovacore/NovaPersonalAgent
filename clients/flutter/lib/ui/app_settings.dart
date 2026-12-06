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
      header: () => SettingsIdentityCard(
        avatar: petAvatarStore,
        name: _assistantName,
        where: _whereNovaRuns,
        language: language,
        onDevice: _chatOnDevice.value,
        onTap: preferences != null && _avatarAvailability.available
            ? () => unawaited(_chooseLook())
            : null,
      ),
      changes: Listenable.merge([
        _chatOnDevice,
        lifeHost,
        ?agentCore,
        ?callController,
        SkillStore.shared,
      ]),
    );
  }

  List<SettingsSection> _settingsSections() {
    final busy = agentCore?.busy == true;
    final locked = {
      if (busy) ...{'chat_model', 'experience_code', 'credentials', 'skills'},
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
          disabled: locked,
          hue: NovaHue.outside,
        ),
      // The conversation model is the first row of 模型服务; one place only.
      SettingsSection(
        _t('模型与密钥', 'Models and keys'),
        [
          ('model_services', _t('模型服务', 'Model services'), LucideIcons.server),
          ('credentials', _t('配置密钥', 'Configure keys'), LucideIcons.lock),
          ('connectors', _t('连接器', 'Connectors'), LucideIcons.plug),
          ('skills', _t('技能', 'Skills'), LucideIcons.puzzle),
        ],
        details: {
          'skills': _t(
            '${enabledSkillCount(SkillStore.shared)} 个已启用',
            '${enabledSkillCount(SkillStore.shared)} on',
          ),
        },
        disabled: locked,
        hue: NovaHue.models,
      ),
      SettingsSection(_t('对话', 'Conversation'), [
        (
          'message_display',
          _t('消息显示', 'Message display'),
          LucideIcons.messageSquareText,
        ),
        if (_diary != null)
          ('diary', _t('每日日记', 'Daily diary'), LucideIcons.notebookPen),
        if (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android)
          ('notifications', _t('通知', 'Notifications'), LucideIcons.bell),
        ('language', _t('语言', 'Language'), LucideIcons.globe),
      ], hue: NovaHue.conversation),
      // Low and apart from what is used every day: it loses messages.
      if (agentCore case final host?)
        SettingsSection(
          null,
          [
            (
              'clear_main',
              _t('清空主对话', 'Clear main conversation'),
              LucideIcons.trash2,
            ),
          ],
          destructive: {'clear_main'},
          disabled: {
            if (_mainClearBlocked(host) ||
                emptyIdeaOpening(
                  host.store.conversation(ConversationStore.mainId)['messages']
                      as List,
                ))
              'clear_main',
          },
          footer: _mainClearBlocked(host)
              ? _t(
                  '有任务在进行，结束后再清空。',
                  'A task is running. Clear it once it ends.',
                )
              : _t(
                  named('只清空和 Nova 的主对话；记忆和任务都不受影响。', _assistantName),
                  'Only your main conversation with $_assistantName; memories and tasks stay.',
                ),
        ),
      SettingsSection(
        appearanceSectionTitle(language),
        appearanceSettingsRows(language, browser: browser != null),
        hue: NovaHue.appearance,
      ),
      SettingsSection(
        _t('手机与设备', 'Phone and devices'),
        [
          ...phoneControlSettingsRows(
            language,
            available: phoneChannel != null,
          ),
          if (callController != null)
            ('calls', _t('AI 接打电话', 'AI phone calls'), LucideIcons.phoneCall),
          if (browser != null)
            (
              'browser_logins',
              _t('网站登录', 'Website sign-ins'),
              LucideIcons.keyRound,
            ),
          if (defaultTargetPlatform == TargetPlatform.iOS ||
              defaultTargetPlatform == TargetPlatform.android)
            (
              'quick_entry',
              _t('分享到 NearSide', 'Share to NearSide'),
              LucideIcons.share,
            ),
          ('devices', _t('设备', 'Devices'), LucideIcons.monitor),
          if (widget.space != null && widget.onSwitchSpace != null)
            (
              'switch_space',
              _t('切换空间', 'Switch Space'),
              LucideIcons.arrowLeftRight,
            ),
        ],
        subtitles: {
          if (callController case final calls?)
            'calls': callsStandingLabel(calls, language),
          if (lifeHost.removedNotice?.seenDevices == false)
            'devices': _t('已移出空间', 'Removed from Space'),
        },
        attention: {'devices'},
        hue: NovaHue.devices,
      ),
      SettingsSection(_t('数据与高级', 'Data and advanced'), [
        ('sync', _t('本机事项', 'Local data'), LucideIcons.refreshCw),
        ('tasks', _t('执行记录', 'Activity'), LucideIcons.clock),
      ], hue: NovaHue.data),
      // Experience Spaces leave out most of the tools these cases check.
      if (devToolsEnabled && agentCore != null && !_experience)
        SettingsSection(
          _t('开发者', 'Developer'),
          [
            (
              'dev_tests',
              _t('开发者测试', 'Developer tests'),
              LucideIcons.flaskConical,
            ),
          ],
          disabled: {if (busy) 'dev_tests'},
          hue: NovaHue.data,
        ),
    ];
  }

  /// Opens one Settings or drawer destination by its row id.
  Future<void> _openSetting(String choice) async {
    if (!mounted) return;
    switch (choice) {
      case 'local_schedules':
        final runner = localSchedules;
        if (runner == null) {
          NovaFloatingNotice.show(
            context,
            title: _t(
              '定时任务还没准备好，稍等一下再来。',
              'Schedules aren’t ready yet. Try again in a moment.',
            ),
            tone: NovaNoticeTone.warning,
          );
        } else {
          final navigator = Navigator.of(context);
          final home = ModalRoute.of(context);
          await navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => LocalSchedulesPage(
                runner: runner,
                language: language,
                space: _scheduleSpace,
                spaceChanges: _scheduleSpaceChanges,
                permissions: _permissions,
                // Back to the home, with the example waiting in a new chat's
                // composer; the same hand-off as the Tasks tab.
                onAsk: (text) {
                  navigator.popUntil((route) => route == home);
                  unawaited(_newChat(draft: text));
                },
              ),
            ),
          );
        }
      case 'connectors':
        await _openConnectors();
      case 'skills':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => SkillsSettingsPage(
              store: SkillStore.shared,
              language: language,
            ),
          ),
        );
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
      case 'dev_tests':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => DevTestCasesPage(
              language: language,
              seeds: DemoSeedScope.read(context),
              onRun: (prompt) {
                Navigator.of(context).popUntil((route) => route.isFirst);
                unawaited(_newChat(send: prompt));
              },
            ),
          ),
        );
      case 'quick_entry':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => QuickEntryPage(language: language),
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
      case 'clear_main':
        await _clearMain();
      case 'switch_space':
        widget.onSwitchSpace?.call();
      case 'phone_control':
        final channel = phoneChannel;
        if (channel != null && mounted) {
          await openPhoneControlPage(context, channel, language: language);
        }
      case 'diary':
        await _diarySettings();
      case 'message_display':
        await _messageDisplaySettings();
      case 'notifications':
        await openNotificationSettings(context, language: language);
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
              body: SingleChildScrollView(
                child: LifeControls(host: lifeHost, language: language),
              ),
            ),
          ),
        );
      default:
        await openAppearanceSetting(
          context,
          choice,
          language: language,
          preferences: preferences,
        );
    }
  }

  /// 「定制你的伙伴」, from the card in 我的 and the pet in the chat header.
  Future<void> _openNova() async {
    if (!mounted) return;
    final settings = agentCore?.settings;
    await openPersonaPage(
      context,
      avatar: petAvatarStore,
      persona: _ownPersona,
      name: _assistantName,
      language: language,
      model: settings == null ? null : settingsDiaryModel(settings),
      onModelServices: () => unawaited(_modelServices()),
      onSamples: SpaceSamplesScope.read(context),
    );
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
      NovaFloatingNotice.show(
        context,
        title: _t(
          '已兑换，这台设备上的空间都可以使用。',
          'Code redeemed for all Spaces on this device.',
        ),
        tone: NovaNoticeTone.success,
      );
    }
  }

  Future<void> _devices() => Navigator.of(context).push<void>(
    CupertinoPageRoute(
      builder: (_) => DevicesPage(
        host: lifeHost,
        language: language,
        onReplaceKeys: () => unawaited(_modelServices()),
      ),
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
                (
                  'full',
                  _t('连同思考和步骤', 'With thinking and steps'),
                  LucideIcons.listChecks,
                ),
                (
                  'concise',
                  _t('只看回复', 'Replies only'),
                  LucideIcons.messageSquareText,
                ),
              ],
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
        NovaFloatingNotice.show(
          context,
          title: _t(
            '无法保存消息显示设置，请重试。',
            'Could not save message display settings. Please retry.',
          ),
          tone: NovaNoticeTone.error,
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
      if (mounted) {
        _update(() => language = selected);
        NovaAppearance.setLanguage(selected);
        announceAssistantName(_assistantName);
      }
    } catch (_) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: _t('无法保存语言设置，请重试。', 'Could not save language. Please retry.'),
          tone: NovaNoticeTone.error,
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
      if (_chatModelBlock != null) 'chat_model',
      if (agentCore?.busy == true) ...{'experience_code', 'credentials'},
    },
  );
}
