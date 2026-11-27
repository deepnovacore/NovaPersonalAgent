part of 'app.dart';

/// Model and model-service pages of the standalone shell.
extension _ModelRoutes on _WorkbenchShellState {
  /// Why the conversation model can't be changed right now, or null when it
  /// can: no conversation host yet, or a reply under way that it would
  /// change under.
  String? get _chatModelBlock {
    final host = agentCore;
    if (host == null) {
      return _t('正在准备，稍后再试', 'Getting ready. Try again in a moment.');
    }
    if (host.busy) {
      return _t('正在回复，结束后再改', 'Replying now. Change it afterwards.');
    }
    return null;
  }

  Future<void> _chooseConversationModel([BuildContext? pageContext]) async {
    final host = agentCore;
    if (host == null || host.busy) {
      // Said, never swallowed: a tap that does nothing reads as broken.
      final why = _chatModelBlock;
      if (why != null && mounted) {
        ScaffoldMessenger.maybeOf(
          pageContext ?? context,
        )?.showSnackBar(SnackBar(content: Text(why)));
      }
      return;
    }
    try {
      await showLocalModelSettings(
        pageContext ?? context,
        host.settings,
        language: language,
        experienceDefault: _canUseExperience,
      );
      if (mounted) {
        _update(() => _modelRevision++);
        profileGeneration?.wake();
        unawaited(_diary?.check());
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '模型设置暂时读不到，再试一次？',
                'I can’t read the model settings right now. Try again?',
              ),
            ),
          ),
        );
      }
    }
  }

  /// The voice row's note on the on-device voice pack: in use, or installed
  /// but not chosen (a cloud voice of the user's own is kept); null otherwise.
  Future<String?> _offlineVoiceNote(LocalModelManager? localModels) async {
    try {
      final voice = await voiceSettings.readDraft();
      if (voice != null &&
          (voice.asrProvider == SpeechProvider.local ||
              voice.ttsProvider == SpeechProvider.local)) {
        return _t('本机离线语音', 'On-device voice');
      }
      if (localModels != null &&
          OfflineVoiceAutoEnable.pack.every(localModels.installed)) {
        return _t('本机离线语音可用', 'On-device voice available');
      }
    } catch (_) {}
    return null;
  }

  Future<void> _modelServices() async {
    final settings = agentCore?.settings ?? ModelSettings();
    try {
      var support = await settings.readSupportDraft();
      // Null off iOS: the on-device group is not shown at all there.
      final localModels = await LocalRuntime.instance.manager();
      var offlineVoice = await _offlineVoiceNote(localModels);
      // Deleting a model first undoes the choices that use it.
      final selections = SettingsLocalModelSelections(
        model: settings,
        voice: voiceSettings,
      );
      bool canDelete() =>
          agentCore?.busy != true &&
          phoneVoice?.active != true &&
          phoneVoice?.connecting != true;
      // A deletion undoes the voice choices that used it; the subtitle follows.
      void Function()? refreshVoice;
      void voiceSaved() => refreshVoice?.call();
      VoiceSettings.saved.addListener(voiceSaved);
      // A pack finishing (or going) here changes the note too.
      final packChanges = localModels?.events.listen((event) {
        if (event is LocalModelStateEvent) voiceSaved();
      });
      // The conversation going busy or idle redraws the rows at once.
      void Function()? redraw;
      void coreChanged() => redraw?.call();
      final core = agentCore?..addListener(coreChanged);
      void stopWatching() {
        VoiceSettings.saved.removeListener(voiceSaved);
        core?.removeListener(coreChanged);
        unawaited(packChanges?.cancel());
      }

      if (!mounted) {
        stopWatching();
        return;
      }
      await Navigator.of(context)
          .push<void>(
            CupertinoPageRoute(
              builder: (context) => StatefulBuilder(
                builder: (context, update) {
                  redraw = () {
                    if (context.mounted) update(() {});
                  };
                  refreshVoice = () async {
                    final voice = await _offlineVoiceNote(localModels);
                    if (context.mounted) update(() => offlineVoice = voice);
                  };
                  return Scaffold(
                    backgroundColor: Nova.sheet,
                    appBar: AppBar(title: Text(_t('模型服务', 'Model services'))),
                    body: ListView(
                      padding: const EdgeInsets.fromLTRB(4, 20, 4, 28),
                      children: [
                        _settingGroup(
                          context,
                          _t('模型与服务', 'Models and services'),
                          [
                            (
                              'chat_model',
                              _t('对话模型', 'Conversation model'),
                              LucideIcons.messageCircle,
                            ),
                            (
                              'support_model',
                              _t('信息整理', 'Information processing'),
                              LucideIcons.sparkles,
                            ),
                            (
                              'voice',
                              _t('语音服务', 'Voice services'),
                              LucideIcons.mic,
                            ),
                          ],
                          subtitles: {
                            'support_model': support == null
                                ? _t('跟随对话模型', 'Follow chat model')
                                : _t(
                                    '独立配置 · ${support!['model']}',
                                    'Separate model · ${support!['model']}',
                                  ),
                            if (offlineVoice != null) 'voice': offlineVoice!,
                            'chat_model': ?_chatModelBlock,
                          },
                          onSelected: (choice) async {
                            try {
                              switch (choice) {
                                case 'chat_model':
                                  await _chooseConversationModel(context);
                                case 'support_model':
                                  await showLocalModelSettings(
                                    context,
                                    settings,
                                    language: language,
                                    support: true,
                                  );
                                  if (mounted) _update(() => _modelRevision++);
                                  profileGeneration?.wake();
                                case 'voice':
                                  await _voiceSettings();
                              }
                              final next = await settings.readSupportDraft();
                              final voice = await _offlineVoiceNote(
                                localModels,
                              );
                              if (context.mounted) {
                                update(() {
                                  support = next;
                                  offlineVoice = voice;
                                });
                              }
                            } catch (_) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      _t(
                                        '无法读取服务设置，请重试。',
                                        'Could not read service settings. Try again.',
                                      ),
                                    ),
                                  ),
                                );
                              }
                            }
                          },
                        ),
                        if (localModels != null)
                          NovaSection(
                            key: const ValueKey('modelServices.local'),
                            header: _t(
                              '离线语音与本地对话',
                              'Offline voice and on-device chat',
                            ),
                            surface: Nova.sheetCell,
                            footer: _t(
                              '本地模型只陪聊，要办的事仍用云端模型。',
                              'On-device models only chat; tasks still use a cloud model.',
                            ),
                            children: [
                              LocalModelRow.voicePack(
                                localModels,
                                language: language,
                                selections: selections,
                                canDelete: canDelete,
                              ),
                              LocalModelRow.chat(
                                localModels,
                                language: language,
                                selections: selections,
                                canDelete: canDelete,
                              ),
                            ],
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          )
          .whenComplete(stopWatching);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '无法读取服务设置，请重试。',
                'Could not read service settings. Try again.',
              ),
            ),
          ),
        );
      }
    }
  }
}
