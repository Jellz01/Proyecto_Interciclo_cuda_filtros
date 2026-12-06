import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Paleta institucional UPS
const upsBlue = Color(0xFF003C71);
const upsNavy = Color(0xFF061A33);
const upsGold = Color(0xFFF2A900);
const glassWhite = Color(0x1FFFFFFF); // 12 % blanco
const glassBorder = Color(0x33FFFFFF); // 20 % blanco

/// Fondo: degradado azul UPS con "orbes" de luz difuminados (estilo glass de Apple).
class GlassBackground extends StatelessWidget {
  const GlassBackground({super.key});

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF0A2A52), upsNavy, Color(0xFF020B18)],
            ),
          ),
        ),
      ),
      _orb(top: -120, left: -80, size: 340, color: const Color(0xFF1E6BC0)),
      _orb(top: 260, right: -120, size: 300, color: upsGold.withValues(alpha: 0.55)),
      _orb(bottom: -140, left: 40, size: 360, color: const Color(0xFF2A4FD6)),
    ]);
  }

  Widget _orb({double? top, double? left, double? right, double? bottom, required double size, required Color color}) {
    return Positioned(
      top: top, left: left, right: right, bottom: bottom,
      child: Container(
        width: size, height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [color.withValues(alpha: color.a * 0.55), color.withValues(alpha: 0)]),
        ),
      ),
    );
  }
}

/// Panel de vidrio esmerilado: desenfoque del fondo + capa translúcida + borde brillante.
class Glass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final double blur;
  const Glass({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.radius = 24, this.blur = 18});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: glassBorder, width: 1),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Colors.white.withValues(alpha: 0.16), Colors.white.withValues(alpha: 0.05)],
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Scaffold con el fondo glass. Mismos parámetros básicos que Scaffold.
class GlassScaffold extends StatelessWidget {
  final PreferredSizeWidget? appBar;
  final Widget? body;
  final Widget? bottomNavigationBar;
  final Widget? floatingActionButton;
  const GlassScaffold({super.key, this.appBar, this.body, this.bottomNavigationBar, this.floatingActionButton});

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      const Positioned.fill(child: GlassBackground()),
      Scaffold(
        backgroundColor: Colors.transparent,
        appBar: appBar,
        body: body,
        bottomNavigationBar: bottomNavigationBar,
        floatingActionButton: floatingActionButton,
      ),
    ]);
  }
}

/// Tema oscuro "liquid glass" con acentos dorados UPS.
ThemeData glassTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: upsBlue,
    brightness: Brightness.dark,
    primary: upsGold,
    onPrimary: upsNavy,
    secondary: const Color(0xFF7FB2FF),
    surface: upsNavy,
  );
  final rounded = RoundedRectangleBorder(borderRadius: BorderRadius.circular(18));
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.transparent,
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      foregroundColor: Colors.white,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -0.5),
    ),
    cardTheme: CardThemeData(
      color: glassWhite,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: const BorderSide(color: glassBorder)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: upsGold,
        foregroundColor: upsNavy,
        minimumSize: const Size.fromHeight(52),
        shape: rounded,
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        backgroundColor: glassWhite,
        minimumSize: const Size.fromHeight(50),
        side: const BorderSide(color: glassBorder),
        shape: rounded,
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: const Color(0xFFFFD36B))),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: glassWhite,
      labelStyle: const TextStyle(color: Color(0xCCFFFFFF)),
      hintStyle: const TextStyle(color: Color(0x88FFFFFF)),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: glassBorder)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: glassBorder)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: upsGold, width: 1.5)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      indicatorColor: upsGold.withValues(alpha: 0.25),
      elevation: 0,
      labelTextStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xEE0B2444),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: const BorderSide(color: glassBorder)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xEE0B2444),
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    sliderTheme: SliderThemeData(activeTrackColor: upsGold, thumbColor: upsGold, inactiveTrackColor: Colors.white.withValues(alpha: 0.2)),
    dividerTheme: const DividerThemeData(color: glassBorder),
    listTileTheme: const ListTileThemeData(iconColor: Colors.white70),
  );
}

/// Desplazamiento sin el efecto "stretch" de Android 12+ (se veía estirado al llegar al borde).
/// Mantiene el pull-to-refresh (RefreshIndicator) funcionando.
class GlassScrollBehavior extends MaterialScrollBehavior {
  const GlassScrollBehavior();

  @override
  Widget buildOverscrollIndicator(BuildContext context, Widget child, ScrollableDetails details) => child;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
}
