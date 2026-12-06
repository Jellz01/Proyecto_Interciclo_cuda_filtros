import 'package:material_ui/material_ui.dart';

import 'dart:ui' as ui;

import 'api.dart';
import 'screens/auth.dart';
import 'screens/create.dart';
import 'screens/feed.dart';
import 'screens/history.dart';
import 'screens/profile.dart';
import 'ui.dart';
export 'ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Api.I.load();
  runApp(const UpsGlamApp());
}

class UpsGlamApp extends StatelessWidget {
  const UpsGlamApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'UPSGlam',
      debugShowCheckedModeBanner: false,
      theme: glassTheme(),
      scrollBehavior: const GlassScrollBehavior(),
      home: Api.I.isLoggedIn ? const HomeShell() : const LoginScreen(),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;
  final _historyKey = GlobalKey<HistoryScreenState>();

  @override
  Widget build(BuildContext context) {
    final pages = [
      const FeedScreen(),
      CreateScreen(onProcessed: () => _historyKey.currentState?.reload()),
      HistoryScreen(key: _historyKey),
      const ProfileScreen(),
    ];
    return GlassScaffold(
      body: IndexedStack(index: _tab, children: pages),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(14, 0, 14, 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: glassBorder),
              ),
              child: NavigationBar(
        height: 68,
        selectedIndex: _tab,
        onDestinationSelected: (i) {
          setState(() => _tab = i);
          if (i == 2) _historyKey.currentState?.reload();
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Feed'),
          NavigationDestination(icon: Icon(Icons.add_photo_alternate_outlined), selectedIcon: Icon(Icons.add_photo_alternate), label: 'Procesar'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Historial'),
          NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: 'Perfil'),
        ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void showError(BuildContext context, Object e) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(e.toString()), backgroundColor: Colors.red.shade700, duration: const Duration(seconds: 5)),
  );
}

void showInfo(BuildContext context, String msg) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
}
