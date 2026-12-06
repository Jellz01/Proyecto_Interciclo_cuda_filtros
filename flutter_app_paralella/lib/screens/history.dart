import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../main.dart';
import 'create.dart' show askText;

/// Historial de procesamiento del usuario autenticado: original, resultado, filtro, estado y métricas GPU.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => HistoryScreenState();
}

class HistoryScreenState extends State<HistoryScreen> {
  List<Map<String, dynamic>> _items = [];
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final list = (await Api.I.get('/api/processing', {'limit': '50'}) as List).map((e) => Map<String, dynamic>.from(e)).toList();
      setState(() => _items = list);
    } catch (e) {
      showError(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Color _color(String? s) => switch (s) {
        'COMPLETED' => Colors.green,
        'FAILED' || 'REJECTED' => Colors.red,
        _ => upsGold,
      };

  @override
  Widget build(BuildContext context) {
    return GlassScaffold(
      appBar: AppBar(title: const Text('Mi historial'), actions: [IconButton(onPressed: reload, icon: const Icon(Icons.refresh))]),
      body: RefreshIndicator(
        onRefresh: reload,
        child: _items.isEmpty
            ? ListView(children: [const SizedBox(height: 200), Center(child: Text(_loading ? 'Cargando...' : 'Sin solicitudes todavía'))])
            : ListView.separated(
                itemCount: _items.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (ctx, i) {
                  final r = _items[i];
                  final thumb = r['resultUrl'] ?? r['originalUrl'];
                  return ListTile(
                    leading: SizedBox(
                      width: 56, height: 56,
                      child: thumb == null ? const Icon(Icons.image) : Image.network(thumb, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image)),
                    ),
                    title: Text('${r['filterName']}  ·  ${r['width']}x${r['height']}'),
                    subtitle: Text('${r['status']}${r['error'] != null ? ' · ${r['error']['code']}' : ''}'
                        '${r['gpuMetrics']?['gpuTime'] != null ? ' · GPU ${r['gpuMetrics']['gpuTime']} ms' : ''}'),
                    trailing: Icon(Icons.circle, size: 12, color: _color(r['status'])),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RequestDetailScreen(request: r))).then((_) => reload()),
                  );
                },
              ),
      ),
    );
  }
}

class RequestDetailScreen extends StatelessWidget {
  final Map<String, dynamic> request;
  const RequestDetailScreen({super.key, required this.request});

  @override
  Widget build(BuildContext context) {
    final r = request;
    final m = r['gpuMetrics'];
    final t = r['timings'] ?? {};
    String na(dynamic v) => v == null ? 'no disponible' : '$v';
    return GlassScaffold(
      appBar: AppBar(title: Text(r['filterName'] ?? 'Solicitud')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SelectableText('ID: ${r['requestId']}'),
        Text('Estado: ${r['status']}'),
        Text('Parámetros: ${r['params']}'),
        Text('Imagen: ${r['width']}x${r['height']} · ${r['mime']} · ${r['bytes']} bytes'),
        if (r['error'] != null) Text('Error: ${r['error']['code']} — ${r['error']['message']}', style: const TextStyle(color: Colors.red)),
        const Divider(),
        const Text('Métricas GPU', style: TextStyle(fontWeight: FontWeight.bold)),
        Text('Bloque: ${na(m?['block'])} · Grid: ${na(m?['grid'])}'),
        Text('Hilos lanzados: ${na(m?['threadsTotal'])} · Lanzamientos: ${na(m?['kernelLaunches'])}'),
        Text('Tiempo GPU (eventos CUDA): ${m?['gpuTime'] == null ? 'no disponible' : '${m['gpuTime']} ${m['gpuTimeUnit']}'}'),
        Text('GPU: ${na(m?['gpuName'])}'),
        const Divider(),
        Text('Espera en cola: ${na(t['queueWaitMs'])} ms'),
        Text('Servicio GPU (HTTP): ${na(t['gpuServiceMs'])} ms'),
        Text('Total: ${na(t['totalMs'])} ms'),
        const Divider(),
        if (r['originalUrl'] != null) ...[const Text('Original'), Image.network(r['originalUrl'])],
        if (r['resultUrl'] != null) ...[const SizedBox(height: 12), const Text('Resultado'), Image.network(r['resultUrl'])],
        if (r['status'] == 'COMPLETED' && r['postId'] == null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: FilledButton.icon(
              icon: const Icon(Icons.public),
              label: const Text('Publicar'),
              onPressed: () async {
                final c = await askText(context, 'Publicar', 'Descripción (opcional)');
                if (c == null) return;
                try {
                  await Api.I.post('/api/posts', {'requestId': r['requestId'], 'caption': c});
                  showInfo(context, 'Publicado');
                  if (context.mounted) Navigator.pop(context);
                } catch (e) {
                  showError(context, e);
                }
              },
            ),
          ),
      ]),
    );
  }
}
