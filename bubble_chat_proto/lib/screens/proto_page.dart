import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../core/colors.dart';
import '../core/world.dart';
import '../sensors/tilt_sensor.dart';
import '../services/local_store.dart';
import '../services/server_client.dart';
import '../widgets/bubble_painter.dart';

/// Phase-0 prototype screen.
///
/// Validates the core interactions on a single device:
///   1. Type in the bottom input bubble and fling it up to send.
///   2. Tap the top-right button to simulate an incoming message dropping in.
///   3. Tilt the phone - history bubbles drift like liquid across the screen.
///   4. Tap a history bubble - it expands from its tapped position into a
///      centered card showing the full message, then collapses back on dismiss.
class ProtoPage extends StatefulWidget {
  const ProtoPage({
    super.key,
    required this.store,
    required this.serverUrl,
    required this.shareCode,
    required this.channelId,
    required this.onUnbind,
  });
  final LocalStore store;
  final String serverUrl;
  final String shareCode;
  final String channelId;
  final Future<void> Function() onUnbind;

  @override
  State<ProtoPage> createState() => _ProtoPageState();
}

class _ProtoPageState extends State<ProtoPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;
  final World world = World();
  late final TiltSensor _tiltSensor;
  late final ServerClient _client;
  StreamSubscription? _sseSub;

  final TextEditingController _input = TextEditingController();
  final FocusNode _focus = FocusNode();
  String _draft = '';

  // --- input-bubble drag state ---
  bool _dragging = false;
  bool _dragEngaged = false;
  Offset _inputOffset = Offset.zero;
  Offset _inputVel = Offset.zero;
  Offset _lastPointer = Offset.zero;
  Duration _lastMoveTime = Duration.zero;

  // --- tap-to-view history bubble (with expand/collapse animation) ---
  String? _viewingText;
  Color? _viewingColor;
  double _viewOriginX = 0;
  double _viewOriginY = 0;
  double _viewOriginR = 10;
  double _viewAnim = 0; // 0 = collapsed at origin, 1 = fully expanded card
  bool _viewClosing = false;

  double get _bubbleW => (_draft.length * 11.0 + 52).clamp(150.0, 260.0);
  double get _bubbleH => 54.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = createTicker(_onTick);
    _ticker.start();
    _tiltSensor = TiltSensor(onTilt: (tx, ty) {
      world.setTilt(tx, ty);
    });
    _tiltSensor.start();
    _input.addListener(() {
      if (_input.text != _draft) {
        setState(() => _draft = _input.text);
      }
    });

    // --- real-time communication ---
    _client = ServerClient(widget.serverUrl, widget.shareCode);
    _client.connectStream(widget.channelId, widget.store.deviceId);
    _sseSub = _client.events.listen((evt) {
      final type = evt['type'];
      if (type == 'message') {
        // Skip our own echoed messages — we already spawned a sending bubble
        // locally when the user flung it. Only show a receiving bubble for
        // messages that came from the peer.
        final senderId = evt['senderId'] as String? ?? '';
        if (senderId == widget.store.deviceId) return;
        world.spawnReceiving(
          text: (evt['text'] as String?) ?? '',
          color: World.peerColor,
        );
      } else if (type == 'unbind') {
        // Peer unbound (or channel was deleted while we were offline).
        // Show a notice before going back to pairing.
        _showUnbindNotice();
      }
    });
  }

  bool _unbindNotified = false;
  void _showUnbindNotice() {
    if (_unbindNotified || !mounted) return;
    _unbindNotified = true;
    _sseSub?.cancel();
    _client.disconnectStream();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A2E),
        title: const Text('连接已解除',
            style: TextStyle(color: Colors.white, fontSize: 18)),
        content: const Text('对方已解除配对，请重新连接。',
            style: TextStyle(color: Colors.white70, fontSize: 15)),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              widget.onUnbind();
            },
            child: const Text('好的',
                style: TextStyle(color: Color(0xFF9C6CF5), fontSize: 16)),
          ),
        ],
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      // App went to background — stop the physics, sensor, and polling
      // to save battery. The server holds events until we resume.
      _ticker.stop();
      _tiltSensor.stop();
      _client.disconnectStream();
    } else if (state == AppLifecycleState.resumed) {
      // App came back — restart everything.
      _tiltSensor.start();
      if (!_ticker.isActive) {
        _lastElapsed = Duration.zero;
        _ticker.start();
      }
      _client.connectStream(widget.channelId, widget.store.deviceId);
    }
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;
    final step = dt.clamp(0.0, 0.033);
    world.tick(step);

    // Spring the input bubble back to its base when not being dragged.
    if (!_dragging) {
      const k = 220.0, d = 22.0;
      final ax = -k * _inputOffset.dx - d * _inputVel.dx;
      final ay = -k * _inputOffset.dy - d * _inputVel.dy;
      _inputVel = Offset(_inputVel.dx + ax * step, _inputVel.dy + ay * step);
      _inputOffset = Offset(
        _inputOffset.dx + _inputVel.dx * step,
        _inputOffset.dy + _inputVel.dy * step,
      );
    }

    // Advance the view expand/collapse animation manually (no extra Ticker).
    if (_viewingText != null) {
      if (_viewClosing) {
        _viewAnim -= step * 5.5; // collapse slightly faster than expand
        if (_viewAnim <= 0) {
          _viewAnim = 0;
          _viewClosing = false;
          _viewingText = null;
        }
      } else if (_viewAnim < 1) {
        _viewAnim = math.min(1, _viewAnim + step * 3.5);
      }
    }

    // Sync input-bubble position to the world so history bubbles can avoid it.
    final base = _inputBase();
    world.setSendBubble(
      base.dx + _inputOffset.dx,
      base.dy + _inputOffset.dy,
      _bubbleW,
      _bubbleH,
    );

    setState(() {});
  }

  Offset _inputBase() => Offset(world.screenW / 2, world.screenH - 149);

  // --- pointer handlers on the input bubble ---

  void _onPointerDown(PointerDownEvent e) {
    _dragging = true;
    _dragEngaged = false;
    _lastPointer = e.position;
    _lastMoveTime = e.timeStamp;
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_dragging) return;
    final delta = e.position - _lastPointer;
    _lastPointer = e.position;

    final moveDt = (e.timeStamp - _lastMoveTime).inMicroseconds / 1e6;
    _lastMoveTime = e.timeStamp;
    if (moveDt > 0 && moveDt < 0.1) {
      final ivx = delta.dx / moveDt;
      final ivy = delta.dy / moveDt;
      _inputVel = Offset(
        _inputVel.dx * 0.5 + ivx * 0.5,
        _inputVel.dy * 0.5 + ivy * 0.5,
      );
    }

    if (!_dragEngaged) {
      final prospective = _inputOffset.dy + delta.dy;
      if (delta.dy < -3 || prospective < -3) {
        _dragEngaged = true;
        if (_focus.hasFocus) _focus.unfocus();
      } else {
        return;
      }
    }

    setState(() {
      _inputOffset = Offset(
        _inputOffset.dx + delta.dx,
        math.min(0, _inputOffset.dy + delta.dy),
      );
    });
  }

  void _onPointerUp(PointerUpEvent e) {
    if (!_dragging) return;
    _dragging = false;
    if (!_dragEngaged) return;

    final upward = _inputOffset.dy;
    final vy = _inputVel.dy;
    final vx = _inputVel.dx;

    if (upward < -90 || vy < -250) {
      _launch(vx: vx, vy: vy);
    } else {
      _inputVel = Offset(vx, vy);
    }
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _dragging = false;
    _dragEngaged = false;
  }

  void _launch({required double vx, required double vy}) {
    double vy0 = vy;
    if (vy0 > -450) vy0 = -1200;
    vy0 = vy0.clamp(-2200.0, -600.0);
    final vx0 = vx.clamp(-700.0, 700.0);

    final base = _inputBase();
    final text = _draft.trim();
    world.spawnSending(
      x: base.dx + _inputOffset.dx,
      y: base.dy + _inputOffset.dy,
      vx: vx0,
      vy: vy0,
      text: text.isEmpty ? ' ' : text,
      color: World.myColor,
    );

    // Send to peer via the relay server (fire-and-forget).
    if (text.isNotEmpty) {
      _client.sendMessage(widget.channelId, widget.store.deviceId, text);
    }

    _input.clear();
    _draft = '';
    _inputOffset = Offset.zero;
    _inputVel = Offset.zero;
  }

  /// Keyboard send: Enter key fires the bubble straight up.
  void _launchFromKeyboard() {
    if (_draft.trim().isEmpty) return;
    _launch(vx: 0, vy: -1200);
    _focus.requestFocus(); // keep focus for continuous typing
  }

  // --- tap a history bubble to view its message (animated expand) ---
  void _onCanvasTap(TapUpDetails details) {
    final b = world.hitTestHistory(details.localPosition);
    if (b == null) return;
    setState(() {
      _viewingText = b.text;
      _viewingColor = b.color;
      _viewOriginX = b.x;
      _viewOriginY = b.y;
      _viewOriginR = b.drawRx;
      _viewAnim = 0;
      _viewClosing = false;
    });
  }

  void _closeView() {
    if (_viewingText == null || _viewClosing) return;
    setState(() => _viewClosing = true);
  }

  Future<void> _doUnbind() async {
    _sseSub?.cancel();
    _client.disconnectStream();
    try {
      await _client.unbind(widget.channelId);
    } catch (_) {}
    await widget.onUnbind();
  }

  void _openSettings() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A1A2E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 20),
            const Text('设置',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 24),
            ListTile(
              leading: const Icon(Icons.link_off_rounded, color: Colors.redAccent),
              title: const Text('解除配对', style: TextStyle(color: Colors.white)),
              subtitle: Text('断开当前连接，可与新用户配对',
                  style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.4),
                      fontSize: 12)),
              onTap: () {
                Navigator.pop(context);
                _doUnbind();
              },
            ),
            ListTile(
              leading: Icon(Icons.info_outline_rounded,
                  color: Colors.white.withValues(alpha: 0.4)),
              title: const Text('关于', style: TextStyle(color: Colors.white)),
              subtitle: Text('Bubble Chat v1.0',
                  style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.4),
                      fontSize: 12)),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sseSub?.cancel();
    _client.dispose();
    _ticker.dispose();
    _tiltSensor.dispose();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          world.setSize(size.width, size.height);
          final base = _inputBase();

          return Stack(
            children: [
              // --- history layer (tappable for viewing past messages) ---
              Positioned.fill(
                child: RepaintBoundary(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: _viewingText != null ? null : _onCanvasTap,
                    child: CustomPaint(
                        painter: BubblePainter(world, historyOnly: true)),
                  ),
                ),
              ),

              // --- frosted glass over the history layer ---
              Positioned.fill(
                child: IgnorePointer(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 2.0, sigmaY: 2.0),
                    child: Container(
                      color: withAlpha(Colors.white, 0.02),
                    ),
                  ),
                ),
              ),

              // --- foreground layer: sending / receiving bubbles ---
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                      painter: BubblePainter(world, historyOnly: false)),
                ),
              ),

              // --- top bar: settings button ---
              Positioned(
                top: 12,
                left: 14,
                child: FloatingActionButton.small(
                  heroTag: 'settings',
                  backgroundColor: withAlpha(Colors.white, 0.1),
                  onPressed: _openSettings,
                  child: Icon(Icons.settings_rounded,
                      color: withAlpha(Colors.white, 0.6), size: 20),
                ),
              ),

              // --- input bubble (draggable) ---
              Positioned(
                left: base.dx + _inputOffset.dx - _bubbleW / 2,
                top: base.dy + _inputOffset.dy - _bubbleH / 2,
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: _onPointerDown,
                  onPointerMove: _onPointerMove,
                  onPointerUp: _onPointerUp,
                  onPointerCancel: _onPointerCancel,
                  child: _buildInputBubble(),
                ),
              ),

              // --- message viewer overlay (animated expand from tap position) ---
              if (_viewingText != null) _buildViewOverlay(),
            ],
          );
        },
      ),
    );
  }

  /// The expand/collapse overlay: the bubble morphs from its tapped position
  /// and size into a centered card, with a darkening scrim fading in behind.
  Widget _buildViewOverlay() {
    final rawT = _viewAnim.clamp(0.0, 1.0);
    final t = Curves.easeOutCubic.transform(rawT);
    final sw = world.screenW;
    final sh = world.screenH;

    // Interpolate centre from origin -> screen centre.
    final cx = _viewOriginX + (sw / 2 - _viewOriginX) * t;
    final cy = _viewOriginY + (sh / 2 - _viewOriginY) * t;

    // Target card size depends on text length.
    final textLen = _viewingText!.length;
    final cardW = (textLen * 13.0 + 56).clamp(200.0, 300.0);
    int lines = 1;
    if (textLen > 16) lines = 2;
    if (textLen > 32) lines = 3;
    final cardH = 28.0 + lines * 24.0;

    // Interpolate size from origin bubble -> card.
    final startSize = _viewOriginR * 2;
    final w = startSize + (cardW - startSize) * t;
    final h = startSize + (cardH - startSize) * t;
    final radius = _viewOriginR + (22 - _viewOriginR) * t;

    // Scrim opacity grows with expansion.
    final scrimAlpha = 0.55 * t;
    // Text fades in during the second half of the expand.
    final textAlpha = ((t - 0.4) / 0.6).clamp(0.0, 1.0);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _closeView,
        child: Stack(
          children: [
            // Scrim
            Positioned.fill(
              child: IgnorePointer(
                child: Container(color: withAlpha(Colors.black, scrimAlpha)),
              ),
            ),
            // Morphing bubble -> card
            Positioned(
              left: cx - w / 2,
              top: cy - h / 2,
              child: GestureDetector(
                onTap: () {}, // swallow taps on the card itself
                child: Container(
                  width: w,
                  height: h,
                  decoration: BoxDecoration(
                    color: withAlpha(_viewingColor!, 0.92),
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
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 24, vertical: 16),
                            child: Text(
                              _viewingText!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: withAlpha(Colors.white, textAlpha),
                                fontSize: 16,
                                height: 1.45,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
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

  Widget _buildInputBubble() {
    return Container(
      width: _bubbleW,
      height: _bubbleH,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: withAlpha(World.myColor, 0.92),
        borderRadius: BorderRadius.circular(_bubbleH / 2),
        border: Border.all(color: withAlpha(Colors.white, 0.18), width: 0.8),
      ),
      child: Center(
        child: TextField(
          controller: _input,
          focusNode: _focus,
          autofocus: true,
          textAlign: TextAlign.center,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => _launchFromKeyboard(),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w500,
          ),
          decoration: InputDecoration(
            border: InputBorder.none,
            isCollapsed: true,
            hintText: '输入后上滑或按回车发送',
            hintStyle: TextStyle(color: withAlpha(Colors.white, 0.55), fontSize: 13),
          ),
        ),
      ),
    );
  }
}
