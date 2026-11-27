import 'dart:io';

/// Keep a firm connect timeout. Do not replace HTTPS sockets here — a custom
/// [SecureSocket] handshake made Railway answer "Invalid request method", so
/// every channel open looked offline ("Imeshindwa kuunganisha na seva").
void installIpv4FirstHttp() {
  HttpOverrides.global = _SupasokaHttpOverrides();
}

class _SupasokaHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..connectionTimeout = const Duration(seconds: 12)
      ..idleTimeout = const Duration(seconds: 30);
  }
}
