import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart' hide MenuItem;
import 'package:local_notifier/local_notifier.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../main.dart' show logWindowsError, navigatorKey;
import '../screens/chat_lists_screen.dart';
import '../screens/order_details_screen.dart';
import '../screens/orders_screen.dart';
import '../screens/tasks_screen.dart';
import '../utils/debt_helper.dart';

enum WindowsSoundCategory {
  order,
  chat,
  reminder,
  none,
}

typedef _PlaySoundWNative = Int32 Function(
  Pointer<Uint16> pszSound,
  IntPtr hmod,
  Uint32 fdwSound,
);
typedef _PlaySoundWDart = int Function(
  Pointer<Uint16> pszSound,
  int hmod,
  int fdwSound,
);

typedef _LocalAllocNative = Pointer<Uint16> Function(
  Uint32 uFlags,
  IntPtr uBytes,
);
typedef _LocalAllocDart = Pointer<Uint16> Function(
  int uFlags,
  int uBytes,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Uint16> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Uint16> hMem);

/// Централизованный сервис Windows Desktop CRM:
/// - Защита от второй копии (Single Instance через локальный TCP-порт loopback);
/// - Сворачивание в системный трей по кнопке «X» + контекстное меню;
/// - Автозапуск вместе с Windows через реестр HKCU (без прав администратора, с флагом --minimized);
/// - Нативные Windows Toast-уведомления (silent) + собственные .wav-мелодии через winmm.dll PlaySoundW.
///
/// Все методы полностью изолированы проверкой `if (kIsWeb || !Platform.isWindows) return;`
/// и никак не затрагивают сборку и работу Android APK.
class WindowsDesktopService with WindowListener, TrayListener {
  static const int _singleInstancePort = 48731;
  static const String _regRunKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const String _regValueName = 'MServiceCRM';

  static const String _prefAutostart = 'win_autostart_enabled';
  static const String _prefStartMinimized = 'win_start_minimized';
  static const String _prefNotifications = 'win_notifications_enabled';
  static const String _prefNotificationsSound = 'win_notifications_sound';
  static const String _prefOrderSoundId = 'win_order_sound_id';
  static const String _prefChatSoundId = 'win_chat_sound_id';
  static const String _prefCustomOrderSoundPath =
      'win_custom_order_sound_path';
  static const String _prefCustomChatSoundPath = 'win_custom_chat_sound_path';

  // Идентификаторы мелодий
  static const String soundOrder = 'order';
  static const String soundChat = 'chat';
  static const String soundReminder = 'reminder';
  static const String soundCustom = 'custom';
  static const String soundNone = 'none';

  // Win32 флаги для PlaySoundW и LocalAlloc
  static const int _lptr = 0x0040;
  static const int _sndAsync = 0x0001;
  static const int _sndNoDefault = 0x0002;
  static const int _sndFilename = 0x00020000;

  ServerSocket? _instanceServer;
  bool _windowAndTrayInitialized = false;
  bool _notifierInitialized = false;
  bool _isExiting = false;

  // Ленивые FFI-указатели для winmm.dll / kernel32.dll (открываются только на Windows)
  bool _winAudioInitAttempted = false;
  _PlaySoundWDart? _playSoundW;
  _LocalAllocDart? _localAlloc;
  _LocalFreeDart? _localFree;

  // Реактивные настройки (синхронизируются между меню трея и SettingsScreen)
  final ValueNotifier<bool> autostartEnabled = ValueNotifier<bool>(false);
  final ValueNotifier<bool> startMinimized = ValueNotifier<bool>(true);
  final ValueNotifier<bool> notificationsEnabled = ValueNotifier<bool>(true);
  final ValueNotifier<bool> notificationsSound = ValueNotifier<bool>(true);
  final ValueNotifier<String> orderSoundId = ValueNotifier<String>(soundOrder);
  final ValueNotifier<String> chatSoundId = ValueNotifier<String>(soundChat);
  final ValueNotifier<String> customOrderSoundPath = ValueNotifier<String>('');
  final ValueNotifier<String> customChatSoundPath = ValueNotifier<String>('');

  // Текущий авторизованный сотрудник (для фильтрации уведомлений по правам)
  String _employeePhone = '';
  String _employeeRole = 'Сотрудник';
  List<dynamic> _employeePermissions = [];
  bool _listenersActive = false;

  // Подписки Firestore + ретрай-таймеры при отсутствии сети
  StreamSubscription<QuerySnapshot>? _ordersSub;
  StreamSubscription<QuerySnapshot>? _chatsSub;
  StreamSubscription<QuerySnapshot>? _tasksSub;
  Timer? _ordersRetryTimer;
  Timer? _chatsRetryTimer;
  Timer? _tasksRetryTimer;
  Timer? _dueTasksCheckTimer;

  // Кэш состояния для защиты от спама при запуске и дедупликации
  static const Duration _orderReminderRepeatInterval = Duration(minutes: 10);

  bool _ordersInitialized = false;
  final Map<String, Map<String, String>> _knownOrders = {};
  final Map<String, Map<String, dynamic>> _activeOrderReminders = {};
  final Map<String, DateTime> _lastOrderReminderNotifiedAt = {};
  final Map<String, int> _knownOrderRemindMs = {};

