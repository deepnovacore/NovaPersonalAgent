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

  /// [focusThinking] opens the page with its thinking row picked out.
  Future<void> _chooseConversationModel([
    BuildContext? pageContext,
    bool focusThinking = false,
  ]) async {
    final host = agentCore;
    if (host == null || host.busy) {
      // Said, never swallowed: a tap that does nothing reads as broken.
      final why = _chatModelBlock;
      if (why != null && mounted) {
        NovaFloatingNotice.show(
          pageContext ?? context,
          title: why,
          tone: NovaNoticeTone.info,
        );
      }
      return;
    }
    try {
      await showLocalModelSettings(
        pageContext ?? context,
        host.settings,
        language: language,
        focusThinking: focusThinking,
      );
      if (mounted) {
        _update(() => _modelRevision++);
        profileGeneration?.wake();
        unawaited(_diary?.check());
      }
    } catch (_) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: _t(
            '模型设置暂时读不到，再试一次？',
            'I can’t read the model settings right now. Try again?',
          ),
          tone: NovaNoticeTone.error,
        );
      }
    }
  }

  /// The conversation model as people name it: the provider, and the model.
  /// Null when nothing is chosen, which is the trial model once a code has
  /// been redeemed.
  Future<(String, String)?> _conversationInUse() async {
    final settings = agentCore?.settings;
    if (settings == null) return null;
    Map<String, dynamic>? draft;
    try {
      // A signed-in ChatGPT account is what the conversation uses first,
      // whatever API draft is left behind it.
      final account = await settings.chatGpt.active();
      final accountModel = account?['model'] as String? ?? '';
      if (account != null) {
        return ('ChatGPT', accountModel.isEmpty ? 'ChatGPT' : accountModel);
      }
      draft = await settings.readConversationDraft();
    } catch (_) {
      return null;
    }
    final model = draft?['model'] as String? ?? '';
    if (draft == null || model.isEmpty) return null;
    final protocol = draft['protocol'] as String?;
    if (protocol == ModelProtocol.local.name) {
      return (_t('本机', 'On this device'), model);
    }
    if (protocol == ModelProtocol.chatgptResponses.name) {
      return ('ChatGPT', model);
    }
    final endpoint = draft['endpoint'] as String? ?? '';
    // The saved provider names it best (「DeepSeek 账号」 as the key page
    // says), then the preset of its address, then the address itself.
    final credential = draft['credentialId'] as String?;
    try {
      final saved = await LocalModelSettingsBackend(settings).savedProviders();
      final match =
          saved.where((p) => p.id == credential).firstOrNull ??
          saved.where((p) => p.endpoint == endpoint).firstOrNull;
      if (match != null) return (match.labelFor(language), model);
    } catch (_) {
      // Falls back to the address below.
    }
    final preset = ModelPreset.forEndpoint(endpoint);
    final provider = preset == null
        ? (Uri.tryParse(endpoint)?.host ?? endpoint)
        : language == 'zh'
        ? preset.name
        : (preset.nameEn ?? preset.name);
    return (provider, model);
  }

  Future<void> _readConversationLabel() async {
    final inUse = await _conversationInUse();
    final label =
        inUse?.$2 ??
        (_canUseExperience && _experienceEnrolled == true
            ? _t('体验模型', 'Trial model')
            : null);
    if (mounted && label != _conversationModelLabel) {
      _conversationModelLabel = label;
      _settingsChanges.changed();
    }
  }

  /// What the 「通话」, 「朗读」 and 「语音识别」 rows say they use, read from
  /// the saved voice settings. A row not on the phone's own voice says when
  /// that voice is ready, and 「自动朗读开」 joins the reading row when it is
  /// on. Recognition with nothing saved falls back to the offline pack, so
  /// it says that rather than 「未设置」 once the pack is here.
  Future<(String, String, String)> _voiceNotes(
    LocalModelManager? localModels,
  ) async {
    VoiceConfiguration? voice;
    try {
      voice = await voiceSettings.readDraft();
    } catch (_) {}
    var packReady = false;
    try {
      packReady =
          localModels != null &&
          OfflineVoiceAutoEnable.pack.every(localModels.installed);
    } catch (_) {}
    var (call, read) = voiceSummary(voice, language);
    var dictation = voice == null
        ? (packReady ? _t('本地离线', 'On-device') : _t('未设置', 'Not set up'))
        : speechProviderLabel(voice.asrProvider, asr: true, language: language);
    final available = _t('本地离线可用', 'on-device available');
    if (packReady && voice != null) {
      // A call already using part of the phone's voice needs no hint.
      final callUsesPhone =
          callModeOf(voice) != CallMode.realtime &&
          (voice.asrProvider == SpeechProvider.local ||
              voice.ttsProvider == SpeechProvider.local);
      if (!callUsesPhone) call = '$call · $available';
      if (voice.ttsProvider != SpeechProvider.local) {
        read = '$read · $available';
      }
      if (voice.asrProvider != SpeechProvider.local) {
        dictation = '$dictation · $available';
      }
    }
    if (AutoRead.enabled.value) {
      read = _t('$read · 自动朗读开', '$read · reads replies');
    }
    return (call, read, dictation);
  }

  /// The on-device chat model list, opened straight from the chat when no
  /// model is set up. Falls back to the model services page when this phone
  /// runs none of them.
  Future<void> _openLocalChatModels() async {
    final settings = agentCore?.settings;
    final localModels = await LocalRuntime.instance.manager();
    final fits =
        localModels != null &&
        localChatModelRows(localModels).any((id) {
          final model = localModels.catalog.find(id);
          return model != null &&
              localModels.fit(model) != LocalModelFit.unsupported;
        });
    if (!mounted) return;
    if (settings == null || !fits) return _modelServices();
    await Navigator.of(context).push<void>(
      CupertinoPageRoute(
        builder: (_) => LocalChatModelsPage(
          manager: localModels,
          settings: settings,
          selections: SettingsLocalModelSelections(
            model: settings,
            voice: voiceSettings,
          ),
          canDelete: () =>
              agentCore?.busy != true &&
              phoneVoice?.active != true &&
              phoneVoice?.connecting != true,
          blocked: () => _chatModelBlock,
          language: language,
        ),
      ),
    );
    if (mounted) {
      _update(() => _modelRevision++);
      unawaited(_readOnDevice());
    }
  }

  Future<void> _modelServices() async {
    final settings = agentCore?.settings ?? ModelSettings();
    try {
      var support = await settings.readSupportDraft();
      // Null off iOS and Android: the on-device group is not shown at all
      // there. Chat rows appear where this phone runs its default chat model.
      final localModels = await LocalRuntime.instance.manager();
      final chatModel = localModels?.catalog.find(
        localModels.target.defaultLlmId,
      );
      final localChat =
          localModels != null &&
          chatModel != null &&
          localModels.runsHere(chatModel);
      var voiceNotes = await _voiceNotes(localModels);
      var localInUse = await localChatModelInUse(settings);
      // Read before the push, so the status card is there on the first
      // frame. Only someone with a redeemed code has two models to choose
      // between, so only they get the card.
      final trial = _canUseExperience && await _experienceSession.enrolled();
      var inUse = await _conversationInUse();
      Future<int> keyCount() async {
        try {
          return (await LocalModelSettingsBackend(
            settings,
          ).savedProviders()).length;
        } catch (_) {
          return 0;
        }
      }

      var keys = await keyCount();
      var reverting = false;
      // One entry when the phone runs at least one model; otherwise the
      // single row that says why not stays inline.
      final localChatFits =
          localModels != null &&
          localChatModelRows(localModels).any((id) {
            final model = localModels.catalog.find(id);
            return model != null &&
                localModels.fit(model) != LocalModelFit.unsupported;
          });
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
      AutoRead.enabled.addListener(voiceSaved);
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
        AutoRead.enabled.removeListener(voiceSaved);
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
                    final notes = await _voiceNotes(localModels);
                    if (context.mounted) update(() => voiceNotes = notes);
                  };
                  return NovaPage(
                    title: _t('模型服务', 'Model services'),
                    body: ListView(
                      padding: const EdgeInsets.fromLTRB(4, 20, 4, 28),
                      children: [
                        if (trial)
                          _ModelStatusCard(
                            key: const ValueKey('modelServices.status'),
                            language: language,
                            inUse: inUse,
                            busy: agentCore?.busy == true,
                            onRevert: () async {
                              // A second tap before the card redraws must
                              // not clear twice.
                              if (reverting) return;
                              reverting = true;
                              Future<void> reread() async {
                                final now = await _conversationInUse();
                                if (mounted) {
                                  _update(() => _modelRevision++);
                                  unawaited(_readConversationLabel());
                                }
                                if (context.mounted) {
                                  update(() => inUse = now);
                                }
                              }

                              final ok = await revertToTrialModel(
                                context,
                                settings,
                                language: language,
                                onChanged: () => unawaited(reread()),
                              );
                              // The card drops its button now, before the
                              // re-read lands, so a second tap finds nothing.
                              if (ok && context.mounted) {
                                update(() => inUse = null);
                              }
                              reverting = false;
                              if (!ok && context.mounted) {
                                NovaFloatingNotice.show(
                                  context,
                                  title: _t(
                                    '没能改回，请重试。',
                                    'Could not switch back. Try again.',
                                  ),
                                  tone: NovaNoticeTone.error,
                                );
                              }
                            },
                          ),
                        _settingGroup(
                          context,
                          _t('模型与服务', 'Models and services'),
                          [
                            // Keys are the way to a model, so they live here.
                            (
                              'credentials',
                              _t('密钥', 'Keys'),
                              LucideIcons.keyRound,
                            ),
                            (
                              'chat_model',
                              _t('对话模型', 'Conversation model'),
                              LucideIcons.messageCircle,
                            ),
                            // Memory and the diary follow the chat model; the
                            // row stays only while an older separate model is
                            // still saved, so it can be set back.
                            if (support != null)
                              (
                                'support_model',
                                _t('记忆生成', 'Memory writing'),
                                LucideIcons.sparkles,
                              ),
                            ('call', _t('通话', 'Calls'), LucideIcons.phone),
                            (
                              'read',
                              _t('朗读', 'Read aloud'),
                              LucideIcons.volume2,
                            ),
                            (
                              'dictation',
                              _t('语音识别', 'Speech to text'),
                              LucideIcons.mic,
                            ),
                          ],
                          subtitles: {
                            if (support != null)
                              'support_model': _t(
                                '独立配置 · ${support!['model']}',
                                'Separate model · ${support!['model']}',
                              ),
                            'call': voiceNotes.$1,
                            'read': voiceNotes.$2,
                            'dictation': voiceNotes.$3,
                            // Without the card, the row says what is in use.
                            'chat_model':
                                _chatModelBlock ??
                                (trial || inUse == null
                                    ? ''
                                    : '${inUse!.$1} · ${inUse!.$2}'),
                          }..removeWhere((_, v) => v.isEmpty),
                          details: {
                            if (keys > 0)
                              'credentials': _t(
                                '$keys 个服务商',
                                '$keys providers',
                              ),
                          },
                          onSelected: (choice) async {
                            try {
                              switch (choice) {
                                case 'credentials':
                                  await _openSetting('credentials');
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
                                case 'call':
                                  await _voiceSettings();
                                case 'read':
                                  await _readAloudSettings();
                                case 'dictation':
                                  await _dictationSettings();
                              }
                              final next = await settings.readSupportDraft();
                              final notes = await _voiceNotes(localModels);
                              final local = await localChatModelInUse(settings);
                              final now = await _conversationInUse();
                              final count = await keyCount();
                              if (mounted) unawaited(_readConversationLabel());
                              if (context.mounted) {
                                update(() {
                                  support = next;
                                  voiceNotes = notes;
                                  localInUse = local;
                                  inUse = now;
                                  keys = count;
                                });
                              }
                            } catch (_) {
                              if (context.mounted) {
                                NovaFloatingNotice.show(
                                  context,
                                  title: _t(
                                    '无法读取服务设置，请重试。',
                                    'Could not read service settings. Try again.',
                                  ),
                                  tone: NovaNoticeTone.error,
                                );
                              }
                            }
                          },
                        ),
                        if (localModels != null)
                          NovaSection(
                            key: const ValueKey('modelServices.local'),
                            header: localChat
                                ? _t(
                                    '离线语音与本地对话',
                                    'Offline voice and on-device chat',
                                  )
                                : _t('离线语音', 'Offline voice'),
                            surface: Nova.sheetCell,
                            footer: localChat
                                ? _t(
                                    '本地模型只陪聊，要办的事仍用云端模型。',
                                    'On-device models only chat; tasks still use a cloud model.',
                                  )
                                : null,
                            children: [
                              LocalModelRow.voicePack(
                                localModels,
                                language: language,
                                selections: selections,
                                canDelete: canDelete,
                              ),
                              if (localChat && localChatFits)
                                NovaTile(
                                  key: const ValueKey('localModels.chatModels'),
                                  surface: Nova.sheetCell,
                                  leading: NovaIconTile(LucideIcons.cpu),
                                  title: _t('本地对话模型', 'On-device chat models'),
                                  subtitle: Text(
                                    localChatModelsSummary(
                                      localModels,
                                      localInUse,
                                      language,
                                    ),
                                  ),
                                  trailing: Icon(
                                    LucideIcons.chevronRight,
                                    size: 18,
                                    color: Nova.tertiary,
                                  ),
                                  onTap: () async {
                                    await Navigator.of(context).push<void>(
                                      CupertinoPageRoute(
                                        builder: (_) => LocalChatModelsPage(
                                          manager: localModels,
                                          settings: settings,
                                          selections: selections,
                                          canDelete: canDelete,
                                          blocked: () => _chatModelBlock,
                                          language: language,
                                        ),
                                      ),
                                    );
                                    final now = await localChatModelInUse(
                                      settings,
                                    );
                                    final chosen = await _conversationInUse();
                                    if (mounted) {
                                      _update(() => _modelRevision++);
                                      unawaited(_readOnDevice());
                                      unawaited(_readConversationLabel());
                                    }
                                    if (context.mounted) {
                                      update(() {
                                        localInUse = now;
                                        inUse = chosen;
                                      });
                                    }
                                  },
                                )
                              else if (localChat)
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
        NovaFloatingNotice.show(
          context,
          title: _t(
            '无法读取服务设置，请重试。',
            'Could not read service settings. Try again.',
          ),
          tone: NovaNoticeTone.error,
        );
      }
    }
  }
}

/// The top of 模型服务 for someone with a redeemed code: which model the
/// conversation is on, and, when it is their own, the way back to the trial
/// model. The switch happens at once and is undone from the notice.
class _ModelStatusCard extends StatelessWidget {
  const _ModelStatusCard({
    super.key,
    required this.language,
    required this.inUse,
    required this.busy,
    required this.onRevert,
  });
  final String language;

  /// The provider and model chosen; null is the trial model.
  final (String, String)? inUse;
  final bool busy;
  final VoidCallback onRevert;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final own = inUse;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Nova.sheetCell,
          borderRadius: BorderRadius.circular(NovaRadius.panel),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    _t('正在使用', 'In use'),
                    style: NovaText.caption.copyWith(color: Nova.tertiary),
                  ),
                  const SizedBox(width: 6),
                  NovaStatusChip(
                    own == null ? _t('体验模型', 'Trial') : _t('自选', 'Your pick'),
                    tone: own == null ? NovaTone.success : NovaTone.active,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                own == null
                    ? _t('体验模型', 'Trial model')
                    : '${own.$1} · ${own.$2}',
                style: NovaText.heading,
              ),
              if (own != null) ...[
                const SizedBox(height: 10),
                FilledButton.tonal(
                  key: const ValueKey('modelServices.revert'),
                  onPressed: busy ? null : onRevert,
                  child: Text(_t('改回体验模型', 'Back to the trial model')),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
