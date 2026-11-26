part of 'app.dart';

/// Model and model-service pages of the standalone shell.
extension _ModelRoutes on _WorkbenchShellState {
  Future<void> _chooseConversationModel([BuildContext? pageContext]) async {
    final host = agentCore;
    if (host == null || host.busy) return;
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

  Future<void> _modelServices() async {
    final settings = agentCore?.settings ?? ModelSettings();
    try {
      var support = await settings.readSupportDraft();
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        CupertinoPageRoute(
          builder: (context) => StatefulBuilder(
            builder: (context, update) => Scaffold(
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
                      ('voice', _t('语音服务', 'Voice services'), LucideIcons.mic),
                    ],
                    subtitles: {
                      'support_model': support == null
                          ? _t('跟随对话模型', 'Follow chat model')
                          : _t(
                              '独立配置 · ${support!['model']}',
                              'Separate model · ${support!['model']}',
                            ),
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
                        if (context.mounted) update(() => support = next);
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
                ],
              ),
            ),
          ),
        ),
      );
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
