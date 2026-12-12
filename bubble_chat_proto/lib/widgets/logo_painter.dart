import 'package:flutter/material.dart';

/// Paints the Bubble Chat logo: two overlapping glossy circles —
/// one blue (you), one purple (peer) — symbolising a one-to-one
/// conversation. Vector-drawn so it scales crisply at any size.
class LogoPainter extends CustomPainter {
  final Color leftColor;
  final Color rightColor;

  const LogoPainter({
    this.leftColor = const Color(0xFF4C8BF5),
    this.rightColor = const Color(0xFF9C6CF5),
  });

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final r = s * 0.3;

    // Left bubble (slightly higher-left)
    _drawGlossyBubble(canvas, Offset(s * 0.37, s * 0.42), r, leftColor);
    // Right bubble (slightly lower-right, overlapping)
    _drawGlossyBubble(canvas, Offset(s * 0.63, s * 0.58), r, rightColor);
  }

  void _drawGlossyBubble(Canvas canvas, Offset center, double radius, Color base) {
    final rect = Rect.fromCircle(center: center, radius: radius);

    // Radial gradient simulating a top-left light source.
    final gradient = RadialGradient(
      center: const Alignment(-0.4, -0.4),
      radius: 1.2,
      colors: [
        Color.lerp(base, Colors.white, 0.35)!,
        base,
        Color.lerp(base, Colors.black, 0.2)!,
      ],
      stops: const [0.0, 0.5, 1.0],
    );
    canvas.drawCircle(center, radius, Paint()..shader = gradient.createShader(rect));

    // Soft specular highlight.
    canvas.drawCircle(
      Offset(center.dx - radius * 0.35, center.dy - radius * 0.35),
      radius * 0.2,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
  }

  @override
  bool shouldRepaint(covariant LogoPainter old) =>
      leftColor != old.leftColor || rightColor != old.rightColor;
}
