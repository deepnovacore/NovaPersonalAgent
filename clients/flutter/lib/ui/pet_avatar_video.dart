import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

/// How a portrait's video plays: muted, yet a non-mixing session would
/// still stop the person's music; and a looping avatar must not keep the
/// screen awake.
final petAvatarVideoOptions = VideoPlayerOptions(
  mixWithOthers: true,
  preventsDisplaySleepDuringVideoPlayback: false,
);

/// One player per portrait file, shared by every avatar that shows it: the
/// header, a Hero in flight and the pages under it would otherwise each
/// decode the same video (feedback 12-14: the app crawled).
class _SharedVideo extends ChangeNotifier {
  _SharedVideo(this.path) {
    _open();
  }

  final String path;
  VideoPlayerController? controller;
  bool ready = false, failed = false, _disposed = false;
  final _users = <Object>{};
  final _playing = <Object>{};

  static final _all = <String, _SharedVideo>{};

  /// Times a failed player is opened again for a newly shown avatar.
  static const _retries = 2;
  var _retried = 0;

  static _SharedVideo acquire(String path, Object user) {
    final shared = _all[path] ??= _SharedVideo(path);
    // A newly shown avatar tries a failed file once more (a passing decoder
    // or media-server hiccup), a bounded number of times per player.
    if (shared.failed &&
        !shared._users.contains(user) &&
        shared._retried < _retries) {
      shared._retried++;
      shared.failed = false;
      unawaited(shared._open());
    }
    return shared.._users.add(user);
  }

  void release(Object user) {
    _users.remove(user);
    _playing.remove(user);
    _sync();
    if (_users.isNotEmpty) return;
    // A Hero or a switcher swaps one avatar for another within a frame: the
    // player outlives the frame so the next one takes it up.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (_users.isEmpty && identical(_all[path], this)) _close();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// Plays while any of its avatars is shown in the foreground.
  void want(Object user, bool play) {
    final changed = play ? _playing.add(user) : _playing.remove(user);
    if (changed) _sync();
  }

  Future<void> _open() async {
    final controller = VideoPlayerController.file(
      File(path),
      videoPlayerOptions: petAvatarVideoOptions,
    );
    this.controller = controller;
    try {
      await controller.initialize();
      await controller.setVolume(0);
      await controller.setLooping(true);
    } catch (error) {
      _fail(error);
      return;
    }
    if (_disposed) return;
    controller.addListener(_watch);
    ready = true;
    notifyListeners();
    _sync();
  }

  void _watch() {
    final value = controller?.value;
    if (value != null && value.hasError) _fail(value.errorDescription);
  }

  void _fail(Object? error) {
    // Said once, so a portrait that never moves can be traced.
    debugPrint('[PetAvatarVideo] cannot play $path: $error');
    failed = true;
    _release();
    if (!_disposed) notifyListeners();
  }

  void _sync() {
    final controller = this.controller;
    if (controller == null || !ready) return;
    if (_playing.isNotEmpty) {
      if (!controller.value.isPlaying) {
        unawaited(controller.play().catchError(_fail));
      }
    } else if (controller.value.isPlaying) {
      unawaited(controller.pause().catchError(_fail));
    }
  }

  void _release() {
    final controller = this.controller;
    this.controller = null;
    ready = false;
    if (controller == null) return;
    controller.removeListener(_watch);
    unawaited(controller.dispose().catchError((_) {}));
  }

  void _close() {
    _all.remove(path);
    _disposed = true;
    _release();
    dispose();
  }
}

/// Plays a portrait's idle video muted and looping, covering its box.
///
/// [placeholder] (the poster) shows until the first frame is ready, and for
/// good if the video cannot play. Playback pauses while the avatar is not
/// shown (a covered route turns its [TickerMode] off) and while the app is
/// not in the foreground. Reduced motion and small sizes are decided by the
/// caller, which then shows the poster alone. Avatars of the same file share
/// one player.
class PetAvatarVideo extends StatefulWidget {
  const PetAvatarVideo({
    super.key,
    required this.path,
    required this.placeholder,
  });

  final String path;
  final Widget placeholder;

  @override
  State<PetAvatarVideo> createState() => _PetAvatarVideoState();
}

class _PetAvatarVideoState extends State<PetAvatarVideo>
    with WidgetsBindingObserver {
  late _SharedVideo _video;
  bool _shown = true;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _attach();
  }

  void _attach() {
    _video = _SharedVideo.acquire(widget.path, this)..addListener(_changed);
  }

  void _detach() {
    _video
      ..removeListener(_changed)
      ..release(this);
  }

  void _changed() {
    if (mounted) setState(() {});
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shown = TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void didUpdateWidget(PetAvatarVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _detach();
      _attach();
      _sync();
    }
  }

  void _sync() => _video.want(this, _shown && _foreground);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _video.controller;
    if (_video.failed || !_video.ready || controller == null) {
      return widget.placeholder;
    }
    final size = controller.value.size;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.placeholder,
        ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: VideoPlayer(controller),
            ),
          ),
        ),
      ],
    );
  }
}
