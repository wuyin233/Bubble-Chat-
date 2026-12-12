import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:sensors_plus/sensors_plus.dart';

typedef TiltCallback = void Function(double tiltX, double tiltY);

/// Reads the accelerometer, auto-calibrates the "upright" baseline on startup,
/// applies a low-pass filter + dead zone, and emits a 2D tilt vector that
/// drives the history-bubble liquid flow in BOTH axes.
///
/// The filter is intentionally heavy (alpha 0.9) so the liquid responds with a
/// slight lag, like real fluid sloshing rather than snapping instantly.
///
/// Silently no-ops on web or when no sensor is available.
class TiltSensor {
  TiltSensor({required this.onTilt});
  final TiltCallback onTilt;

  StreamSubscription<AccelerometerEvent>? _sub;
  double _fx = 0; // low-pass filtered x (heavy, for laggy response)
  double _fy = 0; // low-pass filtered y
  double _baseX = 0; // calibrated upright baseline (raw average)
  double _baseY = 0;
  int _calibCount = 0;
  int _warmup = 4; // discard a few startup spikes, then calibrate fast
  bool _calibrated = false;

  static const int _calibFrames = 18; // ~0.3s: quick so tilt is active almost
  //                                       immediately on launch; the wide dead
  //                                       zone tolerates the shorter average
  static const double _alpha = 0.6; // light low-pass: responsive, not laggy
  static const double _deadZone = 0.9; // wide dead zone: hand-hold bias during
  //                                       calibration won't drift bubbles to a corner

  void start() {
    if (kIsWeb) return; // no accelerometer in the browser
    _sub?.cancel(); // avoid duplicate subscriptions on re-start
    try {
      _sub = accelerometerEventStream(
        samplingPeriod: SensorInterval.uiInterval,
      ).listen(_handle);
    } catch (_) {
      // Sensor unavailable - tilt stays 0, bubbles still settle at the bottom.
    }
  }

  /// Pause the sensor stream without losing the calibrated baseline.
  /// Call [start] to resume.
  void stop() {
    _sub?.cancel();
    _sub = null;
  }

  void _handle(AccelerometerEvent event) {
    // Heavy low-pass on the emitted signal so the liquid sloshes with inertia
    // rather than snapping to the phone's angle instantly.
    _fx = _fx * _alpha + event.x * (1 - _alpha);
    _fy = _fy * _alpha + event.y * (1 - _alpha);

    // Discard the first few samples (sensor often spikes on startup) before
    // collecting the calibration average.
    if (_warmup > 0) {
      _warmup--;
      return;
    }

    // Auto-calibrate using RAW readings (not the filtered value, which starts
    // from 0 and takes time to converge - using it would make the baseline too
    // small and bias the emitted tilt so bubbles float when held upright).
    if (!_calibrated) {
      _baseX += event.x;
      _baseY += event.y;
      _calibCount++;
      if (_calibCount >= _calibFrames) {
        _baseX /= _calibCount;
        _baseY /= _calibCount;
        _calibrated = true;
      }
      return; // don't emit until calibrated
    }

    // Deviation from upright baseline. X is negated so tilting right flows
    // right; Y is NOT negated so that when upright the liquid rests at the
    // bottom and tilting the top edge forward pours it upward.
    double tx = -(_fx - _baseX);
    double ty = (_fy - _baseY);
    if (tx.abs() < _deadZone) tx = 0;
    if (ty.abs() < _deadZone) ty = 0;
    onTilt(tx.clamp(-4.0, 4.0), ty.clamp(-4.0, 4.0));
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
  }
}
