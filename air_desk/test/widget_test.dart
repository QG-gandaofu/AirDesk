import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:airdesk/main.dart';
import 'package:airdesk/monitor.dart';
import 'package:airdesk/graphics.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

const frame = 'AIR1,DEAD42EF,900,2005,247,517,1350,14,18,72';
Sample sample(int t) => Sample.decode(ascii.encode(frame), t)!;
Archive memory() => Archive(sqlite3.openInMemory());

void main() {
  Archive.useNative();
  test(
    'AIR1 readout, invalid packets, legitimate zero and missing readings',
    () {
      expect(sample(7).values, [1350, 14, 18, 72, 24.7, 51.7]);
      expect(
        Sample.decode(
          ascii.encode('AIR1,00001234,12,-,-15,470,-,-,-,0'),
          3,
        )!.values,
        [null, null, null, 0, -1.5, 47.0],
      );
      for (final packet in [
        '',
        '$frame,',
        frame.replaceFirst('517', '1001'),
        frame.replaceFirst('2005', '2004'),
        frame.replaceFirst('1350', 'abc'),
      ]) {
        expect(Sample.decode(ascii.encode(packet), 4), isNull);
      }
    },
  );
  test('History, threshold debounce and disconnection', () {
    final m = Monitor(memory())..prefs.sound = false;
    addTearDown(m.dispose);
    m.accept(sample(100), '127.0.0.1');
    m.accept(sample(101), '127.0.0.1');
    expect(m.alarm.active, isEmpty);
    m.accept(sample(105), '127.0.0.1');
    expect(m.alarm.active, {0});
    m.expire(121);
    expect(m.online, isFalse);
    expect(m.alarm.active, isEmpty);
    expect(m.archive.series('DEAD42EF', 0, 0, 200).length, 2);
    expect(m.archive.series('DEAD42EF', 4, 0, 200).first.value, 24.7);
  });
  test('SQLite persistence, settings and CSV pagination', () async {
    final temp = Directory.systemTemp.createTempSync();
    addTearDown(() => temp.deleteSync(recursive: true));
    Archive openDb() => Archive(
      sqlite3.open('${temp.path}/history.sqlite3'),
      File('${temp.path}/settings.json'),
    );
    final a = openDb();
    a.save(Preferences()..theme = 'dark');
    a.save(Preferences()..theme = 'light');
    a.db.execute('BEGIN');
    for (int i = 0; i <= 1002; i++) {
      a.add(sample(i));
    }
    a.db.execute('COMMIT');
    a.db.dispose();
    final b = openDb();
    addTearDown(b.db.dispose);
    expect(b.load().theme, 'light');
    final file = File('${temp.path}/result.csv');
    await b.export(file.path, 'DEAD42EF', 1010);
    await expectLater(b.export(file.path, 'DEMO', 1010), throwsFormatException);
    final rows = file.readAsLinesSync();
    expect(rows.length, 1004);
    expect(rows.last, endsWith(',1350,14,18,72,24.7,51.7'));
  });
  test('Live loopback discovery request and reply', () async {
    final s = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, port);
    addTearDown(s.close);
    final m = Monitor(memory());
    addTearDown(m.dispose);
    final ready = Completer<void>();
    m.addListener(() {
      if (m.online && !ready.isCompleted) ready.complete();
    });
    s.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final d = s.receive()!;
      expect(ascii.decode(d.data), 'AIR1?');
      s.send(ascii.encode(frame), d.address, d.port);
    });
    m.prefs.source = 'udp';
    m.prefs.ip = '127.0.0.1';
    m.start();
    await ready.future.timeout(const Duration(seconds: 4));
    expect(m.latest!.model, '2005');
    expect(m.latest!.values[0], 1350);
  });
  test('Plot never jumps a missing interval', () {
    final data = Series([(t: 1, value: 12), (t: 55, value: 25)], 0, 60, null);
    expect(data.nearest(32), isNull);
    expect(data.nearest(53)?.value, 25);
  });
  testWidgets(
    'Dashboard selection, range, configuration, desktop and narrow layouts',
    (tester) async {
      final m = Monitor(memory())..prefs.sound = false;
      const channel = MethodChannel('airdesk/ble');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => []);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      // Fixture lives only in the test database, using the same path as real samples.
      final now = epoch();
      for (int t = 1800; t >= 0; t -= 5) {
        final co2 = (780 + 90 * math.sin(t / 186) + 18 * math.cos(t / 44))
            .round();
        final pm = (18 + 3 * math.cos(t / 172) + 2 * math.sin(t / 68)).round();
        m.archive.add(
          Sample('DEAD42EF', '2105', 3600 - t, now - t, [
            co2,
            pm,
            pm + 6,
            12,
            24.7,
            51.7,
          ]),
        );
      }
      final latest = Sample('DEAD42EF', '2105', 3600, now, [
        798,
        21,
        27,
        12,
        24.7,
        51.7,
      ]);
      m.accept(latest, 'BLE');
      final view = tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1200, 760);
      addTearDown(view.resetPhysicalSize);
      addTearDown(view.resetDevicePixelRatio);
      const preview = bool.fromEnvironment('PREVIEW');
      if (preview) {
        await tester.runAsync(() async {
          Future<void> font(String family, String path) async {
            final bytes = await File(path).readAsBytes();
            await (FontLoader(
              family,
            )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
          }

          await font('Microsoft YaHei UI', r'C:\Windows\Fonts\msyh.ttc');
          await font('Roboto', r'C:\Windows\Fonts\segoeui.ttf');
          await font(
            'MaterialIcons',
            "${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf",
          );
        });
      }
      final key = GlobalKey();
      Future<void> snapshot(String name) async {
        if (!preview) return;
        final box =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await box.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '../dist/$name.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      await tester.pumpWidget(RepaintBoundary(key: key, child: AirDesk(m)));
      await tester.pumpAndSettle();
      expect(find.text('已连接  BLE'), findsOneWidget);
      expect(find.text('导出 CSV'), findsOneWidget);
      expect(find.byIcon(Icons.file_download_outlined), findsNothing);
      expect(find.text('查看演示'), findsNothing);
      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      expect(controller.position.maxScrollExtent, closeTo(0, .01));
      expect(find.byType(Tile), findsNWidgets(6));
      await snapshot('AirDesk-light');
      await tester.tap(find.text('PM2.5'));
      await tester.pumpAndSettle();
      expect(find.text('PM2.5 趋势'), findsOneWidget);
      await tester.tap(find.text('24 小时'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('连接与偏好'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('蓝牙'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('黄色屏幕边框'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('黄色屏幕边框'));
      await tester.tap(find.text('系统通知'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('免打扰'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '系统通知'))
            .onSelected,
        isNull,
      );
      await tester.tap(find.text('免打扰'));
      await tester.pumpAndSettle();
      await snapshot('AirDesk-BLE');
      await tester.ensureVisible(find.text('MQTT'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('MQTT'));
      await tester.pumpAndSettle();
      await snapshot('AirDesk-MQTT');
      await tester.tap(find.text('Wi-Fi'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, '999.9.9.9');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('请输入有效'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, '');
      await tester.tap(find.text('蓝牙'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('深色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('深色'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(m.prefs.theme, 'dark');
      expect(m.prefs.border && m.prefs.popup && !m.prefs.quiet, isTrue);
      m.accept(latest, 'BLE');
      await tester.pumpAndSettle();
      await tester.tap(find.text('30 分钟'));
      await tester.pumpAndSettle();
      await snapshot('AirDesk-dark');
      m.accept(sample(now + 5), 'BLE');
      m.accept(sample(now + 10), 'BLE');
      await tester.pumpAndSettle();
      expect(find.textContaining('连续达到提醒值'), findsOneWidget);
      for (final size in const [
        Size(1144, 740),
        Size(1024, 640),
        Size(960, 620),
        Size(840, 600),
        Size(1440, 900),
      ]) {
        view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          controller.position.maxScrollExtent,
          closeTo(0, .01),
          reason: 'unnecessary scrolling at $size',
        );
      }
      for (final width in [830, 730, 590, 440, 360]) {
        view.physicalSize = Size(width.toDouble(), 440);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(controller.position.maxScrollExtent, greaterThan(0));
      }
      final toolbar = tester.getCenter(find.text('导出 CSV'));
      Future<void> wheel(double delta) => tester.sendEventToBinding(
        PointerScrollEvent(
          position: const Offset(175, 245),
          scrollDelta: Offset(0, delta),
        ),
      );
      await wheel(120);
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      await wheel(-120);
      await tester.pumpAndSettle();
      expect(controller.offset, 0);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -950));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      expect(find.text('24 小时').hitTestable(), findsOneWidget);
      expect(tester.getCenter(find.text('导出 CSV')), toolbar);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 950));
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      m.prefs.device = '';
      m.start();
      await tester.pumpAndSettle();
      expect(find.text('搜索设备中'), findsOneWidget);
      view.physicalSize = const Size(1200, 760);
      await tester.pumpAndSettle();
      expect(find.textContaining('正在监听蓝牙广播'), findsOneWidget);
      await snapshot('AirDesk-wait');
      await tester.tap(find.text('导出 CSV'));
      await tester.pumpAndSettle();
      expect(find.text('暂无可导出的记录'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      m.dispose();
      await tester.pump();
    },
  );
}
