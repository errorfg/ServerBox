import 'dart:math' as math;

import 'package:fl_lib/fl_lib.dart';
import 'package:material_ui/material_ui.dart';
import 'package:server_box/core/extension/context/locale.dart';
import 'package:server_box/data/model/app/scripts/cmd_types.dart';
import 'package:server_box/data/model/server/dist.dart';
import 'package:server_box/data/provider/server/metric.dart';
import 'package:server_box/data/provider/server/reading_fmt.dart';
import 'package:server_box/data/provider/server/single.dart';
import 'package:server_box/view/page/server/card/name_hero.dart';
import 'package:server_box/view/page/server/card/style.dart';
import 'package:server_box/view/widget/dist_icon.dart';
import 'package:server_box/view/widget/status/status_shell.dart';

/// A compact overview of a live server. The surrounding ServerCard owns
/// selection, opening the detail page, long presses and connection controls.
class ServerMetricsCard extends StatelessWidget {
  const ServerMetricsCard({
    super.key,
    required this.srv,
    required this.heroName,
    this.selected,
    this.highlighted = false,
  });

  final ServerState srv;
  final bool heroName;
  final bool? selected;
  final bool highlighted;

  static const radius = BorderRadius.all(Radius.circular(17));

  static double _scale(BuildContext context) =>
      (MediaQuery.textScalerOf(context).scale(12) / 12).clamp(1.0, 1.5);

  static double heightOf(BuildContext context) => 31 + 146 * _scale(context);

