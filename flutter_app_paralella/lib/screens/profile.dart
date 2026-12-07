import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../main.dart';
import 'auth.dart';
import 'feed.dart';
import 'history.dart';

/// Perfil estilo Instagram.
///  - Propio (userId == null): estadísticas, editar, historial privado de procesamiento y publicaciones.
///  - De otro usuario: botón Seguir / Siguiendo y cuadrícula de sus publicaciones.
class ProfileScreen extends StatefulWidget {
  final String? userId;
  const ProfileScreen({super.key, this.userId});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Map<String, dynamic>? _me;
  List<Map<String, dynamic>> _history = [];
  List<Map<String, dynamic>> _posts = [];
  int _tab = 0;
  bool _loading = false;
  bool _following = false; // petición de seguir en curso

  bool get _isMe => widget.userId == null || widget.userId == Api.I.userId;
  String? get _uid => _isMe ? Api.I.userId : widget.userId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        Api.I.get(_isMe ? '/api/me' : '/api/users/${widget.userId}'),
        Api.I.get('/api/posts', {'limit': '50', if (_uid != null) 'userId': _uid!}),
        if (_isMe) Api.I.get('/api/processing', {'limit': '60'}),
      ]);
      if (!mounted) return;
      setState(() {
        _me = Map<String, dynamic>.from(results[0]);
        _posts = (results[1] as List).map((e) => Map<String, dynamic>.from(e)).toList();
        if (_isMe) _history = (results[2] as List).map((e) => Map<String, dynamic>.from(e)).toList();
      });
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleFollow() async {
    if (_following || _me == null) return;
    setState(() => _following = true);
    try {
      final path = '/api/users/${widget.userId}/follow';
      final r = _me!['followedByMe'] == true ? await Api.I.delete(path) : await Api.I.put(path);
      if (mounted) setState(() => _me = Map<String, dynamic>.from(r));
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _following = false);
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
      await Api.I.patch('/api/me', {'username': u.text.trim(), 'fullName': n.text.trim(), 'bio': b.text.trim()});
      _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _logout() async {
    await Api.I.logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const LoginScreen()), (_) => false);
  }

  void _openList(String title, String path) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => UsersListScreen(title: title, path: path))).then((_) => _load());
  }

  @override
  Widget build(BuildContext context) {
    final me = _me;
    return GlassScaffold(
      appBar: AppBar(
        title: Text(me == null ? 'Perfil' : '@${me['username']}'),
        actions: [
          if (_isMe) ...[
            IconButton(icon: const Icon(Icons.person_search_outlined), tooltip: 'Buscar usuarios',
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const UsersListScreen(title: 'Buscar', path: '/api/users', search: true)))),
            IconButton(icon: const Icon(Icons.settings_outlined), tooltip: 'URL de la API',
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()))),
            IconButton(icon: const Icon(Icons.logout), tooltip: 'Cerrar sesión', onPressed: _logout),
          ],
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
    final followed = me['followedByMe'] == true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Avatar(username: me['username'], radius: 40, ring: true),
          const SizedBox(width: 16),
          Expanded(
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              _stat('${me['postCount'] ?? 0}', 'Publicaciones', null),
              _stat('${me['followers'] ?? 0}', 'Seguidores', () => _openList('Seguidores', '/api/users/${me['id']}/followers')),
              _stat('${me['following'] ?? 0}', 'Seguidos', () => _openList('Seguidos', '/api/users/${me['id']}/following')),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        if ((me['fullName'] ?? '').toString().isNotEmpty)
          Text(me['fullName'], style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        if (_isMe) Text(me['email'] ?? '', style: const TextStyle(color: inkFaint, fontSize: 13)),
        if (!_isMe && me['followsMe'] == true)
          const Padding(padding: EdgeInsets.only(top: 2), child: Text('Te sigue', style: TextStyle(color: inkFaint, fontSize: 13))),
        if ((me['bio'] ?? '').toString().isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(me['bio'])),
        if (_isMe)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('${me['completedCount'] ?? 0} imágenes procesadas en GPU · ${me['requestCount'] ?? 0} solicitudes',
                style: const TextStyle(color: inkSoft, fontSize: 12)),
          ),
        const SizedBox(height: 12),
        if (_isMe)
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: _edit, child: const Text('Editar perfil'))),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const UsersListScreen(title: 'Buscar', path: '/api/users', search: true))),
                child: const Text('Buscar personas'),
              ),
            ),
          ])
        else
          SizedBox(
            width: double.infinity,
            child: followed
                ? OutlinedButton(onPressed: _following ? null : _toggleFollow, child: const Text('Siguiendo ✓'))
                : FilledButton(onPressed: _following ? null : _toggleFollow, child: const Text('Seguir')),
          ),
      ]),
    );
  }

  Widget _stat(String n, String label, VoidCallback? onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(children: [
            Text(n, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            Text(label, style: const TextStyle(fontSize: 12, color: inkSoft)),
          ]),
        ),
      );

  Widget _tabs() {
    Widget tab(int i, IconData icon, String label, int count) => Expanded(
          child: InkWell(
            onTap: () => setState(() => _tab = i),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: _tab == i ? upsBlue : inkLine, width: _tab == i ? 2 : 1)),
              ),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 20, color: _tab == i ? upsBlue : inkSoft),
                const SizedBox(width: 6),
                Text('$label ($count)', style: TextStyle(fontWeight: FontWeight.w700, color: _tab == i ? inkStrong : inkSoft)),
              ]),
            ),
          ),
        );
    if (!_isMe) return Row(children: [tab(0, Icons.grid_on_rounded, 'Publicaciones', _posts.length)]);
    return Row(children: [
      tab(0, Icons.photo_library_outlined, 'Publicaciones', _posts.length),
      tab(1, Icons.history_rounded, 'Historial', _history.length),
    ]);
  }

  Widget _grid() {
    final showHistory = _isMe && _tab == 1;
    final items = showHistory ? _history : _posts;
    if (items.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(48),
          child: Column(children: [
            Icon(showHistory ? Icons.auto_awesome : Icons.photo_outlined, size: 48, color: inkFaint),
            const SizedBox(height: 10),
            Text(_loading ? 'Cargando…' : (showHistory ? 'Aún no procesas imágenes' : 'Sin publicaciones todavía'),
                style: const TextStyle(color: inkSoft)),
          ]),
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.all(2),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
        delegate: SliverChildBuilderDelegate(
          (ctx, i) => showHistory ? _historyTile(items[i]) : _postTile(items[i]),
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
            ? Container(color: inkLine, child: const Icon(Icons.image_outlined))
            : Image.network(url, fit: BoxFit.cover, errorBuilder: (_, _, _) => Container(color: inkLine, child: const Icon(Icons.broken_image))),
        if (bad) Container(color: Colors.black54, child: const Icon(Icons.error_outline, color: Color(0xFFFF8A8A))),
        if (status != null && status != 'COMPLETED' && !bad)
          Container(color: Colors.black45, child: const Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))),
        Positioned(
          left: 4,
          bottom: 4,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
            child: Text('${r['filterName'] ?? r['filter']}'.split(' ').first, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Colors.white)),
          ),
        ),
        if (r['postId'] != null) const Positioned(right: 4, top: 4, child: Icon(Icons.public, size: 16, color: upsGold)),
      ]),
    );
  }

  Widget _postTile(Map<String, dynamic> p) {
    return GestureDetector(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PostView(post: p))).then((_) => _load()),
      child: Stack(fit: StackFit.expand, children: [
        Image.network(p['imageUrl'], fit: BoxFit.cover, errorBuilder: (_, _, _) => Container(color: inkLine)),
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

/// Avatar con la inicial del usuario (con anillo degradado opcional, estilo historias).
class Avatar extends StatelessWidget {
  final String? username;
  final double radius;
  final bool ring;
  const Avatar({super.key, required this.username, this.radius = 18, this.ring = false});

  @override
  Widget build(BuildContext context) {
    final name = (username == null || username!.isEmpty) ? '?' : username!;
    const palette = [Color(0xFF1E6BC0), Color(0xFF7B4FD6), Color(0xFFD65A7B), Color(0xFF2EA37A), Color(0xFFE07A2E), Color(0xFF0B7A8C)];
    final avatar = CircleAvatar(
      radius: radius,
      backgroundColor: palette[name.codeUnits.fold<int>(0, (a, b) => a + b) % palette.length],
      child: Text(name.substring(0, 1).toUpperCase(),
          style: TextStyle(fontSize: radius * 0.85, fontWeight: FontWeight.w800, color: Colors.white)),
    );
    if (!ring) return avatar;
    return Container(
      padding: EdgeInsets.all(radius * 0.08),
      decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [upsGold, Color(0xFF7FB2FF)])),
      child: Container(
        padding: EdgeInsets.all(radius * 0.06),
        decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white),
        child: avatar,
      ),
    );
  }
}

