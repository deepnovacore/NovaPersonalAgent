// The slice of the TRTC SDK the avatar call uses, behind an interface so the
// call logic is tested without native code. One engine owns the SDK singleton
// from enter() until leave() completes.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:tencent_rtc_sdk/trtc_cloud.dart';
import 'package:tencent_rtc_sdk/trtc_cloud_def.dart';
import 'package:tencent_rtc_sdk/trtc_cloud_listener.dart';
import 'package:tencent_rtc_sdk/trtc_cloud_video_view.dart';

import 'rtc_call_api.dart';

sealed class RtcEngineEvent {
  const RtcEngineEvent();
}

/// [result] > 0 is the time to enter in ms; <= 0 is an SDK error code.
final class RtcEntered extends RtcEngineEvent {
  const RtcEntered(this.result);
  final int result;
}

final class RtcExited extends RtcEngineEvent {
  const RtcExited();
}

final class RtcEngineError extends RtcEngineEvent {
  const RtcEngineError(this.code);
  final int code;
}

final class RtcConnection extends RtcEngineEvent {
  const RtcConnection({required this.lost});
  final bool lost;
}

final class RtcRemoteMedia extends RtcEngineEvent {
  const RtcRemoteMedia(this.user, {required this.video, required this.on});
  final String user;
  final bool video, on;
}

final class RtcFirstFrame extends RtcEngineEvent {
  const RtcFirstFrame(this.user, {required this.video});
  final String user;
  final bool video;
}

final class RtcCustomMessage extends RtcEngineEvent {
  const RtcCustomMessage(this.user, this.cmdId, this.message);
  final String user;
  final int cmdId;
  final String message;
}

abstract interface class RtcEngine {
  Stream<RtcEngineEvent> get events;

  /// Enters the numeric room as a video-call participant that receives
  /// nothing automatically; the call subscribes to the bot only.
  void enter(RtcCallTicket ticket);
  void startMicrophone();
  void muteMicrophone(bool muted);
  void receiveAudio(String user, bool on);

  /// Renders [user]'s main video into [viewId], or stops it when null.
  void bindVideo(String user, int? viewId);
  Widget videoView(ValueChanged<int> onCreated);

  /// Releases the microphone, leaves the room and frees the SDK. Never throws.
  Future<void> leave();
}

class TrtcEngine implements RtcEngine {
  TrtcEngine._(this._cloud);

  static Future<RtcEngine> create() async =>
      TrtcEngine._(await TRTCCloud.sharedInstance());

  final TRTCCloud _cloud;
  final _events = StreamController<RtcEngineEvent>.broadcast(sync: true);
  final _exited = Completer<void>();
  TRTCCloudListener? _listener;
  bool _entered = false, _left = false;

  @override
  Stream<RtcEngineEvent> get events => _events.stream;

  void _emit(RtcEngineEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  @override
  void enter(RtcCallTicket ticket) {
    final listener = _listener = TRTCCloudListener(
      onError: (code, _) => _emit(RtcEngineError(code)),
      onEnterRoom: (result) => _emit(RtcEntered(result)),
      onExitRoom: (_) {
        if (!_exited.isCompleted) _exited.complete();
        _emit(const RtcExited());
      },
      onConnectionLost: () => _emit(const RtcConnection(lost: true)),
      onTryToReconnect: () => _emit(const RtcConnection(lost: true)),
      onConnectionRecovery: () => _emit(const RtcConnection(lost: false)),
      onUserAudioAvailable: (user, on) =>
          _emit(RtcRemoteMedia(user, video: false, on: on)),
      onUserVideoAvailable: (user, on) =>
          _emit(RtcRemoteMedia(user, video: true, on: on)),
      onFirstAudioFrame: (user) => _emit(RtcFirstFrame(user, video: false)),
      onFirstVideoFrame: (user, _, _, _) =>
          _emit(RtcFirstFrame(user, video: true)),
      onRecvCustomCmdMsg: (user, cmdId, _, message) =>
          _emit(RtcCustomMessage(user, cmdId, message)),
    );
    _cloud.setConsoleEnabled(false);
    _cloud.setLogLevel(TRTCLogLevel.none);
    _cloud.registerListener(listener);
    _cloud.setDefaultStreamRecvMode(false, false);
    _entered = true;
    _cloud.enterRoom(
      TRTCParams(
        sdkAppId: ticket.sdkAppId,
        roomId: ticket.roomId,
        userId: ticket.userId,
        userSig: ticket.userSig,
        privateMapKey: ticket.privateMapKey,
      ),
      TRTCAppScene.videoCall,
    );
  }

  @override
  void startMicrophone() => _cloud.startLocalAudio(TRTCAudioQuality.speech);

  @override
  void muteMicrophone(bool muted) => _cloud.muteLocalAudio(muted);

  @override
  void receiveAudio(String user, bool on) => _cloud.muteRemoteAudio(user, !on);

  @override
  void bindVideo(String user, int? viewId) => viewId == null
      ? _cloud.stopRemoteView(user, TRTCVideoStreamType.big)
      : _cloud.startRemoteView(user, TRTCVideoStreamType.big, viewId);

  @override
  Widget videoView(ValueChanged<int> onCreated) =>
      TRTCCloudVideoView(onViewCreated: onCreated);

  @override
  Future<void> leave() async {
    if (_left) return;
    _left = true;
    if (_entered && !_exited.isCompleted) {
      try {
        _cloud.stopLocalAudio();
      } catch (_) {
        // exitRoom releases the microphone too.
      }
      try {
        _cloud.exitRoom();
        await _exited.future.timeout(const Duration(seconds: 4));
      } catch (_) {
        // Destroy even when the exit acknowledgement is lost.
      }
    }
    try {
      if (_listener != null) _cloud.unRegisterListener(_listener!);
    } catch (_) {
      // Destroy unregisters native listeners as well.
    }
    try {
      TRTCCloud.destroySharedInstance();
    } catch (_) {
      // Nothing more to release from here.
    }
    await _events.close();
  }
}
