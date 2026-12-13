import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'monitor.dart';

const accents = [
  Color(0xff644bc4),
  Color(0xff007968),
  Color(0xff3267b5),
  Color(0xffa64b76),
  Color(0xffac4e25),
  Color(0xff006f91),
];
const tints = [
  Color(0xffe7dfff),
  Color(0xffc0f1dc),
  Color(0xffd6e6ff),
  Color(0xffffdbea),
  Color(0xffffdfc7),
  Color(0xffc8edff),
];
const symbols = [
  Icons.air_rounded,
  Icons.blur_on_rounded,
  Icons.grain_rounded,
  Icons.science_outlined,
  Icons.device_thermostat_rounded,
  Icons.water_drop_outlined,
];

Path blossom(Offset center, double r, int petals, {double depth = .085}) {
  final path = Path();
  for (int j = 0; j <= 240; j++) {
    final a = j * math.pi / 120;
    final p =
        center +
        Offset.fromDirection(a, r * (1 - depth + depth * math.cos(a * petals)));
    if (j == 0) {
      path.moveTo(p.dx, p.dy);
    } else {
      path.lineTo(p.dx, p.dy);
    }
  }
  return path..close();
}

class Petal extends CustomPainter {
  final Color color;
  const Petal(this.color);
  @override
  void paint(Canvas c, Size s) => c.drawPath(
    blossom(s.center(Offset.zero), s.width * .5, 11, depth: .055),
    Paint()..color = color,
  );
  @override
  bool shouldRepaint(Petal old) => color != old.color;
}

// Vector landscape drawn at the card's actual aspect ratio.
class Landscape extends CustomPainter {
  final bool dark, alert, asleep;
  const Landscape(this.dark, this.alert, this.asleep);
  @override
  void paint(Canvas c, Size s) {
    final w = s.width, h = s.height;
    final p = Paint();
    void fill(Path path, Color color) {
      c.drawPath(
        path,
        p
          ..style = PaintingStyle.fill
          ..color = color,
      );
    }

    void hill(double start, double end, double rise, Color color) {
      fill(
        Path()
          ..moveTo(0, h * start)
          ..cubicTo(
            w * .4,
            h * (start + rise),
            w * .66,
            h * (end - rise),
            w,
            h * end,
          )
          ..lineTo(w, h)
          ..lineTo(0, h)
          ..close(),
        color,
      );
    }

    hill(
      .81,
      .65,
      .24,
      dark ? const Color(0xff584792) : const Color(0xffc8b8ff),
    );
    hill(
      .87,
      .72,
      .18,
      dark ? const Color(0xff7867b5) : const Color(0xffaa95f1),
    );
    hill(
      .91,
      .79,
      -.14,
      dark ? const Color(0xff9883df) : const Color(0xff8972d9),
    );
    final radius = math.min(w * .153, h * .277);
    final pos = Offset(w - radius * 1.32, h * .405);
    c.save();
    c.translate(pos.dx, pos.dy);
    c.scale(radius / 68);
    c.rotate(-.14);
    const ink = Color(0xff302543);
    fill(
      blossom(Offset.zero, 68, 12, depth: .06),
      alert
          ? const Color(0xffffb99a)
          : asleep
          ? const Color(0xfff4efff)
          : const Color(0xffe3f798),
    );
    p
      ..color = ink
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke;
    for (final x in [-15.0, 15.0]) {
      if (asleep) {
        c.drawPath(
          Path()
            ..moveTo(x - 5, -4)
            ..relativeQuadraticBezierTo(5, 6, 10, 0),
          p,
        );
      } else {
        c.drawLine(Offset(x, -10), Offset(x, -3), p..strokeWidth = 5);
      }
    }
    c.drawPath(
      Path()
        ..moveTo(-10, 10)
        ..relativeQuadraticBezierTo(10, alert ? -10 : 13, 20, 0),
      p..strokeWidth = 3.7,
    );
    for (final x in [-27.0, 27.0]) {
      c.drawOval(
        Rect.fromCenter(center: Offset(x, 5), width: 13, height: 6),
        Paint()
          ..color = alert ? const Color(0xffff8966) : const Color(0x43b1a12a),
      );
    }
    c.restore();
    for (final (dx, dy, r) in [
      (-1.24, -.59, 8.0),
      (-.92, -1.06, 4.0),
      (.97, .72, 6.0),
    ]) {
      final a = pos.translate(dx * radius, dy * radius);
      c.save();
      c.translate(a.dx, a.dy);
      fill(
        Path()
          ..moveTo(-r, 0)
          ..quadraticBezierTo(0, 0, 0, -r * 1.45)
          ..quadraticBezierTo(0, 0, r, 0)
          ..quadraticBezierTo(0, 0, 0, r * 1.45)
          ..quadraticBezierTo(0, 0, -r, 0),
        Colors.white,
      );
      c.restore();
    }
    final wind = Paint()
      ..color = const Color(0xddffffff)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    c.save();
    c.translate(w * .61, h * .81);
    c.rotate(-.26);
    c.drawPath(
      Path()
        ..moveTo(-40, 0)
        ..lineTo(36, 0)
        ..cubicTo(58, 0, 49, -25, 37, -15),
      wind,
    );
    c.drawPath(
      Path()
        ..moveTo(-14, 9)
        ..lineTo(24, 9)
        ..cubicTo(38, 9, 35, 29, 22, 22),
      wind,
    );
    c.drawLine(const Offset(-19, -9), const Offset(24, -9), wind);
    c.restore();
  }

