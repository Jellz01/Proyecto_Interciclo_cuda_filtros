import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Error devuelto por el backend: {status, code, message, details}
class ApiException implements Exception {
  final int status;
  final String code;
  final String message;
  final dynamic details;
  ApiException(this.status, this.code, this.message, [this.details]);

  @override
  String toString() {
    final d = details is List ? '\n• ${(details as List).join('\n• ')}' : '';
    return '$message$d';
  }
}

/// Cliente HTTP de la API UPSGlam (backend WebFlux).
/// La app NO contiene claves de Supabase: solo la URL de la API, configurable.
class Api {
  Api._();
  static final Api I = Api._();

  static const _defaultUrl = String.fromEnvironment('API_URL', defaultValue: 'http://192.168.1.100:8080');

  String baseUrl = _defaultUrl;
  String? accessToken;
  String? refreshToken;
  String? userId;
  String? email;

  final _client = http.Client();

  bool get isLoggedIn => accessToken != null;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    baseUrl = p.getString('api_url') ?? _defaultUrl;
    accessToken = p.getString('access_token');
    refreshToken = p.getString('refresh_token');
    userId = p.getString('user_id');
    email = p.getString('email');
  }

  Future<void> setBaseUrl(String url) async {
    var u = url.trim();
    if (u.endsWith('/')) u = u.substring(0, u.length - 1);
    if (!u.startsWith('http')) u = 'http://$u';
    baseUrl = u;
    final p = await SharedPreferences.getInstance();
    await p.setString('api_url', u);
  }

  Future<void> _saveSession(Map<String, dynamic> s) async {
    accessToken = s['accessToken'];
    refreshToken = s['refreshToken'] ?? refreshToken;
    userId = s['userId'] ?? userId;
    email = s['email'] ?? email;
    final p = await SharedPreferences.getInstance();
    if (accessToken != null) await p.setString('access_token', accessToken!);
    if (refreshToken != null) await p.setString('refresh_token', refreshToken!);
    if (userId != null) await p.setString('user_id', userId!);
    if (email != null) await p.setString('email', email!);
  }

  Future<void> clearSession() async {
    accessToken = null;
    refreshToken = null;
    userId = null;
    email = null;
    final p = await SharedPreferences.getInstance();
    for (final k in ['access_token', 'refresh_token', 'user_id', 'email']) {
      await p.remove(k);
    }
  }

  Uri _u(String path, [Map<String, String>? q]) => Uri.parse('$baseUrl$path').replace(queryParameters: q);

  Map<String, String> _headers({bool json = true}) => {
        if (json) 'Content-Type': 'application/json',
        'Accept': 'application/json',
        if (accessToken != null) 'Authorization': 'Bearer $accessToken',
      };

  dynamic _decode(http.Response r) {
    final text = utf8.decode(r.bodyBytes);
    dynamic body;
    try {
      body = text.isEmpty ? null : jsonDecode(text);
    } catch (_) {
      body = null;
    }
    if (r.statusCode >= 200 && r.statusCode < 300) return body;
    if (body is Map) {
      throw ApiException(r.statusCode, '${body['code'] ?? 'ERROR'}', '${body['message'] ?? 'Error ${r.statusCode}'}', body['details']);
    }
    throw ApiException(r.statusCode, 'HTTP_${r.statusCode}', 'Error del servidor (${r.statusCode})');
  }

  /// Ejecuta la petición; si el token expiró (401) intenta refrescar una vez.
  Future<dynamic> _send(Future<http.Response> Function() call) async {
    http.Response r;
    try {
      r = await call().timeout(const Duration(seconds: 60));
    } on TimeoutException {
      throw ApiException(0, 'TIMEOUT', 'El servidor no respondió a tiempo. Revise la URL de la API.');
    } catch (e) {
      throw ApiException(0, 'NETWORK', 'No se pudo conectar con $baseUrl. Revise la URL de la API y la red.');
    }
    if (r.statusCode == 401 && refreshToken != null) {
      final ok = await _tryRefresh();
      if (ok) r = await call();
    }
    return _decode(r);
  }

  Future<bool> _tryRefresh() async {
    try {
      final r = await _client.post(_u('/api/auth/refresh'),
          headers: {'Content-Type': 'application/json'}, body: jsonEncode({'refreshToken': refreshToken}));
      if (r.statusCode != 200) return false;
      await _saveSession(jsonDecode(r.body));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<dynamic> get(String path, [Map<String, String>? q]) => _send(() => _client.get(_u(path, q), headers: _headers()));
  Future<dynamic> post(String path, [Object? body]) =>
      _send(() => _client.post(_u(path), headers: _headers(), body: body == null ? null : jsonEncode(body)));
  Future<dynamic> patch(String path, Object body) =>
      _send(() => _client.patch(_u(path), headers: _headers(), body: jsonEncode(body)));
  Future<dynamic> put(String path) => _send(() => _client.put(_u(path), headers: _headers()));
  Future<dynamic> delete(String path) => _send(() => _client.delete(_u(path), headers: _headers()));

  // ------------------------------------------------------------- auth
  Future<Map<String, dynamic>> login(String email, String password) async {
    final s = await post('/api/auth/login', {'email': email, 'password': password});
    await _saveSession(Map<String, dynamic>.from(s));
    return Map<String, dynamic>.from(s);
  }

  Future<Map<String, dynamic>> register(String email, String password, String username, String fullName) async {
    final s = Map<String, dynamic>.from(await post('/api/auth/register',
        {'email': email, 'password': password, 'username': username, 'fullName': fullName}));
    if (s['accessToken'] != null) await _saveSession(s);
    return s;
  }

  Future<void> logout() async {
    try {
      await post('/api/auth/logout');
    } catch (_) {}
    await clearSession();
  }

  Future<bool> health() async {
    try {
      final r = await _client.get(_u('/api/health')).timeout(const Duration(seconds: 5));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------- procesamiento
  Future<Map<String, dynamic>> submitProcessing({
    required Uint8List bytes,
    required String filename,
    required String filter,
    required Map<String, dynamic> params,
    required String idempotencyKey,
  }) async {
    Future<http.Response> call() async {
      final req = http.MultipartRequest('POST', _u('/api/processing'))
        ..headers.addAll({
          'Accept': 'application/json',
          'Idempotency-Key': idempotencyKey,
          if (accessToken != null) 'Authorization': 'Bearer $accessToken',
        })
        ..fields['filter'] = filter
        ..fields['params'] = jsonEncode(params)
        ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
      final streamed = await _client.send(req);
      return http.Response.fromStream(streamed);
    }

    return Map<String, dynamic>.from(await _send(call));
  }

  Future<Uint8List> download(String url) async {
    final r = await _client.get(Uri.parse(url));
    if (r.statusCode != 200) throw ApiException(r.statusCode, 'DOWNLOAD', 'No se pudo descargar la imagen');
    return r.bodyBytes;
  }

  // ------------------------------------------------------------- tiempo real (SSE)
  StreamController<Map<String, dynamic>>? _events;
  bool _sseRunning = false;

  /// Stream de eventos del backend (/api/events): LIKE_UPDATED, COMMENT_ADDED, COMMENT_DELETED,
  /// POST_CREATED, POST_UPDATED, POST_DELETED, PROCESSING_UPDATED. Se reconecta automáticamente.
  Stream<Map<String, dynamic>> events() {
    _events ??= StreamController<Map<String, dynamic>>.broadcast(
      onListen: _startSse,
      onCancel: () => _sseRunning = false,
    );
    return _events!.stream;
  }

  Future<void> _startSse() async {
    if (_sseRunning) return;
    _sseRunning = true;
    while (_sseRunning && _events != null && _events!.hasListener) {
      final client = http.Client();
      try {
        final req = http.Request('GET', _u('/api/events'))
          ..headers.addAll({'Accept': 'text/event-stream', if (accessToken != null) 'Authorization': 'Bearer $accessToken'});
        final res = await client.send(req);
        if (res.statusCode == 401) await _tryRefresh();
        if (res.statusCode != 200) throw Exception('SSE ${res.statusCode}');
        String? event;
        final data = StringBuffer();
        await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
          if (!_sseRunning) break;
          if (line.isEmpty) {
            if (data.isNotEmpty) {
              try {
                final m = Map<String, dynamic>.from(jsonDecode(data.toString()));
                m['type'] ??= event;
                _events?.add(m);
              } catch (_) {}
            }
            event = null;
            data.clear();
          } else if (line.startsWith('event:')) {
            event = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            data.write(line.substring(5).trim());
          }
        }
      } catch (_) {
        // se reintenta abajo
      } finally {
        client.close();
      }
      if (_sseRunning) await Future.delayed(const Duration(seconds: 3));
    }
    _sseRunning = false;
  }

  static String newKey() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}
