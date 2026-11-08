import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:supasoka/widgets/supasoka_mark_data.dart';

/// The Supasoka launcher mark (orange S + play) with a real 3D football that
/// spins in place inside the S — used as the cold-start loading indicator.
///
/// [spin] is a repeating 0..1 animation: one full turn of the ball per cycle.
class SupasokaSpinningLogo extends StatelessWidget {
  const SupasokaSpinningLogo({
    super.key,
    required this.spin,
    this.size = 240,
  });

  final Animation<double> spin;
  final double size;

  // Crop of the 192x192 launcher-icon space that contains the S + ball.
  static const Rect _view = Rect.fromLTRB(40, 34, 157, 152);

  @override
  Widget build(BuildContext context) {
    final aspect = _view.width / _view.height;
    return Semantics(
      label: 'Supasoka',
      child: RepaintBoundary(
        child: SizedBox(
          width: size * aspect,
          height: size,
          child: CustomPaint(painter: _LogoPainter(spin)),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Football geometry (truncated icosahedron), computed once.
// ---------------------------------------------------------------------------

class _V3 {
  const _V3(this.x, this.y, this.z);
  final double x, y, z;

  _V3 operator +(_V3 o) => _V3(x + o.x, y + o.y, z + o.z);
  _V3 operator -(_V3 o) => _V3(x - o.x, y - o.y, z - o.z);
  _V3 operator *(double k) => _V3(x * k, y * k, z * k);
  double dot(_V3 o) => x * o.x + y * o.y + z * o.z;
  _V3 cross(_V3 o) => _V3(
        y * o.z - z * o.y,
        z * o.x - x * o.z,
        x * o.y - y * o.x,
      );
  double get length => math.sqrt(x * x + y * y + z * z);
  _V3 get unit {
    final l = length;
    return _V3(x / l, y / l, z / l);
  }
}

class _BallModel {
  _BallModel._(this.patches, this.seams);

  /// 12 pentagon patches; each is a closed loop of unit-sphere points.
  final List<List<_V3>> patches;

  /// 30 hexagon/hexagon seams; each is a polyline of unit-sphere points.
  final List<List<_V3>> seams;

  static final _BallModel instance = _build();

  static _V3 _slerpish(_V3 a, _V3 b, double t) => (a * (1 - t) + b * t).unit;

  static _BallModel _build() {
    final phi = (1 + math.sqrt(5)) / 2;
    final raw = <_V3>[
      for (final s1 in [-1.0, 1.0])
        for (final s2 in [-1.0, 1.0]) ...[
          _V3(0, s1, s2 * phi),
          _V3(s1, s2 * phi, 0),
          _V3(s2 * phi, 0, s1),
        ],
    ];
    final ico = raw.map((v) => v.unit).toList();

    // Icosahedron edges: closest pairs.
    final edges = <List<int>>[];
    var minD = double.infinity;
    for (var i = 0; i < ico.length; i++) {
      for (var j = i + 1; j < ico.length; j++) {
        minD = math.min(minD, (ico[i] - ico[j]).length);
      }
    }
    for (var i = 0; i < ico.length; i++) {
      for (var j = i + 1; j < ico.length; j++) {
        if ((ico[i] - ico[j]).length < minD * 1.05) edges.add([i, j]);
      }
    }

    const edgeSteps = 5;
    const seamSteps = 8;

    // Pentagon patch per icosahedron vertex.
    final patches = <List<_V3>>[];
    for (var vi = 0; vi < ico.length; vi++) {
      final v = ico[vi];
      final nbrs = <_V3>[];
      for (final e in edges) {
        if (e[0] == vi) nbrs.add(ico[e[1]]);
        if (e[1] == vi) nbrs.add(ico[e[0]]);
      }
      final corners = nbrs.map((n) => ((v * 2 + n) * (1 / 3)).unit).toList();

      // Order corners around v.
      final ref = (corners.first - v * corners.first.dot(v)).unit;
      final side = v.cross(ref);
      corners.sort((a, b) {
        final aa = math.atan2(a.dot(side), a.dot(ref));
        final bb = math.atan2(b.dot(side), b.dot(ref));
        return aa.compareTo(bb);
      });

      final loop = <_V3>[];
      for (var i = 0; i < corners.length; i++) {
        final a = corners[i];
        final b = corners[(i + 1) % corners.length];
        for (var s = 0; s < edgeSteps; s++) {
          loop.add(_slerpish(a, b, s / edgeSteps));
        }
      }
      patches.add(loop);
    }

    // Seams between hexagons: the middle third of every icosahedron edge.
    final seams = <List<_V3>>[];
    for (final e in edges) {
      final a = ico[e[0]];
      final b = ico[e[1]];
      final p = ((a * 2 + b) * (1 / 3)).unit;
      final q = ((a + b * 2) * (1 / 3)).unit;
      seams.add([
        for (var s = 0; s <= seamSteps; s++) _slerpish(p, q, s / seamSteps),
      ]);
    }
    return _BallModel._(patches, seams);
  }
}

// ---------------------------------------------------------------------------
// Painter
// ---------------------------------------------------------------------------

class _LogoPainter extends CustomPainter {
  _LogoPainter(this.spin) : super(repaint: spin);

  final Animation<double> spin;

  // Ball placement inside the launcher-icon space.
  static const _ballCenter = Offset(92.4, 80.6);
  static const _ballRadius = 25.2;

  static const _white = Color(0xFFF6F5F2);
  static const _black = Color(0xFF16181D);
  static const _seam = Color(0xFF8E939C);
  static const _backdrop = Color(0xFF05080F);

  static final Path _sPath = _buildSPath();

  static Path _buildSPath() {
    final path = Path()..fillType = PathFillType.evenOdd;
    for (final c in kSupasokaSContours) {
      path.moveTo(c[0], c[1]);
      for (var i = 2; i + 1 < c.length; i += 2) {
        path.lineTo(c[i], c[i + 1]);
      }
      path.close();
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    const view = SupasokaSpinningLogo._view;
    final scale = math.min(size.width / view.width, size.height / view.height);
    canvas.save();
    canvas.translate(
      (size.width - view.width * scale) / 2 - view.left * scale,
      (size.height - view.height * scale) / 2 - view.top * scale,
    );
    canvas.scale(scale);

    _paintGlow(canvas);
    _paintS(canvas);
    _paintBall(canvas, spin.value);

    canvas.restore();
  }

  void _paintGlow(Canvas canvas) {
    final bounds = _sPath.getBounds();
    final c = bounds.center;
    canvas.drawCircle(
      c,
      bounds.longestSide * 0.78,
      Paint()
        ..shader = ui.Gradient.radial(
          c,
          bounds.longestSide * 0.78,
          [
            const Color(0xFFFF7A00).withValues(alpha: 0.16),
            const Color(0xFFFF7A00).withValues(alpha: 0.0),
          ],
        ),
    );
  }

  void _paintS(Canvas canvas) {
    final b = _sPath.getBounds();
    final fill = Paint()
      ..isAntiAlias = true
      ..shader = ui.Gradient.linear(
        Offset(b.left + b.width * 0.35, b.top),
        Offset(b.left + b.width * 0.65, b.bottom),
        const [Color(0xFFFF8A00), Color(0xFFF37300), Color(0xFFDC5200)],
        const [0.0, 0.5, 1.0],
      );
    canvas.drawPath(_sPath, fill);

    // Soft top-edge sheen so the mark feels lit, without altering its shape.
    canvas.save();
    canvas.clipPath(_sPath);
    canvas.drawRect(
      b,
      Paint()
        ..shader = ui.Gradient.linear(
          b.topLeft,
          Offset(b.left, b.top + b.height * 0.45),
          [
            Colors.white.withValues(alpha: 0.16),
            Colors.white.withValues(alpha: 0.0),
          ],
        ),
    );
    canvas.restore();
  }

  void _paintBall(Canvas canvas, double t) {
    final model = _BallModel.instance;
    const r = _ballRadius;
    final c = _ballCenter;

    // Dark gap that separates the ball from the S (as in the icon) + shadow.
    canvas.drawCircle(
      c.translate(1.2, 1.8),
      r + 1.8,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.55)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.6),
    );
    canvas.drawCircle(
      c,
      r + 1.5,
      Paint()..color = _backdrop.withValues(alpha: 0.92),
    );

    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: c, radius: r)));

    // Base sphere.
    canvas.drawCircle(c, r, Paint()..color = _white);

    // Spin: about a tilted axis so the pattern tumbles naturally.
    final yaw = t * math.pi * 2;
    final cy = math.cos(yaw), sy = math.sin(yaw);
    const tilt = 0.42;
    final ct = math.cos(tilt), st = math.sin(tilt);
    const roll = -0.28;
    final cr = math.cos(roll), sr = math.sin(roll);

    _V3 rot(_V3 p) {
      // yaw (around Y)
      var x = p.x * cy + p.z * sy;
      var z = -p.x * sy + p.z * cy;
      var y = p.y;
      // tilt (around X)
      final y2 = y * ct - z * st;
      final z2 = y * st + z * ct;
      y = y2;
      z = z2;
      // roll (around Z)
      final x3 = x * cr - y * sr;
      final y3 = x * sr + y * cr;
      return _V3(x3, y3, z);
    }

    Offset proj(_V3 p) => Offset(c.dx + p.x * r, c.dy + p.y * r);

    // Pentagon patches.
    final patchPaint = Paint()
      ..isAntiAlias = true
      ..color = _black;
    for (final patch in model.patches) {
      final pts = patch.map(rot).toList();
      var mean = const _V3(0, 0, 0);
      for (final p in pts) {
        mean = mean + p;
      }
      mean = mean * (1 / pts.length);
      if (mean.z < -0.38) continue; // fully behind the horizon

      final path = Path();
      for (var i = 0; i < pts.length; i++) {
        var p = pts[i];
        if (p.z < 0) {
          // Snap back-side points to the rim so the patch is clipped by it.
          final l = math.sqrt(p.x * p.x + p.y * p.y);
          p = _V3(p.x / l, p.y / l, 0);
        }
        final o = proj(p);
        if (i == 0) {
          path.moveTo(o.dx, o.dy);
        } else {
          path.lineTo(o.dx, o.dy);
        }
      }
      path.close();
      canvas.drawPath(path, patchPaint);
    }

    // Hexagon seams.
    final seamPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 0.7;
    for (final seam in model.seams) {
      final pts = seam.map(rot).toList();
      for (var i = 0; i + 1 < pts.length; i++) {
        final a = pts[i], b = pts[i + 1];
        final z = math.min(a.z, b.z);
        if (z <= 0.02) continue;
        seamPaint.color = _seam.withValues(alpha: (z * 1.6).clamp(0.0, 0.9));
        canvas.drawLine(proj(a), proj(b), seamPaint);
      }
    }

    // Lighting: warm key light from upper-left, rim falloff, specular.
    final lightCenter = c + const Offset(-r * 0.38, -r * 0.42);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = ui.Gradient.radial(
          lightCenter,
          r * 1.65,
          [
            Colors.white.withValues(alpha: 0.28),
            Colors.white.withValues(alpha: 0.0),
            Colors.black.withValues(alpha: 0.0),
            Colors.black.withValues(alpha: 0.55),
          ],
          const [0.0, 0.3, 0.5, 1.0],
        ),
    );

    // Tight specular glint.
    canvas.drawCircle(
      c + const Offset(-r * 0.40, -r * 0.46),
      r * 0.22,
      Paint()
        ..shader = ui.Gradient.radial(
          c + const Offset(-r * 0.40, -r * 0.46),
          r * 0.22,
          [
            Colors.white.withValues(alpha: 0.55),
            Colors.white.withValues(alpha: 0.0),
          ],
        ),
    );

    // Orange bounce light from the S on the lower-right.
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = ui.Gradient.radial(
          c + const Offset(r * 0.95, r * 0.95),
          r * 0.9,
          [
            const Color(0xFFFF7A00).withValues(alpha: 0.22),
            const Color(0xFFFF7A00).withValues(alpha: 0.0),
          ],
        ),
    );

    canvas.restore();

    // Crisp outline.
    canvas.drawCircle(
      c,
      r - 0.25,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6
        ..color = Colors.black.withValues(alpha: 0.35),
    );
  }

  @override
  bool shouldRepaint(covariant _LogoPainter old) => old.spin != spin;
}
