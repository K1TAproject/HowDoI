import 'model.dart';

String itemType(Map<String, dynamic> d) => switch (d['type']) {
  '游览' => '游览/活动',
  '市内交通' || '自驾' || '出租车' => '交通/移动',
  _ => d['type'] as String,
};

// UI choices map to existing protocol-7 types and fields.mode. Never rewrite
// an old record just to display it under the current taxonomy.
enum ActivityKind {
  visit('游览', '游览/活动'),
  food('餐饮'),
  shopping('购物'),
  other('其他'),
  stay('住宿'),
  drive('驾车', '交通/移动'),
  transit('公共交通', '交通/移动'),
  train('铁路'),
  flight('航班'),
  ferry('轮渡'),
  coach('长途汽车'),
  walk('步行', '交通/移动'),
  cycle('骑行', '交通/移动'),
  taxi('打车', '交通/移动'),
  rental('租车'),
  transfer('其他交通', '交通/移动');

  const ActivityKind(this.label, [String? type]) : type = type ?? label;
  final String label;
  final String type;
  String get mode => type == '交通/移动' && this != transfer ? label : '';
  String get group => isTransport(type) ? '交通' : label;

  static ActivityKind of(Map<String, dynamic> data) {
    final type = itemType(data);
    if (type != '交通/移动') {
      return values.firstWhere((k) => k.type == type, orElse: () => other);
    }
    final raw = fieldText(data, 'mode').trim();
    return switch (raw.isEmpty ? data['type'] : raw) {
      '自驾' || '驾车' || '开车' => drive,
      '公共交通' ||
      '市内交通' ||
      '公交' ||
      '公交车' ||
      '巴士' ||
      '地铁' ||
      '轻轨' ||
      '电车' => transit,
      '出租车' || '打车' || '网约车' => taxi,
      '步行' || '徒步' => walk,
      '骑行' || '自行车' => cycle,
      _ => transfer,
    };
  }
}

String activityLabel(Map<String, dynamic> data) {
  final kind = ActivityKind.of(data);
  if (kind == ActivityKind.transfer || kind == ActivityKind.transit) {
    final mode = fieldText(data, 'mode').trim();
    if (mode.isNotEmpty) return mode;
  }
  return kind.label;
}

// Snapshot order when opening the picker so an incoming sync cannot move a
// target under the pointer. Count a rental, flight or stay once, not per day.
class ActivityChoices {
  final ranked = [...ActivityKind.values];
  final groups = ['游览', '交通', '住宿', '餐饮', '购物', '其他'];
  ActivityChoices(Iterable<Record> items) {
    final counts = <ActivityKind, int>{};
    final totals = <String, int>{};
    for (final r in items) {
      final kind = ActivityKind.of(r.data);
      counts[kind] = (counts[kind] ?? 0) + 1;
      totals[kind.group] = (totals[kind.group] ?? 0) + 1;
    }
    void rank<T>(List<T> list, Map<T, int> frequency) {
      final fixed = [...list];
      list.sort((a, b) {
        final n = (frequency[b] ?? 0).compareTo(frequency[a] ?? 0);
        return n != 0 ? n : fixed.indexOf(a).compareTo(fixed.indexOf(b));
      });
    }

    rank(ranked, counts);
    rank(groups, totals);
  }
}

bool isTransport(String type) => [
  '航班',
  '铁路',
  '交通/移动',
  '市内交通',
  '自驾',
  '出租车',
  '长途汽车',
  '轮渡',
  '租车',
].contains(type);
bool scheduledTransport(String type) =>
    ['航班', '铁路', '长途汽车', '轮渡'].contains(type);
String fieldText(Map<String, dynamic> d, String key) =>
    (d['fields'] as Map)[key] as String? ?? '';
String itemTitle(Map<String, dynamic> d) {
  if (isTransport(d['type'])) {
    final from = fieldText(d, 'origin'), to = fieldText(d, 'destination');
    if (from.isNotEmpty || to.isNotEmpty) {
      return '${from.isEmpty ? '出发地待定' : from} → ${to.isEmpty ? '目的地待定' : to}';
    }
  }
  if ((d['name'] as String).trim().isNotEmpty) return d['name'];
  return fieldText(d, 'number').isNotEmpty
      ? fieldText(d, 'number')
      : activityLabel(d);
}

String itemDate(Record trip, Map<String, dynamic> d, bool end) {
  final fixed = fieldText(d, end ? 'endDate' : 'startDate');
  return fixed.isNotEmpty
      ? fixed
      : dayDate(trip.data, d[end ? 'endDay' : 'day']);
}

String dayLabel(Record trip, int day) => day == 0
    ? '待安排'
    : '${dayDate(trip.data, day).isEmpty ? '' : '${dayDate(trip.data, day)} · '}第 $day 天';
String dayTitle(Record trip, int day) {
  final date = parseDate(dayDate(trip.data, day));
  return date == null
      ? '第 $day 天'
      : '${date.month}月${date.day}日 · 周${'一二三四五六日'[date.weekday - 1]}';
}

