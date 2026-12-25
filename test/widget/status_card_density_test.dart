import 'package:fl_lib/fl_lib.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:server_box/core/extension/context/locale.dart';
import 'package:server_box/data/model/app/scripts/cmd_types.dart';
import 'package:server_box/data/model/server/server.dart';
import 'package:server_box/data/model/server/status/conn.dart';
import 'package:server_box/data/model/server/status/cpu.dart';
import 'package:server_box/data/model/server/status/disk.dart';
import 'package:server_box/data/model/server/status/memory.dart';
import 'package:server_box/data/model/server/status/net_speed.dart';
import 'package:server_box/data/model/server/status/status_history.dart';
import 'package:server_box/data/model/server/status/temp.dart';
import 'package:server_box/data/model/server/system.dart';
import 'package:server_box/data/provider/server/metric.dart';
import 'package:server_box/data/provider/server/single.dart';
import 'package:server_box/data/store/stores.dart';
import 'package:server_box/generated/l10n/l10n.dart';
import 'package:server_box/generated/l10n/l10n_en.dart';
import 'package:server_box/src/rust/api/bmc.dart';
import 'package:server_box/view/page/server/card/card.dart';
import 'package:server_box/view/page/server/card/metrics.dart';
import 'package:server_box/view/page/server/card/style.dart';
import 'package:server_box/view/page/server/tab/tab.dart';
import 'package:server_box/view/widget/status/density.dart';

import '../helpers/route_fixture.dart';
import '../helpers/test_db.dart';

