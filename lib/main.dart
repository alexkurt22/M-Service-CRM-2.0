import 'dart:async';
import 'dart:io' show Directory, File, FileMode, Platform, exit;
import 'package:flutter/foundation.dart' show PlatformDispatcher, kIsWeb;
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'firebase_options.dart';
import 'screens/dashboard_screen.dart';
import 'screens/login_screen.dart';
import 'screens/orders_screen.dart';
import 'screens/chat_lists_screen.dart';
import 'services/windows_desktop_service.dart';
import 'theme/app_theme.dart';
import 'theme/brand_config.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
final ValueNotifier<ThemeMode> crmThemeNotifier = ValueNotifier(ThemeMode.light);

/// Записывает необработанные ошибки в локальный лог-файл на Windows:
/// %APPDATA%\MServiceCRM\crash_log.txt (с запасным путём %TEMP%\mservice_crm_crash_log.txt).
void logWindowsError(String source, Object error, StackTrace? stackTrace) {
  if (kIsWeb || !Platform.isWindows) return;
  final entry =
      '[${DateTime.now().toIso8601String()}] [$source]\n$error\n${stackTrace ?? ''}\n----------------------------------------\n';
  try {
    final appData = Platform.environment['APPDATA'];
    if (appData != null && appData.isNotEmpty) {
      final dir = Directory('$appData\\MServiceCRM');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      File('${dir.path}\\crash_log.txt')
          .writeAsStringSync(entry, mode: FileMode.append, flush: true);
      return;
    }
  } catch (_) {}

  try {
    File('${Directory.systemTemp.path}\\mservice_crm_crash_log.txt')
        .writeAsStringSync(entry, mode: FileMode.append, flush: true);
  } catch (_) {}
}

/// Удаляет старый кэш LevelDB Firestore (%LOCALAPPDATA%\firestore), оставшийся от
/// предыдущих сборок с cloud_firestore 5.x (где persistenceEnabled: false игнорировался).
void _clearLegacyWindowsFirestoreCache() {
  if (kIsWeb || !Platform.isWindows) return;
  try {
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData == null || localAppData.isEmpty) return;
    final firestoreDir = Directory('$localAppData\\firestore');
    if (firestoreDir.existsSync()) {
      firestoreDir.deleteSync(recursive: true);
    }
  } catch (e, st) {
    logWindowsError('CLEAR_FIRESTORE_CACHE', e, st);
  }
}

void main(List<String> args) {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    FlutterError.onError = (FlutterErrorDetails details) {
      FlutterError.presentError(details);
      logWindowsError('FLUTTER_ERROR', details.exception, details.stack);
    };

    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      logWindowsError('PLATFORM_DISPATCHER', error, stack);
      return true;
    };

    // 1. Защита от второй копии (Single Instance) на Windows — ДО запуска окна и Firebase
    if (!kIsWeb && Platform.isWindows) {
      final isFirstInstance =
          await windowsDesktopService.ensureSingleInstance();
      if (!isFirstInstance) {
        exit(0);
      }
      await windowsDesktopService.initWindowAndTray(args);
    }

    try {
      _clearLegacyWindowsFirestoreCache();

      // Лёгкий ретрай инициализации Firebase на случай холодного старта ПК
      Object? lastInitError;
      StackTrace? lastInitStack;
      bool firebaseReady = false;
      for (int attempt = 1; attempt <= 3; attempt++) {
        try {
          await Firebase.initializeApp(
            options: (kIsWeb || Platform.isWindows)
                ? DefaultFirebaseOptions.web
                : DefaultFirebaseOptions.currentPlatform,
          );
          firebaseReady = true;
          break;
        } catch (e, st) {
          lastInitError = e;
          lastInitStack = st;
          logWindowsError('FIREBASE_INIT_ATTEMPT_$attempt', e, st);
          if (attempt < 3) {
            await Future.delayed(Duration(seconds: attempt * 2));
          }
        }
      }
      if (!firebaseReady && lastInitError != null) {
        Error.throwWithStackTrace(
          lastInitError,
          lastInitStack ?? StackTrace.current,
        );
      }

      // КРИТИЧЕСКИЙ ФИКС WINDOWS: отключаем LevelDB-персистентность Firestore
      // ДО первого обращения к базе, чтобы избежать тихого падения C++ SDK.
      if (!kIsWeb && Platform.isWindows) {
        FirebaseFirestore.instance.settings = const Settings(
          persistenceEnabled: false,
        );
      }

      final prefs = await SharedPreferences.getInstance();
      final savedPhone = prefs.getString('employee_phone');
      final bool isDarkSaved = prefs.getBool('is_dark_mode') ?? false;
      crmThemeNotifier.value = isDarkSaved ? ThemeMode.dark : ThemeMode.light;

      // Если сессия сохранена — сразу открываем Dashboard без блокировки запуска
      // (при задержке сети на старте ПК приложение спокойно дождётся подключения в фоне).
      final Widget startScreen =
          (savedPhone != null && savedPhone.isNotEmpty)
              ? const DashboardScreen()
              : const LoginScreen();

      runApp(MyApp(startScreen: startScreen));
    } catch (e, stackTrace) {
      logWindowsError('MAIN_INIT', e, stackTrace);

      runApp(MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.red[900],
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Text(
              'КРИТИЧЕСКАЯ ОШИБКА ЗАПУСКА:\n\n$e\n\n$stackTrace',
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
          ),
        ),
      ));
    }
  }, (Object error, StackTrace stack) {
    debugPrint('UNHANDLED ZONE ERROR: $error\n$stack');
    logWindowsError('UNHANDLED_ZONE', error, stack);
  });
}

