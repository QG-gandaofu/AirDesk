import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

part 'sources.dart';

const port = 48815;
const labels = ['CO₂', 'PM2.5', 'PM10', 'TVOC', '温度', '相对湿度'];
const units = ['ppm', 'µg/m³', 'µg/m³', 'ppb', '°C', '%'];
const defaults = [1000, 35, 75, 500];
const spans = [1800, 21600, 86400];
const columns = ['co2', 'pm25', 'pm10', 'voc', 'temp', 'rh'];
final devicePattern = RegExp(r'^[0-9A-F]{8}$');
int epoch() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
DateTime at(int t) => DateTime.fromMillisecondsSinceEpoch(t * 1000);
String clock(int t, {bool seconds = false}) =>
    at(t).toString().substring(11, seconds ? 19 : 16);
String number(num? v, int index) =>
    v?.toStringAsFixed(index < 4 ? 0 : 1) ?? '—';

class Sample {
  final String id, model;
  final int uptime, ts;
  final List<num?> values;
  Sample(this.id, this.model, this.uptime, this.ts, this.values);

  static Sample? decode(List<int> packet, int now) {
    if (packet.length > 128) return null;
    final a = ascii.decode(packet, allowInvalid: true).split(',');
    if (a.length != 10 ||
        a[0] != 'AIR1' ||
        !devicePattern.hasMatch(a[1]) ||
        !['-', '2005', '2105'].contains(a[3])) {
      return null;
    }
    int? field(int i, int low, int high) {
      if (i != 2 && a[i] == '-') return null;
      final v = int.tryParse(a[i], radix: 10);
      if (v == null ||
          v < low ||
          v > high ||
          !RegExp(r'^-?[0-9]{1,10}$').hasMatch(a[i])) {
        throw const FormatException();
      }
      return v;
    }

    double? tenth(int index, int low, int high) {
      final n = field(index, low, high);
      return n == null ? null : n / 10;
    }

    try {
      return Sample(a[1], a[3], field(2, 0, 0xffffffff)!, now, [
        field(6, 1, 10000),
        field(7, 0, 5000),
        field(8, 0, 5000),
        field(9, 0, 65535),
        tenth(4, -550, 1350),
        tenth(5, 0, 1000),
      ]);
    } on FormatException {
      return null;
    }
  }
}

class Preferences {
  String source = 'ble', broker = '', user = '', secret = '';
  int mqttPort = 1883;
  bool needsPassword = false;
  String ip = '', device = '';
  bool sound = true, border = false, popup = false, quiet = false;
  List<int> limits = [...defaults];
  String theme = 'system';
  Preferences();
  Preferences.from(Map obj) {
    if (['udp', 'ble', 'mqtt'].contains(obj['source'])) source = obj['source'];
    if (obj['broker'] is String && validBroker(obj['broker'])) {
      broker = obj['broker'];
    }
    if (obj['user'] is String) user = obj['user'];
    if (obj['mqttPort'] is int &&
        obj['mqttPort'] >= 1 &&
        obj['mqttPort'] <= 65535) {
      mqttPort = obj['mqttPort'];
    }
    needsPassword = obj['needsPassword'] == true;
    if (obj['ip'] is String && validIp(obj['ip'])) ip = obj['ip'];
    if (obj['device'] is String && devicePattern.hasMatch(obj['device'])) {
      device = obj['device'];
    }
    border = obj['border'] == true;
    popup = obj['popup'] == true;
    quiet = obj['quiet'] == true;
    if (obj['sound'] is bool) sound = obj['sound'];
    if (['dark', 'light', 'system'].contains(obj['theme'])) {
      theme = obj['theme'];
    }
    final entries = obj['limits'];
    if (entries is List &&
        entries.length == 4 &&
        entries.every((x) => x is int && x > 0 && x <= 65535)) {
      limits = entries.cast<int>().toList();
    }
  }
  static bool validBroker(String input) {
    final addr = InternetAddress.tryParse(input);
    if (addr == null || addr.type != InternetAddressType.IPv4) return false;
    final b = addr.rawAddress;
    return addr.isLoopback ||
        b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168);
  }

  static bool validIp(String v) =>
      v.isEmpty ||
      InternetAddress.tryParse(v)?.type == InternetAddressType.IPv4;
  Map<String, dynamic> toJson() => {
    'source': source,
    'broker': broker,
    'mqttPort': mqttPort,
    'user': user,
    'needsPassword': needsPassword || secret.isNotEmpty,
    'ip': ip,
    'device': device,
    'sound': sound,
    'border': border,
    'popup': popup,
    'quiet': quiet,
    'limits': limits,
    'theme': theme,
  };
}

typedef Dot = ({int t, num? value});

class Archive {
  final Database db;
  final File? settings;
  Archive(this.db, [this.settings]) {
    db.execute('PRAGMA busy_timeout=1200');
    db.execute('''CREATE TABLE IF NOT EXISTS samples(
      device TEXT, ts INTEGER, uptime INTEGER, model TEXT, co2 INTEGER,
      pm25 INTEGER, pm10 INTEGER, voc INTEGER, temp REAL, rh REAL,
      PRIMARY KEY(device,ts))''');
  }
  static void useNative() {
    if (Platform.isWindows) {
      open.overrideFor(
        OperatingSystem.windows,
        () => DynamicLibrary.open('winsqlite3.dll'),
      );
    }
  }

