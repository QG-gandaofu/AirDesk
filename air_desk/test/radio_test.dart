import 'dart:convert';
import 'package:airdesk/monitor.dart';
import 'package:airdesk/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

final example = Uint8List.fromList([
  65,
  49,
  2,
  239,
  66,
  173,
  222,
  132,
  3,
  0,
  0,
  241,
  255,
  5,
  2,
  70,
  5,
  14,
  0,
  18,
  0,
  0,
  0,
  10,
]);

void main() {
  Archive.useNative();
  test('BLE frame matches Rust, CRC rejects all single-bit changes', () {
    final s = decodeBeacon(example, 42)!;
    expect(s.id, 'DEAD42EF');
    expect(s.model, '2105');
    expect(s.uptime, 900);
    expect(s.values, [1350, 14, 18, 0, -1.5, 51.7]);
    for (var j = 0; j < 192; j++) {
      final data = Uint8List.fromList(example);
      data[j ~/ 8] ^= 1 << (j % 8);
      expect(decodeBeacon(data, 42), isNull);
    }
    expect(decodeBeacon(Uint8List(0), 42), isNull);
  });
  test('MQTT enforces device, topic, units, missing values and bounds', () {
    final values = {
      'id': 'DEAD42EF',
      'uptime': 60,
      'model': 2105,
      'co2': null,
      'pm25': 4,
      'pm10': 7,
      'temperature': -0.7,
      'humidity': 50.2,
      'tvoc': 0,
    };
    const topic = 'airdesk/DEAD42EF/state';
    final packet = utf8.encode(jsonEncode(values));
    expect(decodeMqtt(topic, packet, 42)!.values, [null, 4, 7, 0, -0.7, 50.2]);
    expect(decodeMqtt('airdesk/AAAAAAAA/state', packet, 42), isNull);
    expect(decodeMqtt(topic, [255], 42), isNull);
    values['humidity'] = 101;
    expect(decodeMqtt(topic, utf8.encode(jsonEncode(values)), 42), isNull);
    expect(Preferences.validBroker('8.8.8.8'), isFalse);
    expect(Preferences.validBroker('192.168.1.2'), isTrue);
    final p = Preferences()
      ..source = 'mqtt'
      ..secret = 'not-on-disk';
    expect(jsonEncode(p.toJson()), isNot(contains('not-on-disk')));
    expect(Preferences.from(p.toJson()).needsPassword, isTrue);
    expect(Preferences.from({}).source, 'ble');
    expect(Preferences.from({'source': 'udp'}).source, 'udp');
  });
  testWidgets(
    'BLE uses the native bridge, deduplicates, and stops on dispose',
    (tester) async {
      const channel = MethodChannel('airdesk/ble');
      var stopped = false;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'stop') {
          stopped = true;
          return null;
        }
        return [example];
      });
      final m = Monitor(Archive(sqlite3.openInMemory()));
      m.prefs.source = 'ble';
      m.prefs.sound = false;
      m.start();
      await tester.pump();
      expect(m.latest!.id, 'DEAD42EF');
      await tester.pump(const Duration(seconds: 6));
      expect(m.alarm.active, isEmpty);
      expect(m.archive.series('DEAD42EF', 0, 0, epoch() + 1).length, 1);
      m.dispose();
      await tester.pump();
      expect(stopped, isTrue);
      messenger.setMockMethodCallHandler(channel, null);
    },
  );
  testWidgets('Alert channels, quiet mode, persistence and rearming', (
    tester,
  ) async {
    final messages = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(desktop, (call) async {
      messages.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(desktop, null));
    final prefs = Preferences.from({'sound': false});
    expect([prefs.quiet, prefs.popup, prefs.border], [false, false, false]);
    prefs
      ..popup = true
      ..border = true
      ..sound = true;
    var beeps = 0;
    alert(prefs, 'CO₂', play: () => beeps++);
    prefs.quiet = true;
    final saved = Preferences.from(prefs.toJson());
    expect(
      [saved.sound, saved.quiet, saved.popup, saved.border],
      [true, true, true, true],
    );
    alert(saved, 'CO₂', play: () => beeps++);
    await tester.pump();
    expect(beeps, 1);
    expect(messages, ['border', 'notify']);
    messages.clear();
    final m = Monitor(Archive(sqlite3.openInMemory()));
    m.prefs
      ..sound = false
      ..popup = true;
    void feed(int t, int co2) => m.accept(
      Sample('DEAD42EF', '2105', t, t, [co2, 1, 2, 3, 21, 50]),
      'BLE',
    );
    feed(10, 1200);
    feed(15, 1200);
    feed(20, 1200);
    expect(messages, ['notify']);
    feed(25, 800);
    feed(30, 1200);
    feed(35, 1200);
    expect(messages, ['notify', 'notify']);
    m.prefs.quiet = true;
    feed(40, 800);
    feed(45, 1200);
    feed(50, 1200);
    await tester.pump();
    expect(messages, ['notify', 'notify']);
    expect(m.alarm.active, {0});
    expect(m.archive.series('DEAD42EF', 0, 0, 50).length, 9);
    m.dispose();
  });
  testWidgets('Connection selector on narrow desktop', (tester) async {
    final view = tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(440, 600);
    addTearDown(view.resetDevicePixelRatio);
    addTearDown(view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Settings(Preferences()))),
    );
    await tester.tap(find.text('蓝牙'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无需配对'), findsOneWidget);
    await tester.tap(find.text('MQTT'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Broker'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
