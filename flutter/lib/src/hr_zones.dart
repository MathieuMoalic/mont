import 'package:flutter/material.dart';

/// The limits of the five heart rate zones.
class HrZones {
  /// Lowest heart rates of zones 2 to 5.
  final List<int> limits;

  /// The user's own limits, rather than shares of the maximum.
  final bool custom;
  final int? maxHr;

  /// Set in the profile, rather than the highest value seen in a run.
  final bool maxFromProfile;

  const HrZones({
    required this.limits,
    this.custom = false,
    this.maxHr,
    this.maxFromProfile = false,
  });

  factory HrZones.fromJson(Map<String, dynamic> j) => HrZones(
    limits: (j['limits'] as List).cast<int>(),
    custom: j['custom'] as bool,
    maxHr: j['max_hr'] as int?,
    maxFromProfile: j['max_from_profile'] as bool,
  );

  static List<int> defaultLimits(int maxHr) => [
    for (final percent in [60, 70, 80, 90]) (maxHr * percent / 100).ceil(),
  ];

  String get note => custom
      ? 'Your own zones'
      : maxFromProfile
      ? 'Max $maxHr bpm'
      : 'Max $maxHr bpm, the highest in your runs. '
            'Set yours in Settings → Profile';
}

/// Seconds of several runs in zones 1 to 5, by run ID.
class RunZones {
  final HrZones? zones;
  final Map<int, List<int>> seconds;

  const RunZones({this.zones, this.seconds = const {}});

  factory RunZones.fromJson(Map<String, dynamic> j) => RunZones(
    zones: j['limits'] == null ? null : HrZones.fromJson(j),
    seconds: {
      for (final run in (j['runs'] as List).cast<Map<String, dynamic>>())
        run['run_id'] as int: (run['seconds'] as List).cast<int>(),
    },
  );
}

/// Blue for easy, grey for steady, red for hard.
const hrZoneColors = [
  Color(0xFF2F6FD0),
  Color(0xFF7FB2F0),
  Color(0xFF85858F),
  Color(0xFFF0A06A),
  Color(0xFFE5484D),
];

/// Share of the time in zones 1 and 2, in percent.
int easyPercent(List<int> seconds) {
  final total = seconds.fold(0, (a, b) => a + b);
  return total == 0 ? 0 : ((seconds[0] + seconds[1]) * 100 / total).round();
}