/// Abre el perfil de un usuario (propio o ajeno).
void openProfile(BuildContext context, String? userId) {
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProfileScreen(userId: userId)));
}

/// Lista de usuarios (seguidores, seguidos o búsqueda) con botón Seguir.
class UsersListScreen extends StatefulWidget {
  final String title;
  final String path;
  final bool search;
  const UsersListScreen({super.key, required this.title, required this.path, this.search = false});

  @override
  State<UsersListScreen> createState() => _UsersListScreenState();
}

class _UsersListScreenState extends State<UsersListScreen> {
  List<Map<String, dynamic>> _users = [];
  final _q = TextEditingController();
  Timer? _debounce;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final list = await Api.I.get(widget.path, widget.search ? {'q': _q.text.trim()} : null) as List;
      if (mounted) setState(() => _users = list.map((e) => Map<String, dynamic>.from(e)).toList());
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggle(Map<String, dynamic> u) async {
    final path = '/api/users/${u['id']}/follow';
    try {
      final r = u['followedByMe'] == true ? await Api.I.delete(path) : await Api.I.put(path);
      setState(() => u['followedByMe'] = r['followedByMe']);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GlassScaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Column(children: [
        if (widget.search)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: TextField(
              controller: _q,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'Buscar por usuario o nombre', prefixIcon: Icon(Icons.search)),
              onChanged: (_) {
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 350), _load);
              },
            ),
          ),
        Expanded(
          child: _users.isEmpty
              ? Center(child: Text(_loading ? 'Cargando…' : 'Sin resultados', style: const TextStyle(color: inkSoft)))
              : ListView.builder(
                  itemCount: _users.length,
                  itemBuilder: (_, i) {
                    final u = _users[i];
                    final isMe = u['id'] == Api.I.userId;
                    final followed = u['followedByMe'] == true;
                    return ListTile(
                      leading: Avatar(username: u['username'], radius: 22),
                      title: Text(u['username'] ?? '', style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: (u['fullName'] ?? '').toString().isEmpty ? null : Text(u['fullName']),
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProfileScreen(userId: u['id']))).then((_) => _load()),
                      trailing: isMe
                          ? null
                          : SizedBox(
                              width: 120,
                              child: followed
                                  ? OutlinedButton(style: OutlinedButton.styleFrom(minimumSize: const Size(0, 38)), onPressed: () => _toggle(u), child: const Text('Siguiendo'))
                                  : FilledButton(style: FilledButton.styleFrom(minimumSize: const Size(0, 38)), onPressed: () => _toggle(u), child: const Text('Seguir')),
                            ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

/// Una publicación a pantalla completa (likes, comentarios; editar y eliminar si es propia).
class PostView extends StatefulWidget {
  final Map<String, dynamic> post;
  const PostView({super.key, required this.post});

  @override
  State<PostView> createState() => _PostViewState();
}

class _PostViewState extends State<PostView> {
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
