import 'dart:ui';

/// Version-safe alpha helper (avoids withOpacity/withValues API drift).
Color withAlpha(Color c, double a) =>
    Color.fromRGBO(c.red, c.green, c.blue, a.clamp(0.0, 1.0));
