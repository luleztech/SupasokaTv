import 'dart:async';
import 'dart:io';

/// Many home and café Wi‑Fi routers advertise IPv6 but do not route it.
/// Dart tries that address first and the app looks offline, while mobile data
/// (usually IPv4) works. Connect over IPv4 with a short timeout, then IPv6,
/// and keep the real hostname on the TLS handshake.
void installIpv4FirstHttp() {
  HttpOverrides.global = _Ipv4FirstOverrides();
}

class _Ipv4FirstOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context)
      ..connectionTimeout = const Duration(seconds: 12);
    client.connectionFactory = _connectIpv4First;
    return client;
  }
}

Future<ConnectionTask<Socket>> _connectIpv4First(
  Uri uri,
  String? proxyHost,
  int? proxyPort,
) {
  if (proxyHost != null && proxyHost.isNotEmpty) {
    return Socket.startConnect(proxyHost, proxyPort ?? 80);
  }

  var cancelled = false;
  Socket? opened;
  final future = _open(uri, () => cancelled).then((socket) {
    opened = socket;
    if (cancelled) {
      socket.destroy();
      throw const SocketException('Connection attempt cancelled');
    }
    return socket;
  });
  return Future.value(
    ConnectionTask.fromSocket<Socket>(future, () {
      cancelled = true;
      opened?.destroy();
    }),
  );
}

Future<Socket> _open(Uri uri, bool Function() cancelled) async {
  final secure = uri.scheme == 'https';
  final port = uri.hasPort ? uri.port : (secure ? 443 : 80);

  final v4 = await _lookup(uri.host, InternetAddressType.IPv4);
  if (!cancelled() && v4.isNotEmpty) {
    final socket = await _connectFamily(uri, v4, port, cancelled);
    if (socket != null) return socket;
  }

  final v6 = await _lookup(uri.host, InternetAddressType.IPv6);
  if (!cancelled() && v6.isNotEmpty) {
    final socket = await _connectFamily(uri, v6, port, cancelled);
    if (socket != null) return socket;
  }

  if (cancelled()) {
    throw const SocketException('Connection attempt cancelled');
  }
  throw SocketException('No reachable address for ${uri.host}');
}

Future<List<InternetAddress>> _lookup(
  String host,
  InternetAddressType type,
) async {
  try {
    return await InternetAddress.lookup(host, type: type).timeout(
      const Duration(milliseconds: 1500),
    );
  } catch (_) {
    return const [];
  }
}

/// Returns a connected socket, or null when every address in this family failed.
/// HTTPS is wrapped here so the certificate and SNI use [uri.host], not the IP.
Future<Socket?> _connectFamily(
  Uri uri,
  List<InternetAddress> addresses,
  int port,
  bool Function() cancelled,
) async {
  for (final address in addresses.take(2)) {
    if (cancelled()) return null;
    Socket? raw;
    try {
      raw = await Socket.connect(
        address,
        port,
        timeout: const Duration(seconds: 4),
      );
      if (cancelled()) {
        raw.destroy();
        return null;
      }
      if (uri.scheme != 'https') return raw;
      // HTTP/2 on a socket opened here makes Dart send a request the server
      // rejects as "Invalid request method", so every API call looks offline.
      return await SecureSocket.secure(
        raw,
        host: uri.host,
        supportedProtocols: const ['http/1.1'],
      );
    } catch (_) {
      try {
        raw?.destroy();
      } catch (_) {}
    }
  }
  return null;
}
