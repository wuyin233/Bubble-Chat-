import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'bubble.dart';

/// Owns every bubble on screen and integrates their physics each frame.
///
/// Three branches:
/// - [BubbleKind.sending]   : flies up along finger velocity, fades at top,
///                            then archives as a history bubble.
/// - [BubbleKind.receiving] : drops from the top under gravity, does one tiny
///                            bounce, then slides along the ground with
///                            friction until it stops, shrinks into history.
/// - [BubbleKind.history]   : lives in a FULL-SCREEN liquid pool - driven by
///                            2D tilt gravity, bounded by screen walls, and
///                            repels neighbouring bubbles so they slosh and
///                            pile up like liquid. History bubbles also AVOID
///                            the input bubble and any active sending/receiving
///                            bubble by treating them as dynamic obstacles.
///                            History is capped; when exceeded the oldest
///                            bubble pops (burst animation) and vanishes.
class World {
  World();

  static const Color myColor = Color(0xFF4C8BF5);
  static const Color peerColor = Color(0xFF9C6CF5);

  final List<Bubble> bubbles = [];
  final List<Bubble> _pending = [];
  double screenW = 400;
  double screenH = 800;
  double tiltX = 0;
  double tiltY = 0;

  // Input bubble position (updated each frame by the page).
  double sendBubbleX = 200, sendBubbleY = 705;
  double sendBubbleW = 200, sendBubbleH = 54;

  static const double _gravity = 2400;
  static const double _sendDrag = 0.35;
  static const int _historyCap = 30;

  // --- liquid-pool tuning ---
  static const double _poolPad = 7;
  static const double _poolTopPad = 52;
  static const double _baseG = 2400; // downward gravity — liquid pools at the bottom
  static const double _flowG = 800;
  static const double _wallBounce = 0.3;
  static const double _liquidDrag = 0.02;
  // Constraint solver: multiple iterations resolve dense piles; FULL (100%)
  // position correction each pass leaves zero residual overlap; on the final
  // pass approaching velocity is fully killed so piles settle dead still.
  static const int _solverIterations = 8;
  static const double _posCorrection = 1.0;

  static final _rng = math.Random();
  int _nextId = 1;
  bool _seeded = false;

  /// When false, tick() will NOT auto-seed demo history bubbles.
  /// Set to false for the lobby page so it stays empty until real users arrive.
  bool autoSeed = true;

  /// When true, history bubbles float around the screen centre instead of
  /// pooling at the bottom under gravity. Used by the lobby page.
  bool lobbyMode = false;

  void setSize(double w, double h) {
    screenW = w;
    screenH = h;
  }

  void setTilt(double tx, double ty) {
    tiltX = tx;
    tiltY = ty;
  }

  void setSendBubble(double x, double y, double w, double h) {
    sendBubbleX = x;
    sendBubbleY = y;
    sendBubbleW = w;
    sendBubbleH = h;
  }

  double _rxForText(String text) {
    final len = text.isEmpty ? 1 : text.length;
    return (len * 9.0 + 34).clamp(46.0, 170.0);
  }

  /// History-bubble radius driven by message length. Balanced so the
  /// smallest is still comfortably tappable (20px) while the largest
  /// (48px) gives visible size variety without dominating the screen
  /// and killing the liquid flow feel.
  double _historyRadiusForText(String text) {
    final len = text.isEmpty ? 1 : text.length;
    return (20.0 + math.min(len, 22) * 1.3).clamp(20.0, 48.6);
  }

  void spawnSending({
    required double x,
    required double y,
    required double vx,
    required double vy,
    required String text,
    required Color color,
  }) {
    bubbles.add(Bubble(
      id: _nextId++,
      kind: BubbleKind.sending,
      text: text,
      color: color,
      x: x,
      y: y,
      vx: vx,
      vy: vy,
      rx: _rxForText(text),
      ry: 30,
    ));
  }

  /// A message arrived from the peer - drops from the top. The x landing
  /// position is randomised across 20%-80% of screen width, and the y landing
  /// position is randomised across 10%-45% of screen height (upper half) so
  /// consecutive messages don't stack on the same spot.
  void spawnReceiving({required String text, required Color color}) {
    final rx = _rxForText(text);
    // Taller bubble for longer text so it doesn't get truncated.
    final ry = text.length > 18 ? 44.0 : 30.0;
    final x = screenW * (0.2 + _rng.nextDouble() * 0.6);
    final landingY = screenH * (0.1 + _rng.nextDouble() * 0.35);
    bubbles.add(Bubble(
      id: _nextId++,
      kind: BubbleKind.receiving,
      text: text,
      color: color,
      x: x,
      y: -40,
      vx: 0,
      vy: 0,
      rx: rx,
      ry: ry,
      landingY: landingY,
    ));
  }

