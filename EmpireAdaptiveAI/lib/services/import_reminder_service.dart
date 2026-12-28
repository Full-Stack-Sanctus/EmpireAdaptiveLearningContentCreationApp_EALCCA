import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Schedules a daily local notification nudging a busy user to import or
/// share data for fine-tuning. Entirely on-device: no server, no push
/// service, nothing sent anywhere - it's just the OS alarm clock showing a
/// notification at a time the user picked (or a sensible default).
class ImportReminderService {
  static const _notifId = 7001;
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  Future<void> _ensureInit() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    try {
      final deviceTimezone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(deviceTimezone.identifier));
    } catch (_) {
      // Fall back to the package default if the OS timezone cannot be read.
    }
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosInit = DarwinInitializationSettings();
    await _plugin.initialize(
      const InitializationSettings(android: androidInit, iOS: iosInit),
    );
    _initialized = true;
  }

  /// Ask the user for notification permission. On iOS this is required
  /// before any notification can be shown; on Android 13+ it maps to
  /// POST_NOTIFICATIONS (already declared in the manifest).
  Future<bool> requestPermission() async {
    await _ensureInit();
    final iosGranted = await _plugin
        .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>()
        ?.requestPermissions(alert: true, badge: true, sound: true);
    final androidGranted = await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
    final granted = (iosGranted ?? true) && (androidGranted ?? true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notification_permission_granted', granted);
    return granted;
  }

  /// Schedules (or re-schedules) a daily reminder at [hour]:[minute] local
  /// time. Safe to call again with a new time - it replaces the old one.
  Future<void> scheduleDaily({int hour = 19, int minute = 0}) async {
    await _ensureInit();
    final now = tz.TZDateTime.now(tz.local);
    var scheduled =
        tz.TZDateTime(tz.local, now.year, now.month, now.day, hour, minute);
    if (scheduled.isBefore(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }

    await _plugin.zonedSchedule(
      _notifId,
      'Got a minute for EmpireAdaptiveAI?',
      'Share or import anything new so your style profile stays up to date.',
      scheduled,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'import_reminders_sound_v2',
          'Data import reminders',
          channelDescription:
              'A daily nudge to share or import text for fine-tuning data.',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          playSound: true,
        ),
        iOS: DarwinNotificationDetails(presentAlert: true, presentBadge: true, presentSound: true),
      ),
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.time, // repeats daily
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('import_reminder_scheduled', true);
    await prefs.setInt('import_reminder_hour', hour);
    await prefs.setInt('import_reminder_minute', minute);
    await prefs.setString('import_reminder_timezone', tz.local.name);
    await prefs.setString(
        'import_reminder_last_scheduled_at', DateTime.now().toIso8601String());
  }

  Future<void> showTestNotification() async {
    await _ensureInit();
    await _plugin.show(
      _notifId + 1,
      'EmpireAdaptiveAI notifications are working',
      'You can now receive your content and data-import reminders.',
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'import_reminders_sound_v2',
          'Data import reminders',
          channelDescription: 'A daily nudge to share or import new content.',
          importance: Importance.high,
          priority: Priority.high,
          playSound: true,
        ),
        iOS: DarwinNotificationDetails(presentAlert: true, presentBadge: true, presentSound: true),
      ),
    );
  }

  Future<void> cancel() async {
    await _ensureInit();
    await _plugin.cancel(_notifId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('import_reminder_scheduled', false);
  }
}
