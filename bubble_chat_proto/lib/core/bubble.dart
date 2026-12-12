import 'dart:math' as math;
import 'dart:ui';

/// Kind of bubble, drives which physics branch updates it.
enum BubbleKind { sending, receiving, history }

/// Lifecycle phase for transient (sending/receiving) bubbles.
enum BubblePhase { falling, sliding, settled, shrinking, done }

/// A single bubble with its own physics state.
///
/// Fields are mutable because [World.tick] integrates them every frame.
class Bubble {
  Bubble({
    required this.id,
    required this.kind,
    required this.text,
    required this.color,
    required double x,
    required double y,
    this.vx = 0,
    this.vy = 0,
    double rx = 44,
    double ry = 30,
    this.scale = 1,
    this.landingY = 0,
  })  : x = x,
        y = y,
        baseRx = rx,
        baseRy = ry,
        alpha = 1,
        squash = 0,
        squashVel = 0,
        phase = _rng.nextDouble() * math.pi * 2,
        phaseSpeed = 0.6 + _rng.nextDouble() * 0.9,
        bounces = 0,
        phaseState = BubblePhase.falling,
        settleTimer = 0,
        fadeOut = false,
        popping = false,
        popTimer = 0,
        restX = x,
        restY = y;

  static final _rng = math.Random();

  final int id;
  BubbleKind kind; // mutable: a settled receiving bubble converts to history
  final String text;
  final Color color;

  double x, y, vx, vy;
  final double baseRx, baseRy;
  double scale;
  double alpha;
  double squash; // >0 = wider + shorter on impact, springs back to 0
  double squashVel;
  double phase; // bobbing phase for history bubbles
  final double phaseSpeed;
  int bounces;
  BubblePhase phaseState;
  double settleTimer;
  bool fadeOut; // history bubble being evicted (legacy, superseded by popping)
  bool popping; // history bubble bursting when evicted over capacity
  double popTimer; // elapsed time in the pop (burst) animation
  double restX, restY; // rest position for history drift
  double landingY; // target Y where a receiving bubble stops (upper half)

  /// Painted half-width after squash + scale.
  double get drawRx => baseRx * (1 + squash) * scale;

  /// Painted half-height after squash + scale.
  double get drawRy => baseRy * (1 - squash) * scale;
}
