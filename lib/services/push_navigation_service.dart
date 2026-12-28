import 'dart:async';
import 'dart:io' show Platform;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../main.dart' show logWindowsError, navigatorKey;
import '../screens/chat_lists_screen.dart';
import '../screens/order_details_screen.dart';
import '../screens/orders_screen.dart';
import '../screens/private_chat_screen.dart';
import '../screens/reviews_management_screen.dart';
import '../theme/app_theme.dart';
import '../utils/chat_helper.dart';
import '../utils/debt_helper.dart';
import '../utils/phone_helper.dart';

/// Единый сервис FCM-токенов, foreground-баннеров и Deep Links для Android-версии `M-Service-CRM-2.0`.
/// На Windows Desktop и Web полностью неактивен (Windows использует `WindowsDesktopService`).
/// Обрабатывает все 3 состояния приложения:
/// 1) Terminated (`getInitialMessage`);
/// 2) Background (`onMessageOpenedApp`);
/// 3) Foreground (`onMessage` -> кликабельный верхний in-app баннер с сохранением RBAC).
class CrmPushNavigationService {
  CrmPushNavigationService._();
  static final CrmPushNavigationService instance = CrmPushNavigationService._();

  bool _routingInitialized = false;
  StreamSubscription<RemoteMessage>? _onMessageSub;
  StreamSubscription<RemoteMessage>? _onMessageOpenedAppSub;
  StreamSubscription<String>? _tokenRefreshSub;

  String? _activeEmployeePhone;
  final Set<String> _handledMessageIds = <String>{};
  RemoteMessage? _pendingInitialMessage;
  bool _dashboardReady = false;
  bool _isConsumingInitial = false;

  OverlayEntry? _activeBannerEntry;
  Timer? _bannerDismissTimer;

  bool get _isMobilePushPlatform => !kIsWeb && !Platform.isWindows;

