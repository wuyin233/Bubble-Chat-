import 'dart:math' as math;
import 'package:flutter/material.dart';

/// A small floating bubble that drifts around a base position via sine/cosine.
class FloatBubble {
  final double x, y, radius;
  final double speedX, speedY; // cycles per second
  final double ampX, ampY; // drift amplitude
  final double phaseX, phaseY;
  final Color color;

  const FloatBubble({
    required this.x,
    required this.y,
    required this.radius,
    required this.speedX,
    required this.speedY,
    required this.ampX,
    required this.ampY,
    required this.phaseX,
    required this.phaseY,
    required this.color,
  });
}

/// Paints the home screen background: a large glossy central bubble
/// surrounded by small translucent floating bubbles.
class HomeBubblePainter extends CustomPainter {
  final double t; // animation value 0..1 (from a repeating controller)
  final List<FloatBubble> bubbles;
  final Color centerColor;

  const HomeBubblePainter({
    required this.t,
    required this.bubbles,
    this.centerColor = const Color(0xFF6C5CE7),
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height * 0.38;
    final cr = size.width * 0.13;

    // Floating small bubbles (behind the central one).
    for (final b in bubbles) {
      final dx = math.sin(t * 2 * math.pi * b.speedX + b.phaseX) * b.ampX;
      final dy = math.cos(t * 2 * math.pi * b.speedY + b.phaseY) * b.ampY;
      _drawSmallBubble(canvas, Offset(b.x + dx, b.y + dy), b.radius, b.color);
    }

    // Central large glossy bubble.
    _drawGlossyBubble(canvas, Offset(cx, cy), cr, centerColor);
  }

  void _drawSmallBubble(Canvas canvas, Offset center, double radius, Color color) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    final gradient = RadialGradient(
      center: const Alignment(-0.3, -0.3),
      colors: [
        color.withValues(alpha: 0.22),
        color.withValues(alpha: 0.06),
      ],
    );
    canvas.drawCircle(center, radius, Paint()..shader = gradient.createShader(rect));
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = color.withValues(alpha: 0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  void _drawGlossyBubble(Canvas canvas, Offset center, double radius, Color base) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    final gradient = RadialGradient(
      center: const Alignment(-0.4, -0.4),
      radius: 1.2,
      colors: [
        Color.lerp(base, Colors.white, 0.4)!,
        base,
        Color.lerp(base, Colors.black, 0.25)!,
      ],
      stops: const [0.0, 0.5, 1.0],
    );
    canvas.drawCircle(center, radius, Paint()..shader = gradient.createShader(rect));

    // Specular highlight.
    canvas.drawCircle(
      Offset(center.dx - radius * 0.35, center.dy - radius * 0.35),
      radius * 0.22,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.5)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );

    // Soft outer glow.
    canvas.drawCircle(
      center,
      radius * 1.15,
      Paint()
        ..color = base.withValues(alpha: 0.12)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );
  }

  @override
  bool shouldRepaint(covariant HomeBubblePainter old) => t != old.t;
}
