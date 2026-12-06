import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../main.dart';
import 'create.dart';
import 'profile.dart';

/// Feed cronológico con likes y comentarios en tiempo real (SSE del backend).
class FeedScreen extends StatefulWidget {
  final String? userId; // si se indica, muestra solo publicaciones de ese usuario
  final String title;
  final bool home; // pantalla de inicio: cámara (filtros), perfil y botón para publicar
  const FeedScreen({super.key, this.userId, this.title = 'UPSGlam', this.home = false});

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  final List<Map<String, dynamic>> _posts = [];
  bool _loading = false;
  bool _hasMore = true;
  bool _newPosts = false;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
    _sub = Api.I.events().listen(_onEvent);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _onEvent(Map<String, dynamic> e) {
    final d = e['data'];
    if (d is! Map) return;
    final idx = _posts.indexWhere((p) => p['id'] == d['postId']);
    setState(() {
      switch (e['type']) {
        case 'LIKE_UPDATED':
          if (idx >= 0) {
            _posts[idx]['likeCount'] = d['likeCount'];
            if (d['userId'] == Api.I.userId) _posts[idx]['likedByMe'] = d['liked'];
          }
        case 'COMMENT_ADDED':
        case 'COMMENT_DELETED':
          if (idx >= 0) _posts[idx]['commentCount'] = d['commentCount'];
        case 'POST_UPDATED':
          if (idx >= 0) _posts[idx]['caption'] = d['caption'];
        case 'POST_DELETED':
          if (idx >= 0) _posts.removeAt(idx);
        case 'POST_CREATED':
          if (widget.userId == null || widget.userId == d['userId']) _newPosts = true;
      }
    });
  }

  void _openCamera() {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CreateScreen())).then((_) => _load(reset: true));
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final q = <String, String>{'limit': '20'};
      if (!reset && _posts.isNotEmpty) q['before'] = _posts.last['createdAt'];
      if (widget.userId != null) q['userId'] = widget.userId!;
      final list = (await Api.I.get('/api/posts', q) as List).map((e) => Map<String, dynamic>.from(e)).toList();
      setState(() {
        if (reset) {
          _posts.clear();
          _newPosts = false;
        }
        _posts.addAll(list);
        _hasMore = list.length == 20;
      });
    } catch (e) {
      showError(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GlassScaffold(
      appBar: AppBar(
        leading: widget.home
            ? IconButton(icon: const Icon(Icons.photo_camera_outlined, size: 28), tooltip: 'Filtros', onPressed: _openCamera)
            : null,
        centerTitle: widget.home,
        title: widget.home
            ? const Text('UPSGlam', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, letterSpacing: -1))
            : Text(widget.title),
        actions: [
          if (widget.home)
            IconButton(
              icon: const Icon(Icons.account_circle_outlined, size: 28),
              tooltip: 'Perfil',
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProfileScreen())).then((_) => _load(reset: true)),
            ),
        ],
      ),
      floatingActionButton: widget.home
          ? FloatingActionButton.extended(
              onPressed: _openCamera,
              backgroundColor: upsGold,
              foregroundColor: upsNavy,
              icon: const Icon(Icons.add_a_photo_rounded),
              label: const Text('Publicar', style: TextStyle(fontWeight: FontWeight.w800)),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: () => _load(reset: true),
        child: Column(children: [
          if (_newPosts)
            MaterialBanner(
              content: const Text('Hay nuevas publicaciones'),
              actions: [TextButton(onPressed: () => _load(reset: true), child: const Text('Ver'))],
            ),
          Expanded(
            child: _posts.isEmpty && !_loading
                ? ListView(children: const [SizedBox(height: 200), Center(child: Text('Aún no hay publicaciones · toca 📷 para crear la primera'))])
                : NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (_hasMore && n.metrics.pixels > n.metrics.maxScrollExtent - 400) _load();
                      return false;
                    },
                    child: ListView.builder(
                      itemCount: _posts.length + (_loading ? 1 : 0),
                      itemBuilder: (ctx, i) => i >= _posts.length
                          ? const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
                          : PostCard(post: _posts[i], onChanged: () => setState(() {}), onDeleted: () => setState(() => _posts.removeAt(i))),
                    ),
                  ),
          ),
        ]),
      ),
    );
  }
}

class PostCard extends StatelessWidget {
  final Map<String, dynamic> post;
  final VoidCallback onChanged;
  final VoidCallback onDeleted;
  const PostCard({super.key, required this.post, required this.onChanged, required this.onDeleted});

  bool get _mine => post['userId'] == Api.I.userId;

  Future<void> _toggleLike(BuildContext context) async {
    final liked = post['likedByMe'] == true;
    try {
      final r = liked ? await Api.I.delete('/api/posts/${post['id']}/like') : await Api.I.put('/api/posts/${post['id']}/like');
      post['likeCount'] = r['likeCount'];
      post['likedByMe'] = r['likedByMe'];
      onChanged();
    } catch (e) {
      showError(context, e);
    }
  }

