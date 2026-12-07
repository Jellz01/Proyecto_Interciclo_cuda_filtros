import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../main.dart';
import 'profile.dart';

/// Pantalla de filtros estilo Snapchat:
///  - Foto a pantalla completa; se desliza a izquierda/derecha para cambiar de filtro.
///  - Carrusel inferior de burbujas (una por filtro) sincronizado con el deslizamiento.
///  - Al detenerse en un filtro se procesa REALMENTE en la GPU (no hay vistas previas
///    simuladas en el teléfono). Los resultados se guardan en memoria por filtro+parámetros.
///  - Botones laterales: ajustar parámetros, guardar en la galería, publicar.
class CreateScreen extends StatefulWidget {
  final VoidCallback? onProcessed;
  const CreateScreen({super.key, this.onProcessed});

  @override
  State<CreateScreen> createState() => _CreateScreenState();
}

/// Estado de una solicitud de procesamiento para un filtro+parámetros concretos.
class _Job {
  String? requestId;
  String status = 'SENDING';
  Map<String, dynamic>? data;
  String? error;
  Timer? poll;
  bool get done => status == 'COMPLETED' || status == 'FAILED' || status == 'REJECTED';
}

class _CreateScreenState extends State<CreateScreen> {
  static const _bubble = 72.0;

  List<Map<String, dynamic>> _filters = [];
  final Map<String, Map<String, dynamic>> _params = {}; // code -> params actuales
  final Map<String, _Job> _jobs = {}; // clave filtro+params -> trabajo

  Uint8List? _image;
  String _filename = 'imagen.jpg';
  String _session = Api.newKey(); // identifica la imagen actual (idempotencia)