  factory Archive.local() {
    useNative();
    final home =
        Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME']!;
    final dir = Directory('$home/AirDesk')..createSync(recursive: true);
    return Archive(
      sqlite3.open('${dir.path}/history.sqlite3'),
      File('${dir.path}/settings.json'),
    );
  }
  Preferences load() {
    try {
      if (settings?.existsSync() == true) {
        final json = jsonDecode(settings!.readAsStringSync());
        if (json is Map) return Preferences.from(json);
      }
    } on FormatException {
      return Preferences();
    }
    return Preferences();
  }

  void save(Preferences prefs) {
    final file = settings;
    if (file == null) return;
    final temp = File('${file.path}.$pid.tmp');
    temp.writeAsStringSync(jsonEncode(prefs), flush: true);
    temp.renameSync(file.path);
  }

  void add(Sample s) {
    db.execute('INSERT OR REPLACE INTO samples VALUES(?,?,?,?,?,?,?,?,?,?)', [
      s.id,
      s.ts,
      s.uptime,
      s.model,
      ...s.values,
    ]);
  }

  List<Dot> series(String id, int i, int since, int until) {
    if (id.isEmpty) return [];
    return [
      for (final r in db.select(
        'SELECT ts,${columns[i]} FROM samples WHERE device=? AND ts BETWEEN ? AND ? ORDER BY ts',
        [id, since, until],
      ))
        (t: r['ts'] as int, value: r[columns[i]] as num?),
    ];
  }

  bool hasData(String id) => db.select(
    'SELECT 1 FROM samples WHERE device=? LIMIT 1',
    [id],
  ).isNotEmpty;
  Future<void> export(String path, String id, int now) async {
    if (!devicePattern.hasMatch(id)) {
      throw const FormatException('设备编号无效');
    }
    final output = File(path).openWrite();
    void row(int t, int up, String model, List<Object?> values) {
      final date = at(t);
      final off = date.timeZoneOffset;
      final h = off.inHours.abs().toString().padLeft(2, '0');
      final m = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
      final iso = '${date.toIso8601String()}${off.isNegative ? "-" : "+"}$h:$m';
      output.write(
        '${[id, iso, up, model, ...values].map((v) => v ?? '').join(',')}\r\n',
      );
    }

    try {
      output.write(
        '\ufeffdevice,local_time,uptime_s,model,co2_ppm,pm25_ug_m3,pm10_ug_m3,tvoc_ppb,temp_C,rh_pct\r\n',
      );
      int last = -1;
      while (true) {
        final rows = db.select(
          'SELECT ts,uptime,model,co2,pm25,pm10,voc,temp,rh FROM samples WHERE device=? AND ts>? AND ts<=? ORDER BY ts LIMIT 1000',
          [id, last, now],
        );
        for (final r in rows) {
          last = r['ts'] as int;
          row(last, r['uptime'] as int, r['model'] as String, [
            for (final key in columns) r[key],
          ]);
        }
        if (rows.length < 1000) break;
        await output.flush();
      }
    } finally {
      await output.close();
    }
  }
}

class Alarm {
  final counts = [0, 0, 0, 0];
  Set<int> get active => {
    for (int i = 0; i < 4; i++)
      if (counts[i] >= 2) i,
  };
  bool update(List<num?> values, List<int> limits) {
    for (int i = 0; i < 4; i++) {
      final v = values[i];
      counts[i] = v != null && v >= limits[i] ? counts[i] + 1 : 0;
    }
    return counts.contains(2);
  }
}

void beep() {
  if (Platform.isWindows) {
    DynamicLibrary.open(
      'user32.dll',
    ).lookupFunction<Int32 Function(Uint32), int Function(int)>('MessageBeep')(
      0x40,
    );
  } else if (Platform.isMacOS) {
    DynamicLibrary.process().lookupFunction<Void Function(), void Function()>(
      'NSBeep',
    )();
  }
}

const desktop = MethodChannel('airdesk/desktop');

Future<void> desktopCommand(String method, [Object? value]) async {
  try {
    await desktop.invokeMethod<void>(method, value);
  } on MissingPluginException {
    // Unit tests and diagnostic runs have no desktop host.
  } on PlatformException catch (e) {
    debugPrint('Desktop: ${e.code}');
  }
}

void alert(Preferences prefs, String text, {VoidCallback play = beep}) {
  if (prefs.quiet) return;
  if (prefs.border) unawaited(desktopCommand('border'));
  if (prefs.popup) unawaited(desktopCommand('notify', text));
  if (prefs.sound) play();
}