  // Full-screen pool bounds.
  double get _poolLeft => _poolPad;
  double get _poolRight => screenW - _poolPad;
  double get _poolTop => _poolTopPad;
  double get _poolBottom => screenH - _poolPad;

  void _spawnHistory(double x, double y, String text, Color color) {
    final r = _historyRadiusForText(text);
    // Try to find a non-overlapping position, spiralling outward from (x,y).
    double sx = x.clamp(_poolLeft + r, _poolRight - r);
    double sy = y.clamp(_poolTop + r, _poolBottom - r);
    for (int attempt = 0; attempt < 24; attempt++) {
      final spread = 60.0 + attempt * 40;
      sx = (x + (_rng.nextDouble() - 0.5) * spread)
          .clamp(_poolLeft + r, _poolRight - r);
      sy = (y + (_rng.nextDouble() - 0.5) * spread)
          .clamp(_poolTop + r, _poolBottom - r);
      bool overlap = false;
      for (final e in bubbles) {
        if (e.kind != BubbleKind.history || e.popping) continue;
        final dx = sx - e.restX;
        final dy = sy - e.restY;
        final minD = r + e.baseRx + 5;
        if (dx * dx + dy * dy < minD * minD) {
          overlap = true;
          break;
        }
      }
      if (!overlap) break;
    }
    _pending.add(Bubble(
      id: _nextId++,
      kind: BubbleKind.history,
      text: text,
      color: color,
      x: sx,
      y: sy,
      vx: 0,
      vy: 0,
      rx: r,
      ry: r,
    ));

    final hist = bubbles.where((b) => b.kind == BubbleKind.history).toList();
    if (hist.length >= _historyCap) {
      hist.first.popping = true;
    }
  }

  void _flushPending() {
    if (_pending.isEmpty) return;
    bubbles.addAll(_pending);
    _pending.clear();
  }

  void seedHistory(int n) {
    const samples = ['hi', 'ok', '好', '嗯', '在吗', '晚安', ':)', '今天天气不错', '收到收到', '好的没问题'];
    for (int i = 0; i < n; i++) {
      _spawnHistory(
        _poolLeft + 20 + _rng.nextDouble() * (screenW - _poolLeft * 2 - 40),
        _poolTop + 20 + _rng.nextDouble() * (screenH - _poolTop - 40),
        samples[_rng.nextInt(samples.length)],
        _rng.nextBool() ? myColor : peerColor,
      );
    }
    _flushPending();
  }

  void tick(double dt) {
    if (!_seeded && screenW > 0 && autoSeed) {
      _seeded = true;
      seedHistory(5);
    }

    for (final b in bubbles) {
      switch (b.kind) {
        case BubbleKind.sending:
          _tickSending(b, dt);
          break;
        case BubbleKind.receiving:
          _tickReceiving(b, dt);
          break;
        case BubbleKind.history:
          _tickHistory(b, dt);
          break;
      }
      _updateSquash(b, dt);
    }

    // Unified constraint solver: repulsion + obstacle avoidance + wall clamp,
    // iterated so dense piles fully separate with zero residual overlap.
    _resolveConstraints();

    _flushPending();

    bubbles.removeWhere(
      (b) =>
          (b.phaseState == BubblePhase.done && b.kind != BubbleKind.history) ||
          (b.kind == BubbleKind.history && b.alpha <= 0),
    );
  }

  void _tickSending(Bubble b, double dt) {
    final drag = math.pow(_sendDrag, dt).toDouble();
    b.vx *= drag;
    b.vy *= drag;

    final topZone = screenH * 0.22;
    if (b.y > topZone && b.vy > -300) {
      b.vy -= 1600 * dt;
    }

    b.x += b.vx * dt;
    b.y += b.vy * dt;

    if (b.y < topZone) {
      final t = ((topZone - b.y) / topZone).clamp(0.0, 1.3);
      b.alpha = (1 - t).clamp(0.0, 1.0);
      b.scale = (1 - 0.45 * t).clamp(0.1, 1.0);
    }

    if (b.alpha <= 0.02 || b.y < -120) {
      b.phaseState = BubblePhase.done;
      _spawnHistory(
        screenW / 2 + (_rng.nextDouble() - 0.5) * 120,
        screenH * (0.3 + _rng.nextDouble() * 0.4),
        b.text,
        b.color,
      );
    }
  }

