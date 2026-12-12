import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';

/// NearSide brand palette, shared with the desktop `--nova-*` tokens.
///
/// Quiet slate surfaces carry the hierarchy; NearSide blue is the one action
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

  /// The accent family in use; NearSide blue unless another was picked in
  /// Settings. Set by [NovaBrightness]; tests may set it directly.
  static NovaTint tint = NovaTint.nova;

  /// The accent: primary actions, selection, links.
  static Color get accent => _p(tint.accent, tint.darkAccent);
  static Color get accentPressed => _p(tint.pressed, tint.darkPressed);

  /// Accent tint behind selected rows and the user's own messages.
  static Color get wash => _p(tint.wash, tint.darkWash);

  /// Accent-coloured text on [wash].
  static Color get accentInk => _p(tint.ink, tint.darkInk);

  /// Iris: calls, voice and the companion.
  static Color get voice => _p(0xff5a5fd6, 0xff818cf8);

  /// Amber star: one focal point per screen.
  static Color get star => _p(0xfff29a1f, 0xfff2a93b);

  /// Amber as readable text (warnings, due dates).
  static Color get amber => _p(0xff884d07, 0xfff2a93b);
  static Color get ok => _p(0xff1e7a3a, 0xff4cc27a);

  /// Marks what runs on this phone's own models (the chat header's dot).
  static Color get mint => _p(0xff3dbe8b, 0xff4cc27a);

  /// The ground's cool top and warm foot (shared with the desktop's
  /// `--timeline-cool` / `--timeline-warm`).
  static Color get groundCool => _p(0xffe8f0f9, 0xff162331);
  static Color get groundWarm => _p(0xfff7efe5, 0xff231d25);
  static Color get red => _p(0xffb42318, 0xffff7b72);
}

/// The accent families, chosen in Settings. NearSide blue is the brand and the
/// default; the rest are quieter. Every value clears 4.5:1 where it is
/// used: white on [accent], [accent] on page and cell, [ink] on [wash]; in
/// dark, [darkAccent] on the page, [Nova.onAccent] on it, and [darkInk] on
/// [darkWash] over the page. Semantic colours (ok, amber, red) never follow.
enum NovaTint {
  nova(
    0xff2f62de,
    0xff2251c6,
    0xffe4edfe,
    0xff1f4fc4,
    0xff6b9cff,
    0xff8fb3ff,
    0x296b9cff,
    0xffa9c4ff,
  ),
  sprig(
    0xff4f7a55,
    0xff42684a,
    0xffe9f0ea,
    0xff3d6043,
    0xff8fbf96,
    0xffaed3b3,
    0x298fbf96,
    0xffb8dcbd,
  ),
  mallow(
    0xff6e679e,
    0xff5d578a,
    0xffecebf4,
    0xff575080,
    0xffa9a3d9,
    0xffc2bde6,
    0x29a9a3d9,
    0xffcbc7ee,
  ),
  pip(
    0xff96612f,
    0xff82532a,
    0xfff4ede6,
    0xff7a4f27,
    0xffd6a370,
    0xffe3bc93,
    0x29d6a370,
    0xffecc9a3,
  ),
  rose(
    0xffa35a73,
    0xff8c4c62,
    0xfff4eaee,
    0xff834659,
    0xffdc97ae,
    0xffe8b4c6,
    0x29dc97ae,
    0xfff0c3d2,
  ),
  slate(
    0xff4d5560,
    0xff3f4650,
    0xffeceef1,
    0xff3b424b,
    0xffaab3be,
    0xffc3cad3,
    0x29aab3be,
    0xffccd3dc,
  );

  const NovaTint(
    this.accent,
    this.pressed,
    this.wash,
    this.ink,
    this.darkAccent,
    this.darkPressed,
    this.darkWash,
    this.darkInk,
  );
  final int accent, pressed, wash, ink;
  final int darkAccent, darkPressed, darkWash, darkInk;

  static NovaTint? parse(String? wire) =>
      values.where((tint) => tint.name == wire).firstOrNull;
}