String daySubtitle(Record trip, int day) {
  final date = parseDate(dayDate(trip.data, day));
  return date == null ? '' : '第 $day 天';
}

String durationText(String value) {
  final minutes = int.tryParse(value);
  if (minutes == null) return value;
  return '${minutes >= 60 ? '${minutes ~/ 60}小时' : ''}${minutes % 60 != 0 || minutes == 0 ? '${minutes % 60}分钟' : ''}';
}

String itemBudgetText(Record trip, Record item, {bool whole = false}) {
  return costsBudgetText(item.data['costs'], whole: whole);
}

String costsBudgetText(List costs, {bool whole = false}) {
  if (costs.isEmpty) return '';
  final budget = Budget.costs(costs);
  if (budget.byCurrency.isEmpty) return whole ? '整条行程预算未估算' : '预算未估算';
  final values = [
    for (final c in currencies.where(budget.byCurrency.containsKey))
      '$c ${formatUnits(budget.byCurrency[c]!, digits(c))}',
  ];
  return '${whole ? '整条行程预算' : '预计'}：${values.join(' · ')}${budget.unknown > 0 ? ' · 含未估算' : ''}';
}

String dateWarning(Record trip, Map<String, dynamic> d) {
  final warnings = <String>[];
  for (final end in [false, true]) {
    final fixed = fieldText(d, end ? 'endDate' : 'startDate');
    final planned = dayDate(trip.data, d[end ? 'endDay' : 'day']);
    if (fixed.isNotEmpty && planned.isNotEmpty && fixed != planned) {
      warnings.add('${end ? '结束' : '开始'}固定日期 $fixed 与旅行日 $planned 不同，请确认');
    }
  }
  return warnings.join('\n');
}

class PlanNode {
  final Record item;
  final int day;
  final String role;
  PlanNode(this.item, this.day, [this.role = 'start']);
  String get id => role == 'start' ? item.id : '${item.id}@$role';
  bool get end => role == 'end';
  bool get stay => role == 'stay';
  String get time {
    if (stay) return '';
    final d = item.data;
    final value = fieldText(d, end ? 'endTime' : 'startTime');
    return value.isNotEmpty || end ? value : fieldText(d, 'reservationTime');
  }

  bool get appointment =>
      !end &&
      !stay &&
      fieldText(item.data, 'startTime').isEmpty &&
      fieldText(item.data, 'reservationTime').isNotEmpty;
  String get prefix => stay
      ? ''
      : itemType(item.data) == '住宿'
      ? (end ? '退房 · ' : '入住 · ')
      : itemType(item.data) == '租车'
      ? (end ? '还车 · ' : '取车 · ')
      : end
      ? '抵达 · '
      : '';
}

List<PlanNode> planNodes(Iterable<Record> items) {
  final nodes = <PlanNode>[];
  for (final item in items) {
    final d = item.data, type = itemType(d);
    final start = d['day'] as int, end = d['endDay'] as int;
    if (type == '住宿' && start > 0) {
      // A partial stay still has a visible draft on its known check-in day.
      for (var day = start; day < (end > start ? end : start + 1); day++) {
        nodes.add(PlanNode(item, day, 'stay'));
      }
      if (fieldText(d, 'startTime').isNotEmpty) {
        nodes.add(PlanNode(item, start));
      }
      if (end > 0 && fieldText(d, 'endTime').isNotEmpty) {
        nodes.add(PlanNode(item, end, 'end'));
      }
    } else {
      nodes.add(PlanNode(item, start));
      if (end > 0 &&
          ((scheduledTransport(type) && start != end) || type == '租车')) {
        nodes.add(PlanNode(item, end, 'end'));
      }
    }
  }
  return nodes;
}

List<PlanNode> orderedNodes(
  List<PlanNode> rows,
  List ids, {
  bool timed = true,
}) {
  final positions = {for (var i = 0; i < ids.length; i++) ids[i]: i};
  rows.sort((a, b) {
    final x = positions[a.id], y = positions[b.id];
    if (x != null || y != null) {
      return (x ?? ids.length).compareTo(y ?? ids.length);
    }
    final result = a.item.modified.compareTo(b.item.modified);
    return result != 0 ? result : a.id.compareTo(b.id);
  });
  if (!timed) return rows;
  final leading = <PlanNode>[];
  final groups = <List<PlanNode>>[];
  for (final node in rows) {
    if (node.time.isNotEmpty) {
      groups.add([node]);
    } else {
      (groups.isEmpty ? leading : groups.last).add(node);
    }
  }
  final original = {
    for (var i = 0; i < groups.length; i++) groups[i].first.id: i,
  };
  groups.sort((a, b) {
    final t = a.first.time.compareTo(b.first.time);
    return t != 0 ? t : original[a.first.id]!.compareTo(original[b.first.id]!);
  });
  return [...leading, for (final group in groups) ...group];
}