  /// Receiving bubble: falls under gravity, does ONE small bounce on impact,
  /// then transitions to a sliding phase where it skids along the ground
  /// with heavy friction until it stops. This replaces the old "bounce 3
  /// times against an invisible wall" feel with a natural skid-to-stop.
  void _tickReceiving(Bubble b, double dt) {
    final landingY = b.landingY > 0 ? b.landingY : screenH * 0.25;
    switch (b.phaseState) {
      case BubblePhase.falling:
        b.vy += _gravity * dt;
        b.y += b.vy * dt;
        if (b.y >= landingY) {
          b.y = landingY;
          final impact = b.vy;
          if (impact > 300 && b.bounces == 0) {
            // One tiny bounce for feel.
            b.vy = -impact * 0.12;
            b.bounces = 1;
            final s = (impact / 3000).clamp(0.0, 0.18);
            if (s > b.squash) b.squash = s;
          } else {
            // Start sliding: kill vertical, give random horizontal velocity
            // proportional to impact so it skids in a random direction.
            b.phaseState = BubblePhase.sliding;
            b.vy = 0;
            final slideDir = _rng.nextBool() ? 1.0 : -1.0;
            b.vx = slideDir * math.min(impact * 0.35, 420);
          }
        }
        break;
      case BubblePhase.sliding:
        b.y = landingY; // hug the ground line
        // Heavy friction - decays velocity as pow(0.04, dt) per second.
        final friction = math.pow(0.04, dt).toDouble();
        b.vx *= friction;
        b.x += b.vx * dt;
        // Clamp to screen edges; stop if hitting a wall.
        final margin = b.baseRx + _poolPad;
        if (b.x < margin) {
          b.x = margin;
          b.vx = 0;
        } else if (b.x > screenW - margin) {
          b.x = screenW - margin;
          b.vx = 0;
        }
        // Slow enough -> settle and pause for reading.
        if (b.vx.abs() < 25) {
          b.vx = 0;
          b.phaseState = BubblePhase.settled;
          b.settleTimer = 1.5;
        }
        break;
      case BubblePhase.settled:
        b.settleTimer -= dt;
        if (b.settleTimer <= 0) {
          b.phaseState = BubblePhase.shrinking;
        }
        break;
      case BubblePhase.shrinking:
        b.scale -= dt * 3.2;
        b.y += dt * 70;
        if (b.scale <= 0.32) {
          _spawnHistory(b.x, b.y, b.text, b.color);
          b.phaseState = BubblePhase.done;
        }
        break;
      case BubblePhase.done:
        break;
    }
  }

  void _tickHistory(Bubble b, double dt) {
    if (b.popping) {
      b.popTimer += dt;
      if (b.popTimer < 0.12) {
        b.scale = 1.0 + (b.popTimer / 0.12) * 0.9;
      } else {
        b.scale = 1.9 + (b.popTimer - 0.12) * 1.6;
        b.alpha = (1.0 - (b.popTimer - 0.12) / 0.22).clamp(0.0, 1.0);
      }
      return;
    }
    if (b.fadeOut) {
      b.alpha -= dt * 2.0;
      return;
    }

    if (lobbyMode) {
      // Lobby: gentle tilt drift + spring pulling toward the screen centre.
      b.vx += (tiltX * _flowG * 0.3) * dt;
      b.vy += (tiltY * _flowG * 0.3) * dt;
      const springK = 5.0;
      const springD = 2.8;
      b.vx += ((screenW / 2 - b.x) * springK - b.vx * springD) * dt;
      b.vy += ((screenH / 2 - b.y) * springK - b.vy * springD) * dt;
    } else {
      // Liquid pool: downward gravity + tilt-driven flow.
      final gx = tiltX * _flowG;
      final gy = _baseG + tiltY * _flowG;
      b.vx += gx * dt;
      b.vy += gy * dt;
    }

    final drag = math.pow(_liquidDrag, dt).toDouble();
    b.vx *= drag;
    b.vy *= drag;

    b.x += b.vx * dt;
    b.y += b.vy * dt;

    // Full-screen walls (velocity reflection here; final zeroing in solver).
    final wallL = _poolLeft + b.baseRx;
    final wallR = _poolRight - b.baseRx;
    final wallT = _poolTop + b.baseRy;
    final wallB = _poolBottom - b.baseRy;
    if (b.x < wallL) {
      b.x = wallL;
      b.vx = -b.vx * _wallBounce;
    } else if (b.x > wallR) {
      b.x = wallR;
      b.vx = -b.vx * _wallBounce;
    }
    if (b.y < wallT) {
      b.y = wallT;
      b.vy = -b.vy * _wallBounce;
    } else if (b.y > wallB) {
      b.y = wallB;
      b.vy = -b.vy * _wallBounce;
    }
  }

