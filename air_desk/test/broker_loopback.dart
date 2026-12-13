import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:airdesk/monitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  Archive.useNative();
  test(
    'Rust encoders through authenticated loopback MQTT to Flutter and SQLite',
    () async {
      final broker = await Process.start('node', ['../tools/broker.cjs']);
      addTearDown(() async {
        broker.stdin.writeln('stop');
        await broker.stdin.close();
        await broker.exitCode;
      });
      final started = Completer<int>(),
          ready = Completer<void>(),
          offline = Completer<void>();
      var online = false;
      broker.stderr.transform(utf8.decoder).listen(stderr.write);
      broker.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (line.startsWith('port ')) {
              started.complete(int.parse(line.substring(5)));
            }
            if (line == 'ready' && !ready.isCompleted) ready.complete();
            if (line == 'online') online = true;
            if (line == 'offline' && !offline.isCompleted) offline.complete();
          });
      final port = await started.future.timeout(const Duration(seconds: 4));
      final m = Monitor(Archive(sqlite3.openInMemory()));
      addTearDown(m.dispose);
      m.prefs
        ..source = 'mqtt'
        ..broker = '127.0.0.1'
        ..mqttPort = port
        ..user = 'desk'
        ..secret = 'local-test'
        ..sound = false;
      final received = Completer<void>();
      m.addListener(() {
        if (m.latest?.uptime == 905 && !received.isCompleted) {
          received.complete();
        }
      });
      m.start();
      await ready.future.timeout(const Duration(seconds: 6));
      final tx = await Process.run(
        '../.cache/portal-host/target/debug/air-http-test.exe',
        ['$port'],
      );
      expect(tx.exitCode, 0, reason: tx.stderr.toString());
      final ble = decodeBeacon(
        Uint8List.fromList(
          (jsonDecode(tx.stdout as String) as List).cast<int>(),
        ),
        epoch(),
      )!;
      await offline.future.timeout(const Duration(seconds: 4));
      await received.future.timeout(const Duration(seconds: 4));
      expect(online, isTrue);
      expect(m.host, 'MQTT');
      expect(m.latest!.values, ble.values);
      expect(m.latest!.uptime, 905);
      expect(m.alarm.active, {0});
      for (var i = 0; i < 6; i++) {
        expect(m.archive.series(ble.id, i, 0, epoch() + 1).length, 2);
      }
    },
  );
}
