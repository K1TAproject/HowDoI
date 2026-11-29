import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:howdoi/main.dart';
import 'package:howdoi/home.dart';
import 'package:howdoi/app_theme.dart';
import 'package:howdoi/store.dart';
import 'package:howdoi/sync.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'core_test.dart' show tripData, itemData;

void main() {
  setUpAll(tz.initializeTimeZones);
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('appearance preserves draft and travel data $platform', (
      t,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      t.view.physicalSize = Size(
        platform == TargetPlatform.windows ? 1440 : 390,
        960,
      );
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final store = Store(':memory:');
      final sync = SyncService(store, host: false);
      final trip = store.save('trip', tripData());
      store.save('item', itemData(trip.id, '城市漫步'));
      final before = store.export();
      await t.pumpWidget(HowDoI(store: store, sync: sync));
      await t.pumpAndSettle();
      // These scenarios exercise the daily page; startup now defaults to overview outside a trip.
      await t.tap(find.text('每日行程'));
      await t.pumpAndSettle();
      await t.tap(find.text('城市漫步').first);
      await t.pumpAndSettle();
      final name = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '活动标题（可空）',
      );
      expect(name, findsOneWidget);
      await t.enterText(name, '未保存的城市漫步');
      if (platform == TargetPlatform.windows) {
        await t.tap(find.byTooltip('更多设置'));
        await t.pumpAndSettle();
        await t.tap(find.text('外观设置'));
        await t.pumpAndSettle();
        await t.tap(find.text('浅色'));
        await t.pumpAndSettle();
        expect(
          Theme.of(t.element(find.text('外观设置'))).brightness,
          Brightness.light,
        );
        await t.tap(find.text('完成'));
      } else {
        // A pushed editor remains alive when the root theme is rebuilt.
        t.widget<Home>(find.byType(Home, skipOffstage: false)).onThemeChanged!(
          ThemeMode.light,
        );
      }
      await t.pumpAndSettle();
      expect(store.setting('appearance'), 'light');
      expect(find.text('未保存的城市漫步'), findsOneWidget);
      expect(store.export(), before);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(HowDoI(store: store, sync: sync));
      await t.pumpAndSettle();
      // These scenarios exercise the daily page; startup now defaults to overview outside a trip.
      await t.tap(find.text('每日行程'));
      await t.pumpAndSettle();
      expect(
        Theme.of(t.element(find.byType(Scaffold).first)).brightness,
        Brightness.light,
      );
      expect(store.export(), before);
      await t.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
      sync.dispose();
      store.dispose();
    });
  }
  test('themes keep readable ink and one primary action accent', () {
    double ratio(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      return (x > y ? x + .05 : y + .05) / (x > y ? y + .05 : x + .05);
    }

    final light = appTheme(Brightness.light), dark = appTheme();
    expect(
      light.filledButtonTheme.style!.backgroundColor!.resolve({}),
      dark.filledButtonTheme.style!.backgroundColor!.resolve({}),
    );
    for (final theme in [light, dark]) {
      final c = theme.colorScheme;
      expect(ratio(c.onSurface, c.surface), greaterThanOrEqualTo(4.5));
      expect(
        ratio(c.onSurfaceVariant, c.surfaceContainer),
        greaterThanOrEqualTo(4.5),
      );
      expect(ratio(c.primary, c.surface), greaterThanOrEqualTo(4.5));
      final button = theme.filledButtonTheme.style!;
      expect(
        ratio(
          button.foregroundColor!.resolve({})!,
          button.backgroundColor!.resolve({})!,
        ),
        greaterThanOrEqualTo(4.5),
      );
    }
  });
}
