import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_theme.dart';

/// The hours a traveller wants to be out on a given day.
@immutable
class TimeWindow {
  final TimeOfDay start;
  final TimeOfDay end;

  const TimeWindow(this.start, this.end);

  @override
  bool operator ==(Object other) =>
      other is TimeWindow && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start.hour, start.minute, end.hour, end.minute);

  @override
  String toString() => '${timeLabel(start)} – ${timeLabel(end)}';
}

/// The shortest window worth planning, and the guarantee that makes the pair
/// valid: the backend rejects `end <= start` outright
/// (itinerary/requirements._build_day_windows), so a traveller must not be
/// able to reach that state at all.
const int minWindowMinutes = 60;

const int _lastMinuteOfDay = 24 * 60 - 1;

int _minutesOf(TimeOfDay t) => t.hour * 60 + t.minute;

TimeOfDay _timeOf(int minutes) {
  final clamped = minutes.clamp(0, _lastMinuteOfDay);
  return TimeOfDay(hour: clamped ~/ 60, minute: clamped % 60);
}

/// "9:00 AM". Shared so the wizard and Quick Build cannot drift apart.
String timeLabel(TimeOfDay t) {
  final period = t.hour >= 12 ? 'PM' : 'AM';
  int h = t.hour % 12;
  if (h == 0) h = 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} $period';
}

/// The window after the traveller picks a new START.
///
/// The end is left exactly where it was whenever that still makes sense. Only
/// when the new start would swallow it does the end move, and then it moves by
/// the span the window already had -- someone dragging a 9-to-6 day later
/// keeps a nine-hour day rather than being handed an arbitrary one.
TimeWindow windowWithStart(TimeWindow current, TimeOfDay picked) {
  final start = _minutesOf(picked).clamp(0, _lastMinuteOfDay - minWindowMinutes);
  var end = _minutesOf(current.end);
  if (end - start < minWindowMinutes) {
    final span = math.max(
        minWindowMinutes, _minutesOf(current.end) - _minutesOf(current.start));
    end = math.min(_lastMinuteOfDay, start + span);
  }
  return TimeWindow(_timeOf(start), _timeOf(end));
}

/// The window after the traveller picks a new END. The mirror of
/// [windowWithStart]: the start only moves when it has to, and by the span the
/// window already had.
TimeWindow windowWithEnd(TimeWindow current, TimeOfDay picked) {
  final end = _minutesOf(picked).clamp(minWindowMinutes, _lastMinuteOfDay);
  var start = _minutesOf(current.start);
  if (end - start < minWindowMinutes) {
    final span = math.max(
        minWindowMinutes, _minutesOf(current.end) - _minutesOf(current.start));
    start = math.max(0, end - span);
  }
  return TimeWindow(_timeOf(start), _timeOf(end));
}

/// A time picker in GoYo's palette.
///
/// Lifted out of the wizard so Quick Build asks the question the same way; the
/// two screens now share one control rather than two that look alike today.
Future<TimeOfDay?> pickGoYoTime(BuildContext context, TimeOfDay initial) {
  return showTimePicker(
    context: context,
    initialTime: initial,
    builder: (context, child) => Theme(
      data: Theme.of(context).copyWith(
        colorScheme: GoYo.dark
            ? const ColorScheme.dark(
                primary: GoYo.verdigris,
                onPrimary: GoYo.abyss,
                surface: Color(0xFF161B28),
              )
            : const ColorScheme.light(
                primary: GoYo.verdigrisDeep,
                onPrimary: Colors.white,
                onSurface: GoYo.abyss,
              ),
      ),
      child: child ?? const SizedBox.shrink(),
    ),
  );
}


/// The touring window a plan was built with, read back out of its own request.
///
/// Restored alongside the area when a trip is reloaded, so "Edit trip" shows
/// the hours the traveller actually chose rather than the 9-to-6 default.
/// Only the first day's window is taken: the wizard can vary them per day, but
/// this is the single pair the sheet and the global state hold.
TimeWindow? touringWindowFromPayload(Map<String, dynamic>? payload) {
  final windows = payload?['day_windows'];
  if (windows is! List || windows.isEmpty) return null;
  final first = windows.first;
  if (first is! List || first.length < 2) return null;
  final start = _parseHhmm(first[0]);
  final end = _parseHhmm(first[1]);
  if (start == null || end == null) return null;
  if (_minutesOf(end) <= _minutesOf(start)) return null;
  return TimeWindow(start, end);
}

TimeOfDay? _parseHhmm(Object? value) {
  final match = RegExp(r'^\s*(\d{1,2}):(\d{2})').firstMatch('${value ?? ''}');
  if (match == null) return null;
  final h = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  if (h > 23 || m > 59) return null;
  return TimeOfDay(hour: h, minute: m);
}