  Future<void> _menu(BuildContext context, String action) async {
    try {
      if (action == 'edit') {
        final c = await askText(context, 'Editar descripción', 'Descripción', initial: post['caption'] ?? '');
        if (c == null) return;
        final r = await Api.I.patch('/api/posts/${post['id']}', {'caption': c});
        post['caption'] = r['caption'];
        onChanged();
      } else if (action == 'delete') {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Eliminar publicación'),
            content: const Text('Esta acción no se puede deshacer.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar')),
            ],
          ),
        );
        if (ok != true) return;
        await Api.I.delete('/api/posts/${post['id']}');
        onDeleted();
      }
    } catch (e) {
      showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Glass(
      padding: EdgeInsets.zero,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ListTile(
          leading: CircleAvatar(backgroundColor: upsGold, child: Text((post['username'] ?? '?').toString().substring(0, 1).toUpperCase())),
          title: Text(post['username'] ?? ''),
          subtitle: Text('${post['filter']} · ${_fmt(post['createdAt'])}'),
          trailing: _mine
              ? PopupMenuButton<String>(
                  onSelected: (a) => _menu(context, a),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Editar descripción')),
                    PopupMenuItem(value: 'delete', child: Text('Eliminar')),
                  ],
                )
              : null,
        ),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: ClipRRect(borderRadius: BorderRadius.circular(18), child: Image.network(post['imageUrl'], fit: BoxFit.cover, width: double.infinity,
            errorBuilder: (_, __, ___) => const SizedBox(height: 200, child: Center(child: Icon(Icons.broken_image)))))),
        Row(children: [
          IconButton(
            icon: Icon(post['likedByMe'] == true ? Icons.favorite : Icons.favorite_border, color: post['likedByMe'] == true ? const Color(0xFFFF5A7A) : Colors.white),
            onPressed: () => _toggleLike(context),
          ),
          Text('${post['likeCount'] ?? 0}'),
          const SizedBox(width: 12),
          IconButton(
            icon: const Icon(Icons.chat_bubble_outline),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CommentsScreen(post: post))).then((_) => onChanged()),
          ),
          Text('${post['commentCount'] ?? 0}'),
        ]),
        if ((post['caption'] ?? '').toString().isNotEmpty)
          Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: Text(post['caption'])),
      ]),
      ),
    );
  }
}

String _fmt(dynamic iso) {
  final d = DateTime.tryParse('$iso')?.toLocal();
  if (d == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
}

class CommentsScreen extends StatefulWidget {
  final Map<String, dynamic> post;
  const CommentsScreen({super.key, required this.post});

  @override
  State<CommentsScreen> createState() => _CommentsScreenState();
}

class _CommentsScreenState extends State<CommentsScreen> {
  final List<Map<String, dynamic>> _comments = [];
  final _text = TextEditingController();
  bool _sending = false;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = Api.I.events().listen((e) {
      final d = e['data'];
      if (d is! Map || d['postId'] != widget.post['id']) return;
      if (e['type'] == 'COMMENT_ADDED') {
        final c = Map<String, dynamic>.from(d['comment']);
        if (!_comments.any((x) => x['id'] == c['id'])) setState(() => _comments.add(c));
        widget.post['commentCount'] = d['commentCount'];
      } else if (e['type'] == 'COMMENT_DELETED') {
        setState(() => _comments.removeWhere((x) => x['id'] == d['commentId']));
        widget.post['commentCount'] = d['commentCount'];
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = (await Api.I.get('/api/posts/${widget.post['id']}/comments') as List).map((e) => Map<String, dynamic>.from(e));
      setState(() => _comments..clear()..addAll(list));
    } catch (e) {
      showError(context, e);
    }
  }

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final c = Map<String, dynamic>.from(await Api.I.post('/api/posts/${widget.post['id']}/comments', {'content': t}));
      _text.clear();
      if (!_comments.any((x) => x['id'] == c['id'])) setState(() => _comments.add(c));
    } catch (e) {
      showError(context, e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _delete(Map<String, dynamic> c) async {
    try {
      await Api.I.delete('/api/comments/${c['id']}');
      setState(() => _comments.removeWhere((x) => x['id'] == c['id']));
    } catch (e) {
      showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final postOwner = widget.post['userId'] == Api.I.userId;
    return GlassScaffold(
      appBar: AppBar(title: const Text('Comentarios')),
      body: Column(children: [
        Expanded(
          child: _comments.isEmpty
              ? const Center(child: Text('Sé el primero en comentar'))
              : ListView.builder(
                  itemCount: _comments.length,
                  itemBuilder: (_, i) {
                    final c = _comments[i];
                    final canDelete = c['userId'] == Api.I.userId || postOwner;
                    return ListTile(
                      title: Text(c['username'] ?? ''),
                      subtitle: Text(c['content'] ?? ''),
                      trailing: canDelete ? IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _delete(c)) : null,
                    );
                  },
                ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              Expanded(child: TextField(controller: _text, maxLength: 500, decoration: const InputDecoration(hintText: 'Escribe un comentario', counterText: ''))),
              IconButton(onPressed: _sending ? null : _send, icon: const Icon(Icons.send)),
            ]),
          ),
        ),
      ]),
    );
  }
}
