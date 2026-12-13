import 'dart:io';
import 'dart:convert';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'monitor.dart';
import 'graphics.dart';
import 'settings.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Optional hardware check uses the native scanner and an in-memory archive.
  if (args.length == 2 && args.first == '--ble-test') {
    final id = args.last.toUpperCase();
    if (!RegExp(r'^[0-9A-F]{8}$').hasMatch(id)) exit(2);
    Archive.useNative();
    final m = Monitor(Archive(sqlite3.openInMemory()));
    m.prefs
      ..device = id
      ..sound = false;
    m.start();
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      final complete = m.archive.db.select(
        'SELECT DISTINCT uptime FROM samples WHERE device = ? '
        'AND co2 IS NOT NULL AND pm25 IS NOT NULL AND pm10 IS NOT NULL '
        'AND voc IS NOT NULL AND temp IS NOT NULL AND rh IS NOT NULL LIMIT 2',
        [id],
      );
      if (m.host == 'BLE' && m.online && complete.length == 2) {
        m.dispose();
        exit(0);
      }
    }
    m.dispose();
    exit(4);
  }
  if (args.contains('--self-test')) {
    try {
      Archive.useNative();
      final probe = Monitor(Archive(sqlite3.openInMemory()));
      final sample = Sample.decode(
        ascii.encode('AIR1,12345678,255,2005,235,500,680,13,19,200'),
        100,
      )!;
      probe.accept(sample, '127.0.0.1');
      final ok = probe.archive.series(sample.id, 0, 0, 100).single.value == 680;
      probe.dispose();
      exit(ok ? 0 : 2);
    } catch (_) {
      exit(3);
    }
  }
  try {
    final monitor = Monitor(Archive.local())
      ..attachDesktop()
      ..start();
    runApp(AirDesk(monitor));
  } catch (e) {
    runApp(
      MaterialApp(
        home: Scaffold(
          body: Center(child: SelectableText('本地记录无法打开，请检查 AirDesk 目录。\n$e')),
        ),
      ),
    );
  }
}

const brand = Color(0xff6650ba);

class AirDesk extends StatelessWidget {
  final Monitor monitor;
  const AirDesk(this.monitor, {super.key});
  ThemeData theme(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: brand,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    );
    final dark = brightness == Brightness.dark;
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: dark
          ? const Color(0xff191720)
          : const Color(0xfff5f3fb),
      fontFamilyFallback: const ['Microsoft YaHei UI', 'PingFang SC'],
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 400),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderSide: BorderSide.none,
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: monitor,
    builder: (context, _) => MaterialApp(
      title: '清气 AirDesk',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN')],
      locale: const Locale('zh', 'CN'),
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      themeMode: ThemeMode.values.byName(monitor.prefs.theme),
      home: Dashboard(monitor),
    ),
  );
}

class Dashboard extends StatefulWidget {
  final Monitor monitor;
  const Dashboard(this.monitor, {super.key});
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  Monitor get m => widget.monitor;
  int index = 0, span = 0;
  bool exporting = false;
  String lastKey = '';
  late Series data;
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> configure() async {
    final result = await showDialog<Preferences>(
      context: context,
      builder: (_) => Settings(m.prefs),
    );
    if (result != null && mounted) m.apply(result);
  }

  void refresh() {
    final range = spans[span], end = m.now, start = end - range;
    final key = '${m.device}-$index-$range-$end-${m.prefs.limits}-${m.online}';
    if (key == lastKey) return;
    final dots = m.archive.series(m.device, index, start, end);
    data = Series(dots, start, end, index < 4 ? m.prefs.limits[index] : null);
    lastKey = key;
  }

