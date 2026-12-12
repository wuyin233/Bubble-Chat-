import 'dart:convert';
import 'dart:io';
import 'dart:async';

/// Encapsulates all communication with the Bubble Chat relay server.
///
/// Uses **short polling** (every 1.5s) — more reliable behind reverse proxies
/// that don't support long-lived SSE connections.
class ServerClient {
  ServerClient(this.serverUrl, this.shareCode);
  final String serverUrl;
  final String shareCode;

  final HttpClient _http = HttpClient();
  bool _polling = false;
  String? _channelId;
  int _lastPollTs = 0;
  StreamController<Map<String, dynamic>>? _ctrl;

  /// Stream of events from the server (messages, paired, unbind).
  Stream<Map<String, dynamic>> get events =>
      (_ctrl ??= StreamController.broadcast()).stream;

  /// Build a full URL with the sharecode access parameter appended.
  String _url(String path) {
    final sep = path.contains('?') ? '&' : '?';
    return '$serverUrl$path${sep}sharecode=$shareCode';
  }

  // --- REST helpers ---

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final uri = Uri.parse(_url(path));
    final req = await _http.postUrl(uri);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final res = await req.close().timeout(const Duration(seconds: 8));
    final str = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
    return jsonDecode(str) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> _get(String path, {Duration? timeout}) async {
    final t = timeout ?? const Duration(seconds: 8);
    final uri = Uri.parse(_url(path));
    final req = await _http.getUrl(uri);
    final res = await req.close().timeout(t);
    final str = await res.transform(utf8.decoder).join().timeout(t);
    return jsonDecode(str) as Map<String, dynamic>;
  }

  // --- Pairing ---

  Future<Map<String, dynamic>> createPairing(String deviceId) async {
    return _post('/pair/create', {'deviceId': deviceId});
  }

  Future<Map<String, dynamic>> joinPairing(String code, String deviceId) async {
    return _post('/pair/join', {'code': code, 'deviceId': deviceId});
  }

  Future<void> unbind(String channelId) async {
    await _post('/pair/unbind', {'channelId': channelId});
  }

  // --- Messaging ---

  Future<void> sendMessage(String channelId, String senderId, String text) async {
    await _post('/msg/send', {
      'channelId': channelId,
      'senderId': senderId,
      'text': text,
    });
  }

  // --- Lobby ---

  /// Join / refresh presence in the lobby with a broadcast message.
  Future<void> broadcastToLobby(String deviceId, String message) async {
    await _post('/lobby/broadcast', {
      'deviceId': deviceId,
      'message': message,
    });
  }

  /// Leave the lobby.
  Future<void> unbroadcast(String deviceId) async {
    await _post('/lobby/unbroadcast', {'deviceId': deviceId});
  }

  /// Fetch current lobby users (excluding self).
  Future<List<Map<String, dynamic>>> listLobby(String deviceId) async {
    final res = await _get('/lobby/list?device_id=$deviceId');
    final users = res['users'] as List? ?? [];
    return users.cast<Map<String, dynamic>>();
  }

  /// Send a pairing invite to a lobby user.
  Future<Map<String, dynamic>> inviteUser(
      String fromDeviceId, String toDeviceId, String message) async {
    return _post('/lobby/invite', {
      'fromDeviceId': fromDeviceId,
      'toDeviceId': toDeviceId,
      'message': message,
    });
  }

  /// Poll for invites related to this device (as sender or receiver).
  Future<List<Map<String, dynamic>>> pollInvites(
      String deviceId, int since) async {
    final res = await _get('/lobby/poll?device_id=$deviceId&since=$since');
    final invites = res['invites'] as List? ?? [];
    return invites.cast<Map<String, dynamic>>();
  }

  /// Accept an invite — returns { channelId }.
  Future<Map<String, dynamic>> acceptInvite(
      String inviteId, String deviceId) async {
    return _post('/lobby/accept', {
      'inviteId': inviteId,
      'deviceId': deviceId,
    });
  }

  /// Reject an invite.
  Future<void> rejectInvite(String inviteId) async {
    await _post('/lobby/reject', {'inviteId': inviteId});
  }

  // --- Polling (replaces SSE) ---

  /// Start polling for events on [channelId]. Events are pushed to [events].
  Future<void> connectStream(String channelId, String deviceId) async {
    if (_polling) return;
    _polling = true;
    _channelId = channelId;
    _lastPollTs = DateTime.now().millisecondsSinceEpoch;
    _ctrl ??= StreamController.broadcast();
    _pollLoop();
  }

  Future<void> _pollLoop() async {
    while (_polling && _channelId != null) {
      try {
        final res = await _get(
            '/msg/poll?channel_id=$_channelId&since=$_lastPollTs');
        final evts = res['events'] as List? ?? [];
        for (final evt in evts) {
          final m = evt as Map<String, dynamic>;
          final ts = (m['ts'] as num?)?.toInt() ?? 0;
          if (ts > _lastPollTs) _lastPollTs = ts;
          _ctrl?.add(m);
        }
      } catch (_) {
        // Network error — retry next cycle.
      }
      if (_polling) {
        await Future.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  void disconnectStream() {
    _polling = false;
    _channelId = null;
  }

  void dispose() {
    _polling = false;
    _channelId = null;
    _ctrl?.close();
    _http.close();
  }
}
