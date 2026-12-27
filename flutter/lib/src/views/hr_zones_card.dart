import 'package:flutter/material.dart';

import '../hr_zones.dart';
import '../theme.dart';

/// Time in each heart rate zone of one run.
class HrZonesCard extends StatelessWidget {
  final HrZones zones;

  /// In zones 1 to 5.
  final List<int> seconds;

  const HrZonesCard({super.key, required this.zones, required this.seconds});

  static String _duration(int seconds) =>
      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final total = seconds.fold(0, (a, b) => a + b);
    final limits = zones.limits;
    String range(int i) => switch (i) {
      0 => '< ${limits[0]}',
      4 => '≥ ${limits[3]}',
      _ => '${limits[i - 1]}–${limits[i] - 1}',
    };
    const small = TextStyle(fontSize: 11, color: MontColors.textSecondary);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    'Heart rate zones',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const Spacer(),
                  Text(
                    '${easyPercent(seconds)}% easy',
                    style: const TextStyle(fontSize: 13),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: SizedBox(
                  height: 12,
                  child: Row(
                    spacing: 2,
                    children: [
                      for (final (i, s) in seconds.indexed)
                        if (s > 0)
                          Expanded(
                            flex: s,
                            child: ColoredBox(
                              color: hrZoneColors[i],
                              child: const SizedBox.expand(),
                            ),
                          ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (i, s) in seconds.indexed)
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          HrZoneLabel(zone: i),
                          const SizedBox(height: 2),
                          Text(
                            _duration(s),
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text('${(s * 100 / total).round()}%', style: small),
                          Text(range(i), style: small),
                        ],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(zones.note, style: small),
            ],
          ),
        ),
      ),
    );
  }
}

class HrZoneLabel extends StatelessWidget {
  final int zone;

  const HrZoneLabel({super.key, required this.zone});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: hrZoneColors[zone],
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      const SizedBox(width: 4),
      Text(
        'Z${zone + 1}',
        style: const TextStyle(fontSize: 11, color: MontColors.textSecondary),
      ),
    ],
  );
}