  void message(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
        );
    }
  }

  Future<void> export() async {
    final id = m.device, now = m.now;
    if (!m.archive.hasData(id)) {
      message('暂无可导出的记录');
      return;
    }
    setState(() => exporting = true);
    try {
      final file = await getSaveLocation(
        suggestedName: 'AirDesk-$id-${at(now).toString().substring(0, 10)}.csv',
        acceptedTypeGroups: const [
          XTypeGroup(label: 'CSV', extensions: ['csv']),
        ],
      );
      if (file == null) return;
      if (!file.path.toLowerCase().endsWith('.csv')) {
        message('请选择 .csv 文件');
        return;
      }
      await m.archive.export(file.path, id, now);
      message('已导出设备 $id 的全部记录');
    } catch (e) {
      message('导出失败 · $e');
    } finally {
      if (mounted) setState(() => exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    refresh();
    final colors = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 650;
    final wide = size.width >= 840;
    final compact = size.height < 690;
    final margin = narrow
        ? 14.0
        : size.width < 1060
        ? 20.0
        : 28.0;
    final gap = compact ? 10.0 : 16.0;
    final tileHeight = wide ? (size.height * .166).clamp(100.0, 140.0) : 108.0;
    final active = m.alarm.active;
    final s = m.latest;
    final info = [
      if (m.error.isNotEmpty) m.error,
      if (active.isNotEmpty)
        '${active.map((i) => labels[i]).join("、")} 连续达到提醒值',
      if (s != null && s.uptime < 180) 'CO₂ 预热剩余 ${180 - s.uptime} 秒',
    ];
    final header = Row(
      children: [
        CustomPaint(
          painter: Petal(colors.primary),
          size: const Size.square(42),
          child: SizedBox.square(
            dimension: 42,
            child: Icon(Icons.air_rounded, color: colors.onPrimary, size: 26),
          ),
        ),
        const SizedBox(width: 10),
        const Text(
          '清气',
          style: TextStyle(
            fontSize: 23,
            fontWeight: FontWeight.w900,
            letterSpacing: 1,
          ),
        ),
        if (!narrow)
          Padding(
            padding: const EdgeInsets.only(left: 10, top: 4),
            child: Text(
              'AirDesk',
              style: TextStyle(
                fontSize: 17,
                color: colors.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        const Spacer(),
        if (!narrow) ...[status(colors), const SizedBox(width: 16)],
        FilledButton.tonalIcon(
          onPressed: exporting ? null : export,
          icon: const Icon(Icons.table_view_rounded, size: 19),
          label: Text(exporting ? '导出中…' : '导出 CSV'),
        ),
        const SizedBox(width: 6),
        IconButton(
          tooltip: '连接与偏好',
          onPressed: configure,
          icon: const Icon(Icons.tune_rounded),
        ),
      ],
    );
    final hero = HeroPanel(m, index, configure);
    final cards = LayoutBuilder(
      builder: (context, c) {
        final count = !wide && c.maxWidth < 485 ? 2 : 3;
        return Wrap(
          spacing: 9,
          runSpacing: 9,
          children: [
            for (int i = 0; i < 6; i++)
              SizedBox(
                width: (c.maxWidth - (count - 1) * 9) / count,
                height: tileHeight,
                child: Tile(
                  i,
                  s?.values[i],
                  active.contains(i),
                  i == index,
                  () => setState(() => index = i),
                ),
              ),
          ],
        );
      },
    );
    final readings = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (narrow)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: status(colors),
            ),
          ),
        if (info.isNotEmpty)
          Container(
            margin: EdgeInsets.only(bottom: gap),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: active.isNotEmpty || m.error.isNotEmpty
                  ? colors.errorContainer
                  : colors.secondaryContainer,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Text(info.join('     ·     ')),
          ),
        if (wide)
          Row(
            children: [
              Expanded(
                flex: 40,
                child: SizedBox(height: tileHeight * 2 + 9, child: hero),
              ),
              const SizedBox(width: 14),
              Expanded(flex: 60, child: cards),
            ],
          )
        else ...[
          SizedBox(height: 198, child: hero),
          const SizedBox(height: 12),
          cards,
        ],
        SizedBox(height: gap),
      ],
    );
    final history = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Trend(data, index, span, (n) => setState(() => span = n)),
        ),
        SizedBox(height: compact ? 6 : 10),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 20,
          runSpacing: 6,
          children: [
            Text(
              'BRY88AB151K${s != null && s.model != "-" ? "   ·   PM${s.model}" : ""}${m.device.isNotEmpty ? "   ·   ${m.device}" : ""}',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
            Text(
              m.online
                  ? '每 5 秒采样   ·   记录保存在本机'
                  : switch (m.prefs.source) {
                      'ble' => '正在监听蓝牙广播，主板开机约 1 分钟后开始发送',
                      'mqtt' => '等待 MQTT 实时消息',
                      _ => '同一局域网自动发现   ·   可在设置中指定 IPv4',
                    },
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ],
        ),
        SizedBox(height: compact ? 7 : 12),
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1516),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: margin,
                    vertical: compact ? 7 : 13,
                  ),
                  child: header,
                ),
                Expanded(
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(
                      context,
                    ).copyWith(scrollbars: false),
                    child: Scrollbar(
                      controller: scroll,
                      thumbVisibility: true,
                      child: CustomScrollView(
                        controller: scroll,
                        physics: const ClampingScrollPhysics(),
                        slivers: [
                          SliverPadding(
                            padding: EdgeInsets.symmetric(horizontal: margin),
                            sliver: SliverToBoxAdapter(child: readings),
                          ),
                          // Measure the header, alerts and cards first. Only scroll when
                          // the remaining space cannot hold a readable plot and footer.
                          SliverPadding(
                            padding: EdgeInsets.symmetric(horizontal: margin),
                            sliver: SliverFillRemaining(
                              hasScrollBody: false,
                              child: history,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget status(ColorScheme colors) {
    final connection = m.online
        ? '已连接  ${m.host}'
        : m.host.isNotEmpty
        ? '离线 · 正在重连'
        : '搜索设备中';
    final text = m.prefs.quiet ? '$connection  ·  免打扰' : connection;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: m.online ? const Color(0xff18a67e) : const Color(0xffda8425),
          ),
        ),
        const SizedBox(width: 7),
        Text(
          text,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: colors.onSurfaceVariant,
            fontSize: 13,
          ),
        ),
      ],
    );
  }
}

