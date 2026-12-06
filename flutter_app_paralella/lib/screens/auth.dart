import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../main.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _email = TextEditingController();
  final _pass = TextEditingController();
  final _user = TextEditingController();
  final _name = TextEditingController();
  bool _register = false;
  bool _busy = false;

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (_register) {
        final s = await Api.I.register(_email.text.trim(), _pass.text, _user.text.trim(), _name.text.trim());
        if (s['accessToken'] == null) {
          showInfo(context, 'Cuenta creada. Confirme su correo y luego inicie sesión.');
          setState(() => _register = false);
          return;
        }
      } else {
        await Api.I.login(_email.text.trim(), _pass.text);
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const HomeShell()));
    } catch (e) {
      showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GlassScaffold(
      appBar: AppBar(
                title: const Text('UPSGlam'),
        actions: [
          IconButton(
            tooltip: 'Configurar URL de la API',
            icon: const Icon(Icons.settings),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Glass(
          padding: const EdgeInsets.fromLTRB(22, 28, 22, 18),
          radius: 32,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.blur_on_rounded, size: 84, color: upsGold),
              const SizedBox(height: 8),
              Text(_register ? 'Crear cuenta' : 'Iniciar sesión',
                  textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 24),
              TextField(controller: _email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Correo', prefixIcon: Icon(Icons.alternate_email))),
              const SizedBox(height: 12),
              TextField(controller: _pass, obscureText: true, decoration: const InputDecoration(labelText: 'Contraseña (mín. 6)', prefixIcon: Icon(Icons.lock_outline))),
              if (_register) ...[
                const SizedBox(height: 12),
                TextField(controller: _user, decoration: const InputDecoration(labelText: 'Usuario (letras, números, _ .)', prefixIcon: Icon(Icons.person_outline))),
                const SizedBox(height: 12),
                TextField(controller: _name, decoration: const InputDecoration(labelText: 'Nombre completo', prefixIcon: Icon(Icons.badge_outlined))),
              ],
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(_register ? 'Registrarme' : 'Entrar'),
              ),
              TextButton(
                onPressed: _busy ? null : () => setState(() => _register = !_register),
                child: Text(_register ? '¿Ya tienes cuenta? Inicia sesión' : '¿No tienes cuenta? Regístrate'),
              ),
              const SizedBox(height: 8),
              Text('API: ${Api.I.baseUrl}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white54)),
            ],
          ),
          ),
        ),
      ),
    );
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _url = TextEditingController(text: Api.I.baseUrl);
  String? _result;

  Future<void> _test() async {
    await Api.I.setBaseUrl(_url.text);
    setState(() => _result = 'Probando...');
    final ok = await Api.I.health();
    setState(() => _result = ok ? '✅ Conectado a ${Api.I.baseUrl}' : '❌ Sin respuesta de ${Api.I.baseUrl}');
  }

  @override
  Widget build(BuildContext context) {
    return GlassScaffold(
      appBar: AppBar(title: const Text('Configuración de la API')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('URL del backend (IP del servidor con GPU en la red local o URL remota):'),
            const SizedBox(height: 12),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(hintText: 'http://192.168.1.50:8080'),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(onPressed: _test, icon: const Icon(Icons.save), label: const Text('Guardar y probar')),
            if (_result != null) Padding(padding: const EdgeInsets.only(top: 16), child: Text(_result!)),
          ],
        ),
      ),
    );
  }
}
