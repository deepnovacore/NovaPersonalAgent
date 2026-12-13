part of 'app.dart';

/// Model and model-service pages of the standalone shell.
extension _ModelRoutes on _WorkbenchShellState {
  /// The chat voice row's state: the saved choice, the model it runs on now
  /// and whether a Gemini key makes the recommended model available.
  Future<(VoiceChoice, String?, bool)> _chatVoiceState(
    ModelSettings settings,
  ) async {
    try {
      final (choice, gemini, route) = await (
        settings.readVoiceChoice(),
        settings.hasGeminiKey(),
        settings.readForPurpose(ModelPurpose.voice),
      ).wait;
      return (choice, route?.model, gemini);
    } catch (_) {
      return (VoiceChoice.auto, null, false);
    }
  }

  String _chatVoiceSubtitle((VoiceChoice, String?, bool) state) {
    final (choice, model, _) = state;
    final running = model == recommendedVoiceModel
        ? 'Gemini 4 Hydrogen'
        : (model ?? _t('跟随对话模型', 'Follows the chat model'));
    return switch (choice) {
      VoiceChoice.auto => _t('自动 · $running', 'Automatic · $running'),
      _ => running,
    };
  }

  Future<void> _chooseChatVoice(
    BuildContext context,
    ModelSettings settings,
    (VoiceChoice, String?, bool) state,
  ) async {
    final (choice, _, gemini) = state;
    final picked = await showChoiceSheet<VoiceChoice>(
      context,
      title: _t('主对话语气', 'Chat voice'),
      language: language,
      current: choice,
      recommended: [
        (VoiceChoice.auto, _t('自动（推荐）', 'Automatic (recommended)')),
      ],
      options: [
        if (gemini || choice == VoiceChoice.gemini)
          (
            VoiceChoice.gemini,
            _t('Gemini 4 Hydrogen（推荐）', 'Gemini 4 Hydrogen (recommended)'),
          ),
        (VoiceChoice.conversation, _t('跟随对话模型', 'Follow the chat model')),
      ],
      footnote: _t(
        '定时任务、主动消息、日记等进对话的文字，用它按$_assistantName的口吻来写。自动时，有 Gemini 密钥就用 Gemini 4 Hydrogen。',
        'Writes what reaches the chat from scheduled tasks, proactive messages and the diary in $_assistantName\'s voice. Automatic uses Gemini 4 Hydrogen when a Gemini key is saved.',
      ),
    );
    if (picked == null || picked == choice) return;
    await settings.saveVoiceChoice(picked);
  }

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
  /// [saved] is the saved providers when the caller has already asked for
  /// them, so they are read once.
  Future<(String, String)?> _conversationInUse({
    Future<List<SavedProvider>>? saved,
  }) async {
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
      final providers =
          await (saved ?? LocalModelSettingsBackend(settings).savedProviders());
      final match =
          providers.where((p) => p.id == credential).firstOrNull ??
          providers.where((p) => p.endpoint == endpoint).firstOrNull;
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
        (!_canUseExperience || _experienceEnrolled != true
            ? null
            : _experiencePaused
            ? _t('体验模型已停用', 'Trial paused')
            : _t('体验模型', 'Trial model'));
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
      novaRoute(
        (_) => LocalChatModelsPage(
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
    Future<int> keyCount([Future<List<SavedProvider>>? saved]) async {
      try {
        return (await (saved ??
                LocalModelSettingsBackend(settings).savedProviders()))
            .length;
      } catch (_) {
        return 0;
      }
    }

    try {
      // Read before the push: what decides the page's layout, each quick.
      // Null off iOS and Android: the on-device group is not shown at all
      // there. Chat rows appear where this phone runs its default chat model.
      // Only someone with a redeemed code has two models to choose between,
      // so only they get the status card.
      final (localModels, enrolled, paused) = await (
        LocalRuntime.instance.manager(),
        _canUseExperience ? _experienceSession.enrolled() : Future.value(false),
        _experienceSession.paused(),
      ).wait;
      final trial = enrolled;
      var trialPaused = trial && paused;
      // Read after the push and filled in when here: each goes through the
      // saved keys, one whole keychain read at a time, and together they
      // held the tap for over a second on a phone.
      Map<String, dynamic>? support;
      // The chat voice row: the saved choice, the model it runs on and
      // whether a Gemini key makes the recommended model available.
      (VoiceChoice, String?, bool) chatVoice = (VoiceChoice.auto, null, false);
      var voiceNotes = ('', '', '');
      String? localInUse;
      (String, String)? inUse;
      var keys = 0;
      // False until the first reload is here: the trial card and the
      // on-device summary say nothing rather than something wrong.
      var loaded = false;
      // Only the latest reload is kept, so an earlier one finishing late does
      // not put back what was just changed.
      var reloads = 0;
      // Set once the page is built; redraws it.
      void Function()? redraw;
      Future<void> reload() async {
        final generation = ++reloads;
        // Read once, for the conversation row and the key count alike.
        final saved = LocalModelSettingsBackend(settings).savedProviders();
        final (next, notes, local, now, count, voiced) = await (
          settings.readSupportDraft(),
          _voiceNotes(localModels),
          localChatModelInUse(settings),
          _conversationInUse(saved: saved),
          keyCount(saved),
          _chatVoiceState(settings),
        ).wait;
        if (generation != reloads) return;
        loaded = true;
        support = next;
        voiceNotes = notes;
        localInUse = local;
        inUse = now;
        keys = count;
        chatVoice = voiced;
        redraw?.call();
      }

      final chatModel = localModels?.catalog.find(
        localModels.target.defaultLlmId,
      );
      final localChat =
          localModels != null &&
          chatModel != null &&
          localModels.runsHere(chatModel);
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
      void coreChanged() => redraw?.call();
      final core = agentCore?..addListener(coreChanged);
      // Pausing, resuming or an Undo from the notice redraws the card.
      void Function()? trialChanged;
      final trialChanges = ExperienceSession.changed.listen(
        (_) => trialChanged?.call(),
      );
      void stopWatching() {
        unawaited(trialChanges.cancel());
        VoiceSettings.saved.removeListener(voiceSaved);
        AutoRead.enabled.removeListener(voiceSaved);
        core?.removeListener(coreChanged);
        unawaited(packChanges?.cancel());
      }

      if (!mounted) {
        stopWatching();
        return;
      }
      var open = true;
      void unreadable() {
        if (!mounted || !open) return;
        NovaFloatingNotice.show(
          context,
          title: _t(
            '无法读取服务设置，请重试。',
            'Could not read service settings. Try again.',
          ),
          tone: NovaNoticeTone.error,
        );
      }

      unawaited(reload().catchError((Object _) => unreadable()));
      await Navigator.of(context)
          .push<void>(
            novaRoute(
              (context) => StatefulBuilder(
                builder: (context, update) {
                  redraw = () {
                    if (context.mounted) update(() {});
                  };
                  refreshVoice = () async {
                    final notes = await _voiceNotes(localModels);
                    if (context.mounted) update(() => voiceNotes = notes);
                  };
                  trialChanged = () async {
                    final paused = await _experienceSession.paused();
                    if (mounted && paused == false) {
                      // A turn that failed for the pause can be sent again.
                      _update(() {
                        if (agentCore?.error == 'experience_paused') {
                          agentCore?.error = null;
                        }
                      });
                    }
                    if (context.mounted) update(() => trialPaused = paused);
                  };
                  Future<void> setPaused(bool pause) async {
                    final ok = await setTrialPaused(
                      context,
                      _experienceSession,
                      pause: pause,
                      language: language,
                    );
                    if (!ok && context.mounted) {
                      NovaFloatingNotice.show(
                        context,
                        title: _t('没能保存，请重试。', 'Could not save. Try again.'),
                        tone: NovaNoticeTone.error,
                      );
                    }
                  }

                  return NovaPage(
                    title: _t('模型服务', 'Model services'),
                    body: ListView(
                      padding: const EdgeInsets.fromLTRB(4, 20, 4, 28),
                      children: [
                        if (trial && loaded)
                          TrialStatusCard(
                            key: const ValueKey('modelServices.status'),
                            language: language,
                            inUse: inUse,
                            paused: trialPaused,
                            busy: agentCore?.busy == true,
                            onPause: () => unawaited(setPaused(true)),
                            onResume: () => unawaited(setPaused(false)),
                            onAddKey: () =>
                                unawaited(_openSetting('credentials')),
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
                            (
                              'voice_model',
                              _t('主对话语气', 'Chat voice'),
                              LucideIcons.feather,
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
                            'voice_model': _chatVoiceSubtitle(chatVoice),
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
                                case 'voice_model':
                                  await _chooseChatVoice(
                                    context,
                                    settings,
                                    chatVoice,
                                  );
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
                              await reload();
                              if (mounted) unawaited(_readConversationLabel());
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
                                    loaded
                                        ? localChatModelsSummary(
                                            localModels,
                                            localInUse,
                                            language,
                                          )
                                        : '',
                                  ),
                                  trailing: Icon(
                                    LucideIcons.chevronRight,
                                    size: 18,
                                    color: Nova.tertiary,
                                  ),
                                  onTap: () async {
                                    await Navigator.of(context).push<void>(
                                      novaRoute(
                                        (_) => LocalChatModelsPage(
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
          .whenComplete(() {
            open = false;
            stopWatching();
          });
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
