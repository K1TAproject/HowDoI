import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:howdoi/main.dart';
import 'package:howdoi/store.dart';
import 'package:howdoi/sync.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'core_test.dart' show tripData, itemData;

void main() {
  setUpAll(tz.initializeTimeZones);
  for (final width in [320, 390, 800, 1100, 1440]) {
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
      s.save('item', itemData(trip.id, '第一站'));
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

      await tap(find.text('行程'));
      expect(find.textContaining('按时间规划'), findsNothing);
      expect(find.text('第一站'), findsOneWidget);
      if (phone) {
        await tap(find.byTooltip('下一天'));
      } else {
        await tap(find.text('1月1日 · 周五'));
      }
      expect(find.text('第三站'), findsOneWidget);
      await tap(find.text('地图'));
      await tap(find.text('路书'));
      await tap(find.text('第三站'));
      expect(find.text('编辑行程'), findsOneWidget);
      expect(find.text('旅行日'), width >= 1100 ? findsOneWidget : findsNothing);
      await tap(find.byTooltip('关闭'));
      if (phone) {
        await tap(find.byTooltip('上一天'));
      }
      await tap(find.text('预算'));
      await tap(find.text('关闭'));
      expect(s.visibleDays(trip.id), [1, 3]);
      expect(s.export(), before);
      await t.pumpWidget(const SizedBox());
      sync.dispose();
      s.dispose();
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
