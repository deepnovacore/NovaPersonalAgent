part of 'app.dart';

/// Settings sections of the standalone shell and where each row leads.
extension _SettingsRoutes on _WorkbenchShellState {
  /// The other device that owns the Space's background work, for the
  /// developer page's proactive section; null when this phone is unsynced or
  /// owns it.
  DevProactiveOwner? _devProactiveOwner() {
    final sync = lifeHost.sync;
    final owner = sync?.ownerOf(BackgroundWork.all);
    if (sync == null || owner == null || owner == sync.device) return null;
    return DevProactiveOwner(
      name:
          sync.deviceNames[owner] ??
          owner.substring(0, owner.length < 8 ? owner.length : 8),
      call: (method, params, {required timeout}) =>
          sync.callDevice(owner, method, params, timeout: timeout),
    );
  }

  Future<void> _settings() async {
    if (!mounted) return;
    // Opened here once, so 「模型服务」 does not wait on it.
    unawaited(LocalRuntime.instance.manager());
    // Read before the push, so the model line is there on the first frame.
    // Once read they are kept, and Settings opens on them at once: the
    // keychain and the month's usage file are read again behind it, and a
    // row that changed follows a frame later.
    if (_settingsRowsRead) {
      unawaited(_readSettingsRows());
    } else {
      await _readSettingsRows();
    }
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
        // The companion's own page; the call look is chosen in a call.
        onTap: () => unawaited(_openNova()),
      ),
      actions: () => [
        if (widget.space != null && widget.onSwitchSpace != null)
          HeaderKey(
            key: const ValueKey('settings.switchSpace'),
            icon: LucideIcons.arrowLeftRight,
            tooltip: _t('切换空间', 'Switch Space'),
            onPressed: widget.onSwitchSpace,
          ),
      ],
      changes: Listenable.merge([
        _chatOnDevice,
        lifeHost,
        ?agentCore,
        ?callController,
        SkillStore.shared,
        AppUpdateChecker.shared,
        _settingsChanges,
      ]),
    );
  }

  /// The rows of Settings read from storage: the model in use and this
  /// month's usage. Both reads run at once. A failed read leaves the rows
  /// as they were.
  Future<void> _readSettingsRows() async {
    try {
      await (_readConversationLabel(), _readUsageDetail()).wait;
    } catch (_) {
      return;
    }
    if (mounted) _settingsRowsRead = true;
  }

  /// Reads [_usageDetail] again. Only the latest read lands: one started
  /// before usage was cleared never puts the old amount back.
  Future<void> _readUsageDetail() async {
    final read = ++_usageReads;
    final usage = await usageSettingsDetail(language);
    if (!mounted || read != _usageReads) return;
    if (usage != _usageDetail) {
      _usageDetail = usage;
      _settingsChanges.changed();
    }
  }

  List<SettingsSection> _settingsSections() {
    final busy = agentCore?.busy == true;
    final skillsOn = enabledSkillCount(SkillStore.shared, _skillSources);
    final locked = {
      if (busy) ...{'chat_model', 'experience_code', 'credentials', 'skills'},
    };
    final mobile =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    // Before a code is redeemed it is the way in, so it leads; once redeemed
    // it is looked at rarely and sits at the bottom.
    final trialRow = ExperienceCodeRow.of(
      canUse: _canUseExperience,
      enrolled: _experienceEnrolled,
      paused: _experiencePaused,
      revealed: ExperienceReveal.revealed.value,
    );
    final trialOpen = trialRow == ExperienceCodeRow.redeem;
    final experience = (
      'experience_code',
      _t('体验码', 'Experience code'),
      LucideIcons.ticket,
    );
    final capabilities = [
      ('connectors', _t('连接器', 'Connectors'), LucideIcons.plug),
      ('skills', _t('技能', 'Skills'), LucideIcons.puzzle),
      if (callController != null)
        ('calls', _t('AI 接打电话', 'AI phone calls'), LucideIcons.phoneCall),
      ...phoneControlSettingsRows(language, available: phoneChannel != null),
      if (browser != null) ...[
        (
          'browser_logins',
          _t('网站登录', 'Website sign-ins'),
          LucideIcons.keyRound,
        ),
        browserWindowSettingsRow(language),
      ],
    ];
    final whereRows = [
      ('devices', _t('设备', 'Devices'), LucideIcons.monitor),
      if (mobile)
        (
          'quick_entry',
          _t('分享到 NearSide', 'Share to NearSide'),
          LucideIcons.share,
        ),
    ];
    return [
      // What NearSide thinks with. Keys live inside 模型服务: they only matter
      // as the way to a model.
      SettingsSection(
        _t('模型', 'Model'),
        [
          if (trialOpen) experience,
          ('model_services', _t('模型服务', 'Model services'), LucideIcons.server),
          // Only once a call paid with the person's own key was recorded.
          if (_usageDetail != null)
            ('usage', _t('用量与费用', 'Usage and cost'), LucideIcons.receipt),
        ],
        // The model in use sits on the row's own line (模型服务 · qwen3.7-plus).
        details: {
          'model_services': ?_conversationModelLabel,
          'usage': ?_usageDetail,
        },
        subtitles: {
          if (trialOpen) 'experience_code': _t('领取体验额度', 'Get trial access'),
        },
        disabled: locked,
        hue: NovaHue.models,
        // Holding the heading reveals the experience code (see
        // [ExperienceReveal]).
        onTitleHold: _canUseExperience && _experienceEnrolled != true
            ? () {
                unawaited(ExperienceReveal.reveal());
                if (agentCore?.busy != true) {
                  unawaited(
                    _openExperienceCode().whenComplete(_readExperienceEnrolled),
                  );
                }
              }
            : null,
      ),
      // What NearSide can do for you.
      SettingsSection(
        _t('能力', 'Capabilities'),
        capabilities,
        details: {'skills': _t('$skillsOn 个已启用', '$skillsOn on')},
        subtitles: {
          if (callController case final calls?)
            'calls': callsStandingLabel(calls, language),
        },
        disabled: locked,
        hue: NovaHue.outside,
      ),
      // Where NearSide is.
      SettingsSection(
        _t('设备与空间', 'Devices and Space'),
        whereRows,
        subtitles: {
          if (lifeHost.removedNotice?.seenDevices == false)
            'devices': _t('已移出空间', 'Removed from Space'),
        },
        attention: {'devices'},
        hue: NovaHue.devices,
      ),
      SettingsSection(
        _t('通用', 'General'),
        [
          if (mobile)
            ('notifications', _t('通知', 'Notifications'), LucideIcons.bell),
          (
            'message_display',
            _t('消息显示', 'Message display'),
            LucideIcons.messageSquareText,
          ),
          if (_diary != null)
            ('diary', _t('每日日记', 'Daily diary'), LucideIcons.notebookPen),
          appearanceSettingsRow(language),
          ('language', _t('语言', 'Language'), LucideIcons.globe),
          (
            'privacy_data',
            _t('隐私与数据', 'Privacy and data'),
            LucideIcons.shieldCheck,
          ),
        ],
        subtitles: {'message_display': _messageDisplaySummary()},
        hue: NovaHue.conversation,
      ),
      // Sideloaded Android builds only: which version this is, and whether
      // a newer one is out (board app-update-1218 ①). iOS updates through
      // TestFlight.
      if (AppUpdateChecker.shared.enabled)
        SettingsSection(
          null,
          [('app_version', _t('版本', 'Version'), LucideIcons.info)],
          details: {'app_version': appVersion},
          subtitles: {
            if (AppUpdateChecker.shared.update case final update?)
              'app_version': _t(
                'v${update.version} 可用',
                'v${update.version} available',
              ),
          },
          attention: {'app_version'},
          hue: Nova.secondary,
        ),
      // A redeemed code sits at the bottom; one never redeemed or revealed
      // shows nowhere.
      if (trialRow == ExperienceCodeRow.active ||
          trialRow == ExperienceCodeRow.paused)
        SettingsSection(
          null,
          [experience],
          details: {
            'experience_code': trialRow == ExperienceCodeRow.paused
                ? _t('已停用', 'Paused')
                : _t('已开通', 'Active'),
          },
          disabled: locked,
          hue: NovaHue.outside,
        ),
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
      // Last and apart from what is used every day: it loses messages.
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
                  '有任务正在执行，请结束后再清空。',
                  'A task is running. Clear it once the task ends.',
                )
              : _t(
                  '仅清空主对话，记忆与任务不受影响。',
                  'Clears only the main conversation. Memories and tasks are unaffected.',
                ),
        ),
    ];
  }

  /// Opens one Settings or drawer destination by its row id.
  Future<void> _openSetting(String choice) async {
    if (!mounted) return;
    switch (choice) {
      case 'app_version':
        await showAppUpdateSheet(
          context,
          checker: AppUpdateChecker.shared,
          language: language,
        );
      case 'connectors':
        await _openConnectors();
      case 'skills':
        await Navigator.of(context).push<void>(
          novaRoute(
            (_) => SkillsSettingsPage(
              store: SkillStore.shared,
              language: language,
              sources: _skillSources,
            ),
          ),
        );
      case 'browser_logins':
        final port = browser?.port;
        if (port != null) {
          await Navigator.of(context).push<void>(
            novaRoute((_) => BrowserLoginsPage(port: port, language: language)),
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
          novaRoute(
            (_) => DevTestCasesPage(
              language: language,
              seeds: DemoSeedScope.read(context),
              proactive: _devProactiveOwner(),
              schedules: localSchedules,
              onRun: (prompt) {
                Navigator.of(context).popUntil((route) => route.isFirst);
                unawaited(_newChat(send: prompt));
              },
            ),
          ),
        );
      case 'quick_entry':
        await Navigator.of(
          context,
        ).push<void>(novaRoute((_) => QuickEntryPage(language: language)));
      case 'experience_code':
        await _openExperienceCode();
        _readExperienceEnrolled();
        await _readConversationLabel();
      case 'chat_model':
        await _chooseConversationModel();
      case 'model_services':
        await _modelServices();
        await _readConversationLabel();
      case 'devices':
        await _devices();
      case 'clear_main':
        await _clearMain();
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
      case 'privacy_data':
        await openPrivacyData(context, language: language);
        // Usage may have been cleared there.
        await _readUsageDetail();
      case 'usage':
        await openUsagePage(context, language: language);
        await _readUsageDetail();
      case 'calls':
        final calls = callController;
        if (calls != null) await _openCalls(calls);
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

  /// 「恢复体验模型」 under a send that failed for the pause.
  Future<void> _resumeTrial() async {
    if (!_canUseExperience) return;
    final ok = await setTrialPaused(
      context,
      _experienceSession,
      pause: false,
      language: language,
    );
    if (!mounted) return;
    if (ok) {
      _update(() {
        if (agentCore?.error == 'experience_paused') agentCore?.error = null;
      });
    } else {
      NovaFloatingNotice.show(
        context,
        title: _t('没能保存，请重试。', 'Could not save. Try again.'),
        tone: NovaNoticeTone.error,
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
    novaRoute(
      (_) => DevicesPage(
        host: lifeHost,
        language: language,
        onReplaceKeys: () => unawaited(_modelServices()),
      ),
    ),
  );

  /// The settings row's second line: one choice when both chats share it,
  /// otherwise each chat's.
  String _messageDisplaySummary() {
    if (showProcessMain == showProcessTask) {
      return showProcessMain
          ? _t('连同思考和步骤', 'With thinking and steps')
          : _t('只看回复', 'Replies only');
    }
    return showProcessMain
        ? _t('主对话显示步骤 · 任务仅显示回复', 'Main chat: steps · Tasks: replies')
        : _t('主对话只看回复 · 任务看步骤', 'Main chat: replies · Tasks: steps');
  }

  /// The main chat and task chats each keep their own choice; a tap saves it
  /// and leaves the sheet open, so both can be set in one visit.
  Future<void> _messageDisplaySettings() => showNovaSheet<void>(
    context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => StatefulBuilder(
      builder: (context, setSheet) {
        Widget group(String title, bool mainChat) => _settingGroup(
          context,
          title,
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
          selected: (mainChat ? showProcessMain : showProcessTask)
              ? 'full'
              : 'concise',
          onSelected: (choice) async {
            await _saveShowProcess(choice == 'full', mainChat: mainChat);
            if (context.mounted) setSheet(() {});
          },
        );
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 16),
              group(_t('主对话', 'Main chat'), true),
              group(_t('任务对话', 'Task chats'), false),
            ],
          ),
        );
      },
    ),
  );

  Future<void> _saveShowProcess(bool value, {required bool mainChat}) async {
    if (value == (mainChat ? showProcessMain : showProcessTask)) return;
    try {
      final saved =
          preferences ?? Preferences(await SharedPreferences.getInstance());
      await saved.saveShowProcess(value, mainChat: mainChat);
      if (mounted) {
        _update(() {
          if (mainChat) {
            showProcessMain = value;
          } else {
            showProcessTask = value;
          }
        });
      }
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
    final selected = await showNovaSheet<String>(
      context,
      useSafeArea: false,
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
        Telemetry.instance.language = selected;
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
    Map<String, String> details = const {},
    ValueChanged<String>? onSelected,
    String? selected,
  }) => SettingsGroup(
    title: title,
    rows: rows,
    subtitles: subtitles,
    details: details,
    selected: selected,
    onSelected: onSelected,
    disabled: {
      if (_chatModelBlock != null) 'chat_model',
      if (agentCore?.busy == true) ...{'experience_code', 'credentials'},
    },
  );
}
