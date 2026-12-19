import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

import '../../l10n/l10n.dart';
import '../link_status.dart';
import 'door_host_config.dart';

/// [HostLink] for a saved 门口: a DSH Web front end reached directly, normally
/// over Tailscale. There is no SSH, relay or launch token here: a cookieless
/// `GET /` answers 303 with the session cookie, and the stock HTTP + WebSocket
/// carrier does the rest.
///
/// A saved cookie is reused until the mux reports unauthorized; then the gate
/// is asked once more and a replacement client is published on [clients].
class DoorHostLink implements HostLink {
  DoorHostLink({
    required this.config,
    required this.loadCookie,
    required this.saveCookie,
    required this.clearCookie,
    Stream<void>? kicks,
    Backoff? backoff,
    this.readyTimeout = const Duration(seconds: 20),
  }) : _backoff = backoff ?? Backoff() {
    _kickSub = kicks?.listen((_) => kick());
  }

  DoorHostConfig config;
  final Future<DshCookie?> Function() loadCookie;
  final Future<void> Function(DshCookie cookie) saveCookie;
  final Future<void> Function() clearCookie;
  final Backoff _backoff;
  final Duration readyTimeout;

  final _statuses = StreamController<HostLinkStatus>.broadcast(sync: true);
  final _clients = StreamController<DshClient>.broadcast();
  final _delay = InterruptibleDelay();
  StreamSubscription<void>? _kickSub;
  StreamSubscription<DshConnectionState>? _muxSub;
  HostLinkStatus _status = HostLinkStatus.idle;
  DshClient? _client;
  Future<DshClient>? _opening;
  bool _closed = false;
  bool _published = false;
  int _reconnects = 0;

  /// A rename applies in place; a new address builds a new link.
  void updateConfig(DoorHostConfig next) {
    if (next.connectionKey != config.connectionKey) return;
    config = next;
  }

  @override
  HostLinkStatus get status => _status;

  @override
  Stream<HostLinkStatus> get statuses => _statuses.stream;

  @override
  Stream<DshClient> get clients => _clients.stream;

  @override
  DshClient? get currentClient => _status.isConnected ? _client : null;

  void _emit(HostLinkStatus next) {
    if (_closed && next.phase != HostLinkPhase.idle) return;
    _status = next;
    _statuses.add(next);
  }

  Future<DshClient> _activeConnect() {
    final client = _client;
    if (client != null && _status.isConnected) return Future.value(client);
    return _opening ??= _run().whenComplete(() => _opening = null);
  }

  @override
  Future<DshClient> open() {
    if (_closed) return Future.error(StateError('link closed'));
    return _activeConnect();
  }

  Future<DshClient> _run() async {
    _backoff.reset();
    var last = HostLinkError(HostLinkErrorKind.other, appL10n.commonConnectionFailed, retryable: true);
    while (!_closed) {
      try {
        return await _connectOnce();
      } on HostLinkError catch (e) {
        last = e;
      } catch (e) {
        last = HostLinkError(HostLinkErrorKind.other, appL10n.commonConnectionFailed, detail: '$e', retryable: true);
      }
      if (_closed || !last.retryable || _backoff.exhausted) break;
      final delay = _backoff.next();
      _emit(
        HostLinkStatus(
          HostLinkPhase.reconnecting,
          attempt: _backoff.attempt,
          error: last,
          nextRetryAt: DateTime.now().add(delay),
        ),
      );
      await _delay.wait(delay);
    }
    _emit(HostLinkStatus(HostLinkPhase.failed, error: last));
    throw last;
  }