class HeroPanel extends StatelessWidget {
  final Monitor m;
  final int index;
  final VoidCallback configure;
  const HeroPanel(this.m, this.index, this.configure, {super.key});
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final alert = m.alarm.active.contains(index);
    final s = m.latest;
    final value = s?.values[index];
    final ink = dark ? const Color(0xfff2ecff) : const Color(0xff36255e);
    final hint = m.online ? '实时读数' : '设备未连接';
    return ClipRRect(
      borderRadius: BorderRadius.circular(36),
      child: ColoredBox(
        color: dark ? const Color(0xff40336d) : const Color(0xffe3daff),
        child: CustomPaint(
          painter: Landscape(dark, alert, !m.online),
          child: LayoutBuilder(
            builder: (context, c) {
              final small = c.maxHeight < 240;
              return Padding(
                padding: EdgeInsets.fromLTRB(
                  small ? 22 : 28,
                  small ? 19 : 25,
                  c.maxWidth * .39,
                  0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(symbols[index], color: ink, size: 21),
                        const SizedBox(width: 7),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '${labels[index]}  ·  $hint',
                              style: TextStyle(
                                fontSize: 15,
                                color: ink,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    SizedBox(
                      height: small ? 76 : 98,
                      child: FittedBox(
                        alignment: Alignment.centerLeft,
                        fit: BoxFit.scaleDown,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 280),
                              switchInCurve: Curves.easeOutCubic,
                              child: Text(
                                number(value, index),
                                key: ValueKey((index, value)),
                                style: TextStyle(
                                  color: ink,
                                  fontSize: 86,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -3.4,
                                  height: 1.1,
                                ),
                              ),
                            ),
                            const SizedBox(width: 9),
                            Text(
                              units[index],
                              style: TextStyle(
                                fontSize: 20,
                                color: ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (m.online)
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            vertical: 7,
                            horizontal: 13,
                          ),
                          decoration: BoxDecoration(
                            color: alert
                                ? const Color(0xffffc9b3)
                                : dark
                                ? const Color(0xff574986)
                                : const Color(0xfff7f3ff),
                            borderRadius: BorderRadius.circular(28),
                          ),
                          child: Text(
                            value == null
                                ? '等待有效读数'
                                : alert
                                ? '达到提醒值'
                                : '${clock(s!.ts, seconds: true)} 更新',
                            style: TextStyle(
                              color: alert ? const Color(0xff7c260e) : ink,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      )
                    else
                      FilledButton.icon(
                        onPressed: configure,
                        icon: const Icon(Icons.router_outlined),
                        label: const Text('连接设置'),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class Tile extends StatefulWidget {
  final int i;
  final num? value;
  final bool alert, selected;
  final VoidCallback tap;
  const Tile(
    this.i,
    this.value,
    this.alert,
    this.selected,
    this.tap, {
    super.key,
  });
  @override
  State<Tile> createState() => _TileState();
}

class _TileState extends State<Tile> {
  bool hover = false;
  @override
  Widget build(BuildContext context) {
    final i = widget.i;
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final accent = widget.alert
        ? cs.error
        : dark
        ? tints[i]
        : accents[i];
    final selected = widget.selected;
    final tint = dark
        ? Color.alphaBlend(
            accents[i].withValues(alpha: .35),
            cs.surfaceContainerHigh,
          )
        : tints[i];
    final radius = BorderRadius.circular(
      selected
          ? 31
          : hover
          ? 20
          : 25,
    );
    return Semantics(
      button: true,
      selected: selected,
      child: MouseRegion(
        onEnter: (_) => setState(() => hover = true),
        onExit: (_) => setState(() => hover = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              width: 2,
              color: selected ? accent : Colors.transparent,
            ),
            color: widget.alert
                ? cs.errorContainer
                : selected
                ? tint
                : hover
                ? Color.lerp(cs.surface, tint, .5)
                : dark
                ? cs.surfaceContainerHigh
                : Colors.white,
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: radius,
              onTap: widget.tap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 15,
                  vertical: 13,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 260),
                          height: 32,
                          width: 32,
                          decoration: BoxDecoration(
                            color: selected ? accent : tint,
                            borderRadius: BorderRadius.circular(
                              selected ? 11 : 18,
                            ),
                          ),
                          child: Icon(
                            symbols[i],
                            size: 20,
                            color: selected
                                ? (dark ? cs.surface : Colors.white)
                                : accent,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              labels[i],
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        if (widget.alert || selected)
                          Icon(
                            widget.alert
                                ? Icons.notifications_active_rounded
                                : Icons.check_circle_rounded,
                            size: 17,
                            color: accent,
                          ),
                      ],
                    ),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(
                              number(widget.value, i),
                              style: TextStyle(
                                fontSize: 35,
                                height: 1.15,
                                letterSpacing: -1,
                                fontWeight: FontWeight.w700,
                                color: widget.alert ? cs.error : cs.onSurface,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Text(
                              units[i],
                              style: TextStyle(
                                color: cs.onSurfaceVariant,
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class Trend extends StatefulWidget {
  final Series data;
  final int index, span;
  final ValueChanged<int> choose;
  const Trend(this.data, this.index, this.span, this.choose, {super.key});
  @override
  State<Trend> createState() => _TrendState();
}

class _TrendState extends State<Trend> {
  double? pointer;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final d = widget.data;
    final i = widget.index;
    final color = dark ? tints[i] : accents[i];
    final dense = MediaQuery.sizeOf(context).width < 560;
    final compact = MediaQuery.sizeOf(context).height < 690;
    return Container(
      decoration: BoxDecoration(
        color: dark ? cs.surfaceContainer : Colors.white,
        borderRadius: BorderRadius.circular(31),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 14 : 25,
        vertical: compact ? 10 : 16,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 10,
            children: [
              Text(
                '${labels[i]} 趋势',
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 3,
                children: [
                  for (int n = 0; n < 3; n++)
                    Builder(
                      builder: (context) {
                        final selected = n == widget.span;
                        final shape = BorderRadius.horizontal(
                          left: Radius.circular(selected || n == 0 ? 24 : 6),
                          right: Radius.circular(selected || n == 2 ? 24 : 6),
                        );
                        return Semantics(
                          selected: selected,
                          button: true,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 290),
                            curve: Curves.easeOutBack,
                            decoration: BoxDecoration(
                              borderRadius: shape,
                              color: selected
                                  ? cs.primary
                                  : cs.surfaceContainerHigh,
                            ),
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: shape,
                                onTap: () => widget.choose(n),
                                child: Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: dense ? 10 : 16,
                                    vertical: 10,
                                  ),
                                  child: Text(
                                    const ['30 分钟', '6 小时', '24 小时'][n],
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: selected
                                          ? cs.onPrimary
                                          : cs.onSurfaceVariant,
                                      fontWeight: selected
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 20,
            runSpacing: 6,
            children: [
              if (d.count > 0)
                for (final (label, value) in [
                  ('平均', d.total / d.count),
                  ('最低', d.low),
                  ('最高', d.high),
                ])
                  Text.rich(
                    TextSpan(
                      text: '$label  ',
                      children: [
                        TextSpan(
                          text: number(value, i),
                          style: TextStyle(
                            color: cs.onSurface,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
                  ),
              if (d.limit != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (int k = 0; k < 3; k++)
                      Container(
                        margin: const EdgeInsets.only(right: 3),
                        width: 5,
                        height: 1.5,
                        color: cs.error.withValues(alpha: .72),
                      ),
                    const SizedBox(width: 4),
                    Text(
                      '提醒值 ${d.limit} ${units[i]}',
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: compact ? 132 : 156),
              child: d.count == 0
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.show_chart_rounded,
                            size: 36,
                            color: cs.outline,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '此时段暂无有效读数',
                            style: TextStyle(color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                    )
                  : MouseRegion(
                      cursor: SystemMouseCursors.precise,
                      onHover: (e) =>
                          setState(() => pointer = e.localPosition.dx),
                      onExit: (_) => setState(() => pointer = null),
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: Plot(d, i, color, cs, pointer),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
