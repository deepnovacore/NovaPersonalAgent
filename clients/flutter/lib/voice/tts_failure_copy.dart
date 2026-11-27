/// User-facing text for speech-synthesis failure codes, shared by the voice
/// settings preview and the call panel. Returns null for unrelated codes.
String? ttsFailureText(
  String? code,
  String Function(String zh, String en) t,
) => switch (code) {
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
