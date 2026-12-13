import 'package:flutter/material.dart';
import 'editors.dart';
import 'model.dart';
import 'pickers.dart';
import 'planner.dart';
import 'store.dart';

Future<int?> changeTravelDay(
  BuildContext context,
  Store store,
  Record trip,
  int source, {
  required bool deleting,
  required VoidCallback onUndo,
}) async {
  final generation = store.generation;
  final primary = store.primaryItems(trip.id, source);
  final related = store.relatedItems(trip.id, source);
  if (deleting && primary.isEmpty && related.isEmpty) {
    store.changeDay(trip, source, expectedGeneration: generation);
    final removed = store.get('day:${trip.id}:$source')!;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.removeCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 7),
        persist: false,
        content: Text('已删除 ${dayLabel(trip, source)}'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            messenger.removeCurrentSnackBar();
            try {
              store.undoEmptyDay(removed);
              onUndo();
            } catch (e) {
              notice(context, e);
            }
          },
        ),
      ),
    );
  } else {
    int? target;
    var deleteItems = false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(
            '${deleting ? '删除' : '调整'}日期 · ${dayTitle(trip, source)}',
          ),
          content: SizedBox(
            width: 480,
            height: (MediaQuery.sizeOf(c).height - 240).clamp(200.0, 520.0),
            child: PickerRegion(
              child: ListView(
                children: [
                  Text('当天开始的行程：${primary.length} 条'),
                  for (final r in primary)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(itemTitle(r.data)),
                      subtitle: Text(
                        '${activityLabel(r.data)} · ${r.data['booking']}${r.data['endDay'] > source ? ' · 延续至第 ${r.data['endDay']} 天' : ''}',
                      ),
                    ),
                  if (related.isNotEmpty) ...[
                    const Divider(),
                    Text('其他日期开始的关联记录：${related.length} 条（保留原记录）'),
                    for (final r in related)
                      Text('• ${itemTitle(r.data)} · 第 ${r.data['day']} 天开始'),
                    Text(
                      deleting
                          ? '此日期仍承载住宿覆盖或跨日到达。请先在原行程中调整关联日期，再删除此日期。'
                          : '此日期仍承载住宿覆盖或跨日到达。本次仅移动当天开始的行程；关联原记录及其日期保留。',
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (deleting)
                    choice(
                      '处理方式',
                      deleteItems,
                      const [false, true],
                      (v) => set(() => deleteItems = v!),
                      name: (v) => v ? '删除当天行程及日期' : '将当天行程移到另一日后删除日期',
                    ),
                  if (!deleteItems)
                    PickField(
                      '目标日期',
                      target == null ? '' : dayLabel(trip, target!),
                      onTap: (anchor) async {
                        final value = await chooseDay(
                          anchor,
                          trip.data,
                          target ?? source,
                        );
                        if (value != null && c.mounted) {
                          set(() => target = value);
                        }
                      },
                      onClear: () => set(() => target = null),
                    ),
                  if (target == source && !deleteItems) const Text('请选择不同的日期。'),
                  if (!deleteItems &&
                      target != null &&
                      store.visibleDays(trip.id).contains(target))
                    Text(
                      '目标日期已有 ${store.primaryItems(trip.id, target!).length} 条行程；确认后合并，并沿用时间与手动排序规则。',
                    ),
                  const SizedBox(height: 8),
                  Text(
                    deleteItems
                        ? '仅删除以上当天开始的记录，其住宿覆盖/跨日显示也会一并移除；其他日期开始的关联记录不会删除。'
                        : '以上行程整体移动，结束旅行日按相同天数平移。已预订的票面日期保持不变，请逐条核对。其他旅行日及编号不变。',
                  ),
                  if (deleteItems && related.isNotEmpty)
                    const Text('请先调整关联记录，再删除此日期。'),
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
              onPressed:
                  (!(deleting && related.isNotEmpty) &&
                      (deleteItems
                          ? related.isEmpty
                          : target != null && target != source))
                  ? () => Navigator.pop(c, true)
                  : null,
              child: Text(deleteItems ? '继续删除…' : '确认移动'),
            ),
          ],
        ),
      ),
    );
    if (accepted != true || !context.mounted) return null;
    if (deleteItems &&
        !await confirm(
          context,
          '再次确认删除 ${primary.length} 条行程',
          '${primary.map((r) => '• ${itemTitle(r.data)}').join('\n')}\n\n这些记录及其跨日显示将被删除并同步。其他日期开始的记录不受影响。',
        )) {
      return null;
    }
    store.changeDay(
      trip,
      source,
      target: deleteItems ? null : target,
      deleteItems: deleteItems,
      requireSourceRemoved: deleting,
      expectedGeneration: generation,
    );
    if (!deleting) return target;
  }
  final days = store.visibleDays(trip.id);
  return days.where((d) => d >= source).firstOrNull ?? days.lastOrNull ?? 0;
}

Future<void> clearTravelDay(
  BuildContext context,
  Store store,
  Record trip,
  int day, {
  required ValueChanged<Record> onEdit,
}) async {
  final generation = store.generation;
  final primary = store.primaryItems(trip.id, day);
  final related = store.relatedItems(trip.id, day);
  final result = await showDialog<Object>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('清空当天行程 · ${dayTitle(trip, day)}'),
      content: SizedBox(
        width: 480,
        height: (MediaQuery.sizeOf(c).height - 240).clamp(160.0, 520.0),
        child: ListView(
          children: [
            if (primary.isEmpty)
              const Text('当天没有可清除的原始行程，不会删除任何记录。')
            else
              Text('将删除当天开始的 ${primary.length} 条原始行程及其预计预算：'),
            for (final r in primary)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(itemTitle(r.data)),
                subtitle: Text(
                  [
                    '${(r.data['costs'] as List).length} 笔预计费用随原记录移除',
                    if (r.data['endDay'] > day)
                      '整条原记录将删除；${dayLabel(trip, day)} 至 ${dayLabel(trip, r.data['endDay'])} 的住宿覆盖/跨日关联展示也将移除',
                    if ((r.data['costs'] as List).isNotEmpty)
                      itemBudgetText(trip, r, whole: true),
                  ].join('\n'),
                ),
              ),
            if (related.isNotEmpty) ...[
              const Divider(),
              Text('保留 ${related.length} 条其他日期开始的关联安排及其预算：'),
              for (final r in related)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(itemTitle(r.data)),
                  subtitle: Text('${dayLabel(trip, r.data['day'])} 开始 · 编辑原行程'),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => Navigator.pop(c, r),
                ),
            ],
            const SizedBox(height: 12),
            const Text('保留本旅行日和真实日期，不压缩编号、不移动其他日期、不影响准备工作。删除标记将同步至另一端。'),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        if (primary.isNotEmpty)
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text('确认删除 ${primary.length} 条行程'),
          ),
      ],
    ),
  );
  if (!context.mounted) return;
  if (result is Record) {
    onEdit(result);
    return;
  }
  if (result != true) return;
  store.clearDay(trip, day, expectedGeneration: generation);
  final remaining = store.relatedItems(trip.id, day).length;
  notice(
    context,
    remaining > 0 ? '已清除当天开始的行程，仍保留 $remaining 条关联安排' : '已清除当天开始的行程，日期已保留',
  );
}
