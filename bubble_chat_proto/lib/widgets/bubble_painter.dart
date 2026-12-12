import 'package:flutter/material.dart';
import '../core/bubble.dart';
import '../core/colors.dart';
import '../core/world.dart';

/// Paints every bubble in [world] onto the canvas each frame.
///
/// All bubbles use radial gradients + specular highlights for a glossy,
/// translucent "liquid" feel — 2D only, no 3D effects.
///
/// Set [historyOnly] to paint only the history background layer (used when
/// a frosted-glass BackdropFilter sits between the history and foreground
/// layers). Set it to false to paint only sending/receiving bubbles.
class BubblePainter extends CustomPainter {
  BubblePainter(this.world, {this.historyOnly = true});
  final World world;
  final bool historyOnly;

  @override
  void paint(Canvas canvas, Size size) {
    for (final b in world.bubbles) {
      final a = b.alpha.clamp(0.0, 1.0);
      if (a <= 0.01) continue;

      if (b.kind == BubbleKind.history) {
        if (historyOnly) _paintHistory(canvas, b, a);
        continue;
      }

      if (!historyOnly) _paintPill(canvas, b, a);
    }
  }

  // ── History bubbles: glossy translucent circles ──────────────────────

  void _paintHistory(Canvas canvas, Bubble b, double a) {
    final cx = Offset(b.x, b.y);
    final r = b.drawRx;
    final rect = Rect.fromCircle(center: cx, radius: r);

    // Pop animation: bright flash ring sweeps outward at the burst peak.
    if (b.popping && b.popTimer < 0.12) {
      final flash = Paint()
        ..color = withAlpha(Colors.white, a * (1 - b.popTimer / 0.12) * 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8;
      canvas.drawCircle(cx, r * 1.15, flash);
    }

    // Soft outer glow — gives depth against the dark background.
    canvas.drawCircle(
      cx,
      r * 1.08,
      Paint()
        ..color = withAlpha(b.color, a * 0.08)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );

    // Radial gradient body: brighter at top-left (light source), darker
    // at the bottom-right edge. Translucent so overlapping bubbles blend.
    final body = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.35),
        radius: 1.1,
        colors: [
          withAlpha(b.color, a * 0.7),
          withAlpha(b.color, a * 0.42),
          withAlpha(b.color, a * 0.18),
        ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(rect);
    canvas.drawCircle(cx, r, body);

    // Brighter rim — reads as a bubble edge against the dark bg.
    canvas.drawCircle(
      cx,
      r,
      Paint()
        ..color = withAlpha(b.color, a * 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    // Specular highlight: a soft white blob top-left.
    final hlR = r * 0.28;
    final hlCx = b.x - r * 0.32;
    final hlCy = b.y - r * 0.32;
    final hlRect = Rect.fromCircle(center: Offset(hlCx, hlCy), radius: hlR);
    canvas.drawCircle(
      Offset(hlCx, hlCy),
      hlR,
      Paint()
        ..shader = RadialGradient(
          colors: [
            withAlpha(Colors.white, a * 0.4),
            withAlpha(Colors.white, 0),
          ],
        ).createShader(hlRect),
    );

    // Message text — faint watermark style.
    if (!b.popping && r > 14 && b.text.isNotEmpty && a > 0.4) {
      final tp = TextPainter(
        text: TextSpan(
          text: b.text,
          style: TextStyle(
            color: withAlpha(Colors.white, a * 0.42),
            fontSize: (r * 0.38).clamp(8.0, 13.0),
            fontWeight: FontWeight.w400,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      );
      tp.layout(maxWidth: r * 2 - 8);
      tp.paint(canvas, Offset(b.x - tp.width / 2, b.y - tp.height / 2));
    }
  }

  // ── Sending / receiving bubbles: glossy pill-shaped bubbles ──────────

  void _paintPill(Canvas canvas, Bubble b, double a) {
    final rx = b.drawRx;
    final ry = b.drawRy;
    final center = Offset(b.x, b.y);
    final outerRect = Rect.fromCenter(
      center: center,
      width: rx * 2,
      height: ry * 2,
    );
    final rrect = RRect.fromRectAndRadius(outerRect, Radius.circular(ry));

    // Soft drop shadow.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        outerRect.translate(0, 3),
        Radius.circular(ry),
      ),
      Paint()
        ..color = withAlpha(Colors.black, a * 0.25)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );

    // Radial gradient body: bright top-left → base → slightly darker edge.
    canvas.drawRRect(
      rrect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.4, -0.6),
          radius: 1.3,
          colors: [
            withAlpha(b.color, a * 1.0),
            withAlpha(b.color, a * 0.9),
            withAlpha(b.color, a * 0.72),
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(outerRect),
    );

    // Glossy highlight strip along the top — simulates light reflecting
    // off the upper curved surface.
    final hlRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(b.x - rx * 0.15, b.y - ry * 0.55),
        width: rx * 1.2,
        height: ry * 0.35,
      ),
      Radius.circular(ry * 0.18),
    );
    canvas.drawRRect(
      hlRect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0, 0),
          colors: [
            withAlpha(Colors.white, a * 0.25),
            withAlpha(Colors.white, 0),
          ],
        ).createShader(hlRect.outerRect),
    );

    // Subtle border for edge definition.
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = withAlpha(Colors.white, a * 0.15)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    // Centered text — up to 2 lines for longer messages.
    if (a > 0.35 && b.text.isNotEmpty) {
      final tp = TextPainter(
        text: TextSpan(
          text: b.text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w500,
            height: 1.25,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '...',
        textAlign: TextAlign.center,
      );
      tp.layout(maxWidth: rx * 2 - 24);
      tp.paint(canvas, Offset(b.x - tp.width / 2, b.y - tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