/// Group colours for icon wells in lists of destinations (Settings, the
/// drawer). A hue says which group a row belongs to, never that it can be
/// tapped or how it is doing; one group keeps its hue on every screen. Each
/// clears 3:1 against its own 12% (light) / 18% (dark) well, see
/// [NovaIconTile].
abstract final class NovaHue {
  /// Models, keys, connectors, skills and abilities. NearSide blue, fixed: the
  /// accent the person picks must not move it onto another group's hue.
  static Color get models =>
      Nova._p(NovaTint.nova.accent, NovaTint.nova.darkAccent);

  /// Conversation, the diary, calls and what NearSide knows of you.
  static Color get conversation => Nova.voice;

  /// Theme and windows.
  static Color get appearance => Nova._p(0xffa85f08, 0xfff2a93b);

  /// The phone, devices and sign-ins.
  static Color get devices => Nova.ok;

  /// Trial access and news: what comes in from outside.
  static Color get outside => Nova._p(0xff0f766e, 0xff2dd4bf);

  /// Data and developer rows: the rose family, apart from the other hues.
  static Color get data =>
      Nova._p(NovaTint.rose.accent, NovaTint.rose.darkAccent);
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

/// The ground every home tab and the diary stand on: cool at the top of the
/// screen, the plain page colour through the middle, warm at the bottom.
/// White surfaces only read as raised against something that isn't white.
BoxDecoration get novaBackground => BoxDecoration(
  gradient: LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Nova.groundCool, Nova.page, Nova.groundWarm],
    stops: const [0, .46, 1],
  ),
);

/// How high a surface sits. Height says how much it wants the reader now,
/// never decoration: what is done or past is [settled] on the ground, plain
/// content is [resting], and what runs or waits on the reader is [lifted],
/// its shadow tinted with its own colour. When the state changes the
/// surface drops a level; that drop is the only motion the system adds.
enum NovaLevel { settled, resting, lifted }

/// The surface for [level]. Shadows stay neutral and low; height shows in
/// how far they reach, not in colour. [tint] colours only a lifted
/// surface's hairline ring (accent while running, amber at a deadline, red
/// when stuck); null keeps it neutral.
///
/// Every level has the same border and two shadows, so an [AnimatedContainer]
/// moving between levels interpolates instead of jumping.
BoxDecoration novaSurface(
  BuildContext context, {
  required NovaLevel level,
  Color? tint,
  BorderRadiusGeometry? radius,
}) {
  final contrast = MediaQuery.highContrastOf(context);
  final dark = Nova.dark;
  final shape =
      radius ??
      BorderRadius.circular(switch (level) {
        NovaLevel.settled => 14,
        NovaLevel.resting => 20,
        NovaLevel.lifted => 22,
      });
  Color hairline() => Nova.separator.withValues(alpha: contrast ? 1 : .9);
  return switch (level) {
    NovaLevel.settled => BoxDecoration(
      color: Nova.inset,
      borderRadius: shape,
      border: Border.all(
        color: contrast ? hairline() : Colors.transparent,
        width: 1,
      ),
      boxShadow: const [
        BoxShadow(color: Colors.transparent),
        BoxShadow(color: Colors.transparent, spreadRadius: -12),
      ],
    ),
    NovaLevel.resting => BoxDecoration(
      color: dark ? Nova.cell : Nova.page,
      borderRadius: shape,
      border: Border.all(color: hairline(), width: contrast ? 1 : .6),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? .18 : .03),
          blurRadius: 2,
          offset: const Offset(0, 1),
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? .3 : .05),
          blurRadius: 12,
          spreadRadius: -4,
          offset: const Offset(0, 4),
        ),
      ],
    ),
    NovaLevel.lifted => BoxDecoration(
      color: dark ? Nova.cell : Nova.page,
      borderRadius: shape,
      border: Border.all(
        color: (tint ?? Nova.separator).withValues(
          alpha: contrast ? 1 : (dark ? .45 : .35),
        ),
        width: 1,
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? .22 : .04),
          blurRadius: 3,
          offset: const Offset(0, 1),
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? .4 : .08),
          blurRadius: 18,
          spreadRadius: -6,
          offset: const Offset(0, 6),
        ),
      ],
    ),
  };
}

