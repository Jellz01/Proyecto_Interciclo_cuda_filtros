import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../main.dart';
import 'auth.dart';
import 'feed.dart';
import 'history.dart';

/// Perfil estilo Instagram: cabecera con estadísticas y dos cuadrículas:
///  - Historial: todas tus imágenes procesadas (con filtro y estado) -> requisito de historial.
///  - Publicaciones: tus posts del feed.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Map<String, dynamic>? _me;
  List<Map<String, dynamic>> _history = [];
  List<Map<String, dynamic>> _posts = [];
  int _tab = 0;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        Api.I.get('/api/me'),
        Api.I.get('/api/processing', {'limit': '60'}),
        Api.I.get('/api/posts', {'limit': '50', if (Api.I.userId != null) 'userId': Api.I.userId!}),
      ]);
      if (!mounted) return;
      setState(() {
        _me = Map<String, dynamic>.from(results[0]);
        _history = (results[1] as List).map((e) => Map<String, dynamic>.from(e)).toList();
        _posts = (results[2] as List).map((e) => Map<String, dynamic>.from(e)).toList();
      });
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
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
            const SizedBox(height: 10),
            TextField(controller: n, decoration: const InputDecoration(labelText: 'Nombre completo')),
            const SizedBox(height: 10),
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
      if (mounted) showError(context, e);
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
      appBar: AppBar(
        title: Text(me == null ? 'Perfil' : '@${me['username']}'),
        actions: [
          IconButton(icon: const Icon(Icons.settings_outlined), tooltip: 'URL de la API',
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()))),
          IconButton(icon: const Icon(Icons.logout), tooltip: 'Cerrar sesión', onPressed: _logout),
        ],
      ),
      body: me == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: CustomScrollView(slivers: [
                SliverToBoxAdapter(child: _header(me)),
                SliverToBoxAdapter(child: _tabs()),
                _grid(),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ]),
            ),
    );
  }

  Widget _header(Map<String, dynamic> me) {
    final initial = (me['username'] ?? '?').toString().substring(0, 1).toUpperCase();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(3),
            decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [upsGold, Color(0xFF7FB2FF)])),
            child: CircleAvatar(
              radius: 40,
              backgroundColor: upsNavy,
              child: Text(initial, style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800, color: Colors.white)),
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              _stat('${me['postCount'] ?? 0}', 'Publicaciones'),
              _stat('${me['completedCount'] ?? 0}', 'Procesadas'),
              _stat('${me['requestCount'] ?? 0}', 'Solicitudes'),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        if ((me['fullName'] ?? '').toString().isNotEmpty)
          Text(me['fullName'], style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        Text(me['email'] ?? '', style: const TextStyle(color: Colors.white54, fontSize: 13)),
        if ((me['bio'] ?? '').toString().isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(me['bio'])),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: OutlinedButton(onPressed: _edit, child: const Text('Editar perfil'))),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FeedScreen())),
              child: const Text('Ver feed'),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _stat(String n, String label) => Column(children: [
        Text(n, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.white70)),
      ]);

  Widget _tabs() {
    Widget tab(int i, IconData icon, String label, int count) => Expanded(
          child: InkWell(
            onTap: () => setState(() => _tab = i),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: _tab == i ? upsGold : Colors.white12, width: _tab == i ? 2 : 1)),
              ),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 20, color: _tab == i ? upsGold : Colors.white60),
                const SizedBox(width: 6),
                Text('$label ($count)', style: TextStyle(fontWeight: FontWeight.w700, color: _tab == i ? Colors.white : Colors.white60)),
              ]),
            ),
          ),
        );
    return Row(children: [
      tab(0, Icons.grid_on_rounded, 'Historial', _history.length),
      tab(1, Icons.photo_library_outlined, 'Publicaciones', _posts.length),
    ]);
  }

  Widget _grid() {
    final items = _tab == 0 ? _history : _posts;
    if (items.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(48),
          child: Column(children: [
            Icon(_tab == 0 ? Icons.auto_awesome : Icons.photo_outlined, size: 48, color: Colors.white38),
            const SizedBox(height: 10),
            Text(_loading ? 'Cargando…' : (_tab == 0 ? 'Aún no procesas imágenes' : 'Aún no publicas nada'),
                style: const TextStyle(color: Colors.white60)),
          ]),
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.all(2),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
        delegate: SliverChildBuilderDelegate(
          (ctx, i) => _tab == 0 ? _historyTile(items[i]) : _postTile(items[i]),
          childCount: items.length,
        ),
      ),
    );
  }

  Widget _historyTile(Map<String, dynamic> r) {
    final url = r['resultUrl'] ?? r['originalUrl'];
    final status = r['status'] as String?;
    final bad = status == 'FAILED' || status == 'REJECTED';
    return GestureDetector(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RequestDetailScreen(request: r))).then((_) => _load()),
      child: Stack(fit: StackFit.expand, children: [
        url == null
            ? Container(color: Colors.white10, child: const Icon(Icons.image_outlined))
            : Image.network(url, fit: BoxFit.cover, errorBuilder: (_, _, _) => Container(color: Colors.white10, child: const Icon(Icons.broken_image))),
        if (bad) Container(color: Colors.black54, child: const Icon(Icons.error_outline, color: Color(0xFFFF8A8A))),
        if (status != null && status != 'COMPLETED' && !bad)
          Container(color: Colors.black45, child: const Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))),
        Positioned(
          left: 4,
          bottom: 4,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
            child: Text('${r['filterName'] ?? r['filter']}'.split(' ').first, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
          ),
        ),
        if (r['postId'] != null) const Positioned(right: 4, top: 4, child: Icon(Icons.public, size: 16, color: upsGold)),
      ]),
    );
  }

  Widget _postTile(Map<String, dynamic> p) {
    return GestureDetector(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => _PostView(post: p))).then((_) => _load()),
      child: Stack(fit: StackFit.expand, children: [
        Image.network(p['imageUrl'], fit: BoxFit.cover, errorBuilder: (_, _, _) => Container(color: Colors.white10)),
        Positioned(
          left: 4,
          bottom: 4,
          child: Row(children: [
            const Icon(Icons.favorite, size: 13, color: Colors.white),
            Text(' ${p['likeCount'] ?? 0}  ', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, shadows: [Shadow(blurRadius: 4)])),
            const Icon(Icons.chat_bubble, size: 12, color: Colors.white),
            Text(' ${p['commentCount'] ?? 0}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, shadows: [Shadow(blurRadius: 4)])),
          ]),
        ),
      ]),
    );
  }
}

/// Una publicación propia a pantalla completa (likes, comentarios, editar, eliminar).
class _PostView extends StatefulWidget {
  final Map<String, dynamic> post;
  const _PostView({required this.post});

  @override
  State<_PostView> createState() => _PostViewState();
}

class _PostViewState extends State<_PostView> {
  bool _deleted = false;

  @override
  Widget build(BuildContext context) {
    return GlassScaffold(
      appBar: AppBar(title: const Text('Publicación')),
      body: _deleted
          ? const Center(child: Text('Publicación eliminada'))
          : ListView(children: [
              PostCard(
                post: widget.post,
                onChanged: () => setState(() {}),
                onDeleted: () => setState(() => _deleted = true),
              ),
            ]),
    );
  }
}
