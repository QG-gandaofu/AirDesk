import 'package:flutter/material.dart';
import 'monitor.dart';

class Settings extends StatefulWidget {
  final Preferences initial;
  const Settings(this.initial, {super.key});
  @override
  State<Settings> createState() => _SettingsState();
}

class _SettingsState extends State<Settings> {
  final form = GlobalKey<FormState>();
  late final prefs = Preferences.from(widget.initial.toJson());
  bool forget = false;
  bool changedQuiet = false;
  bool changedBroker = false;
  late final keyInput = TextEditingController(text: widget.initial.secret);
  @override
  void dispose() {
    keyInput.dispose();
    super.dispose();
  }

  void addressChanged(String _) {
    if (!changedBroker) {
      changedBroker = true;
      keyInput.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!changedQuiet) prefs.quiet = widget.initial.quiet;
    final style = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.bold,
    );
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(16),
      title: const Text('连接与偏好'),
      content: SizedBox(
        width: 460,
        child: Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: 'udp',
                    label: Text('Wi-Fi'),
                    icon: Icon(Icons.wifi_rounded),
                  ),
                  ButtonSegment(
                    value: 'ble',
                    label: Text('蓝牙'),
                    icon: Icon(Icons.bluetooth_rounded),
                  ),
                  ButtonSegment(
                    value: 'mqtt',
                    label: Text('MQTT'),
                    icon: Icon(Icons.hub_outlined),
                  ),
                ],
                selected: {prefs.source},
                onSelectionChanged: (v) => setState(() {
                  prefs.source = v.first;
                }),
              ),
              const SizedBox(height: 14),
              if (prefs.source == 'ble') ...[
                const Text('开启电脑蓝牙并允许应用访问，无需配对。主板开机约 1 分钟后开始广播。'),
                const SizedBox(height: 6),
                Text('广播内容公开，附近的接收器也能读取。', style: theme.textTheme.bodySmall),
              ] else if (prefs.source == 'mqtt') ...[
                TextFormField(
                  key: const ValueKey('broker'),
                  initialValue: prefs.broker,
                  decoration: const InputDecoration(
                    labelText: 'Broker 内网 IPv4',
                    hintText: '192.168.1.20',
                    filled: true,
                  ),
                  onChanged: addressChanged,
                  validator: (v) => Preferences.validBroker(v!.trim())
                      ? null
                      : '请输入局域网 IPv4 地址',
                  onSaved: (v) => prefs.broker = v!.trim(),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: prefs.mqttPort.toString(),
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '端口',
                    filled: true,
                  ),
                  onChanged: addressChanged,
                  validator: (v) {
                    final n = int.tryParse(v!.trim());
                    return n != null && n > 0 && n <= 65535
                        ? null
                        : '请输入 1 至 65535';
                  },
                  onSaved: (v) => prefs.mqttPort = int.parse(v!.trim()),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: prefs.user,
                  decoration: const InputDecoration(
                    labelText: '订阅用户名（可选）',
                    filled: true,
                  ),
                  onChanged: addressChanged,
                  validator: (v) =>
                      v!.trim().isEmpty && keyInput.text.isNotEmpty
                      ? '使用密码时需要用户名'
                      : null,
                  onSaved: (v) => prefs.user = v!.trim(),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: keyInput,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: '密码（仅本次运行）',
                    filled: true,
                  ),
                  onSaved: (v) {
                    prefs.secret = v!;
                    prefs.needsPassword = v.isNotEmpty;
                  },
                ),
                const SizedBox(height: 10),
                Text(
                  '订阅 airdesk/+/state。仅限可信局域网，MQTT 未加密。密码不会写入设置文件。',
                  style: theme.textTheme.bodySmall,
                ),
              ] else
                TextFormField(
                  key: const ValueKey('udp'),
                  initialValue: prefs.ip,
                  decoration: const InputDecoration(
                    filled: true,
                    prefixIcon: Icon(Icons.router_outlined),
                    labelText: '设备 IPv4 地址',
                    hintText: '留空自动发现',
                  ),
                  validator: (v) => Preferences.validIp(v!.trim())
                      ? null
                      : '请输入有效的 IPv4 地址，或留空',
                  onSaved: (v) => prefs.ip = v!.trim(),
                ),
              if (widget.initial.device.isNotEmpty)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('重新搜索设备（当前 ${widget.initial.device}）'),
                  value: forget,
                  onChanged: (v) => setState(() => forget = v!),
                ),
              const SizedBox(height: 20),
              Text('提醒阈值', style: style),
              const SizedBox(height: 5),
              const Text('实测连续两次达到阈值时提醒。数值仅供个人参考。'),
              for (int j = 0; j < 2; j++)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Row(
                    spacing: 10,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final i in [j * 2, j * 2 + 1])
                        Expanded(
                          child: TextFormField(
                            initialValue: prefs.limits[i].toString(),
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: labels[i],
                              suffixText: units[i],
                              filled: true,
                            ),
                            validator: (v) {
                              final n = int.tryParse(v!);
                              return n == null || n < 1 || n > 65535
                                  ? '填入 1 至 65535'
                                  : null;
                            },
                            onSaved: (v) => prefs.limits[i] = int.parse(v!),
                          ),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('免打扰'),
                subtitle: const Text('仅在主界面标记超限，继续记录数据'),
                value: prefs.quiet,
                onChanged: (v) => setState(() {
                  changedQuiet = true;
                  prefs.quiet = v;
                }),
              ),
              Wrap(
                spacing: 8,
                children: [
                  for (final (title, icon, selected, change) in [
                    (
                      '黄色屏幕边框',
                      Icons.crop_free_rounded,
                      prefs.border,
                      (bool v) => prefs.border = v,
                    ),
                    (
                      '系统通知',
                      Icons.notifications_none_rounded,
                      prefs.popup,
                      (bool v) => prefs.popup = v,
                    ),
                    (
                      '提示音',
                      Icons.volume_up_outlined,
                      prefs.sound,
                      (bool v) => prefs.sound = v,
                    ),
                  ])
                    FilterChip(
                      label: Text(title),
                      avatar: Icon(icon, size: 18),
                      selected: selected,
                      onSelected: prefs.quiet
                          ? null
                          : (v) => setState(() {
                              change(v);
                            }),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '可多选。每项连续超限只提醒一次，黄色边框显示 5 秒。关闭窗口后在托盘继续运行。',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Text('外观', style: style),
              const SizedBox(height: 10),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'system', label: Text('跟随系统')),
                  ButtonSegment(value: 'light', label: Text('浅色')),
                  ButtonSegment(value: 'dark', label: Text('深色')),
                ],
                selected: {prefs.theme},
                onSelectionChanged: (v) =>
                    setState(() => prefs.theme = v.first),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (!form.currentState!.validate()) return;
            form.currentState!.save();
            if (forget ||
                prefs.ip != widget.initial.ip ||
                prefs.source != widget.initial.source ||
                prefs.broker != widget.initial.broker ||
                prefs.mqttPort != widget.initial.mqttPort) {
              prefs.device = '';
            }
            if (!changedQuiet) prefs.quiet = widget.initial.quiet;
            Navigator.pop(context, prefs);
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
