/// F-20 pain guard (v7 `KC-painguard.js`): when the person reported discomfort
/// above the threshold, the report does not offer a session.
library;

import '../../intake/domain/intake_models.dart';

/// Discomfort out of 10. The guard is on ABOVE this, so 6 is still allowed.
const num kPainGuardThreshold = 6;

/// Key a fresh report carries its score under. A saved report has the full
/// `intakeData` instead.
const String kReportedDiscomfortKey = 'reportedDiscomfort';

const String kPainGuardTitle = 'Check with a professional first';

const String kPainGuardText =
    'You reported discomfort above $kPainGuardThreshold out of 10. '
    'Hydrawav3 is a general wellness and performance platform and does not '
    'assess discomfort. Please have a qualified professional look at this '
    'before running a session.';

const String kPainGuardReason =
    'Start is off. You reported discomfort above $kPainGuardThreshold out of '
    '10. Please check with a qualified professional before running a session.';

num? _num(Object? v) => v is num ? v : num.tryParse('${v ?? ''}'.trim());

num? _max(Iterable<num> all) =>
    all.isEmpty ? null : all.reduce((a, b) => a > b ? a : b);

/// Highest discomfort in the answers a report is made from.
num? assessmentDiscomfort(GuidedAssessmentData d) =>
    _max(d.discomfortAreas.map((a) => a.discomfortBefore));

/// Highest discomfort a report was made from, or null when it carries none.
num? reportDiscomfort(Map<String, dynamic>? report) {
  if (report == null) return null;
  final intake = report['intakeData'];
  final areas = intake is Map ? intake['discomfort_areas'] : null;
  return _max([
    _num(report[kReportedDiscomfortKey]),
    if (areas is List)
      for (final a in areas)
        if (a is Map) _num(a['pain_level']),
  ].whereType<num>());
}

bool painGuardOn(num? discomfort) =>
    discomfort != null && discomfort > kPainGuardThreshold;