  @override
  Widget build(BuildContext context) {
    final s = srv.status;
    final h = s.history;
    final p = _Palette(Theme.of(context).brightness == Brightness.dark);
    final accent = p.accent(s.dist);
    final factor = _scale(context);
    final (read, write) = s.diskIO.allSpeedBytes;
    final disk = s.diskUsage;
    final cores = s.cpu.coresCount;
    final mem = s.mem.usedPercent;
    final base = p.dark ? const Color(0xff0e1521) : const Color(0xfff1f6fd);
    final edge = highlighted || selected == true ? accent : p.edge;
    return SizedBox(
      height: heightOf(context),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: edge, width: selected == true ? 1.6 : 1),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: const Alignment(0.62, 0.65),
            colors: [
              Color.alphaBlend(accent.withValues(alpha: p.dark ? 0.16 : 0.10), base),
              base,
            ],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(11),
          child: Column(
            children: [
              SizedBox(height: 40 * factor, child: _header(context, p, accent)),
              const SizedBox(height: 9),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _gauge(
                      context,
                      p,
                      'CPU',
                      s.cpu.usedPercent(),
                      cores > 0 ? '$cores ${l10n.cores}' : '—',
                    ),
                    const SizedBox(width: 6),
                    _gauge(
                      context,
                      p,
                      libL10n.memory,
                      mem == null ? null : mem * 100,
                      s.mem.total > 0 ? s.mem.total.kb2Str : '—',
                    ),
                    const SizedBox(width: 6),
                    _gauge(
                      context,
                      p,
                      libL10n.disk,
                      disk == null || disk.size <= BigInt.zero ? null : disk.usedPercent,
                      disk == null || disk.size <= BigInt.zero ? '—' : disk.size.kb2Str,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 19,
                      child: Column(
                        children: [
                          _rates(
                            p,
                            libL10n.network,
                            s.netSpeed.speedInBytesOf(),
                            s.netSpeed.speedOutBytesOf(),
                            h.netRxSnapshot,
                            h.netTxSnapshot,
                          ),
                          const SizedBox(height: 6),
                          _rates(p, 'I/O', read, write, h.diskReadSnapshot, h.diskWriteSnapshot),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, _Palette p, Color accent) {
    final s = srv.status;
    final os = s.more[StatusCmdType.sys]?.trim();
    final up = _uptime(s.more[StatusCmdType.uptime]);
    final temp = hottestSensor(s)?.$2;
    final mark = distIconOf(s.dist, size: 25);
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          if (selected case final checked?) ServerCardCheck(selected: checked),
          if (mark != null) ...[
            Container(
              width: 39,
              height: 39,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: accent.withValues(alpha: p.dark ? 0.15 : 0.10),
                border: Border.all(color: accent.withValues(alpha: 0.24)),
              ),
              child: IconTheme(
                data: IconThemeData(color: accent),
                child: mark,
              ),
            ),
            const SizedBox(width: 9),
          ],
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: ServerNameHero(
                    id: srv.spi.id,
                    enabled: heroName,
                    child: Text(
                      srv.spi.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _style(15, p.ink, FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Semantics(
                      label: l10n.online,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: p.green, shape: BoxShape.circle),
                        child: const SizedBox.square(dimension: 6),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        os == null || os.isEmpty ? s.dist?.name ?? l10n.online : os,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _style(11, p.soft),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 5),
          if (temp != null || up.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .365),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (temp != null && temp.isFinite)
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.thermostat_rounded, size: 16, color: p.temperature(temp)),
                            Text(
                              ReadingFmt.temp(temp),
                              style: _style(13, p.temperature(temp), FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (temp != null && up.isNotEmpty) const SizedBox(height: 4),
                  if (up.isNotEmpty) Flexible(child: _fit('${libL10n.uptime} $up', 10.5, p.soft)),
                ],
              ),
            ),
          const SizedBox(width: 7),
          DecoratedBox(
            decoration: BoxDecoration(color: p.tile, shape: BoxShape.circle),
            child: Icon(Icons.chevron_right_rounded, size: 19, color: p.soft),
          ),
        ],
      ),
    );
  }

  Widget _gauge(BuildContext context, _Palette p, String label, double? value, String caption) {
    final pct = value != null && value.isFinite ? value.clamp(0.0, 100.0) : null;
    final text = pct == null ? '—' : '${pct.round()}%';
    final tint = pct == null ? p.soft : p.usage(pct);
    return Expanded(
      flex: 10,
      child: Semantics(
        label: '$label  $text  $caption',
        excludeSemantics: true,
        child: DecoratedBox(
          decoration: p.panel,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
            child: Column(
              children: [
                _fit(label, 11, p.soft),
                const SizedBox(height: 5),
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: Stack(
                        fit: StackFit.expand,
                        alignment: Alignment.center,
                        children: [
                          TweenAnimationBuilder<double>(
                            tween: Tween<double>(end: (pct ?? 0) / 100),
                            duration: pct == null
                                ? Duration.zero
                                : context.motion(const Duration(milliseconds: 360)),
                            curve: Curves.easeOutCubic,
                            builder: (_, fraction, _) =>
                                CustomPaint(painter: _RingPainter(fraction, tint, p.dark)),
                          ),
                          FractionallySizedBox(
                            widthFactor: .72,
                            heightFactor: .60,
                            child: Center(child: _fit(text, 15, tint, weight: FontWeight.w600)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                _fit(caption, 10.5, p.ink),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _rates(
    _Palette p,
    String label,
    double? inbound,
    double? outbound,
    List<double?> incoming,
    List<double?> outgoing,
  ) {
    const tail = 20;
    var peak = 1.0;
    for (final series in [incoming, outgoing]) {
      for (var i = math.max(0, series.length - tail); i < series.length; i++) {
        final value = series[i];
        if (value != null && value.isFinite && value > peak) peak = value;
      }
    }
    final rx = ReadingFmt.rate(inbound);
    final tx = ReadingFmt.rate(outbound);
    final io = label == 'I/O';
    return Expanded(
      child: Semantics(
        label: '$label  ${io ? l10n.read : '↓'} $rx  ${io ? l10n.write : '↑'} $tx',
        excludeSemantics: true,
        child: DecoratedBox(
          decoration: p.panel,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  flex: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _fit(label, 11, p.soft, weight: FontWeight.w600)),
                      Expanded(child: _rate(rx, p.green, Icons.south_rounded, p.ink)),
                      Expanded(child: _rate(tx, p.blue, Icons.north_rounded, p.ink)),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  flex: 4,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 1),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        for (final (series, color) in [(incoming, p.green), (outgoing, p.blue)])
                          MiniSparkline(
                            samples: series,
                            color: color,
                            maxSamples: tail,
                            ceiling: peak * 1.12,
                            fill: true,
                            strokeWidth: 1.65,
                            showEndDot: true,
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
    );
  }
}

TextStyle _style(double size, Color color, [FontWeight weight = FontWeight.w500]) => TextStyle(
  fontSize: size,
  height: 1.12,
  color: color,
  fontWeight: weight,
  fontFeatures: kTabularFigures,
);

Widget _fit(String value, double size, Color color, {FontWeight weight = FontWeight.w500}) => FittedBox(
  fit: BoxFit.scaleDown,
  child: Text(value, maxLines: 1, style: _style(size, color, weight)),
);

Widget _rate(String rate, Color tint, IconData icon, Color ink) => FittedBox(
  fit: BoxFit.scaleDown,
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 12, color: tint),
      const SizedBox(width: 2),
      Text(rate, style: _style(10, ink)),
    ],
  ),
);

String _uptime(String? raw) {
  if (raw == null) return '';
  return raw
      .trim()
      .replaceFirst(RegExp(r'^up\s+'), '')
      .replaceAll(RegExp(r'\s+days?,?\s*'), 'd ')
      .replaceAllMapped(RegExp(r'\b(\d+):(\d\d)\b'), (m) => '${m[1]}h ${int.parse(m[2]!)}m')
      .trim();
}

class _Palette {
  const _Palette(this.dark);
  final bool dark;
  Color get ink => dark ? const Color(0xfff5f7fc) : const Color(0xff152137);
  Color get soft => dark ? const Color(0xffb1bbcc) : const Color(0xff52627a);
  Color get tile => dark ? const Color(0x0fffffff) : const Color(0xc9ffffff);
  Color get edge => dark ? const Color(0x1fffffff) : const Color(0x19304768);
  Color get green => dark ? const Color(0xff31d79a) : const Color(0xff007b57);
  Color get blue => dark ? const Color(0xff50aeff) : const Color(0xff116bd5);
  Color get amber => dark ? const Color(0xffffb136) : const Color(0xffaf5b00);
  Color get red => dark ? const Color(0xffff5269) : const Color(0xffc12a48);
  Color usage(double pct) => pct >= kServerAlertPercent
      ? red
      : pct >= 70
      ? amber
      : green;
  Color temperature(double c) => c >= 80
      ? red
      : c >= 55
      ? amber
      : green;
  Color accent(Dist? os) => switch (os) {
    Dist.debian || Dist.raspbian => dark ? const Color(0xffff3a72) : const Color(0xffc72052),
    Dist.ubuntu || Dist.armbian => dark ? const Color(0xffff884b) : const Color(0xffc74e16),
    Dist.gentoo || Dist.centos => dark ? const Color(0xffbda3ff) : const Color(0xff7353c4),
    Dist.macos => dark ? const Color(0xffbdcdec) : const Color(0xff435c84),
    Dist.mint || Dist.opensuse || Dist.manjaro => green,
    Dist.arch || Dist.alpine => dark ? const Color(0xff32c2f9) : const Color(0xff0078af),
    _ => blue,
  };

  BoxDecoration get panel => BoxDecoration(
    color: tile,
    borderRadius: BorderRadius.circular(10),
    border: Border.all(color: edge, width: .75),
  );
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.fraction, this.color, this.dark);
  final double fraction;
  final Color color;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.shortestSide * .092;
    final radius = (size.shortestSide - width) / 2;
    if (radius <= 0) return;
    final center = size.center(Offset.zero);
    final paint = Paint()
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke
      ..color = color.withValues(alpha: dark ? .18 : .14);
    canvas.drawCircle(center, radius, paint);
    if (fraction > 0) {
      paint.color = color;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        -2 * math.pi * fraction,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.fraction != fraction || old.color != color || old.dark != dark;
}
