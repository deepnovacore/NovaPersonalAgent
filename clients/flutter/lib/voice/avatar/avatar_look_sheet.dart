// The call look sheet: voice with the current persona, or one of the
// characters the gateway lists. A tap applies the choice and closes it. With a
// character, the framing (whole or enlarged) switches in place and stays open.
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../ui/pet_avatar.dart';
import '../../ui/theme.dart';
import 'avatar_service.dart';
import '../../ui/motion.dart';

/// The chosen look: `id` null means voice. A dismissed sheet returns null.
typedef AvatarLookChoice = ({String? id});

Future<AvatarLookChoice?> showAvatarLookSheet(
  BuildContext context, {
  required List<AvatarCharacter> characters,
  required String? selected,
  required PetAvatarStore petAvatar,
  required String language,
  required Future<ImageProvider?> Function(AvatarCharacter) portrait,
  ValueListenable<bool>? zoom,
  ValueChanged<bool>? onZoom,
}) => showNovaSheet<AvatarLookChoice>(
  context,
  showDragHandle: true,
  builder: (context) => AvatarLookSheet(
    characters: characters,
    selected: selected,
    petAvatar: petAvatar,
    language: language,
    portrait: portrait,
    zoom: zoom,
    onZoom: onZoom,
    onChoose: (id) => Navigator.of(context).pop((id: id)),
  ),
);

class AvatarLookSheet extends StatelessWidget {
  const AvatarLookSheet({
    super.key,
    required this.characters,
    required this.selected,
    required this.petAvatar,
    required this.language,
    required this.portrait,
    required this.onChoose,
    this.zoom,
    this.onZoom,
  });

  final List<AvatarCharacter> characters;
  final String? selected;
  final PetAvatarStore petAvatar;
  final String language;
  final Future<ImageProvider?> Function(AvatarCharacter) portrait;
  final void Function(String? id) onChoose;

  /// The enlarged-video choice; the framing row shows only with both set and
  /// a character chosen.
  final ValueListenable<bool>? zoom;
  final ValueChanged<bool>? onZoom;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final current = characters.any((c) => c.id == selected) ? selected : null;
    return SafeArea(
      // The framing row can outgrow a short sheet (landscape, large text).
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t('通话形象', 'Call look'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 148,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  _Tile(
                    key: const ValueKey('avatar-look-voice'),
                    label: t('语音', 'Voice'),
                    caption: t('当前人设', 'Current persona'),
                    selected: current == null,
                    onTap: () => onChoose(null),
                    child: Center(
                      child: PetAvatar(
                        store: petAvatar,
                        size: 56,
                        borderRadius: BorderRadius.circular(28),
                      ),
                    ),
                  ),
                  for (final character in characters)
                    _Tile(
                      key: ValueKey('avatar-look-${character.id}'),
                      label: character.name(language),
                      selected: current == character.id,
                      onTap: () => onChoose(character.id),
                      child: _Portrait(future: portrait(character)),
                    ),
                ],
              ),
            ),
            if (current != null && zoom != null && onZoom != null) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      t('画面', 'Framing'),
                      style: const TextStyle(fontSize: 15),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: zoom!,
                    builder: (context, zoomed, _) => SegmentedButton<bool>(
                      key: const ValueKey('avatar-look-framing'),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: false,
                          label: Text(t('完整', 'Whole')),
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text(t('放大', 'Closer')),
                        ),
                      ],
                      selected: {zoomed},
                      onSelectionChanged: (value) => onZoom!(value.first),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Text(
              t(
                '数字人需要网络，可能比纯语音多一点延迟',
                'The avatar needs a network and may add a little delay',
              ),
              style: TextStyle(
                fontSize: 12.5,
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: .6),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.child,
    this.caption,
  });

  final String label;
  final String? caption;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        excludeSemantics: true,
        child: Material(
          color: scheme.surfaceContainerHighest.withValues(alpha: .5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: selected ? Nova.voice : Colors.transparent,
              width: 2,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 96,
              child: Stack(
                children: [
                  Column(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: child,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                        child: Column(
                          children: [
                            Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13),
                            ),
                            if (caption != null)
                              Text(
                                caption!,
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: scheme.onSurface.withValues(alpha: .6),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (selected)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: CircleAvatar(
                        radius: 10,
                        backgroundColor: Nova.voice,
                        child: const Icon(
                          Icons.check,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The character's portrait once cached; a neutral silhouette until then.
class _Portrait extends StatelessWidget {
  const _Portrait({required this.future});
  final Future<ImageProvider?> future;

  @override
  Widget build(BuildContext context) {
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Center(
        child: Icon(
          LucideIcons.user,
          size: 32,
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .35),
        ),
      ),
    );
    return FutureBuilder<ImageProvider?>(
      future: future,
      builder: (context, snapshot) {
        final image = snapshot.data;
        if (image == null) return SizedBox.expand(child: placeholder);
        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image(
            image: image,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (_, _, _) => placeholder,
          ),
        );
      },
    );
  }
}
