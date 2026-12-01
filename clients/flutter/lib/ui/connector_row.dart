import 'package:flutter/cupertino.dart';

import 'components.dart';
import 'theme.dart';

/// What sits at the right of a connector row. Only three kinds of words
/// appear there: a grey state, a blue Connect, and an amber fix (sign in
/// again, switch on in Settings).
sealed class ConnectorEnd {
  const ConnectorEnd();
}

/// Grey text saying where the connector stands.
class ConnectorState extends ConnectorEnd {
  const ConnectorState(this.text);
  final String text;
}

/// Blue: connect now.
class ConnectorConnect extends ConnectorEnd {
  const ConnectorConnect(this.onPressed);
  final VoidCallback? onPressed;
}

/// Amber: something that used to work needs the user's hand.
class ConnectorFix extends ConnectorEnd {
  const ConnectorFix(this.label, this.onPressed);
  final String label;
  final VoidCallback? onPressed;
}

/// One row of the Connectors page: icon, name and its [end]. The row itself
/// opens [onTap] when there is more to it (a page, a choice).
class ConnectorRow extends StatelessWidget {
  const ConnectorRow({
    super.key,
    required this.id,
    required this.icon,
    required this.title,
    required this.language,
    this.end,
    this.onTap,
    this.subtitle,
    this.chevron = false,
  });
  final String id, title, language;
  final Widget icon;
  final ConnectorEnd? end;
  final VoidCallback? onTap;

  /// Only rows that are not a connector of their own (a paired computer's
  /// page) explain themselves here.
  final String? subtitle;
  final bool chevron;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  Widget _button(String key, String label, Color color, VoidCallback? onTap) =>
      CupertinoButton(
        key: ValueKey(key),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: const Size(44, 44),
        onPressed: onTap,
        child: Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final trailing = switch (end) {
      ConnectorState(:final text) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 150),
        child: Text(
          text,
          key: ValueKey('connector.state.$id'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: Nova.tertiary, fontSize: 15),
        ),
      ),
      ConnectorConnect(:final onPressed) => _button(
        'connector.connect.$id',
        t('连接', 'Connect'),
        Nova.accent,
        onPressed,
      ),
      ConnectorFix(:final label, :final onPressed) => _button(
        'connector.fix.$id',
        label,
        Nova.amber,
        onPressed,
      ),
      null => null,
    };
    return NovaTile(
      key: ValueKey('connector.$id'),
      leading: icon,
      leadingSize: 30,
      title: title,
      titleLines: 1,
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing: chevron
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [?trailing, const CupertinoListTileChevron()],
            )
          : trailing,
      onTap: onTap,
    );
  }
}
