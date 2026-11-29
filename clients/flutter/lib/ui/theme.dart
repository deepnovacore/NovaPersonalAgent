import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';

/// Nova brand palette, shared with the desktop `--nova-*` tokens.
///
/// Quiet slate surfaces carry the hierarchy; Nova blue is the one action
/// colour, iris marks voice and companionship, and amber is a single point of
/// focus. Every value has a light and a dark variant: the getters read
/// [dark], which [NovaBrightness] keeps in step with the platform.
abstract final class Nova {
  /// Whether the dark palette is in use. Set by [NovaBrightness]; tests may
  /// set it directly before pumping a widget.
  static bool dark = false;

  static Color _p(int light, int night) => Color(dark ? night : light);

  /// Page background.
  static Color get page => _p(0xffffffff, 0xff0f1216);

  /// Foreground on [accent], [voice], [red] and other filled colours.
  static Color get onAccent => _p(0xffffffff, 0xff0b1220);

  /// Grouped-list rows and cards on [page].
  static Color get cell => _p(0xfff3f5f8, 0xff171b21);
  static Color get cellPressed => _p(0xffe7ebf0, 0xff1e232b);

  /// Bottom sheets and pushed secondary pages.
  static Color get sheet => _p(0xfff3f5f8, 0xff0f1216);

  /// Rows on [sheet].
  static Color get sheetCell => _p(0xffffffff, 0xff171b21);

  /// Recessed wells: icon tiles, composer pill, avatar fallbacks.
  static Color get inset => _p(0xffeef1f5, 0xff1e232b);
  static Color get separator => _p(0xffdde2ea, 0xff2a313b);
  static Color get text => _p(0xff1b2027, 0xffe6e9ee);
  static Color get secondary => _p(0xff4f5863, 0xffa7b0bc);
  static Color get tertiary => _p(0xff656e79, 0xff8691a0);

  /// Nova blue: primary actions, selection, links.
  static Color get accent => _p(0xff2f62de, 0xff6b9cff);
  static Color get accentPressed => _p(0xff2251c6, 0xff8fb3ff);

  /// Accent tint behind selected rows and the user's own messages.
  static Color get wash => _p(0xffe4edfe, 0x296b9cff);

  /// Accent-coloured text on [wash].
  static Color get accentInk => _p(0xff1f4fc4, 0xffa9c4ff);

  /// Iris: calls, voice and the companion.
  static Color get voice => _p(0xff5a5fd6, 0xff818cf8);

  /// Amber star: one focal point per screen.
  static Color get star => _p(0xfff29a1f, 0xfff2a93b);

  /// Amber as readable text (warnings, due dates).
  static Color get amber => _p(0xff884d07, 0xfff2a93b);
  static Color get ok => _p(0xff1e7a3a, 0xff4cc27a);

  /// Marks what runs on this phone's own models (the chat header's dot).
  static Color get mint => _p(0xff3dbe8b, 0xff4cc27a);
  static Color get red => _p(0xffb42318, 0xffff7b72);
}

/// The raised material of the floating bottom bar and the composer above
/// it: one surface, border and shadow, so the two read as a pair. [raised]
/// gives the bar its deeper shadow; the composer sits a step lower.
BoxDecoration novaFloating(
  BuildContext context, {
  required double radius,
  bool raised = false,
}) {
  final contrast = MediaQuery.highContrastOf(context);
  return BoxDecoration(
    color: Nova.dark ? Nova.cell : Nova.page,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: Nova.separator.withValues(alpha: contrast ? 1 : .7),
      width: contrast ? 1 : .6,
    ),
    boxShadow: [
      BoxShadow(
        color: Colors.black.withValues(
          alpha: Nova.dark ? (raised ? .42 : .3) : (raised ? .11 : .07),
        ),
        blurRadius: raised ? 24 : 16,
        offset: Offset(0, raised ? 8 : 4),
      ),
    ],
  );
}

BoxDecoration get novaBackground => BoxDecoration(color: Nova.page);

Color get novaTimelineAccent => Nova.accent;
Color get novaTimelineWash => Nova.wash;

/// How far down the screen the timeline's wash reaches before it is the
/// plain page colour every other tab has.
const novaTimelineWashExtent = 280.0;

/// The timeline's backdrop: a cool wash from the very top of the screen that
/// settles into [Nova.page].
///
/// The gradient is anchored to the screen, not to this widget, so the page
/// bar and the page below it each paint their own slice of one continuous
/// wash and no seam shows where they meet.
class NovaTimelineWash extends StatelessWidget {
  const NovaTimelineWash({super.key, this.child});
  final Widget? child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _TimelineWashPainter(
      context,
      top: Nova.dark ? const Color(0xff121a2b) : const Color(0xffe9effc),
      page: Nova.page,
    ),
    child: child,
  );
}

