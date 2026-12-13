import 'dart:async';
import 'package:airdesk/monitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

/// Run explicitly with the serial bridge active and the module warmed up.
void main() {
  Archive.useNative();
  test('Real AIR1 through the local serial bridge', () async {
    final monitor = Monitor(Archive(sqlite3.openInMemory()));
    addTearDown(monitor.dispose);
    monitor.prefs.source = 'udp';
    monitor.prefs.ip = '127.0.0.1';
    monitor.prefs.sound = false;
    final ready = Completer<void>();
    final seen = <int>{};
    monitor.addListener(() {
      final sample = monitor.latest;
      if (sample == null || sample.values.contains(null)) return;
      if (seen.add(sample.uptime)) {
        // Keep device identifiers out of the test log.
        // ignore: avoid_print
        print('At ${sample.uptime}s: ${sample.values}');
      }
      if (seen.length >= 2 && !ready.isCompleted) ready.complete();
    });
    monitor.start();
    await ready.future.timeout(const Duration(seconds: 22));
    expect(monitor.host, '127.0.0.1');
    for (var i = 0; i < 6; i++) {
      final points = monitor.archive.series(monitor.device, i, 0, epoch() + 1);
      expect(points.length, greaterThanOrEqualTo(2));
      expect(points.last.value, monitor.latest!.values[i]);
    }
  });
}