  bool _chatsInitialized = false;
  final Map<String, int> _knownChatLastMs = {};

  bool _tasksInitialized = false;
  final List<QueryDocumentSnapshot> _activeTasks = [];
  final Set<String> _notifiedTaskIds = {};

  final Set<String> _shownEventKeys = {};

  bool get _isWindows => !kIsWeb && Platform.isWindows;

  bool get _canSeeAllOrders =>
      canManageOrdersAndDebts(_employeeRole, _employeePermissions);

  bool get _canSeeClientChats =>
      _canSeeAllOrders || _employeePermissions.contains('manage_clients');

  // ============================================================================
  // 1. SINGLE INSTANCE (ЗАЩИТА ОТ ВТОРОЙ КОПИИ)
  // ============================================================================

  /// Проверяет, не запущена ли уже копия M-Service CRM на этом ПК.
  /// Если копия уже работает (в том числе свёрнута в трей), отправляет ей сигнал SHOW
  /// для разворачивания окна и возвращает `false` (вызывающий код должен завершить процесс).
  Future<bool> ensureSingleInstance() async {
    if (!_isWindows) return true;

    try {
      _instanceServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        _singleInstancePort,
        shared: false,
      );

      _instanceServer!.listen(
        (Socket client) {
          client.cast<List<int>>().transform(utf8.decoder).listen(
            (String data) {
              if (data.contains('SHOW')) {
                showAndFocusWindow();
              }
            },
            onError: (_) {},
            onDone: () => client.destroy(),
          );
        },
        onError: (e, st) {
          logWindowsError('SINGLE_INSTANCE_SERVER', e, st);
        },
      );
      return true;
    } catch (_) {
      // Порт уже занят — пробуем разбудить уже запущенный экземпляр
      try {
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          _singleInstancePort,
          timeout: const Duration(milliseconds: 900),
        );
        socket.write('SHOW\n');
        await socket.flush();
        await socket.close();
      } catch (_) {}
      return false;
    }
  }

  // ============================================================================
  // 2. ОКНО, СИСТЕМНЫЙ ТРЕЙ И НАСТРОЙКИ
  // ============================================================================

  Future<void> initWindowAndTray(List<String> args) async {
    if (!_isWindows || _windowAndTrayInitialized) return;
    _windowAndTrayInitialized = true;

    try {
      await _loadSettings();
      await _syncAutostartFromRegistry();

      await windowManager.ensureInitialized();
      windowManager.addListener(this);

      final bool startHidden =
          args.contains('--minimized') || args.contains('--hidden');

      const windowOptions = WindowOptions(
        size: Size(1280, 800),
        minimumSize: Size(960, 640),
        center: true,
        backgroundColor: Colors.transparent,
        skipTaskbar: false,
        titleBarStyle: TitleBarStyle.normal,
        title: 'MService CRM',
      );

      // НЕ используем await перед waitUntilReadyToShow до runApp(), чтобы не получить deadlock на старте
      unawaited(windowManager.waitUntilReadyToShow(windowOptions, () async {
        try {
          await windowManager.setPreventClose(true);
          if (startHidden) {
            await windowManager.hide();
          } else {
            await windowManager.show();
            await windowManager.focus();
          }
        } catch (e, st) {
          logWindowsError('WINDOWS_READY_TO_SHOW', e, st);
        }
      }));

      await _initTray();
      await _initLocalNotifier();
    } catch (e, st) {
      logWindowsError('WINDOWS_DESKTOP_INIT', e, st);
    }
  }

  Future<void> _loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      autostartEnabled.value = prefs.getBool(_prefAutostart) ?? false;
      startMinimized.value = prefs.getBool(_prefStartMinimized) ?? true;
      notificationsEnabled.value = prefs.getBool(_prefNotifications) ?? true;
      notificationsSound.value =
          prefs.getBool(_prefNotificationsSound) ?? true;
      orderSoundId.value = _sanitizeSoundId(
        prefs.getString(_prefOrderSoundId),
        fallback: soundOrder,
      );
      chatSoundId.value = _sanitizeSoundId(
        prefs.getString(_prefChatSoundId),
        fallback: soundChat,
      );
      customOrderSoundPath.value =
          prefs.getString(_prefCustomOrderSoundPath) ?? '';
      customChatSoundPath.value =
          prefs.getString(_prefCustomChatSoundPath) ?? '';
    } catch (e, st) {
      logWindowsError('WINDOWS_LOAD_SETTINGS', e, st);
    }
  }

  String _sanitizeSoundId(String? raw, {required String fallback}) {
    switch (raw) {
      case soundOrder:
      case soundChat:
      case soundReminder:
      case soundCustom:
      case soundNone:
        return raw!;
      default:
        return fallback;
    }
  }

  Future<void> _initTray() async {
    try {
      trayManager.addListener(this);

      // Сначала берём абсолютный путь относительно .exe — надёжно работает даже при автозапуске из System32
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final absIco = '$exeDir\\data\\flutter_assets\\assets\\app_icon.ico';
      if (File(absIco).existsSync()) {
        await trayManager.setIcon(absIco);
      } else {
        await trayManager.setIcon('assets/app_icon.ico');
      }

      await trayManager.setToolTip('MService CRM');
      await _rebuildTrayMenu();
    } catch (e, st) {
      logWindowsError('WINDOWS_TRAY_INIT', e, st);
    }
  }

  Future<void> _rebuildTrayMenu() async {
    if (!_isWindows) return;
    try {
      final menu = Menu(
        items: [
          MenuItem(
            key: 'open',
            label: 'Открыть MService CRM',
          ),
          MenuItem.checkbox(
            key: 'toggle_notifications',
            label: 'Уведомления',
            checked: notificationsEnabled.value,
          ),
          MenuItem.separator(),
          MenuItem(
            key: 'exit',
            label: 'Выход',
          ),
        ],
      );
      await trayManager.setContextMenu(menu);
    } catch (e, st) {
      logWindowsError('WINDOWS_TRAY_MENU', e, st);
    }
  }

  Future<void> _initLocalNotifier() async {
    if (!_isWindows || _notifierInitialized) return;
    try {
      await localNotifier.setup(
        appName: 'MService CRM',
        shortcutPolicy: ShortcutPolicy.requireCreate,
      );
      _notifierInitialized = true;
    } catch (e, st) {
      logWindowsError('WINDOWS_NOTIFIER_INIT', e, st);
    }
  }

  Future<void> showAndFocusWindow() async {
    if (!_isWindows) return;
    try {
      final isMinimized = await windowManager.isMinimized();
      if (isMinimized) {
        await windowManager.restore();
      }
      await windowManager.show();
      await windowManager.focus();
    } catch (e, st) {
      logWindowsError('WINDOWS_SHOW_FOCUS', e, st);
    }
  }

  /// Перехват крестика «X»: прячем окно в системный трей, не завершая процесс.
  @override
  void onWindowClose() async {
    if (!_isWindows || _isExiting) return;
    try {
      final isPreventClose = await windowManager.isPreventClose();
      if (isPreventClose) {
        await windowManager.hide();
      }
    } catch (e, st) {
      logWindowsError('WINDOWS_ON_CLOSE', e, st);
    }
  }

  @override
  void onTrayIconMouseDown() {
    showAndFocusWindow();
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    switch (menuItem.key) {
      case 'open':
        await showAndFocusWindow();
        break;
      case 'toggle_notifications':
        await setNotificationsEnabled(!notificationsEnabled.value);
        break;
      case 'exit':
        await exitApplication();
        break;
    }
  }

  Future<void> exitApplication() async {
    if (!_isWindows) return;
    _isExiting = true;
    stopEventListeners();
    try {
      _playSoundW?.call(nullptr, 0, 0);
    } catch (_) {}
    try {
      await _instanceServer?.close();
    } catch (_) {}
    try {
      trayManager.removeListener(this);
      await trayManager.destroy();
    } catch (_) {}
    try {
      windowManager.removeListener(this);
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {}
    exit(0);
  }

  // ============================================================================
  // 3. АВТОЗАПУСК С WINDOWS (HKCU\...\Run, БЕЗ ПРАВ АДМИНИСТРАТОРА)
  // ============================================================================

  Future<void> _syncAutostartFromRegistry() async {
    if (!_isWindows) return;
    try {
      final result = await Process.run(
        'reg',
        ['query', _regRunKey, '/v', _regValueName],
        runInShell: false,
      );
      final bool existsInRegistry = result.exitCode == 0;
      autostartEnabled.value = existsInRegistry;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefAutostart, existsInRegistry);

      if (existsInRegistry) {
        final out = result.stdout.toString();
        final bool hasMinFlag =
            out.contains('--minimized') || out.contains('--hidden');
        startMinimized.value = hasMinFlag;
        await prefs.setBool(_prefStartMinimized, hasMinFlag);
      }
    } catch (e, st) {
      logWindowsError('WINDOWS_AUTOSTART_QUERY', e, st);
    }
  }

  Future<bool> setAutostartEnabled(bool enabled) async {
    if (!_isWindows) return false;
    try {
      if (enabled) {
        final exePath = Platform.resolvedExecutable;
        final String cmdValue = startMinimized.value
            ? '"$exePath" --minimized'
            : '"$exePath"';
        final res = await Process.run(
          'reg',
          [
            'add',
            _regRunKey,
            '/v',
            _regValueName,
            '/t',
            'REG_SZ',
            '/d',
            cmdValue,
            '/f',
          ],
          runInShell: false,
        );
        if (res.exitCode != 0) {
          logWindowsError(
            'WINDOWS_AUTOSTART_ADD',
            res.stderr.toString(),
            null,
          );
          return false;
        }
      } else {
        await Process.run(
          'reg',
          ['delete', _regRunKey, '/v', _regValueName, '/f'],
          runInShell: false,
        );
      }

      autostartEnabled.value = enabled;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefAutostart, enabled);
      return true;
    } catch (e, st) {
      logWindowsError('WINDOWS_AUTOSTART_SET', e, st);
      return false;
    }
  }

  Future<void> setStartMinimized(bool minimized) async {
    if (!_isWindows) return;
    startMinimized.value = minimized;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefStartMinimized, minimized);
      // Если автозапуск включён — сразу обновляем аргумент в реестре
      if (autostartEnabled.value) {
        await setAutostartEnabled(true);
      }
    } catch (e, st) {
      logWindowsError('WINDOWS_START_MINIMIZED', e, st);
    }
  }

  Future<void> setNotificationsEnabled(bool enabled) async {
    if (!_isWindows) return;
    notificationsEnabled.value = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefNotifications, enabled);
      await _rebuildTrayMenu();
    } catch (e, st) {
      logWindowsError('WINDOWS_NOTIF_TOGGLE', e, st);
    }
  }

  Future<void> setNotificationsSound(bool enabled) async {
    if (!_isWindows) return;
    notificationsSound.value = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefNotificationsSound, enabled);
    } catch (e, st) {
      logWindowsError('WINDOWS_SOUND_TOGGLE', e, st);
    }
  }

  Future<void> setOrderSoundId(String soundId) async {
    if (!_isWindows) return;
    final clean = _sanitizeSoundId(soundId, fallback: soundOrder);
    orderSoundId.value = clean;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefOrderSoundId, clean);
    } catch (e, st) {
      logWindowsError('WINDOWS_ORDER_SOUND_SET', e, st);
    }
  }

  Future<void> setChatSoundId(String soundId) async {
    if (!_isWindows) return;
    final clean = _sanitizeSoundId(soundId, fallback: soundChat);
    chatSoundId.value = clean;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefChatSoundId, clean);
    } catch (e, st) {
      logWindowsError('WINDOWS_CHAT_SOUND_SET', e, st);
    }
  }

  Future<void> setCustomOrderSoundPath(String filePath) async {
    if (!_isWindows) return;
    customOrderSoundPath.value = filePath;
    orderSoundId.value = soundCustom;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefCustomOrderSoundPath, filePath);
      await prefs.setString(_prefOrderSoundId, soundCustom);
    } catch (e, st) {
      logWindowsError('WINDOWS_CUSTOM_ORDER_SOUND', e, st);
    }
  }

  Future<void> setCustomChatSoundPath(String filePath) async {
    if (!_isWindows) return;
    customChatSoundPath.value = filePath;
    chatSoundId.value = soundCustom;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefCustomChatSoundPath, filePath);
      await prefs.setString(_prefChatSoundId, soundCustom);
    } catch (e, st) {
      logWindowsError('WINDOWS_CUSTOM_CHAT_SOUND', e, st);
    }
  }

  // ============================================================================
  // 3.5 ВОСПРОИЗВЕДЕНИЕ ВСТРОЕННЫХ И ПОЛЬЗОВАТЕЛЬСКИХ .WAV ЧЕРЕЗ WINMM.DLL
  // ============================================================================

  bool _ensureWinAudioBindings() {
    if (!_isWindows) return false;
    if (_playSoundW != null && _localAlloc != null && _localFree != null) {
      return true;
    }
    if (_winAudioInitAttempted) return false;
    _winAudioInitAttempted = true;

    try {
      final winmm = DynamicLibrary.open('winmm.dll');
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      _playSoundW =
          winmm.lookupFunction<_PlaySoundWNative, _PlaySoundWDart>('PlaySoundW');
      _localAlloc = kernel32
          .lookupFunction<_LocalAllocNative, _LocalAllocDart>('LocalAlloc');
      _localFree = kernel32
          .lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');
      return true;
    } catch (e, st) {
      logWindowsError('WINDOWS_WINMM_INIT', e, st);
      return false;
    }
  }

  /// Возвращает абсолютный путь к встроенному .wav относительно папки .exe
  /// (работает корректно даже при автозапуске из C:\Windows\System32).
  String? _resolveBundledWavPath(String fileName) {
    if (!_isWindows) return null;
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final absPath = '$exeDir\\data\\flutter_assets\\assets\\sounds\\$fileName';
      if (File(absPath).existsSync()) return absPath;

      final devPath = '${Directory.current.path}\\assets\\sounds\\$fileName';
      if (File(devPath).existsSync()) return devPath;
    } catch (e, st) {
      logWindowsError('WINDOWS_RESOLVE_WAV', e, st);
    }
    return null;
  }

  String? _resolveSoundFilePath(String soundId, {String customPath = ''}) {
    switch (soundId) {
      case soundNone:
        return null;
      case soundOrder:
        return _resolveBundledWavPath('order.wav');
      case soundChat:
        return _resolveBundledWavPath('chat.wav');
      case soundReminder:
        return _resolveBundledWavPath('reminder.wav');
      case soundCustom:
        final trimmed = customPath.trim();
        if (trimmed.isNotEmpty && File(trimmed).existsSync()) {
          return trimmed;
        }
        return null;
      default:
        return null;
    }
  }

  /// Проигрывает .wav через winmm.dll PlaySoundW (SND_FILENAME | SND_ASYNC | SND_NODEFAULT).
  bool playWavFile(String? wavPath) {
    if (!_isWindows || wavPath == null || wavPath.isEmpty) return false;
    if (!File(wavPath).existsSync()) return false;
    if (!_ensureWinAudioBindings()) return false;

    Pointer<Uint16> ptr = nullptr;
    try {
      final units = wavPath.codeUnits;
      final byteLen = (units.length + 1) * 2;
      ptr = _localAlloc!(_lptr, byteLen);
      if (ptr.address == 0) return false;

      final buf = ptr.asTypedList(units.length + 1);
      for (int i = 0; i < units.length; i++) {
        buf[i] = units[i];
      }
      buf[units.length] = 0;

      final played = _playSoundW!(
            ptr,
            0,
            _sndFilename | _sndAsync | _sndNoDefault,
          ) !=
          0;

      // Освобождаем буфер пути с запасом после асинхронного старта PlaySoundW
      final toFree = ptr;
      ptr = nullptr;
      Timer(const Duration(seconds: 2), () {
        try {
          _localFree?.call(toFree);
        } catch (_) {}
      });
      return played;
    } catch (e, st) {
      if (ptr.address != 0) {
        try {
          _localFree?.call(ptr);
        } catch (_) {}
      }
      logWindowsError('WINDOWS_PLAY_WAV', e, st);
      return false;
    }
  }

  bool playSoundForCategory(
    WindowsSoundCategory category, {
    bool ignoreMasterToggle = false,
  }) {
    if (!_isWindows || category == WindowsSoundCategory.none) return false;
    if (!ignoreMasterToggle && !notificationsSound.value) return false;

    String? path;
    switch (category) {
      case WindowsSoundCategory.order:
        path = _resolveSoundFilePath(
          orderSoundId.value,
          customPath: customOrderSoundPath.value,
        );
        break;
      case WindowsSoundCategory.chat:
        path = _resolveSoundFilePath(
          chatSoundId.value,
          customPath: customChatSoundPath.value,
        );
        break;
      case WindowsSoundCategory.reminder:
        path = _resolveSoundFilePath(soundReminder);
        break;
      case WindowsSoundCategory.none:
        return false;
    }
    return playWavFile(path);
  }

  bool previewOrderSound() => playSoundForCategory(
        WindowsSoundCategory.order,
        ignoreMasterToggle: true,
      );

  bool previewChatSound() => playSoundForCategory(
        WindowsSoundCategory.chat,
        ignoreMasterToggle: true,
      );

  // ============================================================================
  // 4. НАТИВНЫЕ WINDOWS TOAST-УВЕДОМЛЕНИЯ И ФОНОВЫЕ СЛУШАТЕЛИ FIRESTORE
  // ============================================================================

  Future<void> showToast({
    required String title,
    required String body,
    String? dedupKey,
    VoidCallback? onClick,
    bool force = false,
    WindowsSoundCategory soundCategory = WindowsSoundCategory.order,
    bool forcePlaySound = false,
  }) async {
    if (!_isWindows) return;
    if (!force && !notificationsEnabled.value) return;

    if (dedupKey != null && dedupKey.isNotEmpty) {
      if (_shownEventKeys.contains(dedupKey)) return;
      _shownEventKeys.add(dedupKey);
      if (_shownEventKeys.length > 500) {
        _shownEventKeys.remove(_shownEventKeys.first);
      }
    }

    try {
      if (!_notifierInitialized) {
        await _initLocalNotifier();
      }
      // Всегда передаём silent: true (в build-windows.yml патч local_notifier выставляет
      // WinToastTemplate::AudioOption::Silent -> <audio silent="true"/>), чтобы системный
      // звук Windows никогда не накладывался на нашу собственную .wav-мелодию.
      final notification = LocalNotification(
        title: title,
        body: body,
        silent: true,
      );
      notification.onClick = () async {
        await showAndFocusWindow();
        onClick?.call();
      };
      await notification.show();

      // Независимое воспроизведение встроенного или выбранного .wav через winmm.dll
      playSoundForCategory(
        soundCategory,
        ignoreMasterToggle: forcePlaySound,
      );
    } catch (e, st) {
      logWindowsError('WINDOWS_SHOW_TOAST', e, st);
    }
  }

  Future<void> showTestNotification() async {
    await showToast(
      title: 'M-Service CRM',
      body:
          'Windows-уведомления работают! Нажмите, чтобы развернуть окно CRM.',
      force: true,
      soundCategory: WindowsSoundCategory.order,
      forcePlaySound: notificationsSound.value,
    );
  }

  /// Обновляет данные текущего сотрудника и запускает (или обновляет права) фоновых слушателей.
  void updateEmployeeContext({
    required String phone,
    required String role,
    required List<dynamic> permissions,
  }) {
    if (!_isWindows) return;
    final bool phoneChanged = _employeePhone != phone;
    _employeePhone = phone;
    _employeeRole = role;
    _employeePermissions = List<dynamic>.from(permissions);

    if (phone.isEmpty) {
      stopEventListeners();
      return;
    }

    if (!_listenersActive || phoneChanged) {
      stopEventListeners();
      _listenersActive = true;
      _startOrdersListener();
      _startChatsListener();
      _startTasksListener();
    }
  }

  void stopEventListeners() {
    _listenersActive = false;
    _ordersSub?.cancel();
    _chatsSub?.cancel();
    _tasksSub?.cancel();
    _ordersRetryTimer?.cancel();
    _chatsRetryTimer?.cancel();
    _tasksRetryTimer?.cancel();
    _dueTasksCheckTimer?.cancel();

    _ordersSub = null;
    _chatsSub = null;
    _tasksSub = null;
    _ordersInitialized = false;
    _chatsInitialized = false;
    _tasksInitialized = false;
    _knownOrders.clear();
    _activeOrderReminders.clear();
    _lastOrderReminderNotifiedAt.clear();
    _knownOrderRemindMs.clear();
    _knownChatLastMs.clear();
    _activeTasks.clear();
    _notifiedTaskIds.clear();
  }

  void _startOrdersListener() {
    if (!_isWindows || !_listenersActive) return;
    _ordersSub?.cancel();

    // Простой запрос без составных индексов Firestore
    _ordersSub = FirebaseFirestore.instance
        .collection('orders')
        .snapshots()
        .listen(
      (snapshot) {
        if (!_ordersInitialized) {
          _activeOrderReminders.clear();
          _lastOrderReminderNotifiedAt.clear();
          _knownOrderRemindMs.clear();
          final nowInit = DateTime.now();
          final cutoff = nowInit.subtract(const Duration(hours: 24));
          for (final doc in snapshot.docs) {
            final d = doc.data();
            _knownOrders[doc.id] = {
              'status': (d['status'] ?? '').toString(),
              'assigned_to': (d['assigned_to'] ?? '').toString(),
            };
            final remTs = (d['remind_at'] ?? d['reminder_at']) as Timestamp?;
            if (remTs != null && d['reminder_done'] != true) {
              _activeOrderReminders[doc.id] = d;
              _knownOrderRemindMs[doc.id] = remTs.millisecondsSinceEpoch;
              // Защита от лавины старых (>24ч) тостов в момент запуска ПК:
              // стартуем 10-минутный интервал повтора от момента запуска.
              if (remTs.toDate().isBefore(cutoff)) {
                _lastOrderReminderNotifiedAt[doc.id] = nowInit;
              }
            }
          }
          _ordersInitialized = true;
          _checkDueTasks();
          return;
        }

        for (final change in snapshot.docChanges) {
          final id = change.doc.id;
          final data = change.doc.data();
          if (data == null) continue;

          if (change.type == DocumentChangeType.removed) {
            _knownOrders.remove(id);
            _activeOrderReminders.remove(id);
            _lastOrderReminderNotifiedAt.remove(id);
            _knownOrderRemindMs.remove(id);
            continue;
          }

          final remTs = (data['remind_at'] ?? data['reminder_at']) as Timestamp?;
          if (remTs != null && data['reminder_done'] != true) {
            final int nextMs = remTs.millisecondsSinceEpoch;
            final int? prevMs = _knownOrderRemindMs[id];
            _activeOrderReminders[id] = data;
            _knownOrderRemindMs[id] = nextMs;
            // Если время напоминания изменилось (например, нажали «Отложить»),
            // сбрасываем локальный таймер повтора для этого заказа.
            if (prevMs != null && prevMs != nextMs) {
              _lastOrderReminderNotifiedAt.remove(id);
            }
          } else {
            _activeOrderReminders.remove(id);
            _lastOrderReminderNotifiedAt.remove(id);
            _knownOrderRemindMs.remove(id);
          }

          final status = (data['status'] ?? '').toString();
          final assignedTo = (data['assigned_to'] ?? '').toString();
          final prev = _knownOrders[id];
          final prevStatus = prev?['status'] ?? '';
          final prevAssigned = prev?['assigned_to'] ?? '';

          _knownOrders[id] = {
            'status': status,
            'assigned_to': assignedTo,
          };

          final clientName = (data['client_name'] ?? 'Клиент').toString();
          final deviceType = (data['device_type'] ?? 'Устройство').toString();
          final problem = (data['problem'] ?? '').toString().trim();
          final isFromStore = data['is_from_store'] == true;

          // 1. Новый заказ (new)
          if (change.type == DocumentChangeType.added &&
              status == 'new' &&
              _canSeeAllOrders) {
            final String title = isFromStore
                ? 'Новый заказ из магазина 🛒'
                : 'Новая заявка!';
            String body;
            if (isFromStore) {
              final double total = parseOrderAmount(
                data['total_price'] ??
                    data['subtotal'] ??
                    data['price_num'] ??
                    data['price'],
              );
              final pricePart =
                  total > 0 ? ' (${formatOrderAmount(total)} TMT)' : '';
              body = problem.isNotEmpty
                  ? '$clientName$pricePart: $problem'
                  : '$clientName оформил заказ в магазине$pricePart';
            } else {
              body = problem.isNotEmpty
                  ? '$clientName — $deviceType: $problem'
                  : '$clientName — $deviceType';
            }

            showToast(
              title: title,
              body: body,
              dedupKey: 'order_new_$id',
              soundCategory: WindowsSoundCategory.order,
              onClick: () => _openOrderFromToast(id, data),
            );
            continue;
          }

          // 2. Заказ назначен текущему сотруднику
          if (assignedTo.isNotEmpty &&
              assignedTo == _employeePhone &&
              prevAssigned != _employeePhone &&
              !isFromStore) {
            showToast(
              title: 'Вам назначен заказ',
              body: problem.isNotEmpty
                  ? '$clientName — $problem'
                  : '$clientName — $deviceType',
              dedupKey: 'order_assigned_${id}_$assignedTo',
              soundCategory: WindowsSoundCategory.order,
              onClick: () => _openOrderFromToast(id, data),
            );
          }

          // 3. Клиент согласовал ремонт по «Торгу»
          if (prevStatus == 'awaiting_approval' &&
              status == 'in_progress' &&
              (_canSeeAllOrders || assignedTo == _employeePhone)) {
            showToast(
              title: 'Клиент согласовал ремонт!',
              body: '$clientName — $deviceType',
              dedupKey: 'order_approved_$id',
              soundCategory: WindowsSoundCategory.order,
              onClick: () => _openOrderFromToast(id, data),
            );
          }
        }
      },
      onError: (e, st) {
        logWindowsError('WIN_ORDERS_LISTENER', e, st);
        _ordersRetryTimer?.cancel();
        _ordersRetryTimer = Timer(const Duration(seconds: 10), () {
          if (_listenersActive) _startOrdersListener();
        });
      },
    );
  }

  void _startChatsListener() {
    if (!_isWindows || !_listenersActive) return;
    _chatsSub?.cancel();

    // Простой запрос без составных индексов Firestore
    _chatsSub = FirebaseFirestore.instance
        .collection('chat_rooms')
        .snapshots()
        .listen(
      (snapshot) {
        if (!_chatsInitialized) {
          for (final doc in snapshot.docs) {
            final ts = doc.data()['last_message_time'] as Timestamp?;
            _knownChatLastMs[doc.id] = ts?.millisecondsSinceEpoch ?? 0;
          }
          _chatsInitialized = true;
          return;
        }

        for (final change in snapshot.docChanges) {
          if (change.type == DocumentChangeType.removed) {
            _knownChatLastMs.remove(change.doc.id);
            continue;
          }

          final roomId = change.doc.id;
          final data = change.doc.data();
          if (data == null) continue;

          final ts = data['last_message_time'] as Timestamp?;
          final int currentMs = ts?.millisecondsSinceEpoch ?? 0;
          final int prevMs = _knownChatLastMs[roomId] ?? 0;

          if (currentMs <= prevMs) continue;
          _knownChatLastMs[roomId] = currentMs;

          final sender = (data['last_sender'] ?? '').toString().trim();
          final text = (data['last_message'] ?? '').toString().trim();
          final int unread = ((data['unread_count'] ?? 0) as num?)?.toInt() ?? 0;

          // Игнорируем свои сообщения и системные заглушки
          if (sender.isEmpty || sender == _employeePhone) continue;
          if (unread == 0 ||
              text.isEmpty ||
              text == 'Чат начат' ||
              text == 'Чат создан' ||
              text == 'Группа создана') {
            continue;
          }

          final participants = (data['participants'] as List<dynamic>?)
                  ?.map((e) => e.toString())
                  .toList() ??
              [];
          final bool isGroup = data['is_group'] == true;
          final bool isTeam =
              data['type'] == 'team' || roomId.startsWith('team_') || isGroup;

          if (isTeam) {
            if (!participants.contains(_employeePhone)) continue;
            final groupName = (data['group_name'] ?? 'Команда').toString();
            final title = isGroup
                ? 'Командный чат: $groupName'
                : 'Сообщение от коллеги';
            showToast(
              title: title,
              body: text,
              dedupKey: 'chat_${roomId}_$currentMs',
              soundCategory: WindowsSoundCategory.chat,
              onClick: () {
                navigatorKey.currentState?.push(
                  MaterialPageRoute(builder: (_) => const TeamChatsListScreen()),
                );
              },
            );
          } else {
            if (!_canSeeClientChats) continue;
            // Игнорируем ответы других сотрудников клиенту (в клиентском чате сотрудник — admin или не совпадает с client_phone)
            if (sender == 'admin') continue;
            final clientPhone = (data['client_phone'] ?? '').toString().trim();
            final bool looksLikeClient =
                (clientPhone.isNotEmpty && sender == clientPhone) ||
                    roomId.contains(sender);
            if (!looksLikeClient) continue;

            final clientName =
                (data['client_name'] ?? sender).toString().trim();
            showToast(
              title: 'Чат поддержки: $clientName',
              body: text,
              dedupKey: 'chat_${roomId}_$currentMs',
              soundCategory: WindowsSoundCategory.chat,
              onClick: () {
                navigatorKey.currentState?.push(
                  MaterialPageRoute(
                      builder: (_) => const ClientChatsListScreen()),
                );
              },
            );
          }
        }
      },
      onError: (e, st) {
        logWindowsError('WIN_CHATS_LISTENER', e, st);
        _chatsRetryTimer?.cancel();
        _chatsRetryTimer = Timer(const Duration(seconds: 10), () {
          if (_listenersActive) _startChatsListener();
        });
      },
    );
  }

  void _startTasksListener() {
    if (!_isWindows || !_listenersActive) return;
    _tasksSub?.cancel();
    _dueTasksCheckTimer?.cancel();

    // Простой 1-польный запрос без составного индекса Firestore
    _tasksSub = FirebaseFirestore.instance
        .collection('tasks')
        .where('is_completed', isEqualTo: false)
        .snapshots()
        .listen(
      (snapshot) {
        _activeTasks
          ..clear()
          ..addAll(snapshot.docs);

        if (!_tasksInitialized) {
          // При первом запуске отмечаем старые просроченные (>24ч) задачи, чтобы не спамить лавиной
          final cutoff = DateTime.now().subtract(const Duration(hours: 24));
          for (final doc in snapshot.docs) {
            final d = doc.data();
            final dueTs = d['due_date'] as Timestamp?;
            if (dueTs != null && dueTs.toDate().isBefore(cutoff)) {
              _notifiedTaskIds.add(doc.id);
            }
          }
          _tasksInitialized = true;
        }

        _checkDueTasks();
      },
      onError: (e, st) {
        logWindowsError('WIN_TASKS_LISTENER', e, st);
        _tasksRetryTimer?.cancel();
        _tasksRetryTimer = Timer(const Duration(seconds: 15), () {
          if (_listenersActive) _startTasksListener();
        });
      },
    );

    _dueTasksCheckTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _checkDueTasks(),
    );
  }

  void _checkDueTasks() {
    if (!_isWindows || !_listenersActive) return;
    final now = DateTime.now();

    // 1. Напоминания по заказам («Созвониться позже», remind_at <= now):
    // первый сигнал сразу по наступлении, повтор — строго раз в 10 минут пока не нажато «Выполнено»/«Отложить».
    if (_ordersInitialized) {
      for (final entry in _activeOrderReminders.entries) {
        final orderId = entry.key;
        final d = entry.value;
        if (d['reminder_done'] == true) continue;
        final remTs = (d['remind_at'] ?? d['reminder_at']) as Timestamp?;
        if (remTs == null) continue;
        final remDt = remTs.toDate();
        if (remDt.isAfter(now)) continue;

        final assignedTo = (d['assigned_to'] ?? '').toString().trim();
        final bool canSee = _canSeeAllOrders ||
            (assignedTo.isNotEmpty && assignedTo == _employeePhone);
        if (!canSee) continue;

        final DateTime? lastNotified = _lastOrderReminderNotifiedAt[orderId];
        if (lastNotified != null &&
            now.difference(lastNotified) < _orderReminderRepeatInterval) {
          continue;
        }
        final bool isRepeat = lastNotified != null;
        _lastOrderReminderNotifiedAt[orderId] = now;

        final clientName = (d['client_name'] ?? 'Клиент').toString().trim();
        final note = (d['reminder_note'] ?? '').toString().trim();
        final int minuteBucket = now.millisecondsSinceEpoch ~/ 60000;
        showToast(
          title: isRepeat
              ? 'Повторное напоминание: созвониться ⏰'
              : 'Напоминание: созвониться ⏰',
          body: note.isNotEmpty ? '$clientName — $note' : clientName,
          dedupKey: 'order_rem_${orderId}_${remTs.millisecondsSinceEpoch}_$minuteBucket',
          soundCategory: WindowsSoundCategory.reminder,
          onClick: () => _openOrderFromToast(orderId, d),
        );
      }
    }

    // 2. Задачи из коллекции tasks
    if (!_tasksInitialized) return;

    for (final doc in _activeTasks) {
      if (_notifiedTaskIds.contains(doc.id)) continue;
      final d = doc.data() as Map<String, dynamic>;
      final assignedTo = (d['assigned_to'] ?? '').toString().trim();

      // Показываем только свои задачи (или все для Владельца/Админа)
      final bool isMine = assignedTo.isEmpty ||
          assignedTo == _employeePhone ||
          (_employeePhone == 'admin' && assignedTo == 'admin') ||
          _canSeeAllOrders;
      if (!isMine) continue;

      final dueTs = d['due_date'] as Timestamp?;
      if (dueTs == null) continue;
      final dueDate = dueTs.toDate();

      if (!dueDate.isAfter(now)) {
        _notifiedTaskIds.add(doc.id);
        final title = (d['title'] ?? 'Напоминание').toString().trim();
        final desc = (d['description'] ?? '').toString().trim();
        showToast(
          title: 'Напоминание ⏰',
          body: desc.isNotEmpty ? '$title — $desc' : title,
          dedupKey: 'task_due_${doc.id}',
          soundCategory: WindowsSoundCategory.reminder,
          onClick: () {
            navigatorKey.currentState?.push(
              MaterialPageRoute(builder: (_) => const TasksScreen()),
            );
          },
        );
      }
    }
  }

  void _openOrderFromToast(String orderId, Map<String, dynamic> data) {
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    try {
      nav.push(
        MaterialPageRoute(
          builder: (_) => OrderDetailsScreen(
            orderId: orderId,
            orderData: Map<String, dynamic>.from(data),
          ),
        ),
      );
    } catch (_) {
      nav.push(
        MaterialPageRoute(
          builder: (_) => const OrdersScreen(
            status: 'incoming',
            title: 'Поступившие',
          ),
        ),
      );
    }
  }
}

final WindowsDesktopService windowsDesktopService = WindowsDesktopService();
