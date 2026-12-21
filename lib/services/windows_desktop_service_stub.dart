import 'package:flutter/foundation.dart';

enum WindowsSoundCategory {
  order,
  chat,
  reminder,
  none,
}

/// Web-совместимая заглушка сервиса Windows Desktop (используется только при сборке Web,
/// когда недоступны dart:io и dart:ffi).
class WindowsDesktopService {
  static const String soundOrder = 'order';
  static const String soundChat = 'chat';
  static const String soundReminder = 'reminder';
  static const String soundCustom = 'custom';
  static const String soundNone = 'none';

  final ValueNotifier<bool> autostartEnabled = ValueNotifier<bool>(false);
  final ValueNotifier<bool> startMinimized = ValueNotifier<bool>(true);
  final ValueNotifier<bool> notificationsEnabled = ValueNotifier<bool>(true);
  final ValueNotifier<bool> notificationsSound = ValueNotifier<bool>(true);
  final ValueNotifier<String> orderSoundId = ValueNotifier<String>(soundOrder);
  final ValueNotifier<String> chatSoundId = ValueNotifier<String>(soundChat);
  final ValueNotifier<String> customOrderSoundPath = ValueNotifier<String>('');
  final ValueNotifier<String> customChatSoundPath = ValueNotifier<String>('');

  Future<bool> ensureSingleInstance() async => true;
  Future<void> initWindowAndTray(List<String> args) async {}
  Future<void> showAndFocusWindow() async {}
  Future<void> exitApplication() async {}
  Future<bool> setAutostartEnabled(bool enabled) async => false;
  Future<void> setStartMinimized(bool minimized) async {}
  Future<void> setNotificationsEnabled(bool enabled) async {}
  Future<void> setNotificationsSound(bool enabled) async {}
  Future<void> setOrderSoundId(String soundId) async {}
  Future<void> setChatSoundId(String soundId) async {}
  Future<void> setCustomOrderSoundPath(String filePath) async {}
  Future<void> setCustomChatSoundPath(String filePath) async {}
  bool playWavFile(String? wavPath) => false;
  bool playSoundForCategory(
    WindowsSoundCategory category, {
    bool ignoreMasterToggle = false,
  }) =>
      false;
  bool previewOrderSound() => false;
  bool previewChatSound() => false;
  Future<void> showToast({
    required String title,
    required String body,
    String? dedupKey,
    VoidCallback? onClick,
    bool force = false,
    WindowsSoundCategory soundCategory = WindowsSoundCategory.order,
    bool forcePlaySound = false,
  }) async {}
  Future<void> showTestNotification() async {}
  void updateEmployeeContext({
    required String phone,
    required String role,
    required List<dynamic> permissions,
  }) {}
  void stopEventListeners() {}
}

final WindowsDesktopService windowsDesktopService = WindowsDesktopService();
