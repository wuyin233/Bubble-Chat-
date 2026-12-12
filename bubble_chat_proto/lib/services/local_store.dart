import 'dart:convert';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';

/// Local persistence for pairing state and device identity.
///
/// Uses SharedPreferences (platform key-value store). On first launch a
/// unique device_id is generated. After pairing, channel_id and peer info
/// are stored so the app can skip the pairing screen on subsequent launches.
class LocalStore {
  static const _kDeviceId = 'device_id';
  static const _kChannelId = 'channel_id';
  static const _kPaired = 'paired';

  late SharedPreferences _prefs;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    // Generate a persistent device id on first launch.
    if (!_prefs.containsKey(_kDeviceId)) {
      final id = _generateId();
      await _prefs.setString(_kDeviceId, id);
    }
  }

  String get deviceId => _prefs.getString(_kDeviceId) ?? _generateId();

  bool get isPaired => _prefs.getBool(_kPaired) ?? false;

  String? get channelId => _prefs.getString(_kChannelId);

  Future<void> savePaired(String channelId) async {
    await _prefs.setBool(_kPaired, true);
    await _prefs.setString(_kChannelId, channelId);
  }

  Future<void> clearPaired() async {
    await _prefs.setBool(_kPaired, false);
    await _prefs.remove(_kChannelId);
  }

  String _generateId() {
    final r = DateTime.now().microsecondsSinceEpoch;
    final env = Platform.environment['HOME'] ?? Platform.environment['USERNAME'] ?? 'dev';
    return base64Url.encode(utf8.encode('$env$r')).substring(0, 16);
  }
}