  Future<DshClient> _connectOnce() async {
    _emit(_status.withStep(HostLinkStep.connect));
    var cookie = await loadCookie();
    if (_closed) throw StateError('link closed');
    for (var attempt = 0; ; attempt++) {
      final connection = DshConnection(Uri.parse(config.baseUrl), cookie: cookie);
      if (cookie == null) {
        _emit(_status.withStep(HostLinkStep.login));
        try {
          cookie = await connection.acquireCookie();
        } catch (error) {
          connection.close();
          throw _mapError(error);
        }
        try {
          await saveCookie(cookie);
        } catch (_) {
          // A failed secret write must not break a session that already works.
        }
        if (_closed) {
          connection.close();
          throw StateError('link closed');
        }
      }

      final client = DshClient(connection, backgroundLists: true);
      try {
        await client.mux.ready(timeout: readyTimeout);
      } on DshHttpException catch (error) {
        await client.close().catchError((_) {});
        // A saved cookie can be older than the Host's signing key (or the
        // authority changed). Ask the gate once for a fresh one.
        if (attempt == 0 && error.isUnauthorized) {
          cookie = null;
          try {
            await clearCookie();
          } catch (_) {}
          _emit(_status.withStep(HostLinkStep.login));
          continue;
        }
        throw _mapError(error);
      } catch (error) {
        await client.close().catchError((_) {});
        throw _mapError(error);
      }
      if (_closed) {
        await client.close().catchError((_) {});
        throw StateError('link closed');
      }

      final previous = _client;
      _client = client;
      _watchMux(client);
      if (_published) {
        _clients.add(client);
        if (previous != null) unawaited(previous.close().catchError((_) {}));
      }
      _published = true;
      _reconnects = 0;
      _emit(HostLinkStatus(HostLinkPhase.connected, completed: HostLinkStep.values.toSet()));
      return client;
    }
  }

  void _watchMux(DshClient client) {
    unawaited(_muxSub?.cancel());
    _muxSub = client.mux.states.listen((state) {
      if (_closed || !identical(client, _client)) return;
      switch (state) {
        case DshConnectionState.connected:
          _reconnects = 0;
          if (_status.phase != HostLinkPhase.connected) {
            _emit(HostLinkStatus(HostLinkPhase.connected, completed: HostLinkStep.values.toSet()));
          }
        case DshConnectionState.reconnecting:
          _reconnects++;
          _emit(HostLinkStatus(HostLinkPhase.reconnecting, attempt: _reconnects));
        case DshConnectionState.unauthorized:
          _emit(
            HostLinkStatus(
              HostLinkPhase.reconnecting,
              step: HostLinkStep.login,
              error: HostLinkError(HostLinkErrorKind.authFailed, appL10n.remoteErrDshSignInExpired, retryable: true),
            ),
          );
          unawaited(_activeConnect().then((_) {}, onError: (_) {}));
        case DshConnectionState.idle:
        case DshConnectionState.connecting:
        case DshConnectionState.closed:
          break;
      }
    });
  }

  HostLinkError _mapError(Object error) {
    if (error is HostLinkError) return error;
    if (error is DshHttpException) {
      if (error.isUnauthorized) {
        return HostLinkError(HostLinkErrorKind.authFailed, appL10n.remoteErrDshSignInExpired, detail: '$error', retryable: true);
      }
      if (error.isForbidden) {
        return HostLinkError(HostLinkErrorKind.authFailed, appL10n.remoteErrDshSignIn, detail: '$error');
      }
      return HostLinkError(HostLinkErrorKind.unreachable, appL10n.remoteErrHostUnreachable, detail: '$error', retryable: true);
    }
    if (error is DshException) {
      return HostLinkError(HostLinkErrorKind.unreachable, appL10n.remoteErrHostUnreachable, detail: '$error', retryable: true);
    }
    return HostLinkError(HostLinkErrorKind.other, appL10n.commonConnectionFailed, detail: '$error', retryable: true);
  }

  @override
  void kick() {
    if (_closed) return;
    if (_status.phase == HostLinkPhase.reconnecting) {
      if (_opening != null) {
        _backoff.reset();
        _delay.skip();
        return;
      }
      _client?.mux.reconnect();
    } else if (_status.phase == HostLinkPhase.failed && (_status.error?.retryable ?? false)) {
      retry();
    }
  }

  @override
  void retry() {
    if (_status.phase == HostLinkPhase.reconnecting) {
      kick();
      return;
    }
    if (_status.isBusy || _status.phase == HostLinkPhase.connected) return;
    unawaited(_activeConnect().then((_) {}, onError: (_) {}));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _delay.cancel();
    await _kickSub?.cancel();
    await _muxSub?.cancel();
    final client = _client;
    _client = null;
    _emit(HostLinkStatus.idle);
    if (client != null) await client.close().catchError((_) {});
    await _statuses.close();
    await _clients.close();
  }
}
