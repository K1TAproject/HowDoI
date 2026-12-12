import 'day_map.dart';
import 'places.dart';
import 'external_binding.dart';
import 'share_inbox.dart';
import 'dart:io';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'model.dart';
import 'store.dart';
import 'editors.dart';
import 'sync.dart';
import 'planner.dart';
import 'pickers.dart';
import 'updates.dart';
import 'day_actions.dart';
import 'preparations.dart';
import 'overview.dart';
import 'maps.dart';

// Calendar arithmetic uses UTC midnight to avoid local DST-length days.
(Record?, int, bool) startupDestination(Store store, DateTime now) {
  final today = DateTime.utc(now.year, now.month, now.day);
  for (final trip in store.trips) {
    final start = parseDate(trip.data['start']);
    final last = store.visibleDays(trip.id).lastOrNull;
    if (start == null || last == null) continue;
    final offset =
        today
            .difference(DateTime.utc(start.year, start.month, start.day))
            .inDays +
        1;
    if (offset >= 1 && offset <= last) return (trip, offset, false);
  }
  final first = store.trips.firstOrNull;
  return (
    first,
    first == null ? 0 : store.visibleDays(first.id).firstOrNull ?? 0,
    true,
  );
}

class Home extends StatefulWidget {
  final Store store;
  final SyncService sync;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeChanged;
  const Home({
    super.key,
    required this.store,
    required this.sync,
    this.themeMode = ThemeMode.light,
    this.onThemeChanged,
  });
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final scaffoldKey = GlobalKey<ScaffoldState>();
  String? tripId, editId;
  int day = 1;
  (String?, int)? startupDay;
  bool editing = false;
  bool preparing = false, editingPreparation = false;
  bool overview = false;
  bool expandedMap = false;
  bool? mapLayoutWide;
  GlobalKey<PreparationEditorState> preparationKey =
      GlobalKey<PreparationEditorState>();
  final preparationListKey = GlobalKey<PreparationListState>();
  bool showingUpdates = false;
  GlobalKey<ItemEditorState> editorKey = GlobalKey<ItemEditorState>();
  final expandedNotes = <String>{};
  static const windowChannel = MethodChannel('howdoi/window');
  Future<bool> leaveEditor({bool includeQuick = true}) async {
    if (!(await preparationKey.currentState?.mayLeave() ?? true)) return false;
    if (!(await editorKey.currentState?.mayLeave() ?? true)) return false;
    return !includeQuick ||
        (await preparationListKey.currentState?.mayLeave() ?? true);
  }

  Store get store => widget.store;
  @override
  void initState() {
    super.initState();
    store.db.execute(
      "DELETE FROM settings WHERE key LIKE 'mapSearch:%' OR key = 'mapSearchEndpoint'",
    );
    if (Platform.isAndroid) {
      MapShareInbox.instance.addListener(changed);
      MapShareInbox.instance.start();
    }
    final destination = startupDestination(store, DateTime.now());
    tripId = destination.$1?.id;
    day = destination.$2;
    overview = destination.$3;
    if (!overview) startupDay = (tripId, day);
    store.addListener(changed);
    widget.sync.addListener(changed);
    WidgetsBinding.instance.addObserver(this);
    windowChannel.setMethodCallHandler((call) async {
      if (call.method == 'requestClose') {
        return !showingUpdates && await leaveEditor();
      }
      throw MissingPluginException();
    });
  }

  @override
  void dispose() {
    MapShareInbox.instance.removeListener(changed);
    store.removeListener(changed);
    widget.sync.removeListener(changed);
    WidgetsBinding.instance.removeObserver(this);
    windowChannel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.sync.active =
        !showingUpdates &&
        (widget.sync.host || state == AppLifecycleState.resumed);
    if (widget.sync.active) widget.sync.tick();
  }

  void changed() {
    if (mounted) setState(() {});
  }

  Future<void> selectDay(int value) async {
    if (!await leaveEditor() || !mounted) return;
    setState(() {
      mapVisible = false;
      day = value;
      preparing = false;
      overview = false;
      editing = false;
    });
    store.setSetting('selectedDay', '$day');
    scaffoldKey.currentState?.closeDrawer();
  }

