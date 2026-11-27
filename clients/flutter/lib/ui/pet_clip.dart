import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The default pet's call clips (animated WebP, see docs/ASSET_PUBLICATION.md).
abstract final class PetClips {
  /// Idle loop while a call connects.
  static const connecting = 'assets/pets/anim/connecting.webp';

  /// The chest star lighting up, played once when the call connects.
  static const connected = 'assets/pets/anim/connected.webp';
}

/// The default portrait's own cream, so swapping to a clip is seamless.
const petClipBackdrop = Color(0xFFFEFBF1);

/// Insets a clip's frames so the pet sits where the still portrait has it,
/// for a round frame [size] points across.
EdgeInsets petClipFramePadding(double size) =>
    const EdgeInsets.fromLTRB(9, 6, 9, 12) * (size / 148);

/// The default pet's clip on its round cream backdrop, [size] points across.
///
/// The backdrop is drawn on its own and the frames are not clipped to it: in
/// many frames the tail swings past the circle, and a round clip cut it off.
/// The frames stay inside the square, so nothing reaches past [size]. Where
/// the tail runs into the right edge of the clip's own canvas, the last few
/// percent of each frame fade out, so the canvas edge never shows as a cut.
class PetClipStage extends StatelessWidget {
  const PetClipStage({super.key, required this.size, required this.clip});
  final double size;
  final Widget clip;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          key: ValueKey('pet-clip-backdrop'),
          decoration: BoxDecoration(
            color: petClipBackdrop,
            shape: BoxShape.circle,
          ),
        ),
        clip,
      ],
    ),
  );
}

/// Plays an animated image asset frame by frame, either looping or once.
///
/// [placeholder] shows until the first frame is decoded and again if decoding
/// fails, so the pet never blinks out. Switching [asset] keeps the current
/// frame up until the new clip's first frame is ready. A single play releases
/// the decoder at the last frame, shows that frame for its duration, then
/// calls [onDone]. Frames stop advancing while the clip is hidden by
/// [TickerMode] or the app is not in the foreground. [framePadding] insets only the decoded frames, so the
/// placeholder keeps its full size.
class PetClip extends StatefulWidget {
  const PetClip({
    super.key,
    required this.asset,
    required this.placeholder,
    this.loop = true,
    this.onDone,
    this.decodeWidth,
    this.framePadding = EdgeInsets.zero,
  });
  final String asset;
  final Widget placeholder;
  final bool loop;
  final VoidCallback? onDone;
  final int? decodeWidth;
  final EdgeInsets framePadding;

  @override
  State<PetClip> createState() => _PetClipState();
}

class _PetClipState extends State<PetClip> with WidgetsBindingObserver {
  ui.Codec? _codec;
  ui.Image? _frame;

  /// Decoded while the clip was being paused; shown on resume.
  ui.FrameInfo? _held;
  Timer? _next;

  /// The last frame of a single play is up; only [PetClip.onDone] is left.
  bool _ended = false;
  int _shown = 0;
  int _generation = 0;
  bool _ticking = true;
  bool _foreground = true;
  bool _stalled = false;

  bool get _active => _ticking && _foreground;

  @visibleForTesting
  bool get decoding => _codec != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    unawaited(_open());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _setActive(ticking: TickerMode.valuesOf(context).enabled);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _setActive(foreground: state == AppLifecycleState.resumed);

  void _setActive({bool? ticking, bool? foreground}) {
    final was = _active;
    _ticking = ticking ?? _ticking;
    _foreground = foreground ?? _foreground;
    if (was == _active) return;
    if (!_active) {
      if (_next?.isActive ?? false) _stalled = true;
      _next?.cancel();
      _next = null;
    } else if (_stalled) {
      _stalled = false;
      unawaited(_advance(_generation));
    }
  }

  @override
  void didUpdateWidget(covariant PetClip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset != widget.asset ||
        oldWidget.loop != widget.loop ||
        oldWidget.decodeWidth != widget.decodeWidth) {
      _close();
      unawaited(_open());
    }
  }

  Future<void> _open() async {
    final generation = ++_generation;
    try {
      final data = await rootBundle.load(widget.asset);
      final codec = await ui.instantiateImageCodec(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        targetWidth: widget.decodeWidth,
      );
      if (!mounted || generation != _generation) {
        codec.dispose();
        return;
      }
      _codec = codec;
      _shown = 0;
      await _advance(generation);
    } catch (_) {
      _fail(generation);
    }
  }

  /// Missing or undecodable clip: fall back to the placeholder.
  void _fail(int generation) {
    if (!mounted || generation != _generation) return;
    _release();
    setState(() {
      _frame?.dispose();
      _frame = null;
    });
  }

  Future<void> _advance(int generation) async {
    if (generation != _generation) return;
    if (!_active) {
      _stalled = true;
      return;
    }
    if (_ended) {
      _ended = false;
      widget.onDone?.call();
      return;
    }
    final codec = _codec;
    if (codec == null) return;
    var info = _held;
    _held = null;
    if (info == null) {
      try {
        info = await codec.getNextFrame();
      } catch (_) {
        _fail(generation);
        return;
      }
      if (!mounted || generation != _generation) {
        info.image.dispose();
        return;
      }
      if (!_active) {
        _held = info;
        _stalled = true;
        return;
      }
    }
    final shown = info;
    // RawImage hands its render object a clone, so the old handle can go now.
    setState(() {
      _frame?.dispose();
      _frame = shown.image;
    });
    _shown++;
    if (!widget.loop && _shown >= codec.frameCount) {
      _release();
      _ended = true;
    } else if (codec.frameCount <= 1) {
      _release();
      return;
    }
    final wait = shown.duration == Duration.zero
        ? const Duration(milliseconds: 66)
        : shown.duration;
    _next = Timer(wait, () => unawaited(_advance(generation)));
  }

  void _release() {
    _next?.cancel();
    _next = null;
    _stalled = false;
    _ended = false;
    _held?.image.dispose();
    _held = null;
    _codec?.dispose();
    _codec = null;
  }

  void _close() {
    _generation++;
    _release();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _close();
    _frame?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = _frame;
    if (frame == null) return widget.placeholder;
    return Padding(
      padding: widget.framePadding,
      // The clips' canvas cuts the tail at its right edge in some frames;
      // fading the last few percent hides that edge.
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => const LinearGradient(
          colors: [Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00FFFFFF)],
          stops: [0, .93, 1],
        ).createShader(bounds),
        child: RawImage(
          image: frame,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
        ),
      ),
    );
  }
}
