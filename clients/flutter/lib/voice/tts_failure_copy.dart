/// User-facing text for speech-synthesis failure codes, shared by the voice
/// settings preview and the call panel. Returns null for unrelated codes.
String? ttsFailureText(
  String? code,
  String Function(String zh, String en) t,
) => switch (code) {
  // The experience gateway's own refusals.
  'experience_quota_exhausted' => t(
    '今天的体验朗读字数用完了，明天恢复；也可以在语音设置里填自己的服务。',
    'Today’s trial read-aloud allowance is used up. It comes back tomorrow, or add your own service in voice settings.',
  ),
  'experience_busy' => t(
    '体验朗读现在有点忙，过一会儿再试。',
    'Trial read-aloud is busy right now. Try again in a moment.',
  ),
  'experience_inactive' => t(
    '体验码已失效，朗读用不了了。可以在语音设置里填自己的服务。',
    'The trial code is no longer active, so read-aloud is off. You can add your own service in voice settings.',
  ),
  'tts_auth_failed' => t(
    '密钥无效或已被撤销，请重新配置密钥。',
    'The key is invalid or revoked. Configure the key again.',
  ),
  'tts_quota_exceeded' => t(
    '语音合成额度已用完，请检查账户额度或密钥的额度上限。',
    'Speech synthesis quota is used up. Check your account or key credit limit.',
  ),
  'tts_model_unavailable' => t(
    '这个账户用不了所选模型，请换一个模型。',
    'This account can’t use the selected model. Pick another model.',
  ),
  'tts_voice_not_found' => t(
    '所选声音不存在或已下线，请换一个声音。',
    'The selected voice no longer exists. Pick another voice.',
  ),
  'tts_rate_limited' => t(
    '语音合成请求太频繁，请稍后重试。',
    'Too many speech synthesis requests. Try again shortly.',
  ),
  'tts_request_rejected' => t(
    '语音合成服务拒绝了这段文字，请重试或换一个模型。',
    'The speech service rejected this text. Retry or pick another model.',
  ),
  'speech_request_failed' || 'speech_timeout' || 'tts_timeout' => t(
    '无法连接语音服务，请检查网络后重试。',
    'Cannot reach the speech service. Check your connection and retry.',
  ),
  _ => null,
};