class MyApp extends StatefulWidget {
  final Widget startScreen;

  const MyApp({super.key, required this.startScreen});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  @override
  void initState() {
    super.initState();
    _setupPushRouting();
  }

  Future<void> _setupPushRouting() async {
    if (kIsWeb || Platform.isWindows) return;

    try {
      RemoteMessage? initialMessage =
          await FirebaseMessaging.instance.getInitialMessage();
      if (initialMessage != null) {
        _handlePushMessage(initialMessage);
      }
      FirebaseMessaging.onMessageOpenedApp.listen(_handlePushMessage);
    } catch (e, st) {
      debugPrint('Ошибка Push routing: $e');
      logWindowsError('PUSH_ROUTING', e, st);
    }
  }

  Future<void> _handlePushMessage(RemoteMessage message) async {
    final prefs = await SharedPreferences.getInstance();
    final phone = (prefs.getString('employee_phone') ?? '').trim();
    if (phone.isEmpty) return;

    String role = 'Сотрудник';
    List<dynamic> perms = [];
    try {
      final empDoc = await FirebaseFirestore.instance
          .collection('employees')
          .doc(phone)
          .get();
      if (!empDoc.exists || empDoc.data()?['is_approved'] != true) {
        return;
      }
      role = (empDoc.data()?['role'] ?? 'Сотрудник').toString();
      perms = (empDoc.data()?['permissions'] as List<dynamic>?) ?? [];
    } catch (e, st) {
      debugPrint('Ошибка проверки прав для push: $e');
      logWindowsError('PUSH_AUTH_CHECK', e, st);
      return;
    }

    bool hasPerm(String p) => role == 'Владелец' || perms.contains(p);

    final type = message.data['type'];
    if (type == 'chat') {
      final roomId = (message.data['room_id'] ?? '').toString();
      if (roomId.startsWith('private_')) {
        if (!hasPerm('manage_clients')) return;
        navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const ClientChatsListScreen()),
        );
      } else {
        navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const TeamChatsListScreen()),
        );
      }
    } else if (type == 'negotiation') {
      if (!hasPerm('view_all_orders') && !hasPerm('view_own_orders')) return;
      navigatorKey.currentState?.push(MaterialPageRoute(
          builder: (_) => const OrdersScreen(
              status: 'awaiting_approval', title: 'Ожидают ответа')));
    } else if (type == 'order_canceled') {
      if (!hasPerm('view_all_orders') && !hasPerm('view_own_orders')) return;
      navigatorKey.currentState?.push(MaterialPageRoute(
          builder: (_) => const OrdersScreen(
              status: 'canceled', title: 'Отменённые заказы')));
    } else if (type == 'new_order') {
      if (!hasPerm('view_all_orders')) return;
      navigatorKey.currentState?.push(MaterialPageRoute(
          builder: (_) =>
              const OrdersScreen(status: 'new', title: 'Новые заказы')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: crmThemeNotifier,
      builder: (_, currentMode, __) {
        return MaterialApp(
          navigatorKey: navigatorKey,
          debugShowCheckedModeBanner: false,
          title: '${BrandConfig.name} CRM',
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: currentMode,
          builder: (context, child) {
            final double w = MediaQuery.sizeOf(context).width;
            if (w >= 720) {
              final theme = Theme.of(context);
              return Theme(
                data: theme.copyWith(
                  snackBarTheme: theme.snackBarTheme.copyWith(width: 480),
                ),
                child: child ?? const SizedBox.shrink(),
              );
            }
            return child ?? const SizedBox.shrink();
          },
          home: widget.startScreen,
        );
      },
    );
  }
}