  final _page = PageController();
  final _carousel = ScrollController();
  int _index = 0; // 0 = Original, 1..n = filtros
  bool _compare = false; // comparador Antes / Después
  Timer? _debounce;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _loadFilters();
    _sub = Api.I.events().listen((e) {
      final d = e['data'];
      if (e['type'] != 'PROCESSING_UPDATED' || d is! Map) return;
      for (final j in _jobs.values) {
        if (j.requestId == d['requestId'] && !j.done) _refresh(j);
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    for (final j in _jobs.values) {
      j.poll?.cancel();
    }
    _sub?.cancel();
    _page.dispose();
    _carousel.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ datos

  Future<void> _loadFilters() async {
    try {
      final list = (await Api.I.get('/api/filters') as List).map((e) => Map<String, dynamic>.from(e)).toList();
      if (!mounted) return;
      setState(() {
        _filters = list;
        for (final f in list) {
          final schema = Map<String, dynamic>.from(f['paramsSchema'] ?? {});
          _params[f['code']] = {for (final e in schema.entries) e.key: e.value['default']};
        }
      });
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Map<String, dynamic>? get _filter => _index == 0 || _filters.isEmpty ? null : _filters[_index - 1];

  String _key(String code) => '$code|${jsonEncode(_params[code])}';

  _Job? get _job => _filter == null ? null : _jobs[_key(_filter!['code'])];

  Future<void> _pick(ImageSource src) async {
    final x = await ImagePicker().pickImage(source: src, maxWidth: 4096, maxHeight: 4096, imageQuality: 95);
    if (x == null) return;
    final bytes = await x.readAsBytes();
    for (final j in _jobs.values) {
      j.poll?.cancel();
    }
    setState(() {
      _image = bytes;
      _filename = x.name;
      _session = Api.newKey();
      _jobs.clear();
      _index = 0;
    });
    if (_page.hasClients) _page.jumpToPage(0);
    if (_carousel.hasClients) _carousel.jumpTo(0);
  }

  void _closeImage() {
    for (final j in _jobs.values) {
      j.poll?.cancel();
    }
    setState(() {
      _image = null;
      _jobs.clear();
      _index = 0;
    });
  }

  // ------------------------------------------------------------ procesamiento GPU

  void _onPage(int i) {
    setState(() {
      _index = i;
      _compare = false;
    });
    if (_carousel.hasClients) {
      _carousel.animateTo(i * _bubble, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
    _debounce?.cancel();
    // Se procesa al detenerse ~0.6 s en un filtro (evita enviar uno por cada filtro que se cruza).
    _debounce = Timer(const Duration(milliseconds: 600), _processCurrent);
  }

  Future<void> _processCurrent({bool retry = false}) async {
    final f = _filter;
    if (f == null || _image == null) return;
    final code = f['code'] as String;
    final key = _key(code);
    final existing = _jobs[key];
    if (existing != null && !(retry && existing.done && existing.status != 'COMPLETED')) return;

    final job = _Job();
    setState(() => _jobs[key] = job);
    // Misma imagen + filtro + parámetros => misma Idempotency-Key => el backend no duplica.
    final idem = '${_session.substring(0, 12)}-$code-${jsonEncode(_params[code]).hashCode.toUnsigned(32)}${retry ? '-r${DateTime.now().millisecondsSinceEpoch}' : ''}';
    try {
      final r = await Api.I.submitProcessing(
          bytes: _image!, filename: _filename, filter: code, params: Map.of(_params[code]!), idempotencyKey: idem);
      job.requestId = r['requestId'];
      job.status = r['status'] ?? 'PENDING';
      job.poll = Timer.periodic(const Duration(milliseconds: 900), (_) => _refresh(job));
      _refresh(job);
    } on ApiException catch (e) {
      job
        ..status = e.status == 429 ? 'REJECTED' : 'FAILED'
        ..error = e.toString();
    } catch (e) {
      job
        ..status = 'FAILED'
        ..error = e.toString();
    }
    if (mounted) setState(() {});
  }

  Future<void> _refresh(_Job job) async {
    if (job.requestId == null) return;
    try {
      final r = Map<String, dynamic>.from(await Api.I.get('/api/processing/${job.requestId}'));
      job.data = r;
      job.status = r['status'];
      if (r['error'] != null) job.error = '${r['error']['code']}: ${r['error']['message']}';
      if (job.done) {
        job.poll?.cancel();
        if (job.status == 'COMPLETED' && r['resultUrl'] != null && mounted) {
          precacheImage(NetworkImage(r['resultUrl']), context);
        }
        widget.onProcessed?.call();
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  // ------------------------------------------------------------ acciones

  Future<void> _save() async {
    final url = _job?.data?['resultUrl'];
    if (url == null) return;
    try {
      final bytes = await Api.I.download(url);
      if (!await Gal.hasAccess()) await Gal.requestAccess();
      await Gal.putImageBytes(bytes, name: 'upsglam_${_job!.requestId}');
      if (mounted) showInfo(context, 'Guardada en la galería');
    } catch (e) {
      if (mounted) showError(context, 'No se pudo guardar: $e');
    }
  }

  Future<void> _publish() async {
    final job = _job;
    if (job == null || job.data == null) return;
    final caption = await askText(context, 'Publicar', 'Escribe una descripción (opcional)');
    if (caption == null) return;
    try {
      await Api.I.post('/api/posts', {'requestId': job.requestId, 'caption': caption});
      job.data!['postId'] = 'ok';
      if (mounted) {
        setState(() {});
        showInfo(context, 'Publicado en el feed ✨');
        Navigator.of(context).maybePop();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _tune() async {
    final f = _filter;
    if (f == null) return;
    final code = f['code'] as String;
    final schema = Map<String, dynamic>.from(f['paramsSchema'] ?? {});
    if (schema.isEmpty) return;
    final before = jsonEncode(_params[code]);
    await showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.all(12),
          child: Glass(
            radius: 28,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: inkLine, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 12),
              Text(f['name'], style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(f['description'] ?? '', style: const TextStyle(fontSize: 12, color: inkSoft)),
              const SizedBox(height: 12),
              ...schema.entries.map((e) => _paramControl(code, e.key, Map<String, dynamic>.from(e.value), () => setSheet(() {}))),
              const SizedBox(height: 8),
              FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Aplicar en GPU')),
            ]),
          ),
        ),
      ),
    );
    if (jsonEncode(_params[code]) != before) {
      setState(() {});
      _processCurrent();
    }
  }

  Widget _paramControl(String code, String name, Map<String, dynamic> s, VoidCallback changed) {
    final p = _params[code]!;
    if (s['type'] == 'enum') {
      final values = List.from(s['values']);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final v in values)
            ChoiceChip(
              label: Text('$v'),
              selected: p[name] == v,
              onSelected: (_) {
                p[name] = v;
                changed();
              },
            ),
        ]),
      );
    }
    final min = (s['min'] as num).toDouble();
    final max = (s['max'] as num).toDouble();
    final isInt = s['type'] == 'int';
    final odd = s['odd'] == true;
    final value = ((p[name] ?? s['default']) as num).toDouble().clamp(min, max);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('$name: ${isInt ? value.round() : value.toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.w600)),
      Slider(
        value: value, min: min, max: max,
        divisions: isInt ? ((max - min) / (odd ? 2 : 1)).round() : 40,
        onChanged: (v) {
          p[name] = isInt ? v.round() : double.parse(v.toStringAsFixed(2));
          changed();
        },
      ),
    ]);
  }

  // ------------------------------------------------------------ UI

  static IconData _icon(String? code) => switch (code) {
        'mean' => Icons.blur_on,
        'sharpen' => Icons.auto_fix_high,
        'laplacian' => Icons.grain,
        'sobel' => Icons.texture,
        'emboss' => Icons.layers,
        'ups_brand' => Icons.school,
        'neon' => Icons.flare,
        'oleo' => Icons.brush,
        'aberracion' => Icons.vignette,
        _ => Icons.image_outlined,
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: _image == null ? _picker() : _studio(),
    );
  }

  void _openProfile() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProfileScreen()));

