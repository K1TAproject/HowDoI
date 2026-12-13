import 'package:flutter/material.dart';
import 'planner.dart';

IconData activityIcon(ActivityKind kind, {String mode = ''}) => switch (kind) {
  ActivityKind.visit => Icons.photo_camera_outlined,
  ActivityKind.food => Icons.restaurant_outlined,
  ActivityKind.shopping => Icons.shopping_bag_outlined,
  ActivityKind.other => Icons.event_note_outlined,
  ActivityKind.stay => Icons.bed_outlined,
  ActivityKind.drive => Icons.directions_car_outlined,
  ActivityKind.transit =>
    mode == '地铁' ? Icons.subway_outlined : Icons.directions_bus_outlined,
  ActivityKind.train => Icons.train_outlined,
  ActivityKind.flight => Icons.flight_outlined,
  ActivityKind.ferry => Icons.directions_boat_outlined,
  ActivityKind.coach => Icons.airport_shuttle_outlined,
  ActivityKind.walk => Icons.directions_walk,
  ActivityKind.cycle => Icons.directions_bike,
  ActivityKind.taxi => Icons.local_taxi_outlined,
  ActivityKind.rental => Icons.car_rental_outlined,
  // Old free-form modes carry no timetable. Keep their icon without
  // silently turning them into scheduled records.
  ActivityKind.transfer => switch (mode) {
    '航班' || '飞机' => Icons.flight_outlined,
    '铁路' || '火车' || '高铁' => Icons.train_outlined,
    '长途汽车' || '大巴' => Icons.airport_shuttle_outlined,
    '轮渡' || '船' || '渡轮' => Icons.directions_boat_outlined,
    _ => Icons.route_outlined,
  },
};

class ActivityPicker extends StatefulWidget {
  final ActivityChoices choices;
  final ActivityKind current;
  const ActivityPicker({
    super.key,
    required this.choices,
    required this.current,
  });

  @override
  State<ActivityPicker> createState() => _ActivityPickerState();
}

class _ActivityPickerState extends State<ActivityPicker> {
  bool transport = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final options = transport
        ? widget.choices.ranked.where((k) => k.group == '交通').toList()
        : [
            for (final group in widget.choices.groups)
              if (group == '交通')
                null
              else
                ActivityKind.values.firstWhere((k) => k.group == group),
          ];
    Widget option(ActivityKind? kind) {
      final label = kind?.label ?? '交通';
      final active = kind == null
          ? widget.current.group == label
          : widget.current == kind;
      final foreground = active ? colors.primary : colors.onSurface;
      return Semantics(
        selected: active,
        child: OutlinedButton(
          key: ValueKey('kind:$label'),
          style: OutlinedButton.styleFrom(
            foregroundColor: foreground,
            backgroundColor: active ? colors.primaryContainer : colors.surface,
            side: BorderSide(
              color: active ? colors.primary : colors.outlineVariant,
            ),
            minimumSize: const Size(0, 62),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          onPressed: () {
            if (kind == null) {
              setState(() => transport = true);
            } else {
              Navigator.pop(context, kind);
            }
          },
          child: Row(
            children: [
              Icon(
                kind == null ? Icons.route_outlined : activityIcon(kind),
                size: 22,
                color: colors.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: foreground,
                      ),
                    ),
                    if (kind == ActivityKind.rental)
                      Text('取车 / 还车', style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              if (kind == null) const Icon(Icons.chevron_right, size: 18),
            ],
          ),
        ),
      );
    }

    return PopScope<ActivityKind>(
      canPop: !transport,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && transport) setState(() => transport = false);
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 430),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(transport ? 4 : 18, 8, 6, 4),
                child: Row(
                  children: [
                    if (transport)
                      IconButton(
                        tooltip: '返回活动类型',
                        onPressed: () => setState(() => transport = false),
                        icon: const Icon(Icons.arrow_back),
                      ),
                    Expanded(
                      child: Text(
                        transport ? '交通方式' : '活动类型',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  key: ValueKey(transport),
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 16),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.maxWidth;
                      final twoColumns =
                          width >= 250 &&
                          MediaQuery.textScalerOf(context).scale(16) * 4 + 54 <=
                              (width - 10) / 2;
                      return Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          for (var i = 0; i < options.length; i++)
                            SizedBox(
                              width:
                                  twoColumns &&
                                      !(options.length.isOdd &&
                                          i == options.length - 1)
                                  ? (width - 10) / 2
                                  : width,
                              child: option(options[i]),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