class Monitor extends ChangeNotifier {
  final Archive archive;
  Preferences prefs;
  Monitor(this.archive) : prefs = archive.load();
  Sample? latest;
  String host = '', error = '';
  int now = epoch();
  Alarm alarm = Alarm();
  int _serial = 0;
  bool _opening = false;
  Timer? _timer;
  RawDatagramSocket? _socket;
  RadioInput? _radio;
  int? _lastRadioUptime;
  String get device => prefs.device;
  bool get online => latest != null;
  void _save() {
    try {
      archive.save(prefs);
    } on FileSystemException {
      error = '设置无法写入，请检查文件权限';
    }
  }

  void attachDesktop() {
    desktop.setMethodCallHandler((call) async {
      if (call.method == 'toggleQuiet') {
        prefs.quiet = !prefs.quiet;
        _save();
        unawaited(desktopCommand('quiet', prefs.quiet));
        notifyListeners();
      }
    });
    unawaited(desktopCommand('quiet', prefs.quiet));
  }

  void apply(Preferences next) {
    final reconnect =
        next.source != prefs.source ||
        next.device != prefs.device ||
        next.ip != prefs.ip ||
        next.broker != prefs.broker ||
        next.mqttPort != prefs.mqttPort ||
        next.user != prefs.user ||
        next.secret != prefs.secret;
    if (!listEquals(next.limits, prefs.limits)) alarm = Alarm();
    prefs = next;
    _save();
    unawaited(desktopCommand('quiet', prefs.quiet));
    if (reconnect) {
      start();
    } else {
      notifyListeners();
    }
  }

  void start() {
    _stop();
    latest = null;
    host = error = '';
    alarm = Alarm();
    now = epoch();
    if (prefs.source == 'udp') {
      unawaited(_request());
    } else {
      final ticket = _serial;
      _radio = RadioInput(
        prefs,
        (s, label) {
          if (_serial != ticket ||
              s.uptime == _lastRadioUptime && s.id == device) {
            return;
          }
          accept(s, label);
          if (identical(s, latest)) _lastRadioUptime = s.uptime;
        },
        (message) {
          if (_serial == ticket && error != message) {
            error = message;
            notifyListeners();
          }
        },
      );
      unawaited(_radio!.poll());
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final time = epoch();
      if (_radio != null) unawaited(_radio!.poll());
      if (timer.tick % 5 == 0) {
        now = time;
        if (_radio == null) unawaited(_request());
        if (!online) notifyListeners();
      }
      expire(time);
    });
    notifyListeners();
  }

  void expire(int time) {
    if (latest != null && time - latest!.ts >= 16) {
      latest = null;
      alarm = Alarm();
      now = time;
      notifyListeners();
    }
  }

  Future<void> _request() async {
    if (_opening) return;
    final ticket = _serial;
    try {
      if (_socket == null) {
        _opening = true;
        final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        if (ticket != _serial) {
          s.close();
          return;
        }
        _socket = s;
        s.broadcastEnabled = true;
        s.writeEventsEnabled = false;
        s.listen(
          (ev) {
            if (ev != RawSocketEvent.read || ticket != _serial) return;
            final d = s.receive();
            if (d == null || d.port != port || d.data.length > 128) return;
            if (prefs.ip.isNotEmpty && prefs.ip != d.address.address) return;
            final sample = Sample.decode(d.data, epoch());
            if (sample != null) accept(sample, d.address.address);
          },
          onError: (Object e) {
            if (ticket == _serial) _failed();
          },
        );
      }
      _socket!.send(
        ascii.encode('AIR1?'),
        InternetAddress(prefs.ip.isEmpty ? '255.255.255.255' : prefs.ip),
        port,
      );
    } on SocketException {
      if (ticket == _serial) _failed();
    } finally {
      if (ticket == _serial) _opening = false;
    }
  }

  void _failed() {
    _socket?.close();
    _socket = null;
    error = '网络暂不可用，正在重试';
    notifyListeners();
  }

  void accept(Sample s, String address) {
    if (prefs.device.isNotEmpty && s.id != prefs.device) return;
    if (latest != null && s.ts - latest!.ts < 3) return;
    expire(s.ts);
    error = '';
    if (prefs.device != s.id) {
      prefs.device = s.id;
      _save();
    }
    latest = s;
    now = s.ts;
    host = address;
    try {
      archive.add(s);
    } on SqliteException {
      error = '记录写入失败，请检查磁盘和数据库';
    }
    if (alarm.update(s.values, prefs.limits)) {
      final message = [
        for (final i in alarm.active)
          if (alarm.counts[i] == 2)
            '${labels[i]} ${number(s.values[i], i)} ${units[i]}（阈值 ${prefs.limits[i]}）',
      ].join('、');
      try {
        alert(prefs, message);
      } catch (_) {
        error = '系统提示音不可用';
      }
    }
    notifyListeners();
  }

  void _stop() {
    _serial++;
    _radio?.stop();
    _radio = null;
    _lastRadioUptime = null;
    _opening = false;
    _timer?.cancel();
    _socket?.close();
    _socket = null;
  }

  @override
  void dispose() {
    _stop();
    archive.db.dispose();
    super.dispose();
  }
}
