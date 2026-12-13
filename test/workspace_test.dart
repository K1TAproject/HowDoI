import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:howdoi/main.dart';
import 'package:howdoi/store.dart';
import 'package:howdoi/sync.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'core_test.dart' show tripData, itemData;
import 'v020_test.dart' show cost, prep;

void main() {
  setUpAll(tz.initializeTimeZones);
  testWidgets('Windows preview constrains both pages and the editor', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 960);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final s = Store(':memory:');
    final sync = SyncService(s, host: false);
    final trip = s.save('trip', {
      ...tripData(),
      'start': '2020-01-01',
      'preparations': [
        prep(costs: [cost('visa', '125')]),
      ],
    });
    s.save('item', itemData(trip.id, '港口'));
    await t.pumpWidget(HowDoI(store: s, sync: sync, phonePreview: true));
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(Scaffold)), const Size(390, 844));
    expect(find.text('CNY 125.00'), findsOneWidget);
    await t.tap(find.text('准备'));
    await t.pumpAndSettle();
    expect(find.text('签证'), findsOneWidget);
    expect(find.textContaining('CNY 125.00'), findsNothing);
    await t.tap(find.text('行程'));
    await t.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    await t.tap(find.text('港口'));
    await t.pumpAndSettle();
    expect(find.text('编辑行程'), findsOneWidget);
    expect(t.getSize(find.byType(Scaffold).last).width, 390);
    await t.pumpWidget(const SizedBox());
    sync.dispose();
    s.dispose();
  }, skip: !Platform.isWindows);

  for (final width in [320, 390, 800, 900, 1100, 1440, 1920]) {
    testWidgets('Workspace preserves sparse trip and routes at $width', (
      t,
    ) async {
      final phone = width < 800;
      debugDefaultTargetPlatformOverride = phone
          ? TargetPlatform.android
          : TargetPlatform.windows;
      t.view.physicalSize = Size(width.toDouble(), 760);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final s = Store(':memory:');
      final sync = SyncService(s, host: false);
      final trip = s.save('trip', {
        ...tripData(),
        'name': '冰岛环岛长途自驾旅行计划跨年行程',
        'start': '2020-12-30',
      });
      s.save('item', {
        ...itemData(trip.id, '第一站', type: '交通/移动'),
        'fields': {'mode': '自驾'},
      });
      s.save('item', itemData(trip.id, '第三站', day: 3));
      final before = s.export();
      await t.pumpWidget(HowDoI(store: s, sync: sync));
      await t.pumpAndSettle();
      expect(find.text('行程动向'), findsOneWidget);
      Future<void> tap(Finder finder) async {
        await t.tap(finder);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      expect(find.text('预算'), findsNothing);
      expect(find.text('预计预算 · 原币种').hitTestable(), findsOneWidget);
      expect(
        t.getTopLeft(find.text('预计预算 · 原币种')).dy,
        lessThan(t.getTopLeft(find.text('行程动向')).dy),
      );
      for (final label in ['行程', '准备', '总览']) {
        expect(find.byTooltip(label), findsNothing);
      }
      if (!phone) {
        final tab = find.ancestor(
          of: find.text('行程'),
          matching: find.bySubtype<TextButton>(),
        );
        expect(t.getCenter(tab).dx, closeTo(width / 2, 1));
        expect(
          find.byIcon(Icons.calendar_today_outlined),
          findsNWidgets(2),
        ); // Tab + overview count.
      }
      await tap(find.text('行程'));
      expect(find.byIcon(Icons.directions_car_outlined), findsOneWidget);
      expect(find.textContaining('按时间规划'), findsNothing);
      expect(find.text('第一站'), findsOneWidget);
      if (phone) {
        await tap(find.byTooltip('下一天'));
      } else {
        await tap(find.text('1月1日 · 周五'));
      }
      expect(find.text('第三站'), findsOneWidget);
      await tap(find.text('地图'));
      await tap(phone ? find.byTooltip('上一天') : find.text('12月30日 · 周三'));
      expect(find.byKey(ValueKey('map:${trip.id}:1')), findsOneWidget);
      await tap(phone ? find.byTooltip('下一天') : find.text('1月1日 · 周五'));
      expect(find.byKey(ValueKey('map:${trip.id}:3')), findsOneWidget);
      await tap(find.text('路书'));
      await tap(find.text('第三站'));
      expect(find.text('编辑行程'), findsOneWidget);
      expect(find.text('旅行日'), width >= 1100 ? findsOneWidget : findsNothing);
      await tap(find.byTooltip('关闭'));
      if (phone) {
        await tap(find.byTooltip('上一天'));
      }
      await tap(find.text('总览'));
      expect(find.text('暂无预算条目'), findsOneWidget);
      expect(s.visibleDays(trip.id), [1, 3]);
      expect(s.export(), before);
      await t.pumpWidget(const SizedBox());
      sync.dispose();
      s.dispose();
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
