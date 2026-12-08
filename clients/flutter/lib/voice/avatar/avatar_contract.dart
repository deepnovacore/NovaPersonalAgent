// Contract between an avatar call (rtc/) and the call UI.
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/painting.dart' show ImageProvider;
import 'package:flutter/widgets.dart' show Widget;

class AvatarMattingState {
  const AvatarMattingState({
    this.available = false,
    this.enabled = false,
    this.ready = false,
  });
  final bool available, enabled, ready;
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

/// What the call page reads and drives. Implemented by the TRTC call; the UI
/// is tested against a fake. The UI never touches sockets or providers.
abstract interface class AvatarCallState {
  AvatarLook get look;
  ValueListenable<AvatarCallPhase> get phase;
  ValueListenable<AvatarCallMode> get mode;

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

/// A call whose avatar video is rendered natively (TRTC). The page shows
/// [buildVideo] while [videoReady], the portrait otherwise.
abstract interface class AvatarVideoSurface {
  ValueListenable<bool> get videoReady;
  Widget buildVideo();
}
