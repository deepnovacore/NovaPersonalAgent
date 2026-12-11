import '../ui/motion.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui/theme.dart';

typedef ImageLoader = Future<Uint8List> Function(String path);

/// Recently shown photos, so scrolling back does not reread or flash them.
final _loaded = <String, Future<Uint8List>>{};

Future<Uint8List> _load(ImageLoader load, String path) {
  final hit = _loaded.remove(path);
  final future = hit ?? load(path);
  _loaded[path] = future;
  // A failed read is retried next time instead of being remembered.
  future.catchError((Object _) {
    if (identical(_loaded[path], future)) _loaded.remove(path);
    return Uint8List(0);
  });
  while (_loaded.length > 48) {
    _loaded.remove(_loaded.keys.first);
  }
  return future;
}

/// One photo from the workspace, cropped to its box; a missing file shows a
/// quiet placeholder instead of an error.
class WorkspaceImage extends StatelessWidget {
  const WorkspaceImage({
    super.key,
    required this.path,
    required this.load,
    this.fit = BoxFit.cover,
    this.cacheWidth,
  });
  final String path;
  final ImageLoader load;
  final BoxFit fit;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _load(load, path),
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes != null && bytes.isNotEmpty) {
        return Image.memory(
          bytes,
          fit: fit,
          cacheWidth: cacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const _Placeholder(),
        );
      }
      return snapshot.connectionState == ConnectionState.done
          ? const _Placeholder()
          : ColoredBox(color: Nova.wash);
    },
  );
}

class _Placeholder extends StatelessWidget {
  const _Placeholder();
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Nova.wash,
    child: Center(
      child: Icon(LucideIcons.imageOff, size: 22, color: Nova.secondary),
    ),
  );
}

/// Photos sent with a user message: one keeps a generous square, several
/// share a two-column grid. Tapping opens them full screen.
class MessageImages extends StatelessWidget {
  const MessageImages({
    super.key,
    required this.paths,
    required this.load,
    this.language = 'zh',
  });
  final List<String> paths;
  final ImageLoader load;
  final String language;

  @override
  Widget build(BuildContext context) {
    final single = paths.length == 1;
    final side = single ? 200.0 : 110.0;
    final pixels = (side * MediaQuery.devicePixelRatioOf(context)).round();
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (index, path) in paths.indexed)
          Semantics(
            button: true,
            label: language == 'zh'
                ? '图片 ${index + 1}，点按查看'
                : 'Image ${index + 1}, tap to view',
            child: GestureDetector(
              key: ValueKey('message-image:$path'),
              onTap: () => Navigator.of(context).push(
                PageRouteBuilder<void>(
                  opaque: false,
                  barrierColor: Colors.black,
                  pageBuilder: (_, _, _) => ImageViewerPage(
                    paths: paths,
                    initial: index,
                    load: load,
                    language: language,
                  ),
                  transitionDuration: NovaMotion.page,
                  // Leaving is faster than arriving, as everywhere.
                  reverseTransitionDuration: NovaMotion.exit(NovaMotion.page),
                  transitionsBuilder: (_, animation, _, child) =>
                      FadeTransition(
                        // A tween, not a CurvedAnimation: this builder runs
                        // every tick and must not add listeners.
                        opacity: animation.drive(
                          CurveTween(curve: NovaMotion.enter),
                        ),
                        child: child,
                      ),
                ),
              ),
              // The picture flies from the bubble to the viewer and back;
              // under Reduce Motion the viewer only fades.
              child: HeroMode(
                enabled: !NovaMotion.of(context).reduced,
                child: Hero(
                  tag: 'message-image:$path',
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: SizedBox.square(
                      dimension: side,
                      child: WorkspaceImage(
                        path: path,
                        load: load,
                        cacheWidth: pixels,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Full-screen photos: pinch to zoom, swipe between them, tap to close.
class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({
    super.key,
    required this.paths,
    required this.initial,
    required this.load,
    this.language = 'zh',
  });
  final List<String> paths;
  final int initial;
  final ImageLoader load;
  final String language;

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  late final controller = PageController(initialPage: widget.initial);
  late int index = widget.initial;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: Stack(
      children: [
        PageView.builder(
          controller: controller,
          itemCount: widget.paths.length,
          onPageChanged: (value) => setState(() => index = value),
          itemBuilder: (context, i) => GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            child: InteractiveViewer(
              maxScale: 5,
              child: Center(
                child: Hero(
                  tag: 'message-image:${widget.paths[i]}',
                  child: WorkspaceImage(
                    path: widget.paths[i],
                    load: widget.load,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('image-viewer-close'),
                  tooltip: widget.language == 'zh' ? '关闭' : 'Close',
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(LucideIcons.x, color: Colors.white),
                ),
                const Spacer(),
                if (widget.paths.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Text(
                      '${index + 1} / ${widget.paths.length}',
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
