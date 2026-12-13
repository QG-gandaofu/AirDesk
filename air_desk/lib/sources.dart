part of 'monitor.dart';

/// Both radios reuse the range checks and units of AIR1. A missing value is
/// distinct from zero, in particular during the CO2 warm-up period.
Sample? decodeBeacon(Uint8List b, int now) {
  if (b.length != 24 || b[0] != 65 || b[1] != 49 || b[2] > 2) return null;
  var crc = 0;
  for (final byte in b.take(23)) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = ((crc << 1) ^ ((crc & 128) != 0 ? 7 : 0)) & 255;
    }
  }
  if (crc != b[23]) return null;
  final data = ByteData.sublistView(b);
  final id = data
      .getUint32(3, Endian.little)
      .toRadixString(16)
      .padLeft(8, '0')
      .toUpperCase();
  final t = data.getInt16(11, Endian.little);
  final fields = <Object>[
    'AIR1',
    id,
    data.getUint32(7, Endian.little),
    ['-', '2005', '2105'][b[2]],
    t == -32768 ? '-' : t,
  ];
  for (var i = 13; i < 23; i += 2) {
    final x = data.getUint16(i, Endian.little);
    fields.add(x == 65535 ? '-' : x);
  }
  return Sample.decode(ascii.encode(fields.join(',')), now);
}

Sample? decodeMqtt(String topic, List<int> packet, int now) {
  if (packet.length > 512) return null;
  try {
    final obj = jsonDecode(utf8.decode(packet));
    if (obj is! Map<String, dynamic>) return null;
    final id = obj['id'];
    if (id is! String ||
        !devicePattern.hasMatch(id) ||
        topic != 'airdesk/$id/state') {
      return null;
    }
    Object number(String name, {bool tenth = false}) {
      if (!obj.containsKey(name)) throw const FormatException();
      final v = obj[name];
      if (v == null) return '-';
      if (v is! num || !v.isFinite || v.abs() > 0xffffffff) {
        throw const FormatException();
      }
      final x = tenth ? v * 10 : v;
      if ((x - x.round()).abs() > 0.000001) throw const FormatException();
      return x.round();
    }

    final fields = [
      'AIR1',
      id,
      number('uptime'),
      number('model'),
      number('temperature', tenth: true),
      number('humidity', tenth: true),
      number('co2'),
      number('pm25'),
      number('pm10'),
      number('tvoc'),
    ];
    return Sample.decode(ascii.encode(fields.join(',')), now);
  } on FormatException {
    return null;
  }
}

const _ble = MethodChannel('airdesk/ble');

class RadioInput {
  RadioInput(this.prefs, this.receive, this.warn);
  final Preferences prefs;
  final void Function(Sample, String) receive;
  final void Function(String) warn;
  bool closed = false, busy = false;
  int next = 0;
  MqttServerClient? client;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? sub;
  void stop() {
    closed = true;
    if (prefs.source == 'ble') {
      unawaited(_ble.invokeMethod<void>('stop').catchError((Object _) {}));
    }
    unawaited(sub?.cancel());
    client?.disconnect();
    client = null;
  }

  Future<void> poll() async {
    if (closed || busy || epoch() < next) return;
    busy = true;
    try {
      if (prefs.source == 'ble') {
        final frames = await _ble.invokeListMethod<Uint8List>('poll');
        if (closed) return;
        for (final frame in frames ?? <Uint8List>[]) {
          final sample = decodeBeacon(frame, epoch());
          if (sample != null) receive(sample, 'BLE');
        }
      } else if (client == null && prefs.source == 'mqtt') {
        if (!Preferences.validBroker(prefs.broker)) {
          warn('请设置局域网 MQTT 地址');
          return;
        }
        if (prefs.needsPassword && prefs.secret.isEmpty) {
          warn('请在连接设置中输入本次 MQTT 密码');
          return;
        }
        await _connect();
      }
    } catch (_) {
      if (closed) return;
      next = epoch() + 10;
      if (prefs.source == 'ble') {
        warn('蓝牙不可用，请检查蓝牙开关和应用权限');
      } else {
        final old = client;
        client = null;
        old?.disconnect();
        warn('MQTT 连接失败，请检查地址和账号');
      }
    } finally {
      busy = false;
    }
  }

  Future<void> _connect() async {
    final id =
        'desk-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
    final c =
        MqttServerClient.withPort(
            prefs.broker,
            id,
            prefs.mqttPort,
            maxConnectionAttempts: 1,
          )
          ..setProtocolV311()
          ..keepAlivePeriod = 20
          ..connectionTimeout = 5000
          ..connectTimeoutPeriod = 5000;
    client = c;
    bool current() => !closed && client == c;
    void lost() {
      if (!current()) return;
      client = null;
      unawaited(sub?.cancel());
      sub = null;
      next = epoch() + 10;
      warn('MQTT 已断开，正在重试');
    }

    c.onDisconnected = lost;
    c.onSubscribeFail = (_) {
      if (current()) {
        lost();
        c.disconnect();
      }
    };
    final status = await c.connect(
      prefs.user.isEmpty ? null : prefs.user,
      prefs.secret.isEmpty ? null : prefs.secret,
    );
    if (!current()) {
      c.disconnect();
      return;
    }
    if (status?.state != MqttConnectionState.connected) {
      throw const FormatException();
    }
    sub = c.updates!.listen(
      (messages) {
        if (!current()) return;
        for (final item in messages) {
          final p = item.payload;
          if (p is! MqttPublishMessage || p.header?.retain == true) continue;
          final sample = decodeMqtt(item.topic, p.payload.message, epoch());
          if (sample != null) receive(sample, 'MQTT');
        }
      },
      onError: (Object _) {
        lost();
        c.disconnect();
      },
      onDone: lost,
    );
    final device = prefs.device.isEmpty ? '+' : prefs.device;
    if (c.subscribe('airdesk/$device/state', MqttQos.atMostOnce) == null) {
      throw const FormatException();
    }
  }
}
