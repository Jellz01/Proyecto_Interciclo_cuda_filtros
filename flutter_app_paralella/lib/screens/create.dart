import 'dart:async';
import 'dart:typed_data';

import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../main.dart';

/// Cargar imagen -> elegir filtro y parámetros -> procesar en GPU -> ver original/resultado
/// -> guardar en galería -> publicar.
class CreateScreen extends StatefulWidget {
  final VoidCallback? onProcessed;
  const CreateScreen({super.key, this.onProcessed});

  @override
  State<CreateScreen> createState() => _CreateScreenState();
}

class _CreateScreenState extends State<CreateScreen> {
  List<Map<String, dynamic>> _filters = [];
  Map<String, dynamic>? _filter;
  final Map<String, dynamic> _params = {};
  Uint8List? _image;
  String _filename = 'imagen.jpg';

  bool _submitting = false;
  String? _idemKey; // misma clave mientras no cambie la selección -> evita duplicados
  Map<String, dynamic>? _request;
  Timer? _poll;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _loadFilters();
    _sub = Api.I.events().listen((e) {
      final d = e['data'];
      if (e['type'] == 'PROCESSING_UPDATED' && d is Map && _request != null && d['requestId'] == _request!['requestId']) {
        _refresh();
      }
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _loadFilters() async {
    try {
      final list = (await Api.I.get('/api/filters') as List).map((e) => Map<String, dynamic>.from(e)).toList();
      setState(() {
        _filters = list;
        if (list.isNotEmpty) _selectFilter(list.first);
      });
    } catch (e) {
      showError(context, e);
    }
  }

  void _selectFilter(Map<String, dynamic> f) {
    _filter = f;
    _params.clear();
    final schema = Map<String, dynamic>.from(f['paramsSchema'] ?? {});
    schema.forEach((k, v) => _params[k] = v['default']);
    _idemKey = null;
  }

  Future<void> _pick(ImageSource src) async {
    final x = await ImagePicker().pickImage(source: src, maxWidth: 4096, maxHeight: 4096, imageQuality: 95);
    if (x == null) return;
    final bytes = await x.readAsBytes();
    setState(() {
      _image = bytes;
      _filename = x.name;
      _request = null;
      _idemKey = null;
    });
  }

  bool get _terminal => ['COMPLETED', 'FAILED', 'REJECTED'].contains(_request?['status']);

  Future<void> _submit() async {
    if (_submitting || _image == null || _filter == null) return;
    setState(() => _submitting = true);
    _idemKey ??= Api.newKey();
    try {
      final r = await Api.I.submitProcessing(
        bytes: _image!, filename: _filename, filter: _filter!['code'], params: Map.of(_params), idempotencyKey: _idemKey!);
      setState(() => _request = r);
      _startPolling();
    } on ApiException catch (e) {
      // 429 (cola llena) devuelve requestId en estado REJECTED: se muestra el mensaje
      showError(context, e);
      setState(() => _submitting = false);
    } catch (e) {
      showError(context, e);
      setState(() => _submitting = false);
    }
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 1200), (_) => _refresh());
    _refresh();
  }

