import 'package:flutter_app_paralella/api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Idempotency key tiene 32 caracteres hex', () {
    final k = Api.newKey();
    expect(k.length, 32);
    expect(RegExp(r'^[0-9a-f]+$').hasMatch(k), true);
  });

  test('ApiException muestra detalles', () {
    final e = ApiException(400, 'INVALID_PARAMS', 'Parámetros no permitidos', ['kernel_size debe ser impar']);
    expect(e.toString(), contains('kernel_size'));
  });
}