  @override
  bool shouldRepaint(Landscape old) =>
      old.dark != dark || old.alert != alert || old.asleep != asleep;
}

class Series {
  final List<Dot> dots;
  final int start, end;
  final int? limit;
  double low = double.infinity, high = double.negativeInfinity, total = 0;
  int count = 0;
  Series(this.dots, this.start, this.end, this.limit) {
    for (final d in dots) {
      final v = d.value?.toDouble();
      if (v != null) {
        low = math.min(low, v);
        high = math.max(high, v);
        total += v;
        count++;
      }
    }
  }
  Dot? nearest(int t) {
    if (dots.isEmpty) return null;
    int l = 0, r = dots.length - 1;
    while (l < r) {
      final mid = (l + r) ~/ 2;
      if (dots[mid].t < t) {
        l = mid + 1;
      } else {
        r = mid;
      }
    }
    if (l > 0 && t - dots[l - 1].t < dots[l].t - t) l--;
    final d = dots[l];
    return (d.t - t).abs() <= 8 && d.value != null ? d : null;
  }
}

class Plot extends CustomPainter {
  final Series data;
  final int index;
  final Color color;
  final ColorScheme scheme;
  final double? pointer;
  Plot(this.data, this.index, this.color, this.scheme, this.pointer);
  @override
  void paint(Canvas c, Size s) {
    if (data.count == 0 || s.width < 130 || s.height < 60) return;
    const left = 52.0, top = 13.0;
    final right = s.width - 22, bottom = s.height - 28;
    final threshold = data.limit;
    final rawTop = math.max(data.high, threshold?.toDouble() ?? data.high);
    final rawBottom = math.min(data.low, threshold?.toDouble() ?? data.low);
    final range = math.max(index < 4 ? 4.0 : 1.0, rawTop - rawBottom);
    final step = (range * 1.24 / 4);
    final scale = math.pow(10, (math.log(step) / math.ln10).floor()).toDouble();
    final interval = (step / scale * 2).ceil() / 2 * scale;
    final minY = math.max(
      data.low >= 0 ? 0.0 : -100.0,
      (rawTop + rawBottom) / 2 - interval * 2,
    );
    double y(num v) => bottom - (v - minY) * (bottom - top) / (interval * 4);
    double x(int t) =>
        left + (right - left) * (t - data.start) / (data.end - data.start);
    final muted = scheme.onSurfaceVariant;
    final paint = Paint()
      ..strokeWidth = 1
      ..color = muted.withValues(alpha: .13);
    TextPainter text(String msg, Color color, {bool bold = false}) =>
        TextPainter(
          text: TextSpan(
            text: msg,
            style: TextStyle(
              fontFamily: 'Roboto',
              fontFamilyFallback: const [
                'Segoe UI',
                'Helvetica Neue',
                'Microsoft YaHei UI',
              ],
              fontSize: bold ? 13 : 11.5,
              color: color,
              fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
    for (int i = 0; i < 5; i++) {
      final value = minY + i * interval;
      final yy = y(value);
      c.drawLine(Offset(left, yy), Offset(right, yy), paint);
      final t = text(
        value.toStringAsFixed(interval >= 1 && index < 4 ? 0 : 1),
        muted,
      );
      t.paint(c, Offset(left - 12 - t.width, yy - t.height / 2));
      final sec = data.start + ((data.end - data.start) * i / 4).round();
      final t2 = text(clock(sec), muted);
      t2.paint(c, Offset(x(sec) - t2.width / 2, bottom + 10));
    }
    if (threshold != null) {
      paint
        ..color = scheme.error.withValues(alpha: .62)
        ..strokeWidth = 1.4;
      for (double i = left; i < right; i += 10) {
        c.drawLine(Offset(i, y(threshold)), Offset(i + 5, y(threshold)), paint);
      }
    }
    final line = Path(), fill = Path();
    Offset? prev, last;
    int? lastTime;
    void close() {
      if (prev != null) {
        fill.lineTo(prev!.dx, bottom);
        fill.close();
      }
      prev = null;
    }

    for (final d in data.dots) {
      if (d.value == null) {
        close();
        continue;
      }
      final point = Offset(x(d.t), y(d.value!));
      if (prev == null || d.t - lastTime! > 16) {
        close();
        line.moveTo(point.dx, point.dy);
        fill.moveTo(point.dx, bottom);
        c.drawCircle(point, 2.1, Paint()..color = color);
      } else {
        line.lineTo(point.dx, point.dy);
      }
      fill.lineTo(point.dx, point.dy);
      lastTime = d.t;
      prev = last = point;
    }
    close();
    c.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: .27), color.withValues(alpha: .01)],
        ).createShader(Offset.zero & s),
    );
    c.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2.6
        ..color = color,
    );
    if (last != null) {
      c.drawCircle(last, 8, Paint()..color = color.withValues(alpha: .16));
      c.drawCircle(last, 4, Paint()..color = color);
    }
    if (pointer == null) return;
    final t =
        data.start +
        ((pointer! - left) / (right - left) * (data.end - data.start)).round();
    final match = data.nearest(t);
    if (match == null) return;
    final a = Offset(x(match.t), y(match.value!));
    c.drawLine(
      Offset(a.dx, top),
      Offset(a.dx, bottom),
      Paint()..color = color.withValues(alpha: .5),
    );
    c.drawCircle(a, 5, Paint()..color = color);
    final tooltip = text(
      '${clock(match.t, seconds: true)}   ${number(match.value, index)} ${units[index]}',
      scheme.onInverseSurface,
      bold: true,
    );
    final width = tooltip.width + 24;
    final box = Rect.fromLTWH(
      (a.dx - width / 2).clamp(0.0, math.max(0.0, s.width - width)),
      a.dy > 55 ? a.dy - 49 : a.dy + 10,
      width,
      34,
    );
    c.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(13)),
      Paint()..color = scheme.inverseSurface,
    );
    tooltip.paint(
      c,
      box.center - Offset(tooltip.width / 2, tooltip.height / 2),
    );
  }

  @override
  bool shouldRepaint(Plot old) =>
      old.data != data ||
      old.pointer != pointer ||
      old.scheme != scheme ||
      old.color != color;
}
