import 'package:flutter/foundation.dart' show kIsWeb;

/// URL de la API. Se puede cambiar al compilar, sin tocar el código:
///   flutter build web --release --dart-define=API_URL=https://mi-api.onrender.com/api
///   flutter build apk --release --dart-define=API_URL=http://192.168.1.50:8000/api
/// Sin API_URL: en web apunta al backend local; en el emulador de Android, a
/// 10.0.2.2 (la PC anfitriona).
const _apiUrlCompilada = String.fromEnvironment('API_URL');

final String baseUrl = _apiUrlCompilada.isNotEmpty
    ? _apiUrlCompilada
    : (kIsWeb ? 'http://localhost:8000/api' : 'http://10.0.2.2:8000/api');