  Widget _topBar({required bool studio}) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (studio)
              _roundButton(Icons.close, _closeImage)
            else
              _roundButton(Icons.arrow_back_rounded, () => Navigator.of(context).maybePop()),
            const SizedBox(width: 10),
            Expanded(child: studio ? _infoPill() : const SizedBox()),
            if (!studio) _roundButton(Icons.person_rounded, _openProfile),
          ]),
        ),
      );

  Widget _picker() {
    return Stack(children: [
      const Positioned.fill(child: GlassBackground()),
      Positioned(top: 0, left: 0, right: 0, child: _topBar(studio: false)),
      SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.auto_awesome, size: 72, color: upsBlue),
              const SizedBox(height: 16),
              const Text('Filtros en GPU', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              const Text('Elige una foto y desliza para probar los 6 filtros.\nCada uno se procesa con kernels propios en PyCUDA.',
                  textAlign: TextAlign.center, style: TextStyle(color: inkSoft)),
              const SizedBox(height: 28),
              FilledButton.icon(onPressed: () => _pick(ImageSource.camera), icon: const Icon(Icons.photo_camera), label: const Text('Tomar foto')),
              const SizedBox(height: 12),
              OutlinedButton.icon(onPressed: () => _pick(ImageSource.gallery), icon: const Icon(Icons.photo_library_outlined), label: const Text('Elegir de la galería')),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _studio() {
    final pages = _filters.length + 1;
    return Stack(children: [
      // Foto a pantalla completa; deslizar cambia de filtro
      Positioned.fill(
        child: PageView.builder(
          controller: _page,
          physics: _compare ? const NeverScrollableScrollPhysics() : null,
          itemCount: pages,
          onPageChanged: _onPage,
          itemBuilder: (_, i) => _photo(i),
        ),
      ),
      // Degradados para legibilidad
      const Positioned(top: 0, left: 0, right: 0, height: 160, child: _Shade(top: true)),
      const Positioned(bottom: 0, left: 0, right: 0, height: 260, child: _Shade(top: false)),
      // Barra superior
      Positioned(top: 0, left: 0, right: 0, child: _topBar(studio: true)),
      // Botones laterales
      Positioned(
        right: 12,
        top: 0,
        bottom: 0,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_filter != null && (_filter!['paramsSchema'] as Map).isNotEmpty) _sideButton(Icons.tune, 'Ajustar', _tune),
            _sideButton(_compare ? Icons.compare : Icons.compare_outlined, _compare ? 'Listo' : 'Comparar',
                _job?.status == 'COMPLETED' ? () => setState(() => _compare = !_compare) : null),
            _sideButton(Icons.download_rounded, 'Guardar', _job?.status == 'COMPLETED' ? _save : null),
            _sideButton(
              _job?.data?['postId'] != null ? Icons.check_circle : Icons.send_rounded,
              _job?.data?['postId'] != null ? 'Publicado' : 'Publicar',
              _job?.status == 'COMPLETED' && _job?.data?['postId'] == null ? _publish : null,
            ),
          ]),
        ),
      ),
      // Carrusel de filtros
      Positioned(left: 0, right: 0, bottom: 0, child: SafeArea(top: false, minimum: const EdgeInsets.only(bottom: 16), child: _filterCarousel())),
    ]);
  }

  Widget _photo(int i) {
    final code = i == 0 ? null : _filters[i - 1]['code'] as String;
    final job = code == null ? null : _jobs[_key(code)];
    final url = job?.data?['resultUrl'];
    final busy = job != null && !job.done;
    if (url != null && _compare && i == _index) {
      return BeforeAfter(original: Image.memory(_image!, fit: BoxFit.contain), result: Image.network(url, fit: BoxFit.contain));
    }
    return Stack(fit: StackFit.expand, children: [
      if (url != null)
        Image.network(url, fit: BoxFit.contain, gaplessPlayback: true,
            loadingBuilder: (c, w, p) => p == null ? w : Image.memory(_image!, fit: BoxFit.contain))
      else
        Image.memory(_image!, fit: BoxFit.contain, gaplessPlayback: true),
      if (busy || (code != null && job == null))
        Container(
          color: Colors.black26,
          child: Center(
            child: Glass(
              radius: 40,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: upsGold)),
                const SizedBox(width: 12),
                Text(job == null ? 'Detente para procesar…' : 'Procesando en GPU · ${job.status}'),
              ]),
            ),
          ),
        ),
      if (job != null && job.done && job.status != 'COMPLETED')
        Center(
          child: Glass(
            radius: 24,
            padding: const EdgeInsets.all(18),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.error_outline, color: Color(0xFFFF8A8A), size: 36),
              const SizedBox(height: 8),
              Text(job.error ?? job.status, textAlign: TextAlign.center),
              const SizedBox(height: 10),
              TextButton.icon(onPressed: () => _processCurrent(retry: true), icon: const Icon(Icons.refresh), label: const Text('Reintentar')),
            ]),
          ),
        ),
    ]);
  }

  Widget _infoPill() {
    final f = _filter;
    final m = _job?.data?['gpuMetrics'];
    final t = _job?.data?['timings'];
    final lines = <String>[
      if (f == null) 'Desliza ← → para cambiar de filtro',
      if (m != null && m['gpuTime'] != null) 'GPU ${m['gpuTime']} ms · ${m['threadsTotal']} hilos · bloque ${m['block']}',
      if (m != null && m['gpuTime'] == null && _job?.status == 'COMPLETED') 'Métricas GPU no disponibles (${m['gpuName'] ?? 'sin GPU'})',
      if (t != null && t['totalMs'] != null) 'Total ${(t['totalMs'] as num).toStringAsFixed(0)} ms',
    ];
    return Glass(
      radius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(_icon(f?['code']), size: 18, color: upsGold),
          const SizedBox(width: 8),
          Expanded(child: Text(f?['name'] ?? 'Original', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16), overflow: TextOverflow.ellipsis)),
          if (_job != null) _statusDot(_job!.status),
        ]),
        for (final l in lines) Padding(padding: const EdgeInsets.only(top: 2), child: Text(l, style: const TextStyle(fontSize: 11.5, color: inkSoft))),
      ]),
    );
  }

  Widget _statusDot(String s) {
    final c = switch (s) { 'COMPLETED' => const Color(0xFF5EE29A), 'FAILED' || 'REJECTED' => const Color(0xFFFF8A8A), _ => upsGold };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(10), border: Border.all(color: c)),
      child: Text(s, style: TextStyle(fontSize: 10, color: c, fontWeight: FontWeight.w700)),
    );
  }

  Widget _filterCarousel() {
    final w = MediaQuery.of(context).size.width;
    final count = _filters.length + 1;
    return SizedBox(
      height: _bubble + 26,
      child: ListView.builder(
        controller: _carousel,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: (w - _bubble) / 2),
        itemCount: count,
        itemBuilder: (_, i) {
          final selected = i == _index;
          final code = i == 0 ? null : _filters[i - 1]['code'] as String;
          final job = code == null ? null : _jobs[_key(code)];
          final name = i == 0 ? 'Original' : (_filters[i - 1]['name'] as String).split(' ').first;
          return GestureDetector(
            onTap: () => _page.animateToPage(i, duration: const Duration(milliseconds: 300), curve: Curves.easeOut),
            child: SizedBox(
              width: _bubble,
              child: Column(children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: selected ? 64 : 52,
                  height: selected ? 64 : 52,
                  margin: EdgeInsets.only(top: selected ? 0 : 6),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: selected ? upsGold : Colors.white54, width: selected ? 3 : 1.5),
                    image: DecorationImage(image: MemoryImage(_image!), fit: BoxFit.cover,
                        colorFilter: i == 0 ? null : ColorFilter.mode(Colors.black.withValues(alpha: 0.45), BlendMode.darken)),
                  ),
                  child: Stack(alignment: Alignment.center, children: [
                    if (i > 0) Icon(_icon(code), color: Colors.white, size: selected ? 26 : 20),
                    if (job?.status == 'COMPLETED')
                      const Positioned(right: 2, bottom: 2, child: Icon(Icons.check_circle, size: 14, color: Color(0xFF5EE29A))),
                  ]),
                ),
                const SizedBox(height: 4),
                Text(name, style: TextStyle(fontSize: 11, fontWeight: selected ? FontWeight.w800 : FontWeight.w500, color: selected ? upsGold : Colors.white70)),
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _roundButton(IconData icon, VoidCallback onTap) => Glass(
        radius: 22,
        padding: EdgeInsets.zero,
        child: IconButton(icon: Icon(icon), onPressed: onTap),
      );

  Widget _sideButton(IconData icon, String label, VoidCallback? onTap) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Opacity(
          opacity: onTap == null ? 0.4 : 1,
          child: Column(children: [
            Glass(radius: 26, padding: EdgeInsets.zero, child: IconButton(icon: Icon(icon), onPressed: onTap)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 11, shadows: [Shadow(blurRadius: 6)])),
          ]),
        ),
      );
}

