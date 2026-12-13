import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:howdoi/activity_picker.dart';
import 'package:howdoi/editors.dart';
import 'package:howdoi/main.dart';
import 'package:howdoi/model.dart';
import 'package:howdoi/planner.dart';
import 'package:howdoi/places.dart';
import 'package:howdoi/store.dart';
import 'package:howdoi/sync.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'core_test.dart' show tripData, itemData;
import 'v020_test.dart' show cost;

void main() {
  setUpAll(tz.initializeTimeZones);

  test(
    'all historical types import with the same fields and round-trip through sync',
    () {
      final db = Store(':memory:'), peer = Store(':memory:');
      addTearDown(db.dispose);
      addTearDown(peer.dispose);
      final trip = db.save('trip', tripData());
      for (final type in types) {
        db.save('item', {
          ...itemData(trip.id, type, type: type),
          'fields': {'custom': '保留', if (type == '市内交通') 'mode': '地铁'},
          'costs': [cost(type, '15')],
        });
      }
      final before = db.export();
      final choices = db.activityChoices(trip.id);
      expect(choices.ranked.first, ActivityKind.visit);
      expect(choices.groups.first, '交通');
      expect(db.export(), before);
      for (var version = 1; version <= 7; version++) {
        final imported = Store(':memory:');
        addTearDown(imported.dispose);
        final backup = jsonDecode(before)..['version'] = version;
        expect(imported.importCopy(decodeRecords(jsonEncode(backup))), 1);
        final rows = imported.items(imported.trips.single.id);
        expect(rows.map((r) => r.data['type']), unorderedEquals(types));
        for (final r in rows) {
          final original = db
              .items(trip.id)
              .singleWhere((x) => x.data['type'] == r.data['type']);
          expect(r.data['fields'], original.data['fields']);
          expect(r.data['costs'].single['amount'], '15');
        }
        final kinds = rows.map((r) => ActivityKind.of(r.data)).toList();
        expect(kinds.where((k) => k == ActivityKind.visit).length, 2);
        expect(
          kinds,
          containsAll([
            ActivityKind.drive,
            ActivityKind.transit,
            ActivityKind.taxi,
            ActivityKind.rental,
          ]),
        );
      }
      peer.merge(decodeRecords(db.export(sync: true), format: 'howdoi-sync'));
      expect(peer.activityChoices(trip.id).ranked, choices.ranked);
      expect(peer.activityChoices(trip.id).groups, choices.groups);
      for (final kind in ActivityKind.values) {
        final record = peer.save('item', {
          ...itemData(trip.id, kind.label, type: kind.type),
          'fields': {if (kind.mode.isNotEmpty) 'mode': kind.mode},
        });
        expect(ActivityKind.of(record.data), kind);
        expect(types, contains(kind.type));
      }
      db.merge(decodeRecords(peer.export(sync: true), format: 'howdoi-sync'));
      expect(
        db.items(trip.id).length,
        types.length + ActivityKind.values.length,
      );
    },
  );

  for (final width in [320.0, 1440.0]) {
    testWidgets(
      'two levels, back, custom mode, timetable and rental at $width',
      (t) async {
        t.view.physicalSize = Size(width, 760);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final db = Store(':memory:');
        addTearDown(db.dispose);
        final trip = db.save('trip', tripData());
        final original = db.save('item', {
          ...itemData(trip.id, '旧车程', type: '自驾'),
          'fields': {
            'origin': '甲',
            'destination': '乙',
            'distance': '180',
            'custom': '旧备注',
          },
          'costs': [cost('c', '75', category: '交通')],
        });
        final key = GlobalKey<ItemEditorState>();
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              platform: width < 800
                  ? TargetPlatform.android
                  : TargetPlatform.windows,
            ),
            home: Scaffold(
              body: ItemEditor(
                key: key,
                store: db,
                trip: trip,
                day: 1,
                item: original,
                onClose: () {},
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final editor = key.currentState!;
        expect(editor.value(), original.data);
        expect(find.text('交通 / 驾车'), findsOneWidget);
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        Future<void> open() async {
          final scroll = find
              .descendant(
                of: find.byType(ItemEditor),
                matching: find.byType(Scrollable),
              )
              .first;
          t.state<ScrollableState>(scroll).position.jumpTo(0);
          await t.pumpAndSettle();
          await tap(find.byTooltip('选择活动类型'));
        }

        Future<void> pick(String name) =>
            tap(find.byKey(ValueKey('kind:$name')));
        await open();
        expect(find.byKey(const ValueKey('kind:游览')), findsOneWidget);
        expect(find.text('游览/活动'), findsNothing);
        expect(find.text('铁路'), findsNothing);
        await pick('交通');
        expect(find.text('取车 / 还车'), findsOneWidget);
        await tap(find.byTooltip('返回活动类型'));
        await tap(find.byTooltip('关闭').last);
        expect(editor.value(), original.data);
        for (final kind in ActivityKind.values.where((k) => k.group == '交通')) {
          await open();
          await pick('交通');
          await pick(kind.label);
          expect(ActivityKind.of(editor.value()), kind);
          expect(editor.value()['costs'], original.data['costs']);
          expect(editor.value()['fields']['custom'], '旧备注');
          if (kind == ActivityKind.transfer) editor.field('mode').text = '雪地摩托';
          if (kind == ActivityKind.transit) {
            await tap(find.text('不指定'));
            await tap(find.text('地铁').last);
            expect(editor.value()['fields']['mode'], '地铁');
          }
          if (kind == ActivityKind.train) {
            expect(find.text('车次'), findsOneWidget);
          }
        }
        for (final entry in {'公共交通': '地铁', '其他交通': '雪地摩托'}.entries) {
          await open();
          await pick('交通');
          await pick(entry.key);
          expect(editor.value()['fields']['mode'], entry.value);
        }
        await open();
        await pick('交通');
        await pick('租车');
        expect(editor.value()['fields'].containsKey('mode'), isFalse);
        expect(find.text('取车地点'), findsOneWidget);
        expect(find.text('还车地点'), findsOneWidget);
        editor.draft['endDay'] = 4;
        expect(editor.save(), true);
        final first = db.timeline(trip.id, 1).single;
        final last = db.timeline(trip.id, 4).single;
        expect(first.prefix, '取车 · ');
        expect(last.prefix, '还车 · ');
        expect(mapVisits([first], daily: true).single.slot, 'origin');
        expect(mapVisits([last], daily: true).single.slot, 'destination');
        expect(first.item.id, last.item.id);
        expect(
          Budget(trip, db.items(trip.id)).byCurrency['CNY'],
          BigInt.from(7500),
        );
        await t.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'untimed cards show icons and scheduled or reserved times take precedence at $width',
      (t) async {
        t.view.physicalSize = Size(width, 1100);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final db = Store(':memory:');
        final sync = SyncService(db, host: false);
        final trip = db.save('trip', {...tripData(), 'start': '2020-01-01'});
        final entries = {
          for (final type in ['餐饮', '购物', '其他', '游览', '游览/活动', '出租车'])
            type: db.save('item', itemData(trip.id, type, type: type)),
        };
        for (final e in {
          'startTime': '11:10',
          'reservationTime': '12:20',
        }.entries) {
          db.save('item', {
            ...itemData(trip.id, '预定', type: '餐饮'),
            'fields': {e.key: e.value},
          });
        }
        await t.pumpWidget(HowDoI(store: db, sync: sync));
        await t.pumpAndSettle();
        await t.tap(find.text('行程'));
        await t.pumpAndSettle();
        for (final r in entries.values) {
          final card = find.byKey(ValueKey('card:${r.id}'));
          expect(
            find.descendant(
              of: card,
              matching: find.byIcon(activityIcon(ActivityKind.of(r.data))),
            ),
            findsOneWidget,
          );
        }
        expect(find.text('—'), findsNothing);
        expect(find.text('11:10'), findsOneWidget);
        expect(find.text('12:20'), findsOneWidget);
        expect(find.byIcon(Icons.restaurant_outlined), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        sync.dispose();
        db.dispose();
      },
    );
  }
}