void main() {
  setUp(() async {
    await openTestDb();
    Stores.setting.serverStatusUpdateInterval.put(0);
    Stores.setting.globeEnabled.put(false);
  });

  tearDown(() async {
    await closeTestDb();
  });

  ServerState sampledServer() {
    final status = ServerStatus(
      cpu: Cpus(),
      mem: const Memory(total: 1048576, free: 524288, avail: 524288),
      disk: [
        Disk(
          path: '/dev/sda1',
          mount: '/',
          usedPercent: 42,
          used: BigInt.from(4200000),
          size: BigInt.from(10000000),
          avail: BigInt.from(5800000),
        ),
      ],
      tcp: const Conn(maxConn: 0, fail: 0),
      netSpeed: NetSpeed(),
      swap: const Swap(total: 0, free: 0, cached: 0),
      temps: Temperatures()..setAll({'coretemp': 48.5}),
      system: SystemType.linux,
      diskIO: DiskIO(),
    )
      ..diskUsage = DiskUsage(
        used: BigInt.from(4200000),
        size: BigInt.from(10000000),
      );
    status.more[StatusCmdType.uptime] = 'up 5 days';
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < 6; i++) {
      status.history.add(
        StatusHistorySample(
          timeMs: now - (6 - i) * 3000,
          cpu: 24.0 + i * 3,
          mem: 50.0,
        ),
      );
    }
    return ServerState(
      spi: seedSshServer(id: 's1', name: 'h13-epyc', host: '10.0.0.1', user: 'root'),
      status: status,
      conn: ServerConn.finished,
    );
  }

  testWidgets('ServerCard renders cleanly across all densities and widths', (
    tester,
  ) async {
    final srv = sampledServer();
    for (final density in const [
      ServerListDensity.cards,
      ServerListDensity.rows,
      ServerListDensity.grid,
      ServerListDensity.metrics,
    ]) {
      for (final width in const [390.0, 900.0]) {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        ServerMetricKind? promoted;
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              localizationsDelegates: const [...appLocalizationsDelegates],
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: ServerCard(
                  srv: srv,
                  promoted: null,
                  onPromote: (k) => promoted = k,
                  onToggleExpanded: () {},
                  onTap: () {},
                  density: density,
                  pageWidth: width,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('h13-epyc'), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason: '${density.name} @ $width',
        );
        if (density == ServerListDensity.cards) {
          await tester.tap(find.text(shortMetricName(libL10n.memory)));
          expect(promoted, ServerMetricKind.mem);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }
  });

  test('metrics is explicit and stays scoped to its tag', () {
    final original = ServerDensityPref.of('other');
    ServerDensityPref.put('lab', ServerListDensity.metrics);
    expect(ServerDensityPref.of('lab'), ServerListDensity.metrics);
    expect(ServerDensityPref.of('other'), original);
    for (final count in [1, 14, 100]) {
      expect(ServerListDensity.autoFor(count, viewport: const Size(375, 700), folded: true),
          isNot(ServerListDensity.metrics));
    }
  });

  testWidgets('metrics keeps independent rates, capacity and load colours on a small screen', (
    tester,
  ) async {
    final srv = sampledServer();
    final s = srv.status;
    s.more[StatusCmdType.sys] = 'Debian GNU/Linux 13';
    s.more[StatusCmdType.uptime] = '37 days, 19:48';
    s.mem = const Memory(total: 1048576, free: 262144, avail: 262144);
    s.diskUsage = DiskUsage(used: BigInt.from(900), size: BigInt.from(1000));
    for (final i in [0, 1]) {
      s.cpu.update([
        for (final name in ['cpu', 'cpu0', 'cpu1'])
          SingleCpuCore(name, i * 6, 0, 0, i * 94, 0, 0, 0),
      ]);
      s.netSpeed.update([NetSpeedPart('eth0', BigInt.from(i * 1024), BigInt.from(i * 2048), i + 10)]);
      s.diskIO.update([DiskIOPiece(dev: 'sda', sectorsRead: 6 * i, sectorsWrite: 8 * i, time: i + 10)]);
    }
    s.history.add(StatusHistorySample(
      timeMs: DateTime.now().millisecondsSinceEpoch,
      netRx: 1024, netTx: 2048, diskRead: 3072, diskWrite: 4096,
    ));
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var taps = 0;
    var holds = 0;
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: ThemeData(brightness: brightness),
          localizationsDelegates: const [...appLocalizationsDelegates],
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.35)),
            child: Scaffold(
              body: ServerCard(
                srv: srv,
                promoted: null,
                onPromote: (_) {},
                onToggleExpanded: () {},
                onTap: () => taps++,
                onLongPress: () => holds++,
                density: ServerListDensity.metrics,
                pageWidth: 320,
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(ServerMetricsCard), findsOneWidget);
      expect(find.textContaining('37d 19h 48m'), findsOneWidget);
      expect(find.text('1 GB'), findsOneWidget);
      for (final k in [1, 2, 3, 4]) {
        expect(find.text('$k KB/s'), findsOneWidget);
      }
      final colors = {
        for (final label in ['6%', '75%', '90%']) tester.widget<Text>(find.text(label)).style?.color,
      };
      expect(colors, hasLength(3));
      final plots = tester.widgetList<MiniSparkline>(find.byType(MiniSparkline)).toList();
      expect(plots.map((p) => p.samples.last), [1024, 2048, 3072, 4096]);
      expect(plots[0].color, isNot(plots[1].color));
      expect(plots[0].ceiling, plots[1].ceiling);
      expect(plots[2].ceiling, plots[3].ceiling);
      await tester.tap(find.text('75%'));
      await tester.longPress(find.text('CPU'));
      expect(tester.takeException(), isNull);
    }
    expect(taps, 2);
    expect(holds, 2);
  });

  testWidgets('ServerPage updates live when switching grid focus', (
    tester,
  ) async {
    seedSshServer(
      id: 'srv-0',
      name: 'web-0',
      host: 'h0',
      user: 'u',
      autoConnect: false,
    );
    ServerDensityPref.put(TagSwitcher.kDefaultTag, ServerListDensity.grid);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: const [...appLocalizationsDelegates],
          supportedLocales: AppLocalizations.supportedLocales,
          builder: ResponsivePoints.builder,
          home: const ServerPage(),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Narrow 360px phone Grid focus bar renders without overflow.
    expect(tester.takeException(), isNull);

    // Grid focus bar updates the persisted metric.
    await tester.tap(
      find.descendant(
        of: find.byType(InkWell),
        matching: find.text(shortMetricName(libL10n.memory)),
      ).first,
    );
    await tester.pump();
    expect(ServerGridFocusPref.current, ServerGridFocusKind.mem);
    // The grid follows at once, before anything else rebuilds it.
    expect(
      tester.widget<ServerCard>(find.byType(ServerCard)).gridFocus,
      ServerGridFocusKind.mem,
    );
    final memChip = find.ancestor(
      of: find.text(shortMetricName(libL10n.memory)),
      matching: find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.selected != null,
      ),
    );
    expect(
      tester.widget<Semantics>(memChip.first).properties.selected,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Grid tiles collapse without telemetry and show Connect/Retry/Power On actions', (
    tester,
  ) async {
    final l10nEn = AppLocalizationsEn();
    final online = sampledServer();
    final disconnected = ServerState(
      spi: seedSshServer(id: 's-off', name: 'lkd', host: '10.0.0.2', user: 'root'),
      status: ServerStatus(
        cpu: Cpus(),
        mem: const Memory(total: 1, free: 1, avail: 1),
        disk: const [],
        tcp: const Conn(maxConn: 0, fail: 0),
        netSpeed: NetSpeed(),
        swap: const Swap(total: 0, free: 0, cached: 0),
        temps: Temperatures(),
        system: SystemType.linux,
        diskIO: DiskIO(),
      ),
      conn: ServerConn.disconnected,
    );
    final failed = disconnected.copyWith(
      spi: seedSshServer(id: 's-fail', name: 'lkd-wsl', host: '10.0.0.3', user: 'root'),
      conn: ServerConn.failed,
    );
    final bmcOff = disconnected.copyWith(
      spi: seedSshServer(id: 's-bmc', name: 'lkd-win', host: '10.0.0.4', user: 'root'),
      conn: ServerConn.failed,
    );

    const tileWidth = 172.0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: const [...appLocalizationsDelegates],
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(400, 800),
              textScaler: TextScaler.linear(1.25),
            ),
            child: Scaffold(
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: tileWidth,
                    child: ServerCard(
                      srv: online,
                      promoted: null,
                      density: ServerListDensity.grid,
                      pageWidth: tileWidth,
                      onPromote: (_) {},
                      onToggleExpanded: () {},
                      onTap: () {},
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: ServerCard(
                      srv: disconnected,
                      promoted: null,
                      density: ServerListDensity.grid,
                      pageWidth: tileWidth,
                      onPromote: (_) {},
                      onToggleExpanded: () {},
                      onTap: () {},
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: ServerCard(
                      srv: failed,
                      promoted: null,
                      density: ServerListDensity.grid,
                      pageWidth: tileWidth,
                      onPromote: (_) {},
                      onToggleExpanded: () {},
                      onTap: () {},
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: ServerCard(
                      srv: bmcOff,
                      promoted: null,
                      density: ServerListDensity.grid,
                      pageWidth: tileWidth,
                      bmcPower: PowerState.off,
                      onBmcPowerOn: () {},
                      onPromote: (_) {},
                      onToggleExpanded: () {},
                      onTap: () {},
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: ServerCard(
                      srv: disconnected,
                      promoted: null,
                      density: ServerListDensity.grid,
                      selected: true,
                      pageWidth: tileWidth,
                      onPromote: (_) {},
                      onToggleExpanded: () {},
                      onTap: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final cards = find.byType(ServerCard);
    final onlineHeight = tester.getSize(cards.at(0)).height;
    final discHeight = tester.getSize(cards.at(1)).height;
    final failHeight = tester.getSize(cards.at(2)).height;
    final bmcOffHeight = tester.getSize(cards.at(3)).height;

    expect(discHeight, lessThan(onlineHeight));
    expect(failHeight, lessThan(onlineHeight));
    expect(bmcOffHeight, lessThan(onlineHeight));
    // Multi-select hides the tile action icon so only the unselected tile shows Connect.
    expect(find.bySemanticsLabel(l10nEn.connect), findsOneWidget);
    expect(find.bySemanticsLabel(libL10n.retry), findsOneWidget);
    expect(find.bySemanticsLabel(l10nEn.bmcPowerOnAction), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