class _Shade extends StatelessWidget {
  final bool top;
  const _Shade({required this.top});

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: top ? Alignment.topCenter : Alignment.bottomCenter,
              end: top ? Alignment.bottomCenter : Alignment.topCenter,
              colors: [Colors.black.withValues(alpha: 0.65), Colors.transparent],
            ),
          ),
        ),
      );
}

Future<String?> askText(BuildContext context, String title, String hint, {String initial = ''}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, maxLength: 500, maxLines: 3, decoration: InputDecoration(hintText: hint)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Aceptar')),
      ],
    ),
  );
}


/// Comparador Antes / Después: arrastra la línea para ver el original (izquierda)
/// frente al resultado procesado en GPU (derecha).
class BeforeAfter extends StatefulWidget {
  final Widget original;
  final Widget result;
  const BeforeAfter({super.key, required this.original, required this.result});

  @override
  State<BeforeAfter> createState() => _BeforeAfterState();
}

class _BeforeAfterState extends State<BeforeAfter> {
  double _f = 0.5;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, c) {
      final w = c.maxWidth;
      void move(double dx) => setState(() => _f = (dx / w).clamp(0.02, 0.98));
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) => move(d.localPosition.dx),
        onTapDown: (d) => move(d.localPosition.dx),
        child: Stack(fit: StackFit.expand, children: [
          widget.result,
          ClipRect(clipper: _LeftClip(_f), child: widget.original),
          Positioned(
            left: w * _f - 1.5,
            top: 0,
            bottom: 0,
            child: Container(width: 3, color: Colors.white),
          ),
          Positioned(
            left: w * _f - 22,
            top: c.maxHeight / 2 - 22,
            child: Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white,
                  boxShadow: [BoxShadow(color: Color(0x55000000), blurRadius: 10)]),
              child: const Icon(Icons.compare_arrows_rounded, color: upsBlue),
            ),
          ),
          Positioned(left: 14, top: c.maxHeight * 0.22, child: _label('ANTES')),
          Positioned(right: 14, top: c.maxHeight * 0.22, child: _label('DESPUÉS · GPU')),
        ]),
      );
    });
  }

  Widget _label(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
        child: Text(t, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1)),
      );
}

class _LeftClip extends CustomClipper<Rect> {
  final double f;
  _LeftClip(this.f);

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * f, size.height);

  @override
  bool shouldReclip(_LeftClip old) => old.f != f;
}
