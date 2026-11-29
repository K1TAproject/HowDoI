import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:howdoi/home.dart';
import 'package:howdoi/main.dart';
import 'package:howdoi/store.dart';
import 'package:howdoi/sync.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'core_test.dart' show tripData, itemData;

void main() {
  setUpAll(tz.initializeTimeZones);
  test('startup date boundaries, overlap, gaps, undated and no data', () {
    final s = Store(':memory:');
    addTearDown(s.dispose);
    expect(startupDestination(s, DateTime(2026, 12, 1)), (null, 0, true));
    final trip = s.save('trip', {...tripData(), 'start': '2026-12-30'});
    s.save('item', itemData(trip.id, '第三天', day: 3));
    final before = s.export();
    expect(startupDestination(s, DateTime(2026, 12, 30)).$1!.id, trip.id);
    expect(startupDestination(s, DateTime(2026, 12, 30)).$2, 1);
    expect(startupDestination(s, DateTime(2026, 12, 31)).$2, 2);
    expect(startupDestination(s, DateTime(2027, 1, 1)).$2, 3);
    expect(startupDestination(s, DateTime(2027, 1, 2)).$3, true);
    expect(startupDestination(s, DateTime(2026, 12, 29)).$3, true);
    expect(s.export(), before);
    final overlap = s.save('trip', {...tripData(), 'start': '2026-12-31'});
    s.save('item', itemData(overlap.id, '重叠'));
    expect(
      startupDestination(s, DateTime(2026, 12, 31)).$1!.id,
      s.trips.first.id,
    );
    s.save('trip', {...tripData(), 'start': ''});
    expect(startupDestination(s, DateTime(2026, 12, 31)).$1!.id, overlap.id);
    expect(
      startupDestination(s, DateTime(2027, 2, 1)).$1!.id,
      s.trips.first.id,
    );
  });
  testWidgets('today in a gap opens that day without creating it', (t) async {
    final s = Store(':memory:');
    final sync = SyncService(s, host: false);
    final now = DateTime.now();
    final start = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(const Duration(days: 1));
    final date =
        '${start.year}-${start.month.toString().padLeft(2, '0')}-${start.day.toString().padLeft(2, '0')}';
    final trip = s.save('trip', {...tripData(), 'start': date});
    s.save('item', itemData(trip.id, '第三天行程', day: 3));
    final before = s.export();
    await t.pumpWidget(HowDoI(store: s, sync: sync));
    await t.pumpAndSettle();
    expect(find.textContaining('第 2 天'), findsWidgets);
    expect(find.text('还没有安排，添加第一站吧。'), findsOneWidget);
    expect(s.visibleDays(trip.id), [3]);
    expect(s.export(), before);
    await t.pumpWidget(const SizedBox());
    sync.dispose();
    s.dispose();
  });
  testWidgets(
    'out of range opens first overview regardless of saved selection',
    (t) async {
      final s = Store(':memory:');
      final sync = SyncService(s, host: false);
      final old = s.save('trip', {...tripData(), 'start': '2000-01-01'});
      s.save('item', itemData(old.id, '旧行程'));
      final first = s.save('trip', {
        ...tripData(),
        'name': '第一旅行',
        'start': '',
      });
      s.setSetting('selectedTrip', old.id);
      s.setSetting('selectedDay', '99');
      final before = s.export();
      await t.pumpWidget(HowDoI(store: s, sync: sync));
      await t.pumpAndSettle();
      expect(find.text('第一旅行'), findsWidgets);
      expect(find.text('行程动向'), findsOneWidget);
      expect(s.export(), before);
      expect(s.trips.first.id, first.id);
      await t.pumpWidget(const SizedBox());
      sync.dispose();
      s.dispose();
    },
  );
}
