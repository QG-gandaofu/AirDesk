// Run with flutter test test/icon_tool.dart to regenerate native launcher assets.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:airdesk/graphics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('draw the AirDesk icon in native sizes', () async {
    final pngs = <int, Uint8List>{};
    for (final dim in [16, 32, 48, 64, 128, 256, 512, 1024]) {
      final rec = PictureRecorder();
      final c = Canvas(rec)..scale(dim / 128);
      c.drawPath(
        blossom(const Offset(64, 64), 62, 11, depth: .055),
        Paint()..color = const Color(0xff523aab),
      );
      final pen = Paint()
        ..color = const Color(0xfff2ffb7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..strokeCap = StrokeCap.round;
      c.drawPath(
        Path()
          ..moveTo(33, 49)
          ..lineTo(70, 49)
          ..cubicTo(86, 49, 79, 27, 67, 35),
        pen,
      );
      pen.color = const Color(0xffffffff);
      c.drawPath(
        Path()
          ..moveTo(26, 65)
          ..lineTo(91, 65)
          ..cubicTo(108, 65, 103, 43, 92, 50),
        pen,
      );
      c.drawPath(
        Path()
          ..moveTo(41, 81)
          ..lineTo(69, 81)
          ..cubicTo(86, 81, 81, 103, 67, 96),
        pen,
      );
      final image = await rec.endRecording().toImage(dim, dim);
      pngs[dim] = (await image.toByteData(
        format: ImageByteFormat.png,
      ))!.buffer.asUint8List();
      image.dispose();
      if (dim != 48) {
        File(
          'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_$dim.png',
        ).writeAsBytesSync(pngs[dim]!);
      }
    }
    final dims = pngs.keys.where((n) => n <= 256).toList();
    int offset = 6 + 16 * dims.length;
    final header = ByteData(offset)
      ..setUint16(2, 1, Endian.little)
      ..setUint16(4, dims.length, Endian.little);
    for (int i = 0; i < dims.length; i++) {
      final n = dims[i], p = 6 + 16 * i;
      header
        ..setUint8(p, n % 256)
        ..setUint8(p + 1, n % 256)
        ..setUint16(p + 4, 1, Endian.little)
        ..setUint16(p + 6, 32, Endian.little)
        ..setUint32(p + 8, pngs[n]!.length, Endian.little)
        ..setUint32(p + 12, offset, Endian.little);
      offset += pngs[n]!.length;
    }
    File('windows/runner/resources/app_icon.ico').writeAsBytesSync([
      ...header.buffer.asUint8List(),
      for (final n in dims) ...pngs[n]!,
    ]);
  });
}
