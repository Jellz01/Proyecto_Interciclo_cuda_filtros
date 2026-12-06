import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../main.dart';
import 'auth.dart';
import 'feed.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Map<String, dynamic>? _me;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final m = Map<String, dynamic>.from(await Api.I.get('/api/me'));
      setState(() => _me = m);
    } catch (e) {
      showError(context, e);
    }
  }

  Future<void> _edit() async {
    final u = TextEditingController(text: _me?['username']);
    final n = TextEditingController(text: _me?['fullName']);
    final b = TextEditingController(text: _me?['bio']);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Editar perfil'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: u, decoration: const InputDecoration(labelText: 'Usuario')),
            TextField(controller: n, decoration: const InputDecoration(labelText: 'Nombre completo')),
            TextField(controller: b, maxLength: 300, maxLines: 3, decoration: const InputDecoration(labelText: 'Biografía')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final m = await Api.I.patch('/api/me', {'username': u.text.trim(), 'fullName': n.text.trim(), 'bio': b.text.trim()});
      setState(() => _me = Map<String, dynamic>.from(m));
    } catch (e) {
      showError(context, e);
    }
  }

  Future<void> _logout() async {
    await Api.I.logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const LoginScreen()), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final me = _me;
    return GlassScaffold(
      appBar: AppBar(title: const Text('Mi perfil'), actions: [
        IconButton(icon: const Icon(Icons.settings), onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()))),
        IconButton(icon: const Icon(Icons.logout), tooltip: 'Cerrar sesión', onPressed: _logout),
      ]),
      body: me == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.all(16), children: [
                Center(child: CircleAvatar(radius: 40, backgroundColor: upsBlue,
                    child: Text((me['username'] ?? '?').toString().substring(0, 1).toUpperCase(), style: const TextStyle(fontSize: 32, color: Colors.white)))),
                const SizedBox(height: 8),
                Center(child: Text('@${me['username']}', style: Theme.of(context).textTheme.titleLarge)),
                if ((me['fullName'] ?? '').toString().isNotEmpty) Center(child: Text(me['fullName'])),
                Center(child: Text(me['email'] ?? '', style: const TextStyle(color: Colors.grey))),
                if ((me['bio'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(me['bio'], textAlign: TextAlign.center)),
                const SizedBox(height: 16),
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  _stat('Publicaciones', me['postCount']),
                  _stat('Procesadas', me['completedCount']),
                  _stat('Solicitudes', me['requestCount']),
                ]),
                const SizedBox(height: 16),
                OutlinedButton.icon(onPressed: _edit, icon: const Icon(Icons.edit), label: const Text('Editar perfil')),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => FeedScreen(userId: Api.I.userId, title: 'Mis publicaciones'))),
                  icon: const Icon(Icons.grid_on),
                  label: const Text('Mis publicaciones'),
                ),
                const SizedBox(height: 16),
                Text('API: ${Api.I.baseUrl}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
              ]),
            ),
    );
  }

  Widget _stat(String label, dynamic v) => Column(children: [
        Text('${v ?? 0}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        Text(label),
      ]);
}
