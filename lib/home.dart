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
    this.themeMode = ThemeMode.dark,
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
                const Text('包含准备工作与尚未分配日期的历史行程；住宿只计算一次。'),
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
          final current = store.setting('appearance') == 'light'
              ? ThemeMode.light
              : ThemeMode.dark;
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
                  const SizedBox(height: 16),
                  const Text('仅保存在本机，切换外观不会保存或关闭正在编辑的行程。'),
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
      overview = index == 1;
      preparing = index == 2;
      editing = false;
    });
    scaffoldKey.currentState?.closeDrawer();
  }

  Widget sections() => NavigationBar(
    selectedIndex: overview
        ? 1
        : preparing
        ? 2
        : 0,
    onDestinationSelected: selectSection,
    destinations: const [
      NavigationDestination(icon: Icon(Icons.route_outlined), label: '每日行程'),
      NavigationDestination(
        icon: Icon(Icons.view_agenda_outlined),
        label: '旅行总览',
      ),
      NavigationDestination(icon: Icon(Icons.task_alt), label: '预备工作'),
    ],
  );

  Widget dateStrip(Record trip) => SizedBox(
    height: 100,
    child: ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      scrollDirection: Axis.horizontal,
      itemCount: store.visibleDays(trip.id).length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (context, index) {
        final value = store.visibleDays(trip.id)[index];
        return SizedBox(
          width: 212,
          child: _NavigationCard(
            title: dayTitle(trip, value),
            subtitle: daySubtitle(trip, value),
            selected: day == value,
            onTap: () => selectDay(value),
            menu: PopupMenuButton<String>(
              tooltip: '日期操作：第 $value 天',
              onSelected: (v) => dayAction(trip, value, v),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'move', child: Text('调整日期')),
                PopupMenuItem(value: 'clear', child: Text('清空当天行程')),
                PopupMenuItem(value: 'delete', child: Text('删除日期')),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget navigation(Record? trip) {
    Widget action(String label, VoidCallback onPressed) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          alignment: Alignment.centerLeft,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: onPressed,
        icon: const Icon(Icons.add, size: 20),
        label: Text(label),
      ),
    );
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text('我的旅行', style: Theme.of(context).textTheme.titleMedium),
        ),
        for (final t in store.trips)
          _NavigationCard(
            title: t.data['name'],
            subtitle:
                '${store.visibleDays(t.id).length} 个旅行日 · ${t.data['start'] == '' ? '日期待定' : t.data['start']}',
            selected: t.id == trip?.id,
            onTap: () => selectTrip(t),
            menu: PopupMenuButton<String>(
              tooltip: '旅行操作：${t.data['name']}',
              icon: const Icon(Icons.more_horiz),
              onSelected: (v) => tripAction(t, v),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('编辑旅行')),
                PopupMenuItem(value: 'export', child: Text('导出本次旅行')),
                PopupMenuItem(value: 'delete', child: Text('删除旅行')),
              ],
            ),
          ),
        action('创建旅行', () async {
          if (await leaveEditor() && mounted) {
            setState(() => editing = false);
            await editTrip(context, store);
          }
        }),
        if (trip != null) ...[
          action('添加日期', () async {
            if (!await leaveEditor() || !mounted) return;
            try {
              final added = store.addDay(trip);
              setState(() {
                day = added;
                preparing = false;
                overview = false;
                editing = false;
              });
              store.setSetting('selectedDay', '$added');
            } catch (e) {
              if (mounted) notice(context, e);
            }
          }),
          for (final entry in [
            (Icons.route_outlined, '每日行程'),
            (Icons.view_agenda_outlined, '旅行总览'),
            (Icons.task_alt, '预备工作'),
          ].indexed)
            ListTile(
              leading: Icon(entry.$2.$1),
              title: Text(entry.$2.$2),
              selected:
                  (overview
                      ? 1
                      : preparing
                      ? 2
                      : 0) ==
                  entry.$1,
              onTap: () => selectSection(entry.$1),
            ),
          if (MediaQuery.sizeOf(context).width >= 800)
            for (final value in store.visibleDays(trip.id))
              _NavigationCard(
                title: dayTitle(trip, value),
                subtitle: daySubtitle(trip, value),
                selected: !overview && !preparing && day == value,
                onTap: () => selectDay(value),
                menu: PopupMenuButton<String>(
                  tooltip: '日期操作：第 $value 天',
                  onSelected: (v) => dayAction(trip, value, v),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'move', child: Text('调整日期')),
                    PopupMenuItem(value: 'clear', child: Text('清空当天行程')),
                    PopupMenuItem(value: 'delete', child: Text('删除日期')),
                  ],
                ),
              ),
        ],
      ],
    );
  }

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

  Widget itemCard(
    PlanNode node,
    Record trip,
    bool wide, {
    String? hour,
    int? dragIndex,
  }) {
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
    return Padding(
      key: ValueKey(node.id),
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hour != null)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 12, bottom: 4),
              child: Text(
                '$hour:00',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          Container(
            key: ValueKey('card:${node.id}'),
            margin: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: Stack(
              children: [
                InkWell(
                  onTap: () => openEditor(trip, r, wide),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      18,
                      dragIndex == null ? 16 : 52,
                      18,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: wide ? 78 : 56,
                          child: Column(
                            children: [
                              Text(
                                node.stay
                                    ? '住宿'
                                    : node.time.isEmpty
                                    ? '—'
                                    : node.time,
                                style: TextStyle(
                                  fontSize: wide ? 20 : 16,
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (node.appointment)
                                const Text(
                                  '预约',
                                  style: TextStyle(fontSize: 11),
                                ),
                              Checkbox(
                                value: d['done'],
                                onChanged: (v) {
                                  store.save('item', {
                                    ...d,
                                    'done': v,
                                  }, id: r.id);
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${node.prefix}${itemTitle(d)}',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w600,
                                  decoration: d['done']
                                      ? TextDecoration.lineThrough
                                      : null,
                                ),
                              ),
                              Text(
                                type,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                              ),
                              for (final line in info.where(
                                (s) => s.isNotEmpty,
                              ))
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(line),
                                ),
                              if (type == '住宿' &&
                                  fieldText(d, 'bookingPlatform').isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '预订平台：${fieldText(d, 'bookingPlatform')}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              if (budgetText.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                    budgetText,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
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
                                  child: Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Text(
                                      '备注 · ${d['note']}',
                                      maxLines: expandedNotes.contains(r.id)
                                          ? null
                                          : 1,
                                      overflow: expandedNotes.contains(r.id)
                                          ? null
                                          : TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              if (warning.isNotEmpty)
                                Text(
                                  warning,
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (dragIndex != null)
                  Positioned(
                    right: 0,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: ReorderableDragStartListener(
                        index: dragIndex,
                        key: ValueKey('drag:${node.id}'),
                        child: const SizedBox(
                          width: 48,
                          height: 48,
                          child: Icon(Icons.drag_handle, semanticLabel: '拖动行程'),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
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
        if (MediaQuery.sizeOf(context).width < 800) dateStrip(trip),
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
        Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                day == 0 ? '从第一天开始' : dayTitle(trip, day),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 5),
              if (day != 0 && daySubtitle(trip, day).isNotEmpty)
                Text(
                  daySubtitle(trip, day),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              const SizedBox(height: 4),
              Text(
                day == 0 ? '点击左侧添加日期，再安排当天行程。' : '按时间规划 · 未定时间的安排可拖动穿插',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),

        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            itemCount: rows.length,
            header: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DayMap(
                  key: ValueKey('map:${trip.id}:$day'),
                  onExpand: Theme.of(context).platform == TargetPlatform.windows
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
                if (rows.isEmpty)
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
            itemBuilder: (c, i) {
              final hour = rows[i].time.isEmpty || day == 0
                  ? null
                  : rows[i].time.split(':').first;
              final previous = rows
                  .take(i)
                  .where((r) => r.time.isNotEmpty)
                  .lastOrNull
                  ?.time
                  .split(':')
                  .first;
              return itemCard(
                rows[i],
                trip,
                wide,
                hour: hour != previous ? hour : null,
                dragIndex: i,
              );
            },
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
              toolbarHeight: 68,
              title: Text(trip?.data['name'] ?? 'HowDoI'),
              actions: [
                if (Theme.of(context).platform == TargetPlatform.android)
                  IconButton(
                    tooltip: MapShareInbox.instance.value == null
                        ? '粘贴地图链接 / 选择绑定目标'
                        : '收到地图分享 · 确认绑定目标',
                    onPressed: sharedTarget,
                    icon: Icon(
                      MapShareInbox.instance.value == null
                          ? Icons.add_link
                          : Icons.mark_email_unread,
                    ),
                  ),
                if (size.maxWidth >= 600)
                  IconButton(
                    tooltip: '关于 / 检查更新',
                    onPressed: about,
                    icon: const Icon(Icons.info_outline),
                  ),
                IconButton(
                  tooltip: '设备同步',
                  onPressed: () => showSyncDialog(context, widget.sync),
                  icon: const Icon(Icons.sync),
                ),
                if (trip != null) ...[
                  IconButton(
                    tooltip: '预算',
                    onPressed: () => showBudget(trip),
                    icon: const Icon(Icons.account_balance_wallet_outlined),
                  ),
                ],
                PopupMenuButton<String>(
                  tooltip: '更多设置',
                  onSelected: (v) async {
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
            drawer: sidebar
                ? null
                : Drawer(child: SafeArea(child: navigation(trip))),
            bottomNavigationBar: !sidebar && trip != null && !expandedMap
                ? sections()
                : null,
            body: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeFocus(
                  excluding: expandedMap,
                  child: Offstage(
                    offstage: expandedMap,
                    child: Column(
                      children: [
                        Material(
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerLow,
                          child: InkWell(
                            onTap: () => showSyncDialog(context, widget.sync),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 8,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    widget.sync.enabled
                                        ? Icons.wifi
                                        : Icons.offline_bolt_outlined,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      widget.sync.status,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Row(
                            children: [
                              if (sidebar) ...[
                                SizedBox(
                                  width: 230,
                                  child: Material(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.surfaceContainerLow,
                                    child: navigation(trip),
                                  ),
                                ),
                                const VerticalDivider(width: 1),
                              ],
                              Expanded(
                                child: Column(
                                  children: [
                                    Expanded(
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
                                                  const SizedBox(height: 8),
                                                  const Text(
                                                    '离线路书 · 自由编排 · 预算心中有数',
                                                  ),
                                                  const SizedBox(height: 24),
                                                  FilledButton.icon(
                                                    onPressed: () async {
                                                      if (await leaveEditor() &&
                                                          context.mounted) {
                                                        setState(
                                                          () => editing = false,
                                                        );
                                                        await editTrip(
                                                          context,
                                                          store,
                                                        );
                                                      }
                                                    },
                                                    icon: const Icon(Icons.add),
                                                    label: const Text(
                                                      '创建第一次旅行',
                                                    ),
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
                                                  openPreparation(
                                                    trip,
                                                    id,
                                                    wide,
                                                  ),
                                              onPreparations: () async {
                                                if (!await leaveEditor() ||
                                                    !mounted) {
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
                                              onEdit: (id) => openPreparation(
                                                trip,
                                                id,
                                                wide,
                                              ),
                                            )
                                          : itinerary(trip, wide),
                                    ),
                                  ],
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
                                    child: activeEditor(
                                      trip,
                                      embeddedBinding: true,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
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
            floatingActionButton:
                expandedMap ||
                    trip == null ||
                    day == 0 ||
                    editing ||
                    preparing ||
                    overview
                ? null
                : FloatingActionButton.extended(
                    onPressed: () => openEditor(trip, null, wide),
                    icon: const Icon(Icons.add),
                    label: const Text('添加行程'),
                  ),
          ),
        );
      },
    );
  }
}

class _NavigationCard extends StatefulWidget {
  final String title, subtitle;
  final bool selected;
  final VoidCallback onTap;
  final Widget menu;
  const _NavigationCard({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    required this.menu,
  });
  @override
  State<_NavigationCard> createState() => _NavigationCardState();
}

class _NavigationCardState extends State<_NavigationCard> {
  bool focused = false;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: widget.selected
            ? colors.primaryContainer
            : colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: focused ? colors.primary : colors.outlineVariant,
            width: focused ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Focus(
          onFocusChange: (v) => setState(() => focused = v),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: widget.onTap,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 12, 0, 12),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 20,
                          child: widget.selected
                              ? const Icon(
                                  Icons.check,
                                  size: 17,
                                  semanticLabel: '当前选中',
                                )
                              : null,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: widget.selected
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                ),
                              ),
                              if (widget.subtitle.isNotEmpty)
                                Text(
                                  widget.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              widget.menu,
            ],
          ),
        ),
      ),
    );
  }
}
