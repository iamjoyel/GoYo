import 'dart:convert';

/// How one day of a spot's week reads. The server has already applied the
/// rule (a day's own hours, else the spot's usual hours, else unlisted), so
/// the app never has to guess what a blank day means.
enum DayHoursKind { open, closed, allDay, unlisted }

class DayHours {
  /// 0 = Monday .. 6 = Sunday, as the server sends it.
  final int weekday;
  final DayHoursKind kind;

  /// "HH:MM", set only for an [DayHoursKind.open] day. A window that closes
  /// at or before it opens (22:00 – 02:00) runs past midnight.
  final String? opens;
  final String? closes;

  const DayHours({required this.weekday, required this.kind, this.opens, this.closes});

  String get label => switch (kind) {
        DayHoursKind.open => '$opens – $closes',
        DayHoursKind.closed => 'Closed',
        DayHoursKind.allDay => 'Open 24 hours',
        DayHoursKind.unlisted => 'Hours not listed',
      };
}

/// A spot's week of opening hours (GET /api/app/places/{id}/hours).
class WeekHours {
  final List<DayHours> days;
  final int? lastAdmissionMinutes;

  const WeekHours({required this.days, this.lastAdmissionMinutes});

  static const dayNames = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
  ];

  static final _hhmm = RegExp(r'^\d{2}:\d{2}$');

  /// The week in [body], or null for anything that is not exactly seven
  /// well-formed days in order. A garbled answer is a failed load: shown as
  /// "couldn't load", never as somebody's opening hours.
  static WeekHours? tryParse(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final raw = json['days'];
      if (raw is! List || raw.length != 7) return null;
      final days = <DayHours>[];
      for (var i = 0; i < 7; i++) {
        final d = raw[i];
        if (d is! Map || d['weekday'] != i) return null;
        final kind = switch (d['kind']) {
          'open' => DayHoursKind.open,
          'closed' => DayHoursKind.closed,
          'all_day' => DayHoursKind.allDay,
          'unlisted' => DayHoursKind.unlisted,
          _ => null,
        };
        if (kind == null) return null;
        final opens = d['opens'], closes = d['closes'];
        if (kind == DayHoursKind.open &&
            !(opens is String && _hhmm.hasMatch(opens) && closes is String && _hhmm.hasMatch(closes))) {
          return null;
        }
        days.add(DayHours(
          weekday: i,
          kind: kind,
          opens: kind == DayHoursKind.open ? opens as String : null,
          closes: kind == DayHoursKind.open ? closes as String : null,
        ));
      }
      final last = json['last_admission_minutes'];
      return WeekHours(days: days, lastAdmissionMinutes: last is int && last > 0 ? last : null);
    } catch (_) {
      return null;
    }
  }

  /// Today on the device's own calendar. Dart counts Monday as 1.
  DayHours today(DateTime now) => days[now.weekday - 1];

  String todayLabel(DateTime now) {
    final day = today(now);
    return switch (day.kind) {
      DayHoursKind.open => 'Today ${day.label}',
      DayHoursKind.closed => 'Closed today',
      DayHoursKind.allDay => 'Open 24 hours today',
      DayHoursKind.unlisted => 'Hours not listed today',
    };
  }

  /// Whether any day says something. A week of "Hours not listed" is not
  /// worth a row on the spot card.
  bool get anyListed => days.any((d) => d.kind != DayHoursKind.unlisted);

  String? get lastEntryNote {
    final m = lastAdmissionMinutes;
    if (m == null) return null;
    final span = m < 60 ? '$m min' : (m % 60 == 0 ? '${m ~/ 60} h' : '${m ~/ 60} h ${m % 60} min');
    return 'Last entry $span before closing';
  }
}