class _TimelineWashPainter extends CustomPainter {
  _TimelineWashPainter(this.context, {required this.top, required this.page});
  final BuildContext context;
  final Color top;
  final Color page;

  @override
  void paint(Canvas canvas, Size size) {
    final area = Offset.zero & size;
    canvas.drawRect(area, Paint()..color = page);
    final box = context.findRenderObject();
    final y = box is RenderBox && box.attached
        ? box.localToGlobal(Offset.zero).dy
        : 0.0;
    final wash = Rect.fromLTWH(0, -y, size.width, novaTimelineWashExtent);
    final visible = wash.intersect(area);
    if (visible.isEmpty) return;
    canvas.drawRect(
      visible,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, page],
        ).createShader(wash),
    );
  }

  @override
  bool shouldRepaint(_TimelineWashPainter old) => true;
}

/// Keeps [Nova.dark] in step with the platform and rebuilds the whole tree
/// when it flips, so widgets that read the palette directly repaint too.
class NovaBrightness extends StatefulWidget {
  const NovaBrightness({super.key, required this.child, this.brightness});
  final Widget child;

  /// Forces one palette (tests and screenshots); null follows the platform.
  final Brightness? brightness;
  @override
  State<NovaBrightness> createState() => _NovaBrightnessState();
}

class _NovaBrightnessState extends State<NovaBrightness>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _apply(rebuild: false);
  }

  @override
  void didUpdateWidget(NovaBrightness old) {
    super.didUpdateWidget(old);
    // build() follows didUpdateWidget, so no setState here; const children
    // still need marking because their widgets are identical.
    if (old.brightness != widget.brightness && _apply(rebuild: false)) {
      _markDescendants();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => _apply();

  /// Updates [Nova.dark]; returns whether it changed. With [rebuild] (a
  /// platform change outside any build) the whole subtree rebuilds.
  bool _apply({bool rebuild = true}) {
    final brightness =
        widget.brightness ??
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final dark = brightness == Brightness.dark;
    if (dark == Nova.dark) return false;
    Nova.dark = dark;
    if (rebuild && mounted) {
      setState(() {});
      _markDescendants();
    }
    return true;
  }

  void _markDescendants() {
    void mark(Element element) {
      element.markNeedsBuild();
      element.visitChildren(mark);
    }

    (context as Element).visitChildren(mark);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Type scale shared by the hand-built screens.
abstract final class NovaText {
  static TextStyle get title =>
      TextStyle(color: Nova.text, fontSize: 22, fontWeight: FontWeight.w700);
  static TextStyle get heading =>
      TextStyle(color: Nova.text, fontSize: 17, fontWeight: FontWeight.w600);
  static TextStyle get body =>
      TextStyle(color: Nova.text, fontSize: 16, height: 1.5);
  static TextStyle get caption =>
      TextStyle(color: Nova.secondary, fontSize: 13, height: 1.35);
  static TextStyle get group => TextStyle(
    color: Nova.secondary,
    fontSize: 13,
    fontWeight: FontWeight.w500,
  );
}

/// Radii by layer: controls 8, panels 12, bubbles 18, sheets 24.
abstract final class NovaRadius {
  static const control = 8.0, panel = 12.0, bubble = 18.0, sheet = 24.0;
}

/// Builds the Material theme for [brightness] from the same palette.
ThemeData novaTheme([Brightness brightness = Brightness.light]) {
  final previous = Nova.dark;
  Nova.dark = brightness == Brightness.dark;
  try {
    return _build(Nova.dark);
  } finally {
    Nova.dark = previous;
  }
}

ThemeData _build(bool dark) {
  final brightness = dark ? Brightness.dark : Brightness.light;
  // Written out in full so no seed-derived greens or purples leak into
  // Material widgets that read the less common roles.
  final scheme = ColorScheme(
    brightness: brightness,
    primary: Nova.accent,
    onPrimary: Nova.onAccent,
    primaryContainer: Nova.wash,
    onPrimaryContainer: Nova.accentInk,
    secondary: Nova.voice,
    onSecondary: Nova.onAccent,
    secondaryContainer: Nova.inset,
    onSecondaryContainer: Nova.text,
    tertiary: Nova.star,
    onTertiary: const Color(0xff1b2027),
    error: Nova.red,
    onError: Nova.onAccent,
    errorContainer: Nova.red.withValues(alpha: .12),
    onErrorContainer: Nova.red,
    surface: Nova.page,
    onSurface: Nova.text,
    onSurfaceVariant: Nova.secondary,
    surfaceContainerLowest: Nova.page,
    surfaceContainerLow: Nova.cell,
    surfaceContainer: Nova.cell,
    surfaceContainerHigh: Nova.inset,
    surfaceContainerHighest: Nova.inset,
    outline: Nova.tertiary,
    outlineVariant: Nova.separator,
    shadow: Colors.black,
    scrim: Colors.black,
    inverseSurface: Nova.text,
    onInverseSurface: Nova.page,
    inversePrimary: Nova.accent,
    surfaceTint: Colors.transparent,
  );
  final base = dark ? Typography.whiteCupertino : Typography.blackCupertino;
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: Nova.page,
    splashFactory: NoSplash.splashFactory,
    highlightColor: (dark ? Colors.white : Colors.black).withValues(alpha: .04),
    // The open dropdown marks the current item with this; keep it on-brand.
    focusColor: Nova.wash,
    dividerColor: Nova.separator,
    textTheme: base.apply(bodyColor: Nova.text, displayColor: Nova.text),
    iconTheme: IconThemeData(color: Nova.secondary),
    cupertinoOverrideTheme: CupertinoThemeData(
      brightness: brightness,
      primaryColor: Nova.accent,
      scaffoldBackgroundColor: Nova.page,
      barBackgroundColor: Nova.page.withValues(alpha: .98),
    ),
    appBarTheme: AppBarTheme(
      systemOverlayStyle: dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      foregroundColor: Nova.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleSpacing: 20,
      toolbarHeight: 60,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: Nova.sheet,
      surfaceTintColor: Colors.transparent,
      showDragHandle: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(NovaRadius.sheet),
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? Nova.inset : Nova.text,
      contentTextStyle: TextStyle(
        color: dark ? Nova.text : Nova.page,
        fontSize: 15,
      ),
      actionTextColor: dark ? Nova.accent : const Color(0xffa9c4ff),
      elevation: 0,
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Nova.sheetCell,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NovaRadius.sheet),
      ),
      titleTextStyle: TextStyle(
        color: Nova.text,
        fontSize: 18,
        fontWeight: FontWeight.w600,
      ),
      contentTextStyle: TextStyle(color: Nova.text, fontSize: 15, height: 1.4),
    ),
    // Plain Material widgets inherit the same quiet, rounded look as the
    // grouped lists, so screens that have not been rebuilt still match.
    cardTheme: CardThemeData(
      color: Nova.cell,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: Nova.secondary,
      textColor: Nova.text,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      minVerticalPadding: 10,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Nova.sheetCell,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
      textStyle: TextStyle(color: Nova.text, fontSize: 15),
    ),
    expansionTileTheme: ExpansionTileThemeData(
      iconColor: Nova.secondary,
      collapsedIconColor: Nova.tertiary,
    ),
    // Chips sit on both white pages and grey sheets, so an unselected chip is
    // drawn by its hairline rather than a fill that may match the surface.
    chipTheme: ChipThemeData(
      backgroundColor: Colors.transparent,
      selectedColor: Nova.wash,
      checkmarkColor: Nova.accentInk,
      side: WidgetStateBorderSide.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? BorderSide.none
            : BorderSide(color: Nova.separator),
      ),
      shape: const StadiumBorder(),
      labelStyle: TextStyle(color: Nova.text, fontSize: 14),
    ),
    dividerTheme: DividerThemeData(color: Nova.separator, thickness: .5),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: Nova.accent,
        side: BorderSide(color: Nova.separator),
        shape: const StadiumBorder(),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Nova.sheetCell,
      hintStyle: TextStyle(color: Nova.tertiary),
      labelStyle: TextStyle(color: Nova.secondary),
      // An outline border notches its floating label into the top edge; on a
      // borderless filled field that left the label hanging outside the box.
      // An invisible underline keeps the label inside, as Material's filled
      // style intends, and focus shows as an accent underline.
      border: UnderlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide.none,
      ),
      enabledBorder: UnderlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide.none,
      ),
      focusedBorder: UnderlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: Nova.accent, width: 2),
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: Nova.accent,
      selectionColor: Nova.accent.withValues(alpha: .25),
      selectionHandleColor: Nova.accent,
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: Nova.accent,
        textStyle: const TextStyle(
          fontFamily: 'CupertinoSystemText',
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Nova.accent,
        foregroundColor: Nova.onAccent,
        disabledBackgroundColor: Nova.inset,
        disabledForegroundColor: Nova.tertiary,
        shape: const StadiumBorder(),
        textStyle: const TextStyle(
          fontFamily: 'CupertinoSystemText',
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    // A lighter scrim on glass, so the floating drawer still shows the page.
    drawerTheme: DrawerThemeData(
      scrimColor: novaGlassAvailable
          ? Colors.black.withValues(alpha: Nova.dark ? .32 : .16)
          : null,
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: Nova.accent,
      foregroundColor: Nova.onAccent,
      elevation: 0,
      highlightElevation: 0,
      shape: const CircleBorder(),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: Nova.accent),
  );
}
