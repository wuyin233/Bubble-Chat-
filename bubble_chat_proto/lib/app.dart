import 'package:flutter/material.dart';
import 'screens/pairing_page.dart';
import 'screens/proto_page.dart';
import 'screens/lobby_page.dart';
import 'services/local_store.dart';

/// The server URL. After deploying the relay server to the public cloud,
/// this is the public share link. Both phones connect to this URL regardless
/// of which network they are on.
const String kServerUrl = 'https://bubble-chat-relay.app.workbuddy.host';
const String kShareCode = '24JYDRVG6C';

class BubbleChatProtoApp extends StatelessWidget {
  const BubbleChatProtoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Bubble Chat',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF0E1116),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF4C8BF5),
          brightness: Brightness.dark,
        ),
      ),
      home: const _AppGate(),
    );
  }
}

/// Decides which screen to show on launch:
/// - While LocalStore is initialising → a simple loading spinner.
/// - If already paired (channel saved from a previous session) → chat page.
/// - Otherwise → pairing page.
class _AppGate extends StatefulWidget {
  const _AppGate();

  @override
  State<_AppGate> createState() => _AppGateState();
}

class _AppGateState extends State<_AppGate> {
  final LocalStore _store = LocalStore();
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _store.init().then((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(color: Color(0xFF4C8BF5)),
        ),
      );
    }

    if (_store.isPaired && _store.channelId != null) {
      return ProtoPage(
        store: _store,
        serverUrl: kServerUrl,
        shareCode: kShareCode,
        channelId: _store.channelId!,
        onUnbind: _onUnbind,
      );
    }

    return PairingPage(
      store: _store,
      serverUrl: kServerUrl,
      shareCode: kShareCode,
      onPaired: _onPaired,
      onEnterLobby: _onEnterLobby,
    );
  }

  void _onPaired(String channelId) {
    _store.savePaired(channelId).then((_) {
      if (mounted) {
        setState(() {}); // rebuild → shows ProtoPage
      }
    });
  }

  Future<void> _onEnterLobby() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => LobbyPage(
          store: _store,
          serverUrl: kServerUrl,
          shareCode: kShareCode,
          onPaired: (channelId) {
            Navigator.of(context).pop(); // pop LobbyPage first
            _onPaired(channelId);
          },
          onBack: () {
            Navigator.of(context).pop();
          },
        ),
      ),
    );
  }

  Future<void> _onUnbind() async {
    await _store.clearPaired();
    if (mounted) {
      setState(() {}); // rebuild → shows PairingPage
    }
  }
}