/// The user's own bubble: the accent wash with a hairline of the accent, no
/// shadow.
BoxDecoration novaUserBubble(BuildContext context) => BoxDecoration(
  color: Nova.wash,
  borderRadius: const BorderRadius.only(
    topLeft: Radius.circular(NovaRadius.bubble),
    topRight: Radius.circular(NovaRadius.bubble),
    bottomLeft: Radius.circular(NovaRadius.bubble),
    bottomRight: Radius.circular(6),
  ),
  // The fill alone sets it apart; high contrast adds an edge.
  border: MediaQuery.highContrastOf(context)
      ? Border.all(color: Nova.accent, width: .6)
      : null,
);

/// What NearSide says: a plain card with no edge, a faint lift in light mode
/// and none in dark; high contrast adds a hairline.
BoxDecoration novaReplyCard(BuildContext context) => BoxDecoration(
  // In dark the card is a step above [Nova.cell] and keeps a faint rim:
  // cell on the chat ground (#171b21 on #0f1216) left no visible edge.
  color: Nova.dark ? const Color(0xff222831) : Nova.page,
  borderRadius: const BorderRadius.only(
    topLeft: Radius.circular(NovaRadius.bubble),
    topRight: Radius.circular(NovaRadius.bubble),
    bottomRight: Radius.circular(NovaRadius.bubble),
    bottomLeft: Radius.circular(6),
  ),
  border: MediaQuery.highContrastOf(context)
      ? Border.all(color: Nova.separator, width: 1)
      : Nova.dark
      ? Border.all(color: const Color(0x1fffffff), width: 1)
      : null,
  boxShadow: Nova.dark
      ? null
      : const [
          BoxShadow(
            color: Color(0x0d141e32),
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
          BoxShadow(
            color: Color(0x14141e32),
            blurRadius: 16,
            spreadRadius: -8,
            offset: Offset(0, 6),
          ),
        ],
);

/// A quiet pill for how a reply got there (its tools, its thinking).
BoxDecoration novaProcessChip() => BoxDecoration(
  color: Nova.text.withValues(alpha: Nova.dark ? .07 : .05),
  borderRadius: BorderRadius.circular(999),
);

/// Keeps a [novaProcessChip] easy to hit: the pill stays small, the tap
/// area around it is at least 44 pt tall.
Widget novaChipTarget(Widget pill) => ConstrainedBox(
  constraints: const BoxConstraints(minHeight: 44),
  child: Align(alignment: Alignment.centerLeft, widthFactor: 1, child: pill),
);

/// Text on a [novaProcessChip].
TextStyle novaProcessText({Color? color}) => TextStyle(
  color: color ?? Nova.secondary,
  fontSize: 13,
  height: 1.3,
  letterSpacing: 0,
);

/// Keeps [Nova.dark] in step with the platform and rebuilds the whole tree
/// when it flips, so widgets that read the palette directly repaint too.
class NovaBrightness extends StatefulWidget {
  const NovaBrightness({
    super.key,
    required this.child,
    this.brightness,
    this.tint = NovaTint.nova,
  });
  final Widget child;

  /// The accent family laid over everything below.
  final NovaTint tint;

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
    _applyTint();
  }

  /// Updates [Nova.tint]; returns whether it changed.
  bool _applyTint() {
    if (Nova.tint == widget.tint) return false;
    Nova.tint = widget.tint;
    return true;
  }

  @override
  void didUpdateWidget(NovaBrightness old) {
    super.didUpdateWidget(old);
    // build() follows didUpdateWidget, so no setState here; const children
    // still need marking because their widgets are identical.
    final palette =
        old.brightness != widget.brightness && _apply(rebuild: false);
    if (palette | _applyTint()) _markDescendants();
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
ThemeData novaTheme([
  Brightness brightness = Brightness.light,
  NovaTint tint = NovaTint.nova,
]) {
  final previous = Nova.dark, previousTint = Nova.tint;
  Nova.dark = brightness == Brightness.dark;
  Nova.tint = tint;
  try {
    return _build(Nova.dark);
  } finally {
    Nova.dark = previous;
    Nova.tint = previousTint;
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
    // One page transition everywhere: Cupertino's slide with an edge swipe
    // back that follows the finger, on Android as on iOS.
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: CupertinoPageTransitionsBuilder(),
        TargetPlatform.fuchsia: CupertinoPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.linux: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
      },
    ),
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