  Future<void> _refresh() async {
    final id = _request?['requestId'];
    if (id == null) return;
    try {
      final r = Map<String, dynamic>.from(await Api.I.get('/api/processing/$id'));
      if (!mounted) return;
      setState(() => _request = r);
      if (_terminal) {
        _poll?.cancel();
        setState(() {
          _submitting = false;
          _idemKey = null; // permite un nuevo envío intencional
        });
        widget.onProcessed?.call();
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    final url = _request?['resultUrl'];
    if (url == null) return;
    try {
      final bytes = await Api.I.download(url);
      if (!await Gal.hasAccess()) await Gal.requestAccess();
      await Gal.putImageBytes(bytes, name: 'upsglam_${_request!['requestId']}');
      showInfo(context, 'Imagen guardada en la galería');
    } catch (e) {
      showError(context, 'No se pudo guardar: $e');
    }
  }

  Future<void> _publish() async {
    final caption = await askText(context, 'Publicar', 'Descripción (opcional)');
    if (caption == null) return;
    try {
      await Api.I.post('/api/posts', {'requestId': _request!['requestId'], 'caption': caption});
      showInfo(context, 'Publicado en el feed');
      _refresh();
    } catch (e) {
      showError(context, e);
    }
  }

  Widget _paramControl(String name, Map<String, dynamic> s) {
    final type = s['type'];
    if (type == 'enum') {
      final values = List.from(s['values']);
      return Row(children: [
        Expanded(child: Text(name)),
        DropdownButton(
          value: values.firstWhere((v) => v == _params[name], orElse: () => values.first),
          items: values.map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
          onChanged: _submitting ? null : (v) => setState(() { _params[name] = v; _idemKey = null; }),
        ),
      ]);
    }
    final min = (s['min'] as num).toDouble();
    final max = (s['max'] as num).toDouble();
    final isInt = type == 'int';
    final odd = s['odd'] == true;
    final value = ((_params[name] ?? s['default']) as num).toDouble().clamp(min, max);
    int? divisions = isInt ? ((max - min) / (odd ? 2 : 1)).round() : 40;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('$name: ${isInt ? value.round() : value.toStringAsFixed(2)}'),
      Slider(
        value: value, min: min, max: max, divisions: divisions,
        onChanged: _submitting ? null : (v) => setState(() {
          _params[name] = isInt ? v.round() : double.parse(v.toStringAsFixed(2));
          _idemKey = null;
        }),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final schema = Map<String, dynamic>.from(_filter?['paramsSchema'] ?? {});
    final status = _request?['status'];
    final err = _request?['error'];
    final gm = _request?['gpuMetrics'];
    return Scaffold(
      appBar: AppBar(title: const Text('Procesar imagen en GPU')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          Expanded(child: OutlinedButton.icon(onPressed: _submitting ? null : () => _pick(ImageSource.gallery), icon: const Icon(Icons.photo), label: const Text('Galería'))),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton.icon(onPressed: _submitting ? null : () => _pick(ImageSource.camera), icon: const Icon(Icons.camera_alt), label: const Text('Cámara'))),
        ]),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: _filter?['code'],
          decoration: const InputDecoration(labelText: 'Filtro / efecto', border: OutlineInputBorder()),
          items: _filters.map((f) => DropdownMenuItem<String>(value: f['code'], child: Text(f['name']))).toList(),
          onChanged: _submitting ? null : (c) => setState(() => _selectFilter(_filters.firstWhere((f) => f['code'] == c))),
        ),
        if (_filter != null) Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(_filter!['description'] ?? '', style: const TextStyle(fontSize: 12, color: Colors.grey)),
        ),
        ...schema.entries.map((e) => _paramControl(e.key, Map<String, dynamic>.from(e.value))),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: (_image == null || _submitting) ? null : _submit,
          icon: _submitting ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.memory),
          label: Text(_submitting ? 'Procesando...' : 'Procesar en GPU'),
        ),
        if (_request != null) Card(
          margin: const EdgeInsets.only(top: 12),
          child: ListTile(
            leading: Icon(
              status == 'COMPLETED' ? Icons.check_circle : (status == 'FAILED' || status == 'REJECTED') ? Icons.error : Icons.hourglass_top,
              color: status == 'COMPLETED' ? Colors.green : (status == 'FAILED' || status == 'REJECTED') ? Colors.red : upsGold),
            title: Text('Estado: $status'),
            subtitle: Text([
              'Solicitud: ${_request!['requestId']}',
              if (err != null) 'Error: ${err['code']} — ${err['message']}',
              if (gm != null && gm['gpuTime'] != null)
                'GPU: ${gm['gpuTime']} ${gm['gpuTimeUnit']} · bloque ${gm['block']} · grid ${gm['grid']} · hilos ${gm['threadsTotal']}',
              if (_request!['timings']?['totalMs'] != null) 'Tiempo total: ${(_request!['timings']['totalMs'] as num).toStringAsFixed(0)} ms',
            ].join('\n')),
          ),
        ),
        const SizedBox(height: 12),
        if (_image != null) ...[
          const Text('Original', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(_image!, fit: BoxFit.contain)),
        ],
        if (_request?['resultUrl'] != null) ...[
          const SizedBox(height: 12),
          const Text('Resultado', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(_request!['resultUrl'], fit: BoxFit.contain)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton.icon(onPressed: _save, icon: const Icon(Icons.download), label: const Text('Guardar'))),
            const SizedBox(width: 8),
            Expanded(child: FilledButton.icon(
              onPressed: _request!['postId'] == null ? _publish : null,
              icon: const Icon(Icons.public),
              label: Text(_request!['postId'] == null ? 'Publicar' : 'Publicado'))),
          ]),
        ],
      ]),
    );
  }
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