  /// Unified constraint solver: pairwise bubble separation + obstacle
  /// avoidance + wall clamping, iterated [_solverIterations] times per tick.
  ///
  /// Using partial (80%) position correction instead of 100% prevents the
  /// overshoot that causes jitter in dense piles. On the final iteration,
  /// approaching velocity is fully killed (restitution = 0) so stacked
  /// bubbles go completely still instead of buzzing.
  void _resolveConstraints() {
    final hist = bubbles
        .where((b) =>
            b.kind == BubbleKind.history && !b.fadeOut && !b.popping)
        .toList(growable: false);

    // Build obstacle list once.
    // NOTE: sending bubbles are intentionally NOT obstacles. They launch
    // from the bottom where history bubbles are densest; pushing dozens
    // of bubbles aside as the send bubble flies through creates visual
    // chaos. Receiving bubbles ARE obstacles - they drop from the top
    // where the pool is sparse, so the parting looks graceful.
    final rects = <_RectObs>[];
    final circles = <_CircleObs>[];
    rects.add(_RectObs(
        sendBubbleX, sendBubbleY, sendBubbleW / 2, sendBubbleH / 2));
    for (final b in bubbles) {
      if (b.kind == BubbleKind.receiving &&
          b.phaseState != BubblePhase.done) {
        circles.add(_CircleObs(b.x, b.y, b.baseRx));
      }
    }

    final n = hist.length;
    for (int iter = 0; iter < _solverIterations; iter++) {
      final isLast = iter == _solverIterations - 1;

      // --- pairwise separation ---
      for (int i = 0; i < n; i++) {
        final a = hist[i];
        for (int j = i + 1; j < n; j++) {
          final c = hist[j];
          double dx = c.x - a.x;
          double dy = c.y - a.y;
          final minDist = a.baseRx + c.baseRx;
          final d2 = dx * dx + dy * dy;
          if (d2 >= minDist * minDist) continue;
          double d = math.sqrt(d2);
          if (d < 0.001) {
            d = 0.001;
            dx = 1;
            dy = 0;
          }
          final overlap = minDist - d;
          final nx = dx / d;
          final ny = dy / d;
          // Partial correction to avoid overshoot oscillation.
          final corr = overlap * 0.5 * _posCorrection;
          a.x -= nx * corr;
          a.y -= ny * corr;
          c.x += nx * corr;
          c.y += ny * corr;
          // On the last pass, fully kill approaching velocity.
          if (isLast) {
            final rvx = c.vx - a.vx;
            final rvy = c.vy - a.vy;
            final van = rvx * nx + rvy * ny;
            if (van < 0) {
              final imp = -van * 0.5; // rest = 0
              a.vx -= nx * imp;
              a.vy -= ny * imp;
              c.vx += nx * imp;
              c.vy += ny * imp;
            }
          }
        }
      }

      // --- obstacle avoidance ---
      for (final b in hist) {
        for (final r in rects) {
          _pushOutOfRect(b, r);
        }
        for (final c in circles) {
          _pushOutOfCircle(b, c);
        }
      }

      // --- wall clamp ---
      for (final b in hist) {
        final wl = _poolLeft + b.baseRx;
        final wr = _poolRight - b.baseRx;
        final wt = _poolTop + b.baseRy;
        final wb = _poolBottom - b.baseRy;
        if (b.x < wl) {
          b.x = wl;
          if (isLast && b.vx < 0) b.vx = 0;
        } else if (b.x > wr) {
          b.x = wr;
          if (isLast && b.vx > 0) b.vx = 0;
        }
        if (b.y < wt) {
          b.y = wt;
          if (isLast && b.vy < 0) b.vy = 0;
        } else if (b.y > wb) {
          b.y = wb;
          if (isLast && b.vy > 0) b.vy = 0;
        }
      }
    }
  }