  Future<void> about() async {
    if (!await leaveEditor() || !mounted) return;
    if (!Platform.isWindows) {
      final version = await appVersion();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('关于 HowDoI'),
          content: Text('v${version.split('+').first}\n离线路书 · 与自己的电脑同步'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
      return;
    }
    setState(() => editing = false);
    showingUpdates = true;
    widget.sync.active = false;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => UpdateDialog(store: store, beforeInstall: leaveEditor),
      );
    } finally {
      showingUpdates = false;
      widget.sync.active = true;
    }
  }

  Future<void> selectTrip(Record trip) async {
    if (!await leaveEditor() || !mounted) return;
    setState(() {
      mapVisible = false;
      tripId = trip.id;
      preparing = false;
      overview = false;
      editing = false;
      final start = parseDate(trip.data['start']);
      final now = DateTime.now();
      final offset = start == null
          ? -1
          : DateTime(now.year, now.month, now.day).difference(start).inDays;
      final days = store.visibleDays(trip.id);
      day = days.contains(offset + 1) ? offset + 1 : days.firstOrNull ?? 0;
    });
    store.setSetting('selectedTrip', trip.id);
    store.setSetting('selectedDay', '$day');
    scaffoldKey.currentState?.closeDrawer();
  }

  Future<void> backup(Record? trip) async {
    try {
      final bytes = utf8.encode(store.export(trip: trip?.id));
      final result = await FilePicker.platform.saveFile(
        dialogTitle: '导出路书备份',
        fileName: 'HowDoI-${dateText(DateTime.now())}.json',
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: bytes,
      );
      if (result != null && mounted) notice(context, '备份已导出');
    } catch (e) {
      if (mounted) notice(context, '导出失败：$e');
    }
  }

  Future<void> importBackup() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (picked == null) return;
      final file = File(picked.files.single.path!);
      if (await file.length() > 20 * 1024 * 1024) {
        throw const FormatException('文件超过 20 MB');
      }
      final rows = decodeRecords(await file.readAsString());
      final count = rows.where((r) => r.kind == 'trip' && !r.deleted).length;
      if (mounted &&
          await confirm(
            context,
            '导入 $count 次旅行',
            '将创建独立副本，不覆盖现有旅行，也不导入设备配对信息。',
          )) {
        final n = store.importCopy(rows);
        if (mounted) notice(context, '已导入 $n 次旅行');
      }
    } catch (e) {
      if (mounted) notice(context, '未导入：$e');
    }
  }

  Future<void> sharedTarget() async {
    String? selectedTrip, selectedItem, selectedSlot;
    final pending = store.setting('pendingMapBinding');
    if (pending != null && pending.isNotEmpty) {
      final p = jsonDecode(pending) as Map;
      if (store.trips.any((t) => t.id == p['trip'])) selectedTrip = p['trip'];
      if (selectedTrip != null &&
          store.items(selectedTrip).any((r) => r.id == p['item'])) {
        selectedItem = p['item'];
      }
      if (selectedItem != null &&
          placeSlots(store.get(selectedItem)!.data).contains(p['slot'])) {
        selectedSlot = p['slot'];
      }
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('选择地图链接绑定目标'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '请重新确认目标。若应用曾被系统回收，未保存草稿无法恢复；这里只读取已保存行程，不会自动覆盖。没有行程时，请先创建行程后再绑定。',
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: selectedTrip,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: '旅行'),
                    items: [
                      for (final t in store.trips)
                        DropdownMenuItem(
                          value: t.id,
                          child: Text(t.data['name']),
                        ),
                    ],
                    onChanged: (v) => set(() {
                      selectedTrip = v;
                      selectedItem = null;
                      selectedSlot = null;
                    }),
                  ),
                  if (selectedTrip != null)
                    DropdownButtonFormField<String>(
                      key: ValueKey(selectedTrip),
                      initialValue: selectedItem,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '行程'),
                      items: [
                        for (final r in store.items(selectedTrip!))
                          DropdownMenuItem(
                            value: r.id,
                            child: Text(
                              '${r.data['name'] == '' ? r.data['type'] : r.data['name']} · 第 ${r.data['day']} 天',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) => set(() {
                        selectedItem = v;
                        selectedSlot = null;
                      }),
                    ),
                  if (selectedItem != null)
                    DropdownButtonFormField<String>(
                      key: ValueKey(selectedItem),
                      initialValue: selectedSlot,
                      decoration: const InputDecoration(labelText: '字段'),
                      items: [
                        for (final slot in placeSlots(
                          store.get(selectedItem!)!.data,
                        ))
                          DropdownMenuItem(
                            value: slot,
                            child: Text(
                              '${placeSlotLabel(slot)} · ${placeText(store.get(selectedItem!)!.data, slot)}',
                            ),
                          ),
                      ],
                      onChanged: (v) => set(() => selectedSlot = v),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: selectedSlot == null
                  ? null
                  : () => Navigator.pop(c, true),
              child: const Text('确认目标'),
            ),
          ],
        ),
      ),
    );
    if (accepted == true && mounted) {
      final item = store.get(selectedItem!), trip = store.get(selectedTrip!);
      if (item != null && trip != null && !item.deleted && !trip.deleted) {
        await openEditor(trip, item, false, bindingSlot: selectedSlot);
      }
    }
  }

  Future<void> openEditor(
    Record trip,
    Record? item,
    bool wide, {
    String? bindingSlot,
  }) async {
    if (!await leaveEditor() || !mounted) return;
    editingPreparation = false;
    editorKey = GlobalKey<ItemEditorState>();
    if (wide) {
      setState(() {
        editId = item?.id;
        editing = true;
      });
    } else {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (c) => PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) async {
              if (!didPop && await leaveEditor() && c.mounted) Navigator.pop(c);
            },
            child: Scaffold(
              body: SafeArea(
                child: ItemEditor(
                  key: editorKey,
                  store: store,
                  trip: trip,
                  day: day,
                  item: item,
                  bindingSlot: bindingSlot,
                  onClose: () => Navigator.pop(c),
                ),
              ),
            ),
          ),
        ),
      );
    }
  }

  Future<void> openPreparation(Record trip, String id, bool wide) async {
    if (!await leaveEditor() || !mounted) return;
    final current = store.get(trip.id)!;
    preparationKey = GlobalKey<PreparationEditorState>();
    editingPreparation = true;
    if (wide) {
      setState(() {
        editId = id;
        editing = true;
      });
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (c) => PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) async {
              if (!didPop && await leaveEditor() && c.mounted) Navigator.pop(c);
            },
            child: Scaffold(
              body: SafeArea(
                child: PreparationEditor(
                  key: preparationKey,
                  store: store,
                  trip: current,
                  id: id,
                  onClose: () => Navigator.pop(c),
                ),
              ),
            ),
          ),
        ),
      );
    }
  }

  Widget activeEditor(Record trip, {bool embeddedBinding = false}) =>
      editingPreparation
      ? PreparationEditor(
          key: preparationKey,
          store: store,
          trip: trip,
          id: editId!,
          onClose: () => setState(() => editing = false),
        )
      : ItemEditor(
          key: editorKey,
          embeddedBinding: embeddedBinding,
          store: store,
          trip: trip,
          day: day,
          item: editId == null ? null : store.get(editId!),
          onClose: () => setState(() => editing = false),
        );

  void showBudget(Record trip) {
    final b = Budget(trip, store.items(trip.id));
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('预计预算'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (b.byCurrency.isEmpty) const Text('尚无已填写金额的预算'),
                for (final currency in currencies.where(
                  b.byCurrency.containsKey,
                ))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(currency),
                    trailing: Text(
                      formatUnits(b.byCurrency[currency]!, digits(currency)),
                    ),
                  ),
                const SizedBox(height: 16),
                for (final category in categories.where(
                  b.byCategory.containsKey,
                )) ...[
                  Text(category, style: Theme.of(c).textTheme.titleMedium),
                  for (final currency in currencies.where(
                    b.byCategory[category]!.containsKey,
                  ))
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(currency),
                      trailing: Text(
                        formatUnits(
                          b.byCategory[category]![currency]!,
                          digits(currency),
                        ),
                      ),
                    ),
                ],
                Text('未估算：${b.unknown} 项'),
                const SizedBox(height: 8),

                TextButton(
                  onPressed: () async {
                    Navigator.pop(c);
                    if (!await leaveEditor() || !mounted) return;
                    setState(() {
                      overview = true;
                      preparing = false;
                      editing = false;
                    });
                  },
                  child: const Text('查看预算明细'),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> allocateHistory(Record trip) async {
    if (!await leaveEditor() || !mounted) return;
    setState(() => editing = false);
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) {
          final pending = store
              .items(trip.id)
              .where((r) => r.data['day'] == 0)
              .toList();
          return AlertDialog(
            title: const Text('为历史行程分配日期'),
            content: SizedBox(
              width: 480,
              height: 340,
              child: pending.isEmpty
                  ? const Center(child: Text('已全部分配，原有资料和预算均已保留。'))
                  : ListView(
                      children: [
                        for (final item in pending)
                          ListTile(
                            title: Text(itemTitle(item.data)),
                            subtitle: Text(itemType(item.data)),
                            trailing: const Icon(Icons.calendar_month_outlined),
                            onTap: () async {
                              final chosen = await chooseDay(
                                c,
                                trip.data,
                                day > 0 ? day : 1,
                              );
                              if (chosen == null || !c.mounted) return;
                              int? endDay;
                              if (item.data['type'] == '住宿' &&
                                  item.data['endDay'] > 0 &&
                                  item.data['endDay'] <= chosen) {
                                if (!await confirm(
                                      c,
                                      '选择退房日',
                                      '原退房日不晚于新入住日，请选择新的退房日。',
                                    ) ||
                                    !c.mounted) {
                                  return;
                                }
                                endDay = await chooseDay(
                                  c,
                                  trip.data,
                                  chosen + 1,
                                );
                                if (endDay == null || !c.mounted) return;
                              }
                              try {
                                store.assignDay(item, chosen, endDay: endDay);
                                refresh(() {});
                              } catch (e) {
                                notice(c, e);
                              }
                            },
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> tripAction(Record trip, String action) async {
    if (!await leaveEditor() || !mounted) return;
    setState(() => editing = false);
    final current = store.get(trip.id);
    if (current == null || current.deleted) return;
    switch (action) {
      case 'edit':
        await editTrip(context, store, current);
      case 'export':
        await backup(current);
      case 'delete':
        if (await confirm(
          context,
          '删除旅行 · ${current.data['name']}',
          '整趟旅行将被删除并同步。建议先导出备份。',
        )) {
          store.remove(current);
        }
    }
  }

  Future<void> dayAction(Record trip, int source, String action) async {
    if (!await leaveEditor() || !mounted) return;
    final wasSelected = day == source;
    setState(() => editing = false);
    try {
      final current = store.get(trip.id);
      if (current == null || current.deleted) return;
      if (action == 'clear') {
        await clearTravelDay(
          context,
          store,
          current,
          source,
          onEdit: (r) =>
              openEditor(current, r, MediaQuery.sizeOf(context).width >= 1100),
        );
        return;
      }
      final selected = await changeTravelDay(
        context,
        store,
        trip,
        source,
        deleting: action == 'delete',
        onUndo: () {
          if (mounted) selectDay(source);
        },
      );
      if (selected != null && mounted && wasSelected) {
        setState(() => day = selected);
        store.setSetting('selectedDay', '$day');
      }
    } catch (e) {
      if (mounted) notice(context, e);
    }
  }

  Future<void> appearance() async {
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) {
          final current = store.setting('appearance') == 'dark'
              ? ThemeMode.dark
              : ThemeMode.light;
          return AlertDialog(
            title: const Text('外观设置'),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final option in [ThemeMode.light, ThemeMode.dark])
                    ListTile(
                      leading: Icon(
                        option == ThemeMode.light
                            ? Icons.light_mode_outlined
                            : Icons.dark_mode_outlined,
                      ),
                      title: Text(option == ThemeMode.light ? '浅色' : '深色'),
                      selected: current == option,
                      trailing: current == option
                          ? const Icon(Icons.check, semanticLabel: '当前主题')
                          : null,
                      onTap: () {
                        widget.onThemeChanged?.call(option);
                        refresh(() {});
                      },
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('完成'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> selectSection(int index) async {
    if (!await leaveEditor() || !mounted) return;
    setState(() {
      mapVisible = false;
      overview = index == 1;
      preparing = index == 2;
      editing = false;
    });
    scaffoldKey.currentState?.closeDrawer();
  }

  static const destinations = [
    (Icons.grid_view_outlined, '总览', 1),
    (Icons.calendar_today_outlined, '行程', 0),
    (Icons.work_outline, '准备', 2),
    (Icons.account_balance_wallet_outlined, '预算', 3),
  ];
  int get section => overview
      ? 1
      : preparing
      ? 2
      : 0;

  void navigate(Record trip, int index) {
    if (index == 3) {
      showBudget(trip);
    } else {
      selectSection(index);
    }
  }

  Widget sections(Record trip) => NavigationBar(
    selectedIndex: destinations.indexWhere((entry) => entry.$3 == section),
    onDestinationSelected: (i) => navigate(trip, destinations[i].$3),
    destinations: [
      for (final entry in destinations)
        NavigationDestination(
          icon: Icon(entry.$1),
          label: entry.$2,
          tooltip: entry.$2,
        ),
    ],
  );

  Widget brand(Record? trip, double width) {
    final desktop = width >= 800;
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Image.asset('assets/howdoi-a6.png', width: desktop ? 48 : 36),
        if (desktop || width >= 355) ...[
          const SizedBox(width: 6),
          Text(
            'HowDoI',
            style: TextStyle(
              fontSize: desktop ? 23 : 18,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
        SizedBox(width: desktop ? 20 : 10),
        Flexible(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width >= 1100 ? 215 : 150),
            child: Tooltip(
              message: '切换旅行',
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(48, 40),
                  side: BorderSide(color: colors.outlineVariant),
                  foregroundColor: colors.onSurface,
                ),
                onPressed: () => scaffoldKey.currentState?.openDrawer(),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        trip?.data['name'] ?? '我的旅行',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.expand_more, size: 18),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget desktopTabs(Record trip, double width) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        for (final entry in destinations)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: width >= 1100 ? 6 : 1),
            child: Tooltip(
              message: entry.$2,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: entry.$3 == section
                      ? colors.primary
                      : colors.onSurface,
                  backgroundColor: entry.$3 == section
                      ? colors.primaryContainer
                      : null,
                  padding: EdgeInsets.symmetric(
                    horizontal: width >= 1100 ? 20 : 8,
                  ),
                  minimumSize: const Size(48, 44),
                  textStyle: Theme.of(context).textTheme.titleMedium!.copyWith(
                    fontSize: width >= 1100 ? 17 : 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onPressed: () => navigate(trip, entry.$3),
                icon: Icon(entry.$1, size: 20),
                label: Text(entry.$2),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> addDate(Record trip) async {
    scaffoldKey.currentState?.closeDrawer();
    if (!await leaveEditor() || !mounted) return;
    try {
      final added = store.addDay(trip);
      setState(() {
        day = added;
        preparing = overview = editing = false;
      });
      store.setSetting('selectedDay', '$day');
    } catch (e) {
      if (mounted) notice(context, e);
    }
  }

  Widget dateMenu(Record trip, int value) => PopupMenuButton<String>(
    tooltip: '日期操作：第 $value 天',
    icon: const Icon(Icons.more_horiz, size: 20),
    onSelected: (v) {
      scaffoldKey.currentState?.closeDrawer();
      dayAction(trip, value, v);
    },
    itemBuilder: (_) => const [
      PopupMenuItem(value: 'move', child: Text('调整日期')),
      PopupMenuItem(value: 'clear', child: Text('清空当天行程')),
      PopupMenuItem(value: 'delete', child: Text('删除日期')),
    ],
  );

  Widget dayList(Record trip) {
    final days = store.visibleDays(trip.id);
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '旅行日',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton.filled(
                tooltip: '添加日期',
                onPressed: () => addDate(trip),
                icon: const Icon(Icons.add),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            key: PageStorageKey('dates:${trip.id}'),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            itemCount: days.length,
            itemBuilder: (c, i) {
              final value = days[i];
              final active = !preparing && !overview && value == day;
              return Material(
                color: active ? colors.primaryContainer : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                clipBehavior: Clip.antiAlias,
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => selectDay(value),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 16, 0, 16),
                          child: Row(
                            children: [
                              Icon(
                                Icons.calendar_today_outlined,
                                size: 18,
                                color: active
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Text(
                                  dayTitle(trip, value),
                                  style: TextStyle(
                                    fontSize: 15,
                                    color: active
                                        ? colors.primary
                                        : colors.onSurface,
                                    fontWeight: active
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    dateMenu(trip, value),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget navigation(Record? trip) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      ListTile(
        title: Text('我的旅行', style: Theme.of(context).textTheme.titleLarge),
        trailing: IconButton(
          tooltip: '关闭',
          icon: const Icon(Icons.close),
          onPressed: () => scaffoldKey.currentState?.closeDrawer(),
        ),
      ),
      for (final t in store.trips)
        ListTile(
          title: Text(t.data['name']),
          subtitle: Text(t.data['start'] == '' ? '日期待定' : t.data['start']),
          selected: t.id == trip?.id,
          onTap: () => selectTrip(t),
          trailing: PopupMenuButton<String>(
            tooltip: '旅行操作：${t.data['name']}',
            icon: const Icon(Icons.more_horiz),
            onSelected: (v) {
              scaffoldKey.currentState?.closeDrawer();
              tripAction(t, v);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('编辑旅行')),
              PopupMenuItem(value: 'export', child: Text('导出本次旅行')),
              PopupMenuItem(value: 'delete', child: Text('删除旅行')),
            ],
          ),
        ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: () async {
          scaffoldKey.currentState?.closeDrawer();
          if (await leaveEditor() && mounted) {
            setState(() => editing = false);
            await editTrip(context, store);
          }
        },
        icon: const Icon(Icons.add),
        label: const Text('创建旅行'),
      ),
      if (trip != null) ...[
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => addDate(trip),
          icon: const Icon(Icons.add),
          label: const Text('添加日期'),
        ),
        const Divider(height: 32),
        for (final value in store.visibleDays(trip.id))
          ListTile(
            selected: day == value && section == 0,
            title: Text(dayTitle(trip, value)),
            onTap: () => selectDay(value),
            trailing: dateMenu(trip, value),
          ),
      ],
    ],
  );

  String linkWarning(Record r, Record trip) {
    if (!isTransport(r.data['type'])) return '';
    final f = r.data['fields'] as Map;
    final from = f['fromId'] ?? '', to = f['toId'] ?? '';
    if (from == '' && to == '') return '';
    final rows = store
        .timeline(trip.id, r.data['day'])
        .map((n) => n.item)
        .toList();
    final ids = rows.map((r) => r.id).toList();
    final index = ids.indexOf(r.id),
        left = ids.indexOf(from),
        right = ids.indexOf(to);
    if (from != '' && (left < 0 || left >= index) ||
        to != '' && (right < 0 || right <= index)) {
      return '地点顺序或日期已改变，交通待确认';
    }
    final places = rows
        .where((v) => !isTransport(v.data['type']))
        .map((v) => v.id)
        .toList();
    if (from != '' &&
        to != '' &&
        places.indexOf(to) != places.indexOf(from) + 1) {
      return '前后地点已改变，交通待确认';
    }
    return '';
  }

  Widget itemCard(PlanNode node, Record trip, bool wide, {int? dragIndex}) {
    final r = node.item, d = r.data;
    final type = itemType(d), f = d['fields'] as Map;
    final warning = [
      dateWarning(trip, d),
      linkWarning(r, trip),
    ].where((s) => s.isNotEmpty).join('\n');
    final info = <String>[];
    if (scheduledTransport(type)) {
      if (fieldText(d, 'number').isNotEmpty) info.add(fieldText(d, 'number'));
      for (final end in [false, true]) {
        final place = fieldText(d, end ? 'destination' : 'origin');
        final terminal = fieldText(d, end ? 'terminalTo' : 'terminalFrom');
        final date = itemDate(trip, d, end);
        final time = fieldText(d, end ? 'endTime' : 'startTime');
        info.add(
          [
            end ? '到达' : '出发',
            place,
            terminal,
            if (date.isNotEmpty && (end || dateWarning(trip, d).isNotEmpty))
              date,
            time,
          ].where((x) => x.isNotEmpty).join(' · '),
        );
      }
    }
    if (type == '住宿') {
      final start = itemDate(trip, d, false), end = itemDate(trip, d, true);
      info.add(
        '${start.isEmpty
            ? d['day'] == 0
                  ? '入住日待定'
                  : '第 ${d['day']} 天'
            : start} 入住 → ${end.isEmpty
            ? d['endDay'] == 0
                  ? '退房日待定'
                  : '第 ${d['endDay']} 天退房'
            : '$end 退房'}',
      );
      if (d['endDay'] > d['day'] && d['day'] > 0) {
        info.add('共 ${d['endDay'] - d['day']} 晚');
      }
    }
    if (type == '租车') {
      info.add(fieldText(d, node.end ? 'destination' : 'origin'));
    }
    if (fieldText(d, 'address').isNotEmpty) info.add(fieldText(d, 'address'));
    final detail = <String>[];
    for (final entry in {
      if (type == '交通/移动') ...{'mode': '', 'number': '', 'transfer': ''},
      if (isTransport(type)) 'gate': type == '航班' ? '登机口' : '检票/登船口',
      if (['铁路', '长途汽车', '轮渡'].contains(type)) ...{
        'platform': '站台',
        'carriage': '车厢',
        'seat': '座位/铺位',
      },
    }.entries) {
      if (fieldText(d, entry.key).isNotEmpty) {
        detail.add('${entry.value} ${fieldText(d, entry.key)}'.trim());
      }
    }
    if (detail.isNotEmpty) info.add(detail.join(' · '));
    if (fieldText(d, 'duration').isNotEmpty) {
      info.add('预计 ${durationText(fieldText(d, 'duration'))}');
    }
    if (fieldText(d, 'reservationTime').isNotEmpty) {
      info.add(
        '预约 ${fieldText(d, 'reservationDate')} ${fieldText(d, 'reservationTime')}',
      );
    }
    if (fieldText(d, 'reservation').isNotEmpty) {
      info.add('预约信息：${f['reservation']}');
    }
    if (d['booking'] != '不适用') info.add(d['booking']);
    final budgetText = itemBudgetText(
      trip,
      r,
      whole: node.stay || node.end || d['endDay'] != d['day'],
    );
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 800;
    final selected = editing && !editingPreparation && editId == r.id;
    final subtitle = TextStyle(
      color: colors.onSurfaceVariant,
      fontSize: compact ? 14 : 15,
      height: 1.45,
    );
    return Padding(
      key: ValueKey(node.id),
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 16),
      child: Material(
        key: ValueKey('card:${node.id}'),
        color: selected ? colors.primaryContainer : colors.surface,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => openEditor(trip, r, wide),
          child: Container(
            constraints: BoxConstraints(minHeight: compact ? 70 : 82),
            foregroundDecoration: BoxDecoration(
              border: selected
                  ? Border(left: BorderSide(color: colors.primary, width: 5))
                  : Border(bottom: BorderSide(color: colors.outlineVariant)),
            ),
            padding: EdgeInsets.fromLTRB(compact ? 6 : 12, 10, 0, 10),
            child: Row(
              children: [
                SizedBox(
                  width: compact ? 50 : 72,
                  child: Column(
                    children: [
                      if (node.stay)
                        Icon(
                          Icons.bed_outlined,
                          color: colors.primary,
                          size: 30,
                        )
                      else
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            node.time.isEmpty ? '—' : node.time,
                            style: TextStyle(
                              fontSize: compact ? 16 : 20,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      if (node.appointment) Text('预约', style: subtitle),
                    ],
                  ),
                ),
                Checkbox(
                  shape: const CircleBorder(),
                  value: d['done'],
                  onChanged: (v) =>
                      store.save('item', {...d, 'done': v}, id: r.id),
                ),
                if (!compact) const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${node.prefix}${itemTitle(d)}',
                        style: TextStyle(
                          fontSize: compact ? 17 : 20,
                          fontWeight: FontWeight.w700,
                          decoration: d['done']
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                      ),
                      if (type != '游览/活动' && !node.stay && type != itemTitle(d))
                        Text(type, style: subtitle),
                      for (final line in info.where((s) => s.isNotEmpty))
                        Text(line, style: subtitle),
                      if (type == '住宿' &&
                          fieldText(d, 'bookingPlatform').isNotEmpty)
                        Text(
                          '预订平台：${fieldText(d, 'bookingPlatform')}',
                          style: subtitle,
                        ),
                      if (budgetText.isNotEmpty)
                        Text(budgetText, style: subtitle),
                      PlaceLinks(
                        store: store,
                        node: node,
                        onEdit: () => openEditor(trip, r, wide),
                      ),
                      if ((d['note'] as String).isNotEmpty)
                        InkWell(
                          onTap: () => setState(() {
                            if (!expandedNotes.add(r.id)) {
                              expandedNotes.remove(r.id);
                            }
                          }),
                          child: Text(
                            '备注 · ${d['note']}',
                            style: subtitle,
                            maxLines: expandedNotes.contains(r.id) ? null : 1,
                            overflow: expandedNotes.contains(r.id)
                                ? null
                                : TextOverflow.ellipsis,
                          ),
                        ),
                      if (warning.isNotEmpty)
                        Text(warning, style: TextStyle(color: colors.error)),
                    ],
                  ),
                ),
                if (!compact)
                  IconButton(
                    tooltip: '编辑行程',
                    onPressed: () => openEditor(trip, r, wide),
                    icon: Icon(
                      Icons.edit_outlined,
                      color: colors.onSurfaceVariant,
                      size: 21,
                    ),
                  ),
                if (dragIndex != null)
                  ReorderableDragStartListener(
                    index: dragIndex,
                    key: ValueKey('drag:${node.id}'),
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(
                        Icons.drag_indicator,
                        semanticLabel: '拖动行程',
                        color: colors.outline,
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

  bool mapVisible = false;
  Widget dayHeader(Record trip, bool wide) {
    final theme = Theme.of(context);
    final days = store.visibleDays(trip.id);
    final previous = days.where((v) => v < day).lastOrNull;
    final next = days.where((v) => v > day).firstOrNull;
    final compact = MediaQuery.sizeOf(context).width < 800;
    final title = Column(
      crossAxisAlignment: compact
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Text(
          day == 0 ? '从第一天开始' : dayTitle(trip, day),
          style: theme.textTheme.headlineSmall?.copyWith(
            fontSize: compact ? 21 : 28,
          ),
          textAlign: TextAlign.center,
        ),
        if (day > 0 && daySubtitle(trip, day).isNotEmpty)
          Text(
            daySubtitle(trip, day),
            style: TextStyle(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: 15,
            ),
          ),
      ],
    );
    final add = FilledButton.icon(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      ),
      onPressed: day == 0
          ? () => addDate(trip)
          : () => openEditor(trip, null, wide),
      icon: const Icon(Icons.add),
      label: Text(day == 0 ? '添加日期' : '添加行程'),
    );
    Widget actions(bool fill) => Row(
      mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (fill) Expanded(child: add) else add,
        if (day != 0) ...[
          const SizedBox(width: 12),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              backgroundColor: mapVisible
                  ? theme.colorScheme.primaryContainer
                  : null,
              foregroundColor: mapVisible
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurface,
              side: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
            onPressed: () => setState(() => mapVisible = !mapVisible),
            icon: Icon(
              mapVisible ? Icons.view_list_outlined : Icons.map_outlined,
            ),
            label: Text(mapVisible ? '路书' : '地图'),
          ),
        ],
      ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 14 : 24,
        vertical: compact ? 10 : 20,
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          if (!compact && box.maxWidth >= 500) {
            return Row(
              children: [
                Expanded(child: title),
                actions(false),
              ],
            );
          }
          return Column(
            children: [
              Row(
                children: [
                  if (compact)
                    IconButton.filledTonal(
                      tooltip: '上一天',
                      onPressed: previous == null
                          ? null
                          : () => selectDay(previous),
                      icon: const Icon(Icons.chevron_left),
                    ),
                  Expanded(
                    child: compact
                        ? InkWell(
                            onTap: () => scaffoldKey.currentState?.openDrawer(),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Flexible(child: title),
                                const Icon(Icons.expand_more, size: 18),
                              ],
                            ),
                          )
                        : title,
                  ),
                  if (compact)
                    IconButton.filledTonal(
                      tooltip: '下一天',
                      onPressed: next == null ? null : () => selectDay(next),
                      icon: const Icon(Icons.chevron_right),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              actions(true),
            ],
          );
        },
      ),
    );
  }

  Widget itinerary(Record trip, bool wide) {
    final rows = day == 0 ? <PlanNode>[] : store.timeline(trip.id, day);
    final stays = planNodes(
      store.items(trip.id),
    ).where((n) => n.stay && n.day == day).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        dayHeader(trip, wide),
        const Divider(height: 1),
        if (store.items(trip.id).any((r) => r.data['day'] == 0))
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: OutlinedButton.icon(
              icon: const Icon(Icons.calendar_month_outlined),
              onPressed: () => allocateHistory(trip),
              label: Text(
                '为 ${store.items(trip.id).where((r) => r.data['day'] == 0).length} 条历史行程分配日期',
              ),
            ),
          ),
        Expanded(
          child: ReorderableListView.builder(
            key: ValueKey((trip.id, day, mapVisible)),
            buildDefaultDragHandles: false,
            itemCount: rows.length,
            header: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (mapVisible && day != 0) ...[
                  if (dayVisits([...rows, ...stays]).isEmpty)
                    const ListTile(
                      leading: Icon(Icons.location_off_outlined),
                      title: Text('当天没有可显示的地点'),
                    ),
                  DayMap(
                    key: ValueKey('map:${trip.id}:$day'),
                    onExpand:
                        Theme.of(context).platform == TargetPlatform.windows
                        ? () => setState(() {
                            expandedMap = true;
                            mapLayoutWide = wide;
                          })
                        : null,
                    nodes: [...rows, ...stays],
                    onItem: (r) => openEditor(trip, r, wide),
                  ),
                  UnboundPlaces(
                    nodes: [...rows, ...stays],
                    onItem: (r) => openEditor(trip, r, wide),
                  ),
                ],
                if (rows.isEmpty && day != 0)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('还没有安排，添加第一站吧。'),
                  ),
              ],
            ),
            footer: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (stays.isNotEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      '当晚住宿',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                for (final stay in stays) itemCard(stay, trip, wide),
                const SizedBox(height: 96),
              ],
            ),
            itemBuilder: (c, i) => itemCard(rows[i], trip, wide, dragIndex: i),
            onReorderItem: (a, b) {
              final moved = rows[a];
              final proposed = [...rows];
              proposed.insert(b, proposed.removeAt(a));
              final timed = proposed
                  .where((n) => n.time.isNotEmpty)
                  .map((n) => n.time)
                  .toList();
              if (day != 0 &&
                  moved.time.isNotEmpty &&
                  !List.generate(
                    timed.isNotEmpty ? timed.length - 1 : 0,
                    (i) => timed[i].compareTo(timed[i + 1]) <= 0,
                  ).every((x) => x)) {
                notice(context, '已定时行程按时间排序，请修改时间来调整顺序');
                return;
              }
              store.reorder(trip.id, day, proposed.map((n) => n.id).toList());
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final trips = store.trips;
    final trip =
        trips.where((r) => r.id == tripId).firstOrNull ?? trips.firstOrNull;
    if (trip != null &&
        !editing &&
        startupDay != (trip.id, day) &&
        !store.visibleDays(trip.id).contains(day)) {
      day = store.visibleDays(trip.id).firstOrNull ?? 0;
    }
    return LayoutBuilder(
      builder: (context, size) {
        final wide = expandedMap ? mapLayoutWide! : size.maxWidth >= 1100;
        final sidebar = size.maxWidth >= 800;
        return PopScope(
          canPop: Theme.of(context).platform != TargetPlatform.android,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop ||
                Theme.of(context).platform != TargetPlatform.android ||
                ModalRoute.of(context)?.isCurrent != true) {
              return;
            }
            if (scaffoldKey.currentState?.isDrawerOpen ?? false) {
              scaffoldKey.currentState?.closeDrawer();
              return;
            }
            if (await leaveEditor() && mounted) await SystemNavigator.pop();
          },
          child: Scaffold(
            key: scaffoldKey,
            appBar: AppBar(
              toolbarHeight: sidebar ? 70 : 56,
              automaticallyImplyLeading: false,
              titleSpacing: sidebar ? 22 : 12,
              title: brand(trip, size.maxWidth),
              shape: Border(
                bottom: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              actions: [
                if (sidebar && trip != null && !expandedMap)
                  desktopTabs(trip, size.maxWidth),
                if (size.maxWidth >= 1150) const SizedBox(width: 38),
                if (size.maxWidth >= 1000)
                  Tooltip(
                    message: widget.sync.status,
                    child: TextButton.icon(
                      onPressed: () => showSyncDialog(context, widget.sync),
                      icon: const Icon(Icons.sync),
                      label: const Text('设备同步'),
                    ),
                  ),
                if (size.maxWidth >= 800 && size.maxWidth < 1000)
                  IconButton(
                    tooltip: '设备同步',
                    onPressed: () => showSyncDialog(context, widget.sync),
                    icon: const Icon(Icons.sync),
                  ),
                if (size.maxWidth >= 600)
                  IconButton(
                    tooltip: '关于 / 检查更新',
                    onPressed: about,
                    icon: const Icon(Icons.info_outline),
                  ),
                if (Theme.of(context).platform == TargetPlatform.android &&
                    MapShareInbox.instance.value != null)
                  IconButton(
                    tooltip: '收到地图分享 · 确认绑定目标',
                    onPressed: sharedTarget,
                    icon: const Icon(Icons.mark_email_unread),
                  ),
                PopupMenuButton<String>(
                  tooltip: '更多设置',
                  onSelected: (v) async {
                    if (v == 'sync') {
                      showSyncDialog(context, widget.sync);
                      return;
                    }
                    if (v == 'share') {
                      await sharedTarget();
                      return;
                    }
                    if (v == 'about') {
                      await about();
                      return;
                    }
                    if (v == 'appearance') {
                      await appearance();
                      return;
                    }
                    if (!await leaveEditor() || !context.mounted) return;
                    setState(() => editing = false);
                    switch (v) {
                      case 'all':
                        await backup(null);
                      case 'import':
                        await importBackup();
                    }
                  },
                  itemBuilder: (c) => [
                    if (!sidebar)
                      const PopupMenuItem(value: 'sync', child: Text('设备同步')),
                    if (Theme.of(context).platform == TargetPlatform.android)
                      const PopupMenuItem(
                        value: 'share',
                        child: Text('粘贴地图链接 / 选择绑定目标'),
                      ),
                    if (size.maxWidth < 600)
                      const PopupMenuItem(
                        value: 'about',
                        child: Text('关于 / 检查更新'),
                      ),
                    const PopupMenuItem(
                      value: 'appearance',
                      child: Text('外观设置'),
                    ),
                    const PopupMenuItem(value: 'all', child: Text('导出全部旅行')),
                    const PopupMenuItem(value: 'import', child: Text('导入备份副本')),
                  ],
                ),
              ],
            ),
            drawer: Drawer(child: SafeArea(child: navigation(trip))),
            bottomNavigationBar: !sidebar && trip != null && !expandedMap
                ? sections(trip)
                : null,
            body: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeFocus(
                  excluding: expandedMap,
                  child: Offstage(
                    offstage: expandedMap,
                    child: Row(
                      children: [
                        if (sidebar && trip != null) ...[
                          SizedBox(
                            width: size.maxWidth >= 1200 ? 240 : 212,
                            child: dayList(trip),
                          ),
                          const VerticalDivider(width: 1),
                        ],
                        Expanded(
                          child: Material(
                            color: Theme.of(context).colorScheme.surface,
                            child: trip == null
                                ? Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.explore_outlined,
                                          size: 64,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primary,
                                        ),
                                        const SizedBox(height: 20),
                                        Text(
                                          '每段旅程，从这里开始',
                                          style: Theme.of(
                                            context,
                                          ).textTheme.headlineSmall,
                                        ),

                                        const SizedBox(height: 24),
                                        FilledButton.icon(
                                          onPressed: () async {
                                            if (await leaveEditor() &&
                                                context.mounted) {
                                              setState(() => editing = false);
                                              await editTrip(context, store);
                                            }
                                          },
                                          icon: const Icon(Icons.add),
                                          label: const Text('创建第一次旅行'),
                                        ),
                                      ],
                                    ),
                                  )
                                : editing && !wide
                                ? activeEditor(trip)
                                : overview
                                ? TripOverview(
                                    store: store,
                                    trip: trip,
                                    onDay: selectDay,
                                    onPreparation: (id) =>
                                        openPreparation(trip, id, wide),
                                    onPreparations: () async {
                                      if (!await leaveEditor() || !mounted) {
                                        return;
                                      }
                                      setState(() {
                                        preparing = true;
                                        overview = false;
                                        editing = false;
                                      });
                                    },
                                    onItem: (item) =>
                                        openEditor(trip, item, wide),
                                  )
                                : preparing
                                ? PreparationList(
                                    key: preparationListKey,
                                    store: store,
                                    trip: trip,
                                    beforeChange: () async {
                                      if (!await leaveEditor(
                                            includeQuick: false,
                                          ) ||
                                          !mounted) {
                                        return false;
                                      }
                                      setState(() => editing = false);
                                      return true;
                                    },
                                    onEdit: (id) =>
                                        openPreparation(trip, id, wide),
                                  )
                                : itinerary(trip, wide),
                          ),
                        ),
                        if (wide && trip != null && editing) ...[
                          const VerticalDivider(width: 1),
                          SizedBox(
                            width: 410,
                            child: Material(
                              color: Theme.of(
                                context,
                              ).colorScheme.surfaceContainerLow,
                              child: activeEditor(trip, embeddedBinding: true),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (expandedMap && trip != null)
                  Material(
                    child: Column(
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () =>
                                setState(() => expandedMap = false),
                            icon: const Icon(Icons.arrow_back),
                            label: const Text('返回行程'),
                          ),
                        ),
                        Expanded(
                          child: DayMap(
                            fillWindow: true,
                            nodes: [
                              ...store.timeline(trip.id, day),
                              ...planNodes(
                                store.items(trip.id),
                              ).where((n) => n.day == day && n.stay),
                            ],
                            onItem: (item) {
                              setState(() => expandedMap = false);
                              openEditor(trip, item, size.maxWidth >= 1100);
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
