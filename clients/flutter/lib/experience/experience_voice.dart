// Calls, dictation and read-aloud for a redeemed code with no voice service of
// its own. Built in memory per use: the short-lived token is never saved.
import '../agent_core/model_client.dart' show AgentFailure;
import '../voice/voice_settings.dart';
import 'experience_session.dart';

const experienceVoiceBase = 'https://api.deepnovacore.com/nearside/beta/v1';
const experienceRealtimeEndpoint =
    'wss://api.deepnovacore.com/nearside/beta/v1/realtime';

/// The gateway's configuration for [slot]; null when this phone holds no
/// code. A code the gateway no longer honours throws `experience_inactive`,
/// and a gateway that cannot answer now throws `experience_busy`, so neither
/// reads as "set up your own service".
Future<VoiceConfiguration?> experienceVoice(
  ExperienceSession session,
  VoiceSlot slot,
) async {
  try {
    final key = await session.token(
      await session.enrolledTester(),
      switch (slot) {
        VoiceSlot.call => 'realtime',
        VoiceSlot.dictation => 'asr',
        VoiceSlot.speech => 'tts',
      },
    );
    const base = VoiceConfiguration();
    return switch (slot) {
      VoiceSlot.call => base.copyWith(
        integrated: VoiceServiceConfiguration(
          endpoint: experienceRealtimeEndpoint,
          model: 'qwen-audio-3.0-realtime-flash',
          voice: 'longanqian',
          key: key,
        ),
      ),
      VoiceSlot.dictation => base.copyWith(
        asrProvider: SpeechProvider.openaiCompatible,
        asr: VoiceServiceConfiguration(
          endpoint: experienceVoiceBase,
          model: 'qwen3-asr-flash',
          key: key,
        ),
      ),
      VoiceSlot.speech => base.copyWith(
        ttsProvider: SpeechProvider.openaiCompatible,
        tts: VoiceServiceConfiguration(
          endpoint: experienceVoiceBase,
          model: 'qwen3-tts-flash',
          voice: 'Cherry',
          key: key,
        ),
      ),
    };
  } on ExperienceFailure catch (failure) {
    switch (failure.code) {
      // No code, a paused one, or an older gateway that does not know the
      // voice scopes.
      case 'enrollment_required' ||
          'paused' ||
          'cancelled' ||
          'invalid_request':
        return null;
      case 'enrollment_inactive' || 'invalid_installation':
        throw const AgentFailure('experience_inactive');
      default:
        throw const AgentFailure('experience_busy');
    }
  }
}

/// Whether a call's [config] is the gateway's rather than the user's own.
bool isExperienceCall(VoiceConfiguration config) =>
    config.pipeline == VoicePipeline.integrated &&
    config.integrated.endpoint == experienceRealtimeEndpoint;