  void _pushOutOfRect(Bubble b, _RectObs r) {
    final nx = b.x.clamp(r.x - r.hw, r.x + r.hw);
    final ny = b.y.clamp(r.y - r.hh, r.y + r.hh);
    double dx = b.x - nx;
    double dy = b.y - ny;
    final d2 = dx * dx + dy * dy;
    final radius = b.baseRx;
    if (d2 >= radius * radius) return;
    if (d2 < 0.001) {
      final dL = (b.x - (r.x - r.hw)).abs();
      final dR = (b.x - (r.x + r.hw)).abs();
      final dT = (b.y - (r.y - r.hh)).abs();
      final dB = (b.y - (r.y + r.hh)).abs();
      final m = [dL, dR, dT, dB];
      final mi = m.indexOf(m.reduce(math.min));
      if (mi == 0) {
        b.x = r.x - r.hw - radius;
        if (b.vx > 0) b.vx = -b.vx * _wallBounce;
      } else if (mi == 1) {
        b.x = r.x + r.hw + radius;
        if (b.vx < 0) b.vx = -b.vx * _wallBounce;
      } else if (mi == 2) {
        b.y = r.y - r.hh - radius;
        if (b.vy > 0) b.vy = -b.vy * _wallBounce;
      } else {
        b.y = r.y + r.hh + radius;
        if (b.vy < 0) b.vy = -b.vy * _wallBounce;
      }
    } else {
      final d = math.sqrt(d2);
      final overlap = radius - d;
      dx /= d;
      dy /= d;
      b.x += dx * overlap;
      b.y += dy * overlap;
      final van = b.vx * dx + b.vy * dy;
      if (van < 0) {
        b.vx -= (1 + _wallBounce) * van * dx;
        b.vy -= (1 + _wallBounce) * van * dy;
      }
    }
  }

  void _pushOutOfCircle(Bubble b, _CircleObs c) {
    double dx = b.x - c.x;
    double dy = b.y - c.y;
    final minDist = b.baseRx + c.r;
    final d2 = dx * dx + dy * dy;
    if (d2 >= minDist * minDist) return;
    double d = math.sqrt(d2);
    if (d < 0.001) {
      d = 0.001;
      dx = 1;
      dy = 0;
    }
    final overlap = minDist - d;
    dx /= d;
    dy /= d;
    b.x += dx * overlap;
    b.y += dy * overlap;
    final van = b.vx * dx + b.vy * dy;
    if (van < 0) {
      b.vx -= (1 + _wallBounce) * van * dx;
      b.vy -= (1 + _wallBounce) * van * dy;
    }
  }

  Bubble? hitTestHistory(Offset pos) {
    Bubble? hit;
    for (final b in bubbles) {
      if (b.kind != BubbleKind.history || b.popping || b.alpha < 0.3) continue;
      final dx = pos.dx - b.x;
      final dy = pos.dy - b.y;
      final r = b.drawRx;
      if (dx * dx + dy * dy <= r * r) hit = b;
    }
    return hit;
  }

  /// Spawn a lobby bubble near the screen centre. In lobby mode bubbles
  /// float around the centre via a spring force, so spawning them close
  /// avoids a long fall from the top.
  Bubble spawnLobbyBubble(String text, Color color) {
    final r = _historyRadiusForText(text);
    final x = screenW / 2 + (_rng.nextDouble() - 0.5) * 60;
    final y = screenH / 2 + (_rng.nextDouble() - 0.5) * 60;
    final b = Bubble(
      id: _nextId++,
      kind: BubbleKind.history,
      text: text,
      color: color,
      x: x,
      y: y,
      vx: (_rng.nextDouble() - 0.5) * 80,
      vy: (_rng.nextDouble() - 0.5) * 80,
      rx: r,
      ry: r,
    );
    bubbles.add(b);
    return b;
  }

  /// Mark a bubble for removal (pop animation) by its id.
  void removeBubbleById(int id) {
    for (final b in bubbles) {
      if (b.id == id && !b.popping) {
        b.popping = true;
        break;
      }
    }
  }

  void _updateSquash(Bubble b, double dt) {
    const k = 140.0, d = 16.0;
    final a = -k * b.squash - d * b.squashVel;
    b.squashVel += a * dt;
    b.squash += b.squashVel * dt;
  }
}

class _RectObs {
  final double x, y, hw, hh;
  _RectObs(this.x, this.y, this.hw, this.hh);
}

class _CircleObs {
  final double x, y, r;
  _CircleObs(this.x, this.y, this.r);
}
