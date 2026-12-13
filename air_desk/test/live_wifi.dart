import 'dart:async';
import 'package:airdesk/monitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

/// Run explicitly after warm-up. Use --dart-define=AIR_IP=192.168.x.y for unicast.
void main() {
  Archive.useNative();
  test('Real AIR1 over Wi-Fi', () async {
    final monitor = Monitor(Archive(sqlite3.openInMemory()));
    addTearDown(monitor.dispose);
    const target = String.fromEnvironment('AIR_IP');
    monitor.prefs.source = 'udp';
    monitor.prefs.ip = target;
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
    expect(monitor.host, isNotEmpty);
    expect(monitor.host, isNot(startsWith('127.')));
    if (target.isNotEmpty) expect(monitor.host, target);
    for (var i = 0; i < 6; i++) {
      final points = monitor.archive.series(monitor.device, i, 0, epoch() + 1);
      expect(points.length, greaterThanOrEqualTo(2));
      expect(points.last.value, monitor.latest!.values[i]);
    }
  });
}
