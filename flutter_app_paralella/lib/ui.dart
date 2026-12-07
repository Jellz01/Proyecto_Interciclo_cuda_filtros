import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Paleta institucional UPS
const upsBlue = Color(0xFF0B5CAD); // azul UPS más luminoso para fondos claros
const upsNavy = Color(0xFF0B1F3A);
const upsGold = Color(0xFFF2A900);
const inkStrong = Color(0xFF0B1F3A); // texto principal
const inkSoft = Color(0xFF51607A); // texto secundario
const inkFaint = Color(0xFF8A96AA); // texto terciario
const inkLine = Color(0x1A0B1F3A); // divisores
const paper = Color(0xFFF7F9FC);
const glassWhite = Color(0xB3FFFFFF); // 70 % blanco
const glassBorder = Color(0xCCFFFFFF); // borde brillante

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
              colors: [Color(0xFFFDFCF8), Color(0xFFEFF4FB), Color(0xFFE3ECF8)],
            ),
          ),
        ),
      ),
      _orb(top: -120, left: -80, size: 360, color: const Color(0xFF7DB8FF)),
      _orb(top: 240, right: -120, size: 320, color: const Color(0xFFFFD36B)),
      _orb(bottom: -140, left: 20, size: 380, color: const Color(0xFFA9C8FF)),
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
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [BoxShadow(color: Color(0x1A0B1F3A), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: glassBorder, width: 1.2),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Colors.white.withValues(alpha: 0.82), Colors.white.withValues(alpha: 0.55)],
            ),
          ),
          child: child,
        ),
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
    brightness: Brightness.light,
    primary: upsBlue,
    onPrimary: Colors.white,
    secondary: upsGold,
    onSecondary: upsNavy,
    surface: paper,
    onSurface: inkStrong,
  );
  final rounded = RoundedRectangleBorder(borderRadius: BorderRadius.circular(18));
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.transparent,
    textTheme: Typography.blackMountainView.apply(bodyColor: inkStrong, displayColor: inkStrong),
    iconTheme: const IconThemeData(color: inkStrong),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      foregroundColor: inkStrong,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: inkStrong, letterSpacing: -0.5),
    ),
    cardTheme: CardThemeData(
      color: glassWhite,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: const BorderSide(color: glassBorder)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: upsBlue,
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(52),
        shape: rounded,
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: upsBlue,
        backgroundColor: glassWhite,
        minimumSize: const Size.fromHeight(50),
        side: const BorderSide(color: Color(0x330B5CAD)),
        shape: rounded,
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: upsBlue)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.85),
      labelStyle: const TextStyle(color: inkSoft),
      hintStyle: const TextStyle(color: inkFaint),
      prefixIconColor: inkSoft,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: inkLine)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: inkLine)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: upsBlue, width: 1.5)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        backgroundColor: Colors.white.withValues(alpha: 0.6),
        selectedBackgroundColor: upsBlue,
        selectedForegroundColor: Colors.white,
        foregroundColor: inkSoft,
        side: const BorderSide(color: inkLine),
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(backgroundColor: upsGold, foregroundColor: upsNavy),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xF7FFFFFF),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: Colors.transparent),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: upsNavy,
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Colors.white.withValues(alpha: 0.7),
      selectedColor: upsBlue.withValues(alpha: 0.15),
      labelStyle: const TextStyle(color: inkStrong),
      side: const BorderSide(color: inkLine),
    ),
    sliderTheme: SliderThemeData(activeTrackColor: upsBlue, thumbColor: upsBlue, inactiveTrackColor: upsBlue.withValues(alpha: 0.15)),
    dividerTheme: const DividerThemeData(color: inkLine),
    listTileTheme: const ListTileThemeData(iconColor: inkSoft, textColor: inkStrong),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: upsBlue),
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
