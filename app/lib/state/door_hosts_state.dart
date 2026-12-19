import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../remote/door/door_host_config.dart';
import '../remote/secret_store.dart';
import 'hosts_state.dart';
import 'read_list_epoch.dart';

class DoorHostsState {
  const DoorHostsState({this.hosts = const [], this.loaded = false, this.readError});

  final List<DoorHostConfig> hosts;
  final bool loaded;
  final AsyncError<Never>? readError;

  DoorHostConfig? byId(String id) {
    for (final h in hosts) {
      if (h.id == id) return h;
    }
    return null;
  }
}

/// Saved 门口 hosts: configs in SharedPreferences, session cookies in
/// [SecretStore].
class DoorHostsController extends Notifier<DoorHostsState> {
  static const prefsKey = 'remote_door_hosts';

  SecretStore get _secrets => ref.read(secretStoreProvider);
  Future<void>? _loadAttempt;

  @override
  DoorHostsState build() {
    _loadAttempt = _load();
    return const DoorHostsState();
  }

  Future<void> get ready => _loadAttempt ??= _load();

  Future<void> _load() async {
    final owner = ref;
    final String? raw;
    try {
      raw = (await SharedPreferences.getInstance()).getString(prefsKey);
    } catch (error, stack) {
      if (owner.mounted) {
        _loadAttempt = null;
        state = DoorHostsState(readError: AsyncError(error, stack));
      }
      return;
    }

    var hosts = const <DoorHostConfig>[];
    var seeded = false;
    try {
      if (raw != null) {
        final list = jsonDecode(raw);
        if (list is List) hosts = list.map(DoorHostConfig.fromJson).whereType<DoorHostConfig>().toList();
      } else {
        // Fresh install: the built-in 门口 is ready to connect; an empty
        // stored list still means the person deleted it on purpose.
        hosts = const [defaultDoorHost];
        seeded = true;
      }
    } catch (_) {
      // Keep the empty fallback for corrupt JSON in a readable store.
    }
    if (owner.mounted) {
      state = DoorHostsState(hosts: hosts, loaded: true);
      if (seeded) unawaited(_persist(hosts));
    }
  }

  Future<bool> _waitForSnapshot() async {
    final owner = ref;
    await ready;
    return owner.mounted && state.loaded;
  }

  Future<bool> _persist(List<DoorHostConfig> hosts) async {
    state = DoorHostsState(hosts: List.unmodifiable(hosts), loaded: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setString(prefsKey, jsonEncode([for (final h in hosts) h.toJson()]));
    } catch (_) {
      return false;
    }
  }

  Future<bool> saveDoor(DoorHostConfig config) async {
    if (!await _waitForSnapshot()) return false;
    ref.read(readListCredentialEpochProvider.notifier).advance();
    final previous = state.byId(config.id);
    if (previous != null && previous.baseUrl != config.baseUrl) await clearCookie(config.id);
    final hosts = [...state.hosts];
    final index = hosts.indexWhere((h) => h.id == config.id);
    if (index >= 0) {
      hosts[index] = config;
    } else {
      hosts.add(config);
    }
    return _persist(hosts);
  }

  /// Removes the host and its cookie; switches back to the default host if it
  /// was active.
  Future<bool> removeDoor(String id) async {
    if (!await _waitForSnapshot()) return false;
    ref.read(readListCredentialEpochProvider.notifier).advance();
    final saved = await _persist([...state.hosts.where((h) => h.id != id)]);
    await clearCookie(id);
    unawaited(ref.read(activeHostProvider.notifier).forget((h) => h.kind == HostKind.door && h.id == id));
    return saved;
  }

  Future<DshCookie?> loadCookie(String id) async {
    try {
      final raw = await _secrets.read(DoorCookieKeys.cookie(id));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final cookie = DshCookie.fromJson(decoded.cast<String, Object?>());
      if (cookie.name.isEmpty || cookie.value.isEmpty || cookie.authority.isEmpty) return null;
      if (cookie.isExpiredAt(DateTime.now())) return null;
      return cookie;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveCookie(String id, DshCookie cookie) async {
    ref.read(readListCredentialEpochProvider.notifier).advance();
    await _secrets.write(DoorCookieKeys.cookie(id), jsonEncode(cookie.toJson()));
  }

  Future<void> clearCookie(String id) async {
    ref.read(readListCredentialEpochProvider.notifier).advance();
    try {
      await _secrets.delete(DoorCookieKeys.cookie(id));
    } catch (_) {}
  }
}

final doorHostsProvider = NotifierProvider<DoorHostsController, DoorHostsState>(DoorHostsController.new);
