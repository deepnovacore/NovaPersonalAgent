// Contract shared by the avatar relay, the sync decorator and the call UI.
// Wire format and alignment rules: see PROTOCOL.md in this directory.
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/painting.dart' show ImageProvider;
import 'package:flutter/widgets.dart' show Widget;

/// One chunk of assistant speech sent to the relay. PCM16 LE mono.
class AvatarAudioChunk {
  const AvatarAudioChunk({
    required this.epoch,
    required this.offsetMs,
    required this.sampleRate,
    required this.pcm,
  });

  /// Bumped on every interruption; stale frames carry an older epoch.
  final int epoch;

  /// Start of this chunk on the epoch audio timeline: cumulative milliseconds
  /// of assistant audio sent since the epoch began (silence is not counted).
  final int offsetMs;
  final int sampleRate;
  final Uint8List pcm;

  int get durationMs => pcm.length ~/ 2 * 1000 ~/ sampleRate;
}

/// One rendered avatar frame. [tMs] is on the same epoch audio timeline as
/// [AvatarAudioChunk.offsetMs]; the frame is due when the audio at [tMs] plays.
class AvatarFrame {
  const AvatarFrame({
    required this.epoch,
    required this.tMs,
    required this.jpeg,
    required this.width,
    required this.height,
    this.mediaMs,
    this.sequence,
    this.mode,
    this.audioEndMs,
    this.alphaPng,
    this.nativeTextureId,
  });
  final int epoch, tMs, width, height;
  final int? mediaMs, sequence, audioEndMs;
  final String? mode;
  final Uint8List jpeg;
  final int? nativeTextureId;

  /// White RGB with foreground opacity in the PNG alpha channel; same identity.
  final Uint8List? alphaPng;
}

sealed class AvatarRelayEvent {
  const AvatarRelayEvent();
}

/// Relay accepted the session and the avatar worker is ready to render.
final class AvatarRelayReady extends AvatarRelayEvent {
  const AvatarRelayReady({
    this.continuous = false,
    this.alpha = false,
    this.mattingControl = false,
    this.character,
  });
  final bool continuous, alpha, mattingControl;

  /// Renderer character verified by the relay, when it reports one.
  final String? character;
}

class AvatarMattingState {
  const AvatarMattingState({
    this.available = false,
    this.enabled = false,
    this.ready = false,
  });
  final bool available, enabled, ready;
}

final class AvatarRelayMatting extends AvatarRelayEvent {
  const AvatarRelayMatting(this.state);
  final AvatarMattingState state;
}

final class AvatarRelayFrame extends AvatarRelayEvent {
  const AvatarRelayFrame(this.frame);
  final AvatarFrame frame;
}

/// The avatar cannot keep up or went away; the call continues voice-only.
final class AvatarRelayDegraded extends AvatarRelayEvent {
  const AvatarRelayDegraded(this.reason);
  final String reason;
}

final class AvatarRelayClosed extends AvatarRelayEvent {
  const AvatarRelayClosed(this.reason);
  final String reason;
}

/// Transport to the avatar gateway. Phase 1 is WebSocket; phase 2 may be
/// WebRTC behind the same interface.
abstract interface class AvatarRelay {
  Stream<AvatarRelayEvent> get events;
  Future<void> connect();

  /// Fire and forget; never throws after [close].
  void sendAudio(AvatarAudioChunk chunk);

  /// Tell the relay to drop everything for epochs older than [newEpoch].
  void interrupt(int newEpoch);

  /// false stops generation on the GPU; true resumes it.
  void setAvatarEnabled(bool enabled);
  Future<void> close();
}

/// Optional continuous-media capabilities; legacy test relays remain valid.
abstract interface class ContinuousAvatarRelay {
  void sendMicrophone(Uint8List pcm);
  void sendCamera(Uint8List jpeg, int width, int height);
  void played(int epoch, int sequence);
  void setCameraEnabled(bool enabled);
}

abstract interface class MattingAvatarRelay {
  void setMattingEnabled(bool enabled);
}

abstract interface class ReconnectableAvatarRelay {
  Future<void> reconnect();
}

enum AvatarCallPhase { connecting, live, recovering, voiceOnly, failed, ended }

enum AvatarTurnRole { user, nova }

class AvatarTurn {
  const AvatarTurn({
    required this.id,
    required this.role,
    required this.text,
    this.isFinal = false,
    this.interrupted = false,
    this.spokenChars,
  });
  final String id, text;
  final AvatarTurnRole role;
  final bool isFinal;

  /// The turn was cut off by the user.
  final bool interrupted;

  /// For an interrupted nova turn: how many leading characters were actually
  /// played. The rest renders struck through. null means all of [text].
  final int? spokenChars;
}

enum AvatarPerformanceRoute { relay }

enum AvatarVoiceRoute { realtime }

typedef AvatarCallMode = ({
  AvatarPerformanceRoute? avatar,
  AvatarVoiceRoute? voice,
});

/// Numeric diagnostics scoped to one call.
class AvatarSyncStats {
  const AvatarSyncStats({
    required this.delayMs,
    required this.fps,
    this.route = AvatarPerformanceRoute.relay,
    this.firstFrameMs,
    this.bufferedFrames = 0,
    this.receivedFrames = 0,
    this.submittedFrames = 0,
    this.droppedFrames = 0,
  });

  /// Current playback delay D that audio is held back for the video.
  final int delayMs;
  final double fps;
  final AvatarPerformanceRoute route;
  final int? firstFrameMs;
  final int bufferedFrames, receivedFrames, submittedFrames, droppedFrames;
}

/// Character look delivered by the manifest. Both images may be absent; the
/// UI must then draw a neutral placeholder.
class AvatarLook {
  const AvatarLook({
    required this.name,
    this.portrait,
    this.wallpaper,
    this.accentArgb = 0xFF4FD1B8,
  });
  final String name;
  final ImageProvider? portrait, wallpaper;
  final int accentArgb;
}

/// What the call page reads and drives. Implemented by the sync layer; the UI
/// is tested against a fake. The UI never touches sockets or providers.
abstract interface class AvatarCallState {
  AvatarLook get look;
  ValueListenable<AvatarCallPhase> get phase;
  ValueListenable<AvatarCallMode> get mode;

  /// Latest frame whose time is due at the audio playhead; null before the
  /// first frame, then the UI shows the portrait.
  ValueListenable<AvatarFrame?> get frame;
  ValueListenable<List<AvatarTurn>> get turns;
  ValueListenable<Duration> get elapsed;
  ValueListenable<bool> get micMuted;
  ValueListenable<bool> get userCameraOn;

  /// nova camera. false means voice-only: audio plays immediately.
  ValueListenable<bool> get novaVideoOn;
  ValueListenable<AvatarMattingState> get matting;
  ValueListenable<bool> get mattingRequested;
  void setMattingEnabled(bool enabled);

  /// Null when diagnostics are hidden or the call has ended.
  ValueListenable<AvatarSyncStats?> get stats;

  void setMicMuted(bool muted);
  void setUserCamera(bool on);
  void setNovaVideo(bool on);
  Future<void> hangUp();
}

/// A call whose avatar video is rendered natively (TRTC) instead of through
/// [AvatarCallState.frame]. The page shows [buildVideo] while [videoReady].
abstract interface class AvatarVideoSurface {
  ValueListenable<bool> get videoReady;
  Widget buildVideo();
}
