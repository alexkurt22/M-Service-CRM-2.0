import 'dart:async';
import 'dart:io' show Platform;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../main.dart' show logWindowsError, navigatorKey;
import '../screens/login_screen.dart';
import '../services/windows_desktop_service.dart';
import '../theme/app_theme.dart';
import 'phone_helper.dart';

/// Все ключи SharedPreferences, отвечающие за сессию и автологин сотрудника.
/// Тема (`is_dark_mode` / `is_dark_theme`) и настройки Windows (`win_*`) НЕ трогаются.
const List<String> kEmployeeSessionPrefKeys = [
  'employee_phone',
  'employee_name',
  'employee_role',
  'employee_permissions',
  'employee_id',
  'staff_phone',
  'staff_name',
  'staff_role',
];

/// Гарантированно очищает все ключи сессии сотрудника в SharedPreferences,
/// сохраняя тему (`is_dark_mode` / `is_dark_theme`) и настройки окна/звука Windows.
Future<void> clearEmployeeSessionPrefs(SharedPreferences prefs) async {
  for (final key in kEmployeeSessionPrefKeys) {
    if (prefs.containsKey(key)) {
      await prefs.remove(key);
    }
  }
}

/// Безопасная отписка от топика `admins` и очистка `fcm_token` в Firestore
/// с жёстким таймаутом 2 секунды, чтобы проблемы с сетью/FCM никогда не блокировали выход.
Future<void> revokeEmployeePushAccessSafely(String phone) async {
  final List<Future<void>> tasks = [];

  if (!kIsWeb && !Platform.isWindows) {
    tasks.add(
      FirebaseMessaging.instance
          .unsubscribeFromTopic('admins')
          .timeout(const Duration(seconds: 2))
          .catchError((Object e, StackTrace st) {
        debugPrint('Не удалось отписаться от топика admins: $e');
        logWindowsError('LOGOUT_UNSUBSCRIBE_TOPIC', e, st);
      }),
    );
  }

  final rawClean = phone.trim();
  final cleanPhone =
      rawClean.isNotEmpty ? (normalizeTmPhone(rawClean) ?? rawClean) : '';
  if (cleanPhone.isNotEmpty) {
    tasks.add(
      FirebaseFirestore.instance
          .collection('employees')
          .doc(cleanPhone)
          .update({'fcm_token': FieldValue.delete()})
          .timeout(const Duration(seconds: 2))
          .catchError((Object e) {
        debugPrint('Не удалось очистить fcm_token для $cleanPhone: $e');
      }),
    );
  }

  if (tasks.isEmpty) return;

  try {
    await Future.wait(tasks).timeout(const Duration(seconds: 2));
  } catch (e) {
    debugPrint('Таймаут сетевой очистки при выходе: $e');
  }
}

/// Единая надёжная процедура выхода из аккаунта CRM (для бокового меню и Настроек).
/// Возвращает `true`, если пользователь подтвердил выход.
Future<bool> confirmAndSignOutEmployee(
  BuildContext rootContext, {
  String currentPhone = '',
  VoidCallback? onConfirmedBeforeCleanup,
  String dialogMessage =
      'Вы точно хотите выйти из CRM? Push-уведомления на этом устройстве будут отключены.',
}) async {
  final c = rootContext.appColors;

  final bool? confirm = await showDialog<bool>(
    context: rootContext,
    useRootNavigator: true,
    builder: (ctx) => AlertDialog(
      title: Row(
        children: [
          Icon(Icons.logout_rounded, color: c.danger, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Выход из аккаунта',
              style: AppTheme.displayStyle(fontSize: 18, color: c.textPrimary),
            ),
          ),
        ],
      ),
      content: Text(
        dialogMessage,
        style: TextStyle(color: c.textSecondary),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: c.danger,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Выйти'),
        ),
      ],
    ),
  );

  if (confirm != true) return false;

  onConfirmedBeforeCleanup?.call();

  if (!kIsWeb && Platform.isWindows) {
    try {
      windowsDesktopService.stopEventListeners();
    } catch (_) {}
  }

  SharedPreferences? prefs;
  String phoneToRevoke = currentPhone.trim();
  try {
    prefs = await SharedPreferences.getInstance();
    if (phoneToRevoke.isEmpty) {
      phoneToRevoke = (prefs.getString('employee_phone') ?? '').trim();
    }
  } catch (e) {
    debugPrint('Ошибка чтения SharedPreferences при выходе: $e');
  }

  // Сетевая очистка FCM и токена — строго с таймаутом 2 сек, никогда не блокирует выход
  await revokeEmployeePushAccessSafely(phoneToRevoke);

  // Гарантированно удаляем все ключи сессии сотрудника (сохраняя тему и настройки окна Windows)
  try {
    prefs ??= await SharedPreferences.getInstance();
    await clearEmployeeSessionPrefs(prefs);
  } catch (e) {
    debugPrint('Ошибка очистки SharedPreferences при выходе: $e');
  }

  final route = MaterialPageRoute(builder: (_) => const LoginScreen());
  if (rootContext.mounted) {
    Navigator.of(rootContext, rootNavigator: true).pushAndRemoveUntil(
      route,
      (_) => false,
    );
  } else {
    navigatorKey.currentState?.pushAndRemoveUntil(route, (_) => false);
  }

  return true;
}
