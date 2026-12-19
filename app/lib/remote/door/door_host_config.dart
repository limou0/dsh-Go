import 'dart:math' as math;

/// One saved 门口 host: a DSH Web front end reached directly, normally over
/// Tailscale. Persisted as JSON in SharedPreferences; the bearer cookie lives
/// in [SecretStore].
class DoorHostConfig {
  const DoorHostConfig({required this.id, required this.name, required this.baseUrl});

  /// Stable id (`door-<hex>`); also the secret-store namespace.
  final String id;

  /// What the person calls it ("家里的电脑").
  final String name;

  /// Origin of the 门口, e.g. `http://100.68.5.23:2719`, no trailing slash.
  final String baseUrl;

  /// Changing the address needs a new link: the cookie is bound to the old
  /// authority.
  String get connectionKey => baseUrl;

  Uri get uri => Uri.parse(baseUrl);

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'baseUrl': baseUrl};

  static DoorHostConfig? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final url = raw['baseUrl'];
    if (id is! String || id.isEmpty || url is! String) return null;
    final normalized = normalizeDoorBaseUrl(url);
    if (normalized == null) return null;
    final name = raw['name'];
    return DoorHostConfig(
      id: id,
      name: name is String && name.trim().isNotEmpty ? name.trim() : Uri.parse(normalized).host,
      baseUrl: normalized,
    );
  }

  /// Accepts `http://host:port`, `https://host`, or a bare `host:port`
  /// (assumed http). The 门口 answers on its root, so a mount path is refused.
  static String? normalizeDoorBaseUrl(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return null;
    if (!text.contains('://')) text = 'http://$text';
    final uri = Uri.tryParse(text);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) return null;
    if (uri.path.isNotEmpty && uri.path != '/') return null;
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) return null;
    return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null).toString();
  }

  static String newId([math.Random? random]) {
    final r = random ?? math.Random.secure();
    final hex = List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    return 'door-$hex';
  }
}

/// Secret-store keys for a 门口 host.
class DoorCookieKeys {
  static String cookie(String hostId) => 'door.$hostId.cookie';
}

/// The host this build ships with: the provider's DSH 门口 over Tailscale.
/// It is only an address, not a credential; the session cookie is minted on
/// demand by the gate and kept in the Keychain.
const defaultDoorHost = DoorHostConfig(
  id: 'door-home',
  name: '电脑',
  baseUrl: 'http://100.68.5.23:2719',
);
