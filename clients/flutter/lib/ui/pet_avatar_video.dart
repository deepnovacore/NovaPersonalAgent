import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

/// How a portrait's video plays: muted, yet a non-mixing session would
/// still stop the person's music; and a looping avatar must not keep the
/// screen awake.
final petAvatarVideoOptions = VideoPlayerOptions(
  mixWithOthers: true,
  preventsDisplaySleepDuringVideoPlayback: false,
);

/// Plays a portrait's idle video muted and looping, covering its box.
///
/// [placeholder] (the poster) shows until the first frame is ready, and for
/// good if the video cannot play. Playback pauses while the avatar is not
/// shown (a covered route turns its [TickerMode] off) and while the app is
/// not in the foreground. Reduced motion and small sizes are decided by the
/// caller, which then shows the poster alone.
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
  VideoPlayerController? _controller;
  bool _ready = false, _failed = false, _shown = true;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _open();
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
      _release();
      _failed = false;
      _open();
    }
  }

  Future<void> _open() async {
    final controller = VideoPlayerController.file(
      File(widget.path),
      videoPlayerOptions: petAvatarVideoOptions,
    );
    _controller = controller;
    try {
      await controller.initialize();
      await controller.setVolume(0);
      await controller.setLooping(true);
    } catch (_) {
      if (identical(_controller, controller)) _fail();
      unawaited(controller.dispose().catchError((_) {}));
      return;
    }
    if (!mounted || !identical(_controller, controller)) {
      unawaited(controller.dispose().catchError((_) {}));
      return;
    }
    controller.addListener(_watch);
    setState(() => _ready = true);
    _sync();
  }

  void _watch() {
    if (_controller?.value.hasError ?? false) _fail();
  }

  void _fail() {
    _release();
    if (mounted) setState(() => _failed = true);
  }

  void _sync() {
    final controller = _controller;
    if (controller == null || !_ready) return;
    void failed(Object _) {
      if (identical(_controller, controller)) _fail();
    }

    if (_shown && _foreground) {
      if (!controller.value.isPlaying) {
        unawaited(controller.play().catchError(failed));
      }
    } else if (controller.value.isPlaying) {
      unawaited(controller.pause().catchError(failed));
    }
  }

  void _release() {
    final controller = _controller;
    _controller = null;
    _ready = false;
    if (controller == null) return;
    controller.removeListener(_watch);
    unawaited(controller.dispose().catchError((_) {}));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (_failed || !_ready || controller == null) return widget.placeholder;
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
