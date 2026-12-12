import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:image_picker/image_picker.dart';
import '../core/colors.dart';
import '../services/local_store.dart';
import '../services/server_client.dart';
import '../widgets/logo_painter.dart';
import '../widgets/home_painter.dart';

/// Pairing screen — shown when the user is not yet connected to a peer.
///
/// Ways to pair:
/// - **Create**: generates a 6-char code + QR, waits for someone to join.
/// - **Enter code**: type a 6-char code manually.
/// - **Scan QR**: scan the other person's QR code.
/// - **Lobby**: enter the lobby, browse broadcasting users, send invites.
/// - **Broadcast**: turn on to appear in the lobby so others can find you.
class PairingPage extends StatefulWidget {
  const PairingPage({
    super.key,
    required this.store,
    required this.serverUrl,
    required this.shareCode,
    required this.onPaired,
    required this.onEnterLobby,
  });
  final LocalStore store;
  final String serverUrl;
  final String shareCode;
  final void Function(String channelId) onPaired;
  final Future<void> Function() onEnterLobby;

  @override
  State<PairingPage> createState() => _PairingPageState();
}

class _PairingPageState extends State<PairingPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final ServerClient _client;
  final _codeInput = TextEditingController();
  final _broadcastInput = TextEditingController();
  bool _busy = false;
  String? _createdCode;
  String? _createdChannelId;
  StreamSubscription? _sub;
  String _errorText = '';
  bool _scanning = false;
  late final MobileScannerController _scannerController;

  // --- broadcast / lobby ---
  bool _broadcasting = false;
  Timer? _heartbeatTimer;
  Timer? _inviteTimer;
  // Start from current time so a freshly-created PairingPage (e.g. after
  // unbind) doesn't pick up stale 'accepted' invites from a previous
  // pairing session — that was the root cause of the flash-back-to-chat bug.
  int _inviteSinceTs = DateTime.now().millisecondsSinceEpoch;

  // --- incoming invite popup ---
  String? _inviteId;
  String? _inviteMessage;

  // --- home screen floating-bubble animation ---
  late final AnimationController _floatAnim;
  late final List<FloatBubble> _floatBubbles;

  @override
  void initState() {
    super.initState();
    _client = ServerClient(widget.serverUrl, widget.shareCode);
    _scannerController = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
    );
    WidgetsBinding.instance.addObserver(this);

    // Floating-bubble animation for the home screen.
    _floatAnim = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    )..repeat();
    _floatBubbles = _generateFloatBubbles();

    // Start polling for incoming invites (even without broadcasting,
    // in case someone sends one from the lobby).
    _startInvitePolling();
  }

  /// Generate a ring of small translucent bubbles around the screen centre.
  /// Positions are relative fractions of screen size, finalised in build
  /// via LayoutBuilder.
  List<FloatBubble> _generateFloatBubbles() {
    final rng = math.Random(42); // fixed seed → stable layout
    const palette = [
      Color(0xFF4C8BF5), Color(0xFF9C6CF5), Color(0xFF6C5CE7),
      Color(0xFF00B894), Color(0xFFE17055), Color(0xFFFD79A8),
    ];
    final list = <FloatBubble>[];
    for (int i = 0; i < 9; i++) {
      final angle = (i / 9) * 2 * math.pi + rng.nextDouble() * 0.5;
      final dist = 0.18 + rng.nextDouble() * 0.12; // fraction of screen
      list.add(FloatBubble(
        x: 0.5 + math.cos(angle) * dist, // relative X (0..1)
        y: 0.38 + math.sin(angle) * dist * 0.7, // relative Y (0..1)
        radius: 12 + rng.nextDouble() * 22,
        speedX: 0.08 + rng.nextDouble() * 0.12,
        speedY: 0.06 + rng.nextDouble() * 0.10,
        ampX: 15 + rng.nextDouble() * 25,
        ampY: 12 + rng.nextDouble() * 20,
        phaseX: rng.nextDouble() * 2 * math.pi,
        phaseY: rng.nextDouble() * 2 * math.pi,
        color: palette[i % palette.length],
      ));
    }
    return list;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Release the camera when the app goes to background.
    if (state == AppLifecycleState.paused && _scanning) {
      _scannerController.stop();
    } else if (state == AppLifecycleState.resumed && _scanning) {
      _scannerController.start();
    }
    // Pause / resume broadcast heartbeat.
    if (state == AppLifecycleState.paused) {
      _heartbeatTimer?.cancel();
    } else if (state == AppLifecycleState.resumed && _broadcasting) {
      _startHeartbeat();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _floatAnim.dispose();
    _sub?.cancel();
    _heartbeatTimer?.cancel();
    _inviteTimer?.cancel();
    _codeInput.dispose();
    _broadcastInput.dispose();
    _scannerController.dispose();
    // Best-effort leave lobby.
    if (_broadcasting) {
      try {
        _client.unbroadcast(widget.store.deviceId);
      } catch (_) {}
    }
    _client.dispose();
    super.dispose();
  }

  Future<void> _createPairing() async {
    setState(() {
      _busy = true;
      _errorText = '';
    });
    try {
      final res = await _client.createPairing(widget.store.deviceId);
      final code = res['code'] as String;
      final channelId = res['channelId'] as String;
      setState(() {
        _createdCode = code;
        _createdChannelId = channelId;
        _busy = false;
      });

      // Start polling — wait for "paired" event.
      await _client.connectStream(channelId, widget.store.deviceId);
      _sub = _client.events.listen((evt) {
        if (evt['type'] == 'paired' && _createdChannelId != null) {
          widget.onPaired(_createdChannelId!);
        }
      });
    } catch (e) {
      setState(() {
        _busy = false;
        _errorText = '连接服务器失败，请检查网络';
      });
    }
  }

  Future<void> _joinPairing() async {
    final code = _codeInput.text.trim().toUpperCase();
    if (code.length != 6) {
      setState(() {
        _errorText = '请输入6位配对码';
      });
      return;
    }
    setState(() {
      _busy = true;
      _errorText = '';
    });
    try {
      final res = await _client.joinPairing(code, widget.store.deviceId);
      if (res.containsKey('error')) {
        setState(() {
          _busy = false;
          _errorText = '配对码无效或已过期';
        });
        return;
      }
      final channelId = res['channelId'] as String;
      widget.onPaired(channelId);
    } catch (e) {
      setState(() {
        _busy = false;
        _errorText = '连接服务器失败，请检查网络';
      });
    }
  }

  void _cancelCreate() {
    _sub?.cancel();
    _client.disconnectStream();
    setState(() {
      _createdCode = null;
      _createdChannelId = null;
    });
  }

  // ==================== LOBBY BROADCAST ====================

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    // Immediate broadcast, then refresh every 10s.
    _doHeartbeat();
    _heartbeatTimer =
        Timer.periodic(const Duration(seconds: 10), (_) => _doHeartbeat());
  }

  Future<void> _doHeartbeat() async {
    try {
      await _client.broadcastToLobby(
          widget.store.deviceId, _broadcastInput.text.trim());
    } catch (_) {}
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    try {
      _client.unbroadcast(widget.store.deviceId);
    } catch (_) {}
  }

  void _toggleBroadcast(bool value) {
    setState(() => _broadcasting = value);
    if (value) {
      _startHeartbeat();
    } else {
      _stopHeartbeat();
    }
  }

  // ==================== INVITE POLLING ====================

  void _startInvitePolling() {
    _inviteTimer?.cancel();
    _pollInvites();
    _inviteTimer = Timer.periodic(
        const Duration(milliseconds: 1500), (_) => _pollInvites());
  }

  void _stopInvitePolling() {
    _inviteTimer?.cancel();
    _inviteTimer = null;
  }

  /// Pause invite polling while the lobby page is open (it has its own).
  void pauseInvitePolling() => _stopInvitePolling();

  /// Resume invite polling when returning from the lobby.
  void resumeInvitePolling() => _startInvitePolling();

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
            _stopHeartbeat();
            _stopInvitePolling();
            widget.onPaired(channelId);
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _acceptInvite() async {
    if (_inviteId == null) return;
    try {
      final res =
          await _client.acceptInvite(_inviteId!, widget.store.deviceId);
      final channelId = res['channelId'] as String?;
      if (channelId != null) {
        _stopHeartbeat();
        _stopInvitePolling();
        widget.onPaired(channelId);
      }
    } catch (_) {
      setState(() {
        _inviteId = null;
        _inviteMessage = null;
        _errorText = '接受失败，邀请可能已过期';
      });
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

  void _enterLobby() {
    _stopInvitePolling();
    widget.onEnterLobby().then((_) {
      // Returned from lobby — resume invite polling.
      if (mounted && _inviteId == null) _startInvitePolling();
    });
  }

  void _onDetect(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final code = barcode.rawValue;
      if (code != null && code.length == 6) {
        _scannerController.stop();
        _codeInput.text = code.toUpperCase();
        setState(() => _scanning = false);
        _joinPairing();
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_scanning) return _buildScannerView();
    return Stack(
      children: [
        Scaffold(
          body: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF1A1A2E), Color(0xFF0F0F1E)],
              ),
            ),
            child: SafeArea(
              child: _createdCode != null
                  ? _buildWaitingView()
                  : _buildHomeView(),
            ),
          ),
        ),
        if (_inviteId != null) _buildInvitePopup(),
      ],
    );
  }

  Widget _buildScannerView() {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close, color: Colors.white),
          onPressed: () {
            _scannerController.stop();
            setState(() => _scanning = false);
          },
        ),
        title: const Text('扫描二维码', style: TextStyle(color: Colors.white)),
        actions: [
          IconButton(
            icon: const Icon(Icons.photo_library_rounded, color: Colors.white),
            onPressed: _pickFromGallery,
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _scannerController,
            onDetect: _onDetect,
          ),
          // Scan frame hint
          Center(
            child: Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                border: Border.all(
                    color: Colors.white.withValues(alpha: 0.4), width: 2),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          // Gallery button hint at bottom
          Positioned(
            left: 0,
            right: 0,
            bottom: 32,
            child: Center(
              child: GestureDetector(
                onTap: _pickFromGallery,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.photo_library_rounded,
                          color: Colors.white.withValues(alpha: 0.7), size: 18),
                      const SizedBox(width: 8),
                      Text('从相册选择',
                          style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.7),
                              fontSize: 14)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickFromGallery() async {
    try {
      final picker = ImagePicker();
      final xfile = await picker.pickImage(source: ImageSource.gallery);
      if (xfile == null) return;
      // Use mobile_scanner to analyze the selected image.
      final capture = await _scannerController.analyzeImage(xfile.path);
      if (capture != null) {
        _onDetect(capture);
      } else {
        if (mounted) {
          setState(() => _errorText = '未识别到二维码');
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() => _errorText = '选择图片失败');
      }
    }
  }

  Widget _buildHomeView() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        // Convert relative bubble positions (0..1) to absolute pixels.
        final absBubbles = _floatBubbles
            .map((b) => FloatBubble(
                  x: b.x * w,
                  y: b.y * h,
                  radius: b.radius,
                  speedX: b.speedX,
                  speedY: b.speedY,
                  ampX: b.ampX,
                  ampY: b.ampY,
                  phaseX: b.phaseX,
                  phaseY: b.phaseY,
                  color: b.color,
                ))
            .toList();

        return Stack(
          children: [
            // --- floating bubbles + central bubble background ---
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _floatAnim,
                builder: (context, _) {
                  return CustomPaint(
                    painter: HomeBubblePainter(
                      t: _floatAnim.value,
                      bubbles: absBubbles,
                    ),
                  );
                },
              ),
            ),

            // --- logo + title (below the central bubble) ---
            Positioned(
              left: 0,
              right: 0,
              top: h * 0.6,
              child: Column(
                children: [
                  const SizedBox(
                    width: 36,
                    height: 36,
                    child: CustomPaint(painter: LogoPainter()),
                  ),
                  const SizedBox(height: 14),
                  const Text('Bubble Chat',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5)),
                  const SizedBox(height: 6),
                  Text('一对一泡泡聊天',
                      style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.35),
                          fontSize: 13)),
                ],
              ),
            ),

            // --- connect button ---
            Positioned(
              left: 56,
              right: 56,
              bottom: 56,
              child: SizedBox(
                height: 54,
                child: FilledButton(
                  onPressed: _showConnectMenu,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF6C5CE7),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(27)),
                  ),
                  child: const Text('连接',
                      style: TextStyle(
                          fontSize: 18, fontWeight: FontWeight.bold)),
                ),
              ),
            ),

            // --- broadcast active indicator ---
            if (_broadcasting)
              Positioned(
                top: 16,
                right: 16,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: withAlpha(const Color(0xFF00B894), 0.15),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: withAlpha(const Color(0xFF00B894), 0.35)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Color(0xFF00B894),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text('广播中',
                          style: TextStyle(
                              color: withAlpha(
                                  const Color(0xFF00B894), 0.8),
                              fontSize: 12)),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  void _showConnectMenu() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A1A2E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => StatefulBuilder(
        builder: (context, sheetSetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: SingleChildScrollView(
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
                  const SizedBox(height: 24),

                  // --- Join code input ---
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: TextField(
                      controller: _codeInput,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          letterSpacing: 8),
                      maxLength: 6,
                      textCapitalization: TextCapitalization.characters,
                      decoration: InputDecoration(
                        hintText: '输入配对码',
                        hintStyle: TextStyle(
                            color: Colors.white.withValues(alpha: 0.25),
                            fontSize: 16,
                            letterSpacing: 2),
                        counterText: '',
                        border: InputBorder.none,
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: FilledButton(
                      onPressed: _busy
                          ? null
                          : () async {
                              await _joinPairing();
                              if (context.mounted) sheetSetState(() {});
                            },
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF9C6CF5),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2))
                          : const Text('加入',
                              style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold)),
                    ),
                  ),

                  if (_errorText.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(_errorText,
                        style: const TextStyle(
                            color: Colors.redAccent, fontSize: 13)),
                  ],

                  const SizedBox(height: 20),
                  Row(children: [
                    Expanded(
                        child: Divider(
                            color: Colors.white.withValues(alpha: 0.1))),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text('或',
                          style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.2),
                              fontSize: 12)),
                    ),
                    Expanded(
                        child: Divider(
                            color: Colors.white.withValues(alpha: 0.1))),
                  ]),
                  const SizedBox(height: 16),

                  // --- Scan QR ---
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () {
                              Navigator.pop(context);
                              setState(() => _scanning = true);
                            },
                      icon: Icon(Icons.qr_code_scanner_rounded,
                          color: Colors.white.withValues(alpha: 0.6)),
                      label: Text('扫码加入',
                          style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.6),
                              fontSize: 15)),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.12)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),

                  // --- Create pairing code ---
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () {
                              Navigator.pop(context);
                              _createPairing();
                            },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF4C8BF5),
                        side: BorderSide(
                            color: const Color(0xFF4C8BF5)
                                .withValues(alpha: 0.4)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                      child: const Text('创建配对码',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                    ),
                  ),

                  const SizedBox(height: 20),
                  Row(children: [
                    Expanded(
                        child: Divider(
                            color: Colors.white.withValues(alpha: 0.1))),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text('大厅',
                          style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.2),
                              fontSize: 12)),
                    ),
                    Expanded(
                        child: Divider(
                            color: Colors.white.withValues(alpha: 0.1))),
                  ]),
                  const SizedBox(height: 16),

                  // --- Enter lobby ---
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _enterLobby();
                      },
                      icon: const Icon(Icons.groups_rounded, size: 20),
                      label: const Text('进入大厅',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF6C5CE7),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // --- Broadcast toggle + message ---
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Icon(Icons.campaign_rounded,
                                color: Colors.white.withValues(alpha: 0.5),
                                size: 20),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text('公开广播',
                                  style: TextStyle(
                                      color: Colors.white
                                          .withValues(alpha: 0.7),
                                      fontSize: 15)),
                            ),
                            Switch(
                              value: _broadcasting,
                              onChanged: (v) {
                                _toggleBroadcast(v);
                                sheetSetState(() {});
                              },
                              activeColor: const Color(0xFF6C5CE7),
                            ),
                          ],
                        ),
                        if (_broadcasting) ...[
                          TextField(
                            controller: _broadcastInput,
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.8),
                                fontSize: 14),
                            maxLength: 50,
                            decoration: InputDecoration(
                              hintText: '写一句话，让别人认识你',
                              hintStyle: TextStyle(
                                  color:
                                      Colors.white.withValues(alpha: 0.25),
                                  fontSize: 13),
                              counterText: '',
                              border: InputBorder.none,
                              isCollapsed: true,
                              contentPadding:
                                  const EdgeInsets.symmetric(vertical: 8),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWaitingView() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: SingleChildScrollView(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(height: 40),
            Text('你的配对码',
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.4),
                    fontSize: 14)),
            const SizedBox(height: 16),
            // Big code display
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              decoration: BoxDecoration(
                color: const Color(0xFF4C8BF5).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                    color: const Color(0xFF4C8BF5).withValues(alpha: 0.3),
                    width: 1),
              ),
              child: Text(
                _createdCode!,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 48,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 12,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 28),

            // QR code
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: QrImageView(
                data: _createdCode!,
                version: QrVersions.auto,
                size: 180.0,
              ),
            ),
            const SizedBox(height: 24),

            // Waiting indicator
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: Color(0xFF4C8BF5)),
            ),
            const SizedBox(height: 16),
            Text('等待对方加入…',
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.4),
                    fontSize: 15)),
            Text('让对方输入配对码或扫描二维码',
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.25),
                    fontSize: 12)),
            const SizedBox(height: 40),
            TextButton(
              onPressed: _cancelCreate,
              child: Text('取消',
                  style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.4))),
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
                  border: Border.all(
                      color: withAlpha(Colors.white, 0.1)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color:
                            withAlpha(const Color(0xFF6C5CE7), 0.2),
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
                                    color:
                                        withAlpha(Colors.white, 0.15)),
                                shape: RoundedRectangleBorder(
                                    borderRadius:
                                        BorderRadius.circular(12)),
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
                                backgroundColor:
                                    const Color(0xFF6C5CE7),
                                shape: RoundedRectangleBorder(
                                    borderRadius:
                                        BorderRadius.circular(12)),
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
