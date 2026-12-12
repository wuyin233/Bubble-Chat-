import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../core/colors.dart';
import '../core/world.dart';
import '../sensors/tilt_sensor.dart';
import '../services/local_store.dart';
import '../services/server_client.dart';
import '../widgets/bubble_painter.dart';

/// Lobby page — a floating bubble pool of all users who have turned on
/// their broadcast. Tap a bubble to read their message and send a pairing
/// invite. Or hit "Random Match" to invite a random lobby user.
class LobbyPage extends StatefulWidget {
  const LobbyPage({
    super.key,
    required this.store,
    required this.serverUrl,
    required this.shareCode,
    required this.onPaired,
    required this.onBack,
  });
  final LocalStore store;
  final String serverUrl;
  final String shareCode;
  final void Function(String channelId) onPaired;
  final VoidCallback onBack;

  @override
  State<LobbyPage> createState() => _LobbyPageState();
}

class _LobbyPageState extends State<LobbyPage>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;
  final World world = World();
  late final TiltSensor _tiltSensor;
  late final ServerClient _client;

  /// deviceId -> bubble.id  (so we can sync the physics world with the lobby)
  final Map<String, int> _userBubbles = {};
  Timer? _listTimer;
  Timer? _inviteTimer;
  int _inviteSinceTs = 0;

  // --- tap-to-view a lobby bubble ---
  String? _viewDeviceId;
  String? _viewText;
  Color? _viewColor;
  double _viewX = 0, _viewY = 0, _viewR = 10;
  double _viewAnim = 0;
  bool _viewClosing = false;
  bool _inviteSent = false;

  // --- incoming invite popup ---
  String? _inviteId;
  String? _inviteMessage;

  // --- transient toast ---
  String? _toastText;
  Timer? _toastTimer;

  static const _lobbyColors = [
    Color(0xFF4C8BF5), Color(0xFF9C6CF5), Color(0xFFE17055),
    Color(0xFF00B894), Color(0xFFFD79A8), Color(0xFFFDCB6E),
    Color(0xFF6C5CE7), Color(0xFF00CEC9),
  ];

  @override
  void initState() {
    super.initState();
    world.autoSeed = false;
    world.lobbyMode = true;
    _ticker = createTicker(_onTick);
    _ticker.start();
    _tiltSensor = TiltSensor(onTilt: (tx, ty) => world.setTilt(tx, ty));
    _tiltSensor.start();
    _client = ServerClient(widget.serverUrl, widget.shareCode);
    _startPolling();
  }

  void _startPolling() {
    _refreshLobby();
    _listTimer =
        Timer.periodic(const Duration(seconds: 3), (_) => _refreshLobby());
    _inviteTimer = Timer.periodic(
        const Duration(milliseconds: 1500), (_) => _pollInvites());
  }

  Future<void> _refreshLobby() async {
    try {
      final users = await _client.listLobby(widget.store.deviceId);
      _syncBubbles(users);
    } catch (_) {}
  }

  void _syncBubbles(List<Map<String, dynamic>> users) {
    final currentIds = users.map((u) => u['deviceId'] as String).toSet();

    // Remove bubbles for departed users.
    final toRemove = <String>[];
    _userBubbles.forEach((did, bid) {
      if (!currentIds.contains(did)) {
        world.removeBubbleById(bid);
        toRemove.add(did);
      }
    });
    for (final did in toRemove) {
      _userBubbles.remove(did);
    }

    // Add bubbles for new users.
    for (final u in users) {
      final did = u['deviceId'] as String;
      if (!_userBubbles.containsKey(did)) {
        final message = u['message'] as String? ?? '';
        final color = _colorForDevice(did);
        final b = world.spawnLobbyBubble(message, color);
        _userBubbles[did] = b.id;
      }
    }
  }

  Color _colorForDevice(String deviceId) {
    final hash = deviceId.hashCode.abs();
    return _lobbyColors[hash % _lobbyColors.length];
  }

  Future<void> _pollInvites() async {
    try {
      final invites =
          await _client.pollInvites(widget.store.deviceId, _inviteSinceTs);
      for (final inv in invites) {
        final ts = (inv['ts'] as num?)?.toInt() ?? 0;
        if (ts > _inviteSinceTs) _inviteSinceTs = ts;

        final status = inv['status'] as String? ?? '';
        final to = inv['to'] as String? ?? '';
        final from = inv['from'] as String? ?? '';

        if (status == 'pending' &&
            to == widget.store.deviceId &&
            _inviteId == null) {
          setState(() {
            _inviteId = inv['id'] as String?;
            _inviteMessage = inv['message'] as String? ?? '';
          });
        } else if (status == 'accepted' && from == widget.store.deviceId) {
          final channelId = inv['channelId'] as String?;
          if (channelId != null) {
            _cleanup();
            widget.onPaired(channelId);
          }
        } else if (status == 'rejected' && from == widget.store.deviceId) {
          _showToast('对方拒绝了邀请');
        }
      }
    } catch (_) {}
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;
    final step = dt.clamp(0.0, 0.033);
    world.tick(step);

    // Park the send-bubble obstacle off-screen so it doesn't push lobby bubbles.
    world.setSendBubble(-1000, -1000, 10, 10);

    // Advance view expand/collapse.
    if (_viewText != null) {
      if (_viewClosing) {
        _viewAnim -= step * 5.5;
        if (_viewAnim <= 0) {
          _viewAnim = 0;
          _viewClosing = false;
          _viewText = null;
          _inviteSent = false;
        }
      } else if (_viewAnim < 1) {
        _viewAnim = math.min(1, _viewAnim + step * 3.5);
      }
    }

    setState(() {});
  }

  void _onCanvasTap(TapUpDetails details) {
    if (_inviteId != null) return;
    final b = world.hitTestHistory(details.localPosition);
    if (b == null) return;

    String? deviceId;
    for (final entry in _userBubbles.entries) {
      if (entry.value == b.id) {
        deviceId = entry.key;
        break;
      }
    }
    if (deviceId == null) return;

    setState(() {
      _viewDeviceId = deviceId;
      _viewText = b.text;
      _viewColor = b.color;
      _viewX = b.x;
      _viewY = b.y;
      _viewR = b.drawRx;
      _viewAnim = 0;
      _viewClosing = false;
      _inviteSent = false;
    });
  }

  void _closeView() {
    if (_viewText == null || _viewClosing) return;
    setState(() => _viewClosing = true);
  }

  Future<void> _sendInvite() async {
    if (_viewDeviceId == null) return;
    try {
      await _client.inviteUser(
          widget.store.deviceId, _viewDeviceId!, '想和你聊天');
      setState(() => _inviteSent = true);
      _showToast('邀请已发出，等待对方响应…');
      _closeView();
    } catch (_) {
      _showToast('发送失败，对方可能已下线');
    }
  }

  Future<void> _randomMatch() async {
    if (_userBubbles.isEmpty) {
      _showToast('大厅里还没有其他人');
      return;
    }
    final ids = _userBubbles.keys.toList()..shuffle();
    final target = ids.first;
    try {
      await _client.inviteUser(widget.store.deviceId, target, '想和你聊天');
      _showToast('已向随机用户发出邀请…');
    } catch (_) {
      _showToast('发送失败，请重试');
    }
  }

  Future<void> _acceptInvite() async {
    if (_inviteId == null) return;
    try {
      final res = await _client.acceptInvite(_inviteId!, widget.store.deviceId);
      final channelId = res['channelId'] as String?;
      if (channelId != null) {
        _cleanup();
        widget.onPaired(channelId);
      }
    } catch (_) {
      _showToast('接受失败，邀请可能已过期');
    }
  }

  Future<void> _rejectInvite() async {
    if (_inviteId == null) return;
    try {
      await _client.rejectInvite(_inviteId!);
    } catch (_) {}
    setState(() {
      _inviteId = null;
      _inviteMessage = null;
    });
  }

  void _showToast(String text) {
    setState(() => _toastText = text);
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toastText = null);
    });
  }

  void _cleanup() {
    _listTimer?.cancel();
    _inviteTimer?.cancel();
    _toastTimer?.cancel();
  }

  @override
  void dispose() {
    _cleanup();
    _client.dispose();
    _ticker.dispose();
    _tiltSensor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          world.setSize(size.width, size.height);

          return Stack(
            children: [
              // --- physics canvas ---
              Positioned.fill(
                child: RepaintBoundary(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp:
                        (_viewText != null || _inviteId != null)
                            ? null
                            : _onCanvasTap,
                    child: CustomPaint(painter: BubblePainter(world)),
                  ),
                ),
              ),

              // --- back button ---
              Positioned(
                top: 12,
                left: 14,
                child: FloatingActionButton.small(
                  heroTag: 'lobby-back',
                  backgroundColor: withAlpha(Colors.white, 0.1),
                  onPressed: () {
                    _cleanup();
                    widget.onBack();
                  },
                  child: Icon(Icons.arrow_back_rounded,
                      color: withAlpha(Colors.white, 0.6), size: 20),
                ),
              ),

              // --- refresh button ---
              Positioned(
                top: 12,
                right: 14,
                child: FloatingActionButton.small(
                  heroTag: 'lobby-refresh',
                  backgroundColor: withAlpha(Colors.white, 0.1),
                  onPressed: () {
                    _refreshLobby();
                    _showToast('已刷新');
                  },
                  child: Icon(Icons.refresh_rounded,
                      color: withAlpha(Colors.white, 0.6), size: 20),
                ),
              ),

              // --- title ---
              Positioned(
                top: 18,
                left: 0,
                right: 0,
                child: Center(
                  child: Text('大厅',
                      style: TextStyle(
                          color: withAlpha(Colors.white, 0.5),
                          fontSize: 16,
                          fontWeight: FontWeight.w500)),
                ),
              ),

              // --- hint ---
              Positioned(
                left: 0,
                right: 0,
                bottom: 90,
                child: Center(
                  child: Text(
                    _userBubbles.isEmpty
                        ? '等待其他用户加入大厅…'
                        : '点击气泡查看留言 · 倾斜手机让气泡流动',
                    style: TextStyle(
                        color: withAlpha(Colors.white, 0.22), fontSize: 11),
                  ),
                ),
              ),

              // --- random match button ---
              Positioned(
                left: 32,
                right: 32,
                bottom: 28,
                child: SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: _randomMatch,
                    icon: const Icon(Icons.shuffle_rounded, size: 20),
                    label: const Text('随机配对',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF6C5CE7),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24)),
                    ),
                  ),
                ),
              ),

              // --- toast ---
              if (_toastText != null)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 100,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 10),
                      decoration: BoxDecoration(
                        color: withAlpha(Colors.black, 0.7),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(_toastText!,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 13)),
                    ),
                  ),
                ),

              // --- view overlay (tap bubble → message + invite) ---
              if (_viewText != null) _buildViewOverlay(),

              // --- invite popup ---
              if (_inviteId != null) _buildInvitePopup(),
            ],
          );
        },
      ),
    );
  }

  Widget _buildViewOverlay() {
    final rawT = _viewAnim.clamp(0.0, 1.0);
    final t = Curves.easeOutCubic.transform(rawT);
    final sw = world.screenW;
    final sh = world.screenH;

    final cx = _viewX + (sw / 2 - _viewX) * t;
    final cy = _viewY + (sh / 2 - _viewY) * t;

    final textLen = _viewText!.length;
    final cardW = (textLen * 13.0 + 56).clamp(220.0, 300.0);
    int lines = 1;
    if (textLen > 16) lines = 2;
    if (textLen > 32) lines = 3;
    final cardH = 28.0 + lines * 24.0 + 52;

    final startSize = _viewR * 2;
    final w = startSize + (cardW - startSize) * t;
    final h = startSize + (cardH - startSize) * t;
    final radius = _viewR + (22 - _viewR) * t;

    final scrimAlpha = 0.55 * t;
    final textAlpha = ((t - 0.4) / 0.6).clamp(0.0, 1.0);
    final buttonAlpha = ((t - 0.6) / 0.4).clamp(0.0, 1.0);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _closeView,
        child: Stack(
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: Container(color: withAlpha(Colors.black, scrimAlpha)),
              ),
            ),
            Positioned(
              left: cx - w / 2,
              top: cy - h / 2,
              child: GestureDetector(
                onTap: () {},
                child: Container(
                  width: w,
                  height: h,
                  decoration: BoxDecoration(
                    color: withAlpha(_viewColor!, 0.92),
                    borderRadius: BorderRadius.circular(radius),
                    boxShadow: [
                      BoxShadow(
                        color: withAlpha(Colors.black, 0.3 * t),
                        blurRadius: 20 * t,
                        offset: Offset(0, 6 * t),
                      ),
                    ],
                  ),
                  child: textAlpha > 0.01
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 24, vertical: 12),
                              child: Text(
                                _viewText!.isEmpty ? '（无留言）' : _viewText!,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: withAlpha(Colors.white, textAlpha),
                                  fontSize: 16,
                                  height: 1.45,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            if (buttonAlpha > 0.01)
                              Opacity(
                                opacity: buttonAlpha,
                                child: FilledButton.icon(
                                  onPressed:
                                      _inviteSent ? null : _sendInvite,
                                  icon: Icon(
                                      _inviteSent
                                          ? Icons.check_rounded
                                          : Icons.send_rounded,
                                      size: 18),
                                  label: Text(_inviteSent ? '已发出' : '发送邀请'),
                                  style: FilledButton.styleFrom(
                                    backgroundColor:
                                        withAlpha(Colors.white, 0.2),
                                    foregroundColor: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        )
                      : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInvitePopup() {
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Stack(
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: Container(color: withAlpha(Colors.black, 0.6)),
              ),
            ),
            Center(
              child: Container(
                width: 280,
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: const Color(0xFF1A1A2E),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: withAlpha(Colors.white, 0.1)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: withAlpha(const Color(0xFF6C5CE7), 0.2),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.favorite_rounded,
                          color: Color(0xFF6C5CE7), size: 28),
                    ),
                    const SizedBox(height: 16),
                    const Text('收到配对邀请',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: withAlpha(Colors.white, 0.06),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(
                        _inviteMessage?.isNotEmpty == true
                            ? _inviteMessage!
                            : '想和你聊天',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: withAlpha(Colors.white, 0.8),
                            fontSize: 15,
                            height: 1.4),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: OutlinedButton(
                              onPressed: _rejectInvite,
                              style: OutlinedButton.styleFrom(
                                foregroundColor:
                                    withAlpha(Colors.white, 0.5),
                                side: BorderSide(
                                    color: withAlpha(Colors.white, 0.15)),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              child: const Text('拒绝'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: FilledButton(
                              onPressed: _acceptInvite,
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF6C5CE7),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              child: const Text('同意',
                                  style: TextStyle(
                                      fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