  /// Запрашивает разрешение, берёт свежий `fcm_token`, сохраняет в `employees/{normalized_phone}`
  /// и слушает `onTokenRefresh`.
  Future<void> syncEmployeeFcmToken(String rawPhone) async {
    if (!_isMobilePushPlatform) return;
    final cleaned = rawPhone.trim();
    if (cleaned.isEmpty) return;
    final normalized = normalizeTmPhone(cleaned) ?? cleaned;
    _activeEmployeePhone = normalized;

    try {
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      final token = await messaging.getToken();
      if (token != null && token.isNotEmpty) {
        await FirebaseFirestore.instance
            .collection('employees')
            .doc(normalized)
            .set({
          'fcm_token': token,
          'fcm_token_updated_at': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }

      await _tokenRefreshSub?.cancel();
      _tokenRefreshSub = messaging.onTokenRefresh.listen((newToken) async {
        final phone = _activeEmployeePhone;
        if (phone == null || phone.isEmpty || newToken.isEmpty) return;
        try {
          await FirebaseFirestore.instance
              .collection('employees')
              .doc(phone)
              .set({
            'fcm_token': newToken,
            'fcm_token_updated_at': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
        } catch (e, st) {
          debugPrint('Ошибка обновления fcm_token сотрудника: $e');
          logWindowsError('CRM_FCM_REFRESH', e, st);
        }
      });
    } catch (e, st) {
      debugPrint('Ошибка инициализации Push сотрудника: $e');
      logWindowsError('CRM_FCM_SETUP', e, st);
    }
  }

  /// Очищает локальные подписки токена и закрывает активный баннер при выходе.
  Future<void> clearSession() async {
    _activeEmployeePhone = null;
    _dashboardReady = false;
    _pendingInitialMessage = null;
    await _tokenRefreshSub?.cancel();
    _tokenRefreshSub = null;
    _dismissActiveBanner();
  }

  /// Сообщает сервису, что `DashboardScreen` смонтирован и готов принимать Deep Link
  /// при холодном старте (`getInitialMessage()`).
  void markDashboardReady() {
    _dashboardReady = true;
    if (_pendingInitialMessage != null) {
      unawaited(_consumePendingInitialMessage());
    }
  }

  /// Ожидает готовности `navigatorKey.currentState` и стартового `DashboardScreen`
  /// перед выполнением перехода по Deep Link.
  Future<NavigatorState?> _waitForNavigatorReady({
    bool waitForDashboard = false,
  }) async {
    const step = Duration(milliseconds: 100);
    const maxAttempts = 60; // до 6 секунд
    for (int i = 0; i < maxAttempts; i++) {
      final nav = navigatorKey.currentState;
      if (nav != null && nav.mounted) {
        // Даём DashboardScreen до 2.5 сек на первичную инициализацию, дальше не блокируем
        if (!waitForDashboard || _dashboardReady || i >= 25) {
          return nav;
        }
      }
      await Future.delayed(step);
    }
    final nav = navigatorKey.currentState;
    return (nav != null && nav.mounted) ? nav : null;
  }

  Future<void> _consumePendingInitialMessage() async {
    if (_isConsumingInitial || _pendingInitialMessage == null) return;
    _isConsumingInitial = true;
    try {
      final nav = await _waitForNavigatorReady(waitForDashboard: true);
      final msg = _pendingInitialMessage;
      if (nav == null || msg == null) return;
      _pendingInitialMessage = null;
      await _handleRemoteMessageTap(msg, waitForDashboard: false);
    } finally {
      _isConsumingInitial = false;
    }
  }

  /// Инициализирует обработку Deep Links во всех 3 состояниях приложения (Android/iOS).
  Future<void> initRouting() async {
    if (!_isMobilePushPlatform || _routingInitialized) return;
    _routingInitialized = true;

    try {
      // 1. Terminated (приложение было полностью закрыто)
      final initialMessage =
          await FirebaseMessaging.instance.getInitialMessage();
      if (initialMessage != null) {
        _pendingInitialMessage = initialMessage;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_consumePendingInitialMessage());
        });
      }

      // 2. Background (приложение было свёрнуто)
      await _onMessageOpenedAppSub?.cancel();
      _onMessageOpenedAppSub = FirebaseMessaging.onMessageOpenedApp.listen(
        (msg) => unawaited(_handleRemoteMessageTap(msg)),
      );

      // 3. Foreground (приложение открыто) -> кликабельный верхний баннер
      await _onMessageSub?.cancel();
      _onMessageSub = FirebaseMessaging.onMessage.listen((RemoteMessage msg) {
        HapticFeedback.heavyImpact();
        _showForegroundBanner(msg);
      });
    } catch (e, st) {
      _routingInitialized = false;
      debugPrint('Ошибка Push routing CRM: $e');
      logWindowsError('CRM_PUSH_ROUTING', e, st);
    }
  }

  void _dismissActiveBanner() {
    _bannerDismissTimer?.cancel();
    _bannerDismissTimer = null;
    try {
      _activeBannerEntry?.remove();
    } catch (_) {}
    _activeBannerEntry = null;
  }

  void _showForegroundBanner(RemoteMessage message) {
    final overlay = navigatorKey.currentState?.overlay;
    if (overlay == null) return;

    final String title =
        (message.notification?.title ?? message.data['title'] ?? 'Новое уведомление')
            .toString()
            .trim();
    final String body =
        (message.notification?.body ?? message.data['body'] ?? '')
            .toString()
            .trim();
    if (title.isEmpty && body.isEmpty) return;

    final String type =
        (message.data['type'] ?? '').toString().trim().toLowerCase();
    final String subtype =
        (message.data['subtype'] ?? '').toString().trim().toLowerCase();
    IconData bannerIcon = Icons.notifications_active_outlined;
    if (subtype == 'reminder' || type == 'reminder') {
      bannerIcon = Icons.alarm_on_rounded;
    } else if (type == 'chat') {
      bannerIcon = Icons.chat_bubble_outline_rounded;
    } else if (type == 'order' ||
        type == 'new_order' ||
        type == 'negotiation' ||
        type == 'order_canceled') {
      bannerIcon = Icons.assignment_outlined;
    } else if (type == 'review') {
      bannerIcon = Icons.star_outline_rounded;
    }

    _dismissActiveBanner();

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (ctx) {
        final c = ctx.appColors;
        return Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Material(
                color: Colors.transparent,
                child: Dismissible(
                  key: ValueKey(
                    message.messageId ??
                        'crm_fg_${DateTime.now().millisecondsSinceEpoch}',
                  ),
                  direction: DismissDirection.up,
                  onDismissed: (_) => _dismissActiveBanner(),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                    onTap: () {
                      _dismissActiveBanner();
                      handlePushData(message.data);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                        border: Border.all(
                          color: c.accent.withOpacity(0.55),
                          width: 1.2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.18),
                            blurRadius: 14,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: c.accent.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              bannerIcon,
                              color: c.accentText,
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.displayStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: c.textPrimary,
                                  ),
                                ),
                                if (body.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    body,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            Icons.chevron_right_rounded,
                            color: c.accentText,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    _activeBannerEntry = entry;
    overlay.insert(entry);
    _bannerDismissTimer = Timer(const Duration(seconds: 5), () {
      _dismissActiveBanner();
    });
  }

  Future<void> _handleRemoteMessageTap(
    RemoteMessage message, {
    bool waitForDashboard = false,
  }) async {
    final nav = await _waitForNavigatorReady(waitForDashboard: waitForDashboard);
    if (nav == null) return;

    final msgId = message.messageId;
    if (msgId != null && msgId.isNotEmpty) {
      if (_handledMessageIds.contains(msgId)) return;
      _handledMessageIds.add(msgId);
      if (_handledMessageIds.length > 50) {
        _handledMessageIds.remove(_handledMessageIds.first);
      }
    }
    await handlePushData(message.data);
  }

  Future<String> _resolveClientName(String clientPhone) async {
    final normalized = normalizeTmPhone(clientPhone) ?? clientPhone.trim();
    if (normalized.isEmpty) return 'Клиент';
    try {
      final direct = await FirebaseFirestore.instance
          .collection('clients')
          .doc(normalized)
          .get();
      if (direct.exists && direct.data() != null) {
        final name = (direct.data()!['name'] ?? '').toString().trim();
        if (name.isNotEmpty) return name;
      }
    } catch (_) {}
    return normalized;
  }

  /// Выполняет переход по Deep Link с жёсткой проверкой авторизации и RBAC.
  Future<void> handlePushData(Map<String, dynamic> data) async {
    if (await _waitForNavigatorReady() == null) return;

    final prefs = await SharedPreferences.getInstance();
    final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
    if (rawPhone.isEmpty) return;
    final phone = normalizeTmPhone(rawPhone) ?? rawPhone;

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

    final String type = (data['type'] ?? '').toString().trim().toLowerCase();
    final String subtype =
        (data['subtype'] ?? '').toString().trim().toLowerCase();
    final String orderId = (data['order_id'] ?? '').toString().trim();
    final String roomId = (data['room_id'] ?? '').toString().trim();
    final String rawClientPhone = (data['client_phone'] ?? '').toString().trim();

    if (type == 'order' ||
        type == 'new_order' ||
        type == 'negotiation' ||
        type == 'order_canceled' ||
        type == 'order_status' ||
        type == 'order_completed') {
      if (orderId.isNotEmpty) {
        try {
          final orderDoc = await FirebaseFirestore.instance
              .collection('orders')
              .doc(orderId)
              .get();
          if (orderDoc.exists && orderDoc.data() != null) {
            final orderData = orderDoc.data()!;
            final assignedRaw =
                (orderData['assigned_to'] ?? '').toString().trim();
            final assignedNorm = normalizeTmPhone(assignedRaw) ?? assignedRaw;
            final bool isAssignedToMe =
                assignedNorm.isNotEmpty && assignedNorm == phone;

            if (!hasPerm('view_all_orders') && !isAssignedToMe) {
              return;
            }
            navigatorKey.currentState?.push(
              MaterialPageRoute(
                builder: (_) => OrderDetailsScreen(
                  orderId: orderDoc.id,
                  orderData: orderData,
                ),
              ),
            );
            return;
          }
        } catch (e) {
          debugPrint('Ошибка открытия заказа по Deep Link ($orderId): $e');
        }
      }

      if (subtype == 'negotiation' || type == 'negotiation') {
        if (!hasPerm('view_all_orders') && !hasPerm('view_own_orders')) return;
        navigatorKey.currentState?.push(
          MaterialPageRoute(
            builder: (_) => const OrdersScreen(
              status: 'awaiting_approval',
              title: 'Ожидают ответа',
            ),
          ),
        );
      } else if (subtype == 'order_canceled' || type == 'order_canceled') {
        if (!canViewOrderHistory(role, perms)) return;
        navigatorKey.currentState?.push(
          MaterialPageRoute(
            builder: (_) => const OrdersScreen(
              status: 'canceled',
              title: 'История',
            ),
          ),
        );
      } else {
        if (!hasPerm('view_all_orders') && !hasPerm('view_own_orders')) return;
        navigatorKey.currentState?.push(
          MaterialPageRoute(
            builder: (_) => const OrdersScreen(
              status: 'incoming',
              title: 'Поступившие',
            ),
          ),
        );
      }
      return;
    }

    if (type == 'chat') {
      if (roomId.isNotEmpty) {
        try {
          final roomSnap = await FirebaseFirestore.instance
              .collection('chat_rooms')
              .doc(roomId)
              .get();
          final roomData = roomSnap.data() ?? <String, dynamic>{};
          final bool isPrivateClientChat =
              roomData['type'] == 'private' || roomId.startsWith('private_');

          if (isPrivateClientChat) {
            final resolvedClientPhone = rawClientPhone.isNotEmpty
                ? (normalizeTmPhone(rawClientPhone) ?? rawClientPhone)
                : extractClientPhoneFromRoom(roomData, roomId: roomId);

            // Проверка RBAC видимости клиентского чата (0 составных индексов)
            Map<String, Set<String>> activeMastersByClient = {};
            if (role != 'Владелец' && resolvedClientPhone.isNotEmpty) {
              final ordersSnap = await FirebaseFirestore.instance
                  .collection('orders')
                  .where('phone', isEqualTo: resolvedClientPhone)
                  .get();
              activeMastersByClient =
                  buildActiveClientMastersMap(ordersSnap.docs);
            }

            final allowed = canEmployeeSeeClientChat(
              role: role,
              permissions: perms,
              employeePhone: phone,
              clientPhone: resolvedClientPhone,
              activeMastersByClient: activeMastersByClient,
            );
            if (!allowed) return;

            final targetName = await _resolveClientName(resolvedClientPhone);
            navigatorKey.currentState?.push(
              MaterialPageRoute(
                builder: (_) => PrivateChatScreen(
                  roomId: roomId,
                  targetName: targetName,
                ),
              ),
            );
            return;
          } else {
            // Командный чат
            final bool isGeneral = roomId == kTeamGeneralChatRoomId ||
                roomData['is_general'] == true;
            final participants =
                (roomData['participants'] as List<dynamic>? ?? [])
                    .map((e) => normalizeTmPhone(e.toString()) ?? e.toString())
                    .toSet();
            if (!isGeneral &&
                participants.isNotEmpty &&
                !participants.contains(phone)) {
              return;
            }

            String targetName = (roomData['group_name'] ?? '').toString().trim();
            if (isGeneral && targetName.isEmpty) {
              targetName = 'Общий чат команды';
            }
            if (targetName.isEmpty) {
              final otherPhone = participants.firstWhere(
                (p) => p.isNotEmpty && p != phone && p != 'admin',
                orElse: () => '',
              );
              if (otherPhone.isNotEmpty) {
                final otherDoc = await FirebaseFirestore.instance
                    .collection('employees')
                    .doc(otherPhone)
                    .get();
                targetName =
                    (otherDoc.data()?['name'] ?? otherPhone).toString().trim();
              }
            }
            if (targetName.isEmpty) targetName = 'Чат команды';

            navigatorKey.currentState?.push(
              MaterialPageRoute(
                builder: (_) => PrivateChatScreen(
                  roomId: roomId,
                  targetName: targetName,
                ),
              ),
            );
            return;
          }
        } catch (e) {
          debugPrint('Ошибка открытия чата по Deep Link ($roomId): $e');
        }
      }

      if (roomId.startsWith('private_') || rawClientPhone.isNotEmpty) {
        if (!hasPerm('manage_clients')) return;
        navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const ClientChatsListScreen()),
        );
      } else {
        navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const TeamChatsListScreen()),
        );
      }
      return;
    }

    if (type == 'review') {
      if (role == 'Владелец' ||
          hasPerm('manage_settings') ||
          hasPerm('manage_clients')) {
        navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const ReviewsManagementScreen()),
        );
      }
      return;
    }
  }
}
