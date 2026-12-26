import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import '../main.dart' show logWindowsError;
import '../services/windows_desktop_service.dart';
import '../theme/app_theme.dart';
import '../utils/chat_helper.dart';
import '../utils/debt_helper.dart';
import '../utils/phone_helper.dart';
import '../widgets/brand_widgets.dart';
import '../widgets/responsive_layout.dart';
import 'users_screen.dart';
import 'orders_screen.dart';
import 'debtors_screen.dart';
import 'database_cleanup_screen.dart';
import 'settings_screen.dart';
import 'chat_lists_screen.dart';
import 'statistics_screen.dart';
import 'tasks_screen.dart';
import 'bulk_push_screen.dart';
import 'content_manager_screen.dart';
import 'store_management_screen.dart';
import 'cash_register_screen.dart';
import 'login_screen.dart';
import 'company_editor_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  String _myPhone = '';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];

  // Единые стабильные подписки (включая живую подписку на права сотрудника)
  StreamSubscription<DocumentSnapshot>? _employeeSub;
  StreamSubscription<QuerySnapshot>? _ordersSub;
  StreamSubscription<QuerySnapshot>? _clientsSub;
  StreamSubscription<QuerySnapshot>? _tasksSub;
  StreamSubscription<QuerySnapshot>? _chatsSub;
  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<RemoteMessage>? _fcmOnMessageSub;
  Timer? _streamsRetryTimer;
  Timer? _employeeRetryTimer;

  bool _pushInitialized = false;
  bool? _subscribedToAdminsTopic;
  bool _isLoggingOut = false;

  List<QueryDocumentSnapshot> _ordersDocs = [];
  List<QueryDocumentSnapshot> _clientsDocs = [];
  List<QueryDocumentSnapshot> _tasksDocs = [];
  List<QueryDocumentSnapshot> _chatRoomDocs = [];

  bool _ordersLoaded = false;
  bool _clientsLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadUserData();
    _startFirestoreListeners();
  }

  @override
  void dispose() {
    _cancelAllSubscriptions();
    super.dispose();
  }

  void _cancelAllSubscriptions() {
    _employeeSub?.cancel();
    _ordersSub?.cancel();
    _clientsSub?.cancel();
    _tasksSub?.cancel();
    _chatsSub?.cancel();
    _tokenRefreshSub?.cancel();
    _fcmOnMessageSub?.cancel();
    _streamsRetryTimer?.cancel();
    _employeeRetryTimer?.cancel();
  }

  void _scheduleStreamsReconnect() {
    if (!mounted || _isLoggingOut) return;
    if (_streamsRetryTimer?.isActive == true) return;
    _streamsRetryTimer = Timer(const Duration(seconds: 10), () {
      if (!mounted || _isLoggingOut) return;
      _ordersSub?.cancel();
      _clientsSub?.cancel();
      _tasksSub?.cancel();
      _chatsSub?.cancel();
      _startFirestoreListeners();
    });
  }

  void _startFirestoreListeners() {
    final db = FirebaseFirestore.instance;

    _ordersSub = db.collection('orders').snapshots().listen(
      (snap) {
        if (!mounted) return;
        setState(() {
          _ordersDocs = snap.docs;
          _ordersLoaded = true;
        });
      },
      onError: (e, st) {
        debugPrint('Ошибка подписки orders: $e');
        logWindowsError('DASHBOARD_ORDERS_STREAM', e, st);
        _scheduleStreamsReconnect();
      },
    );

    _clientsSub = db.collection('clients').snapshots().listen(
      (snap) {
        if (!mounted) return;
        setState(() {
          _clientsDocs = snap.docs;
          _clientsLoaded = true;
        });
      },
      onError: (e, st) {
        debugPrint('Ошибка подписки clients: $e');
        logWindowsError('DASHBOARD_CLIENTS_STREAM', e, st);
        _scheduleStreamsReconnect();
      },
    );

    _tasksSub = db
        .collection('tasks')
        .where('is_completed', isEqualTo: false)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted) return;
        setState(() => _tasksDocs = snap.docs);
      },
      onError: (e, st) {
        debugPrint('Ошибка подписки tasks: $e');
        logWindowsError('DASHBOARD_TASKS_STREAM', e, st);
        _scheduleStreamsReconnect();
      },
    );

    _chatsSub = db.collection('chat_rooms').snapshots().listen(
      (snap) {
        if (!mounted) return;
        setState(() => _chatRoomDocs = snap.docs);
      },
      onError: (e, st) {
        debugPrint('Ошибка подписки chat_rooms: $e');
        logWindowsError('DASHBOARD_CHATS_STREAM', e, st);
        _scheduleStreamsReconnect();
      },
    );
  }

  Future<void> _loadUserData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = (prefs.getString('employee_phone') ?? '').trim();
      if (mounted) {
        setState(() => _myPhone = phone);
      }

      if (phone.isEmpty) {
        if (_isLoggingOut) return;
        _isLoggingOut = true;
        _cancelAllSubscriptions();
        if (!kIsWeb && Platform.isWindows) {
          windowsDesktopService.stopEventListeners();
        }
        await _revokePushAccess('');
        if (mounted) {
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute(builder: (_) => const LoginScreen()),
            (route) => false,
          );
        }
        return;
      }

      await _employeeSub?.cancel();
      _employeeSub = FirebaseFirestore.instance
          .collection('employees')
          .doc(phone)
          .snapshots()
          .listen(
        (doc) async {
          if (!doc.metadata.isFromCache &&
              (!doc.exists || doc.data()?['is_approved'] != true)) {
            if (_isLoggingOut) return;
            _isLoggingOut = true;
            _cancelAllSubscriptions();
            if (!kIsWeb && Platform.isWindows) {
              windowsDesktopService.stopEventListeners();
            }
            await _revokePushAccess(phone);
            await prefs.remove('employee_phone');
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Доступ к аккаунту не подтверждён или отозван'),
                  backgroundColor: Colors.red,
                ),
              );
              Navigator.pushAndRemoveUntil(
                context,
                MaterialPageRoute(builder: (_) => const LoginScreen()),
                (route) => false,
              );
            }
            return;
          }

          if (doc.exists) {
            final data = doc.data();
            final role = (data?['role'] ?? 'Сотрудник').toString();
            final permissions = (data?['permissions'] as List<dynamic>?) ?? [];
            if (mounted) {
              setState(() {
                _myRole = role;
                _myPermissions = permissions;
              });
            }
            if (!kIsWeb && Platform.isWindows) {
              windowsDesktopService.updateEmployeeContext(
                phone: phone,
                role: role,
                permissions: permissions,
              );
            }
          }

          // Firebase Messaging поддерживается только на Android/iOS (на Windows вызывает краш!)
          if (!kIsWeb && !Platform.isWindows) {
            await _initPushNotificationsOnce();
            await _syncAdminTopicSubscription();
          }
        },
        onError: (e, st) {
          debugPrint('Ошибка живой подписки сотрудника: $e');
          logWindowsError('DASHBOARD_EMPLOYEE_STREAM', e, st);
          // При задержке интернета на старте ПК не сбрасываем сессию — тихо переподключаемся
          if (mounted && !_isLoggingOut) {
            _employeeRetryTimer?.cancel();
            _employeeRetryTimer = Timer(const Duration(seconds: 10), () {
              if (mounted && !_isLoggingOut) _loadUserData();
            });
          }
        },
      );
    } catch (e, st) {
      debugPrint('Ошибка загрузки данных сотрудника: $e');
      logWindowsError('DASHBOARD_LOAD_USER', e, st);
    }
  }

  bool _hasPermission(String permission) {
    if (_myRole == 'Владелец') return true;
    return _myPermissions.contains(permission);
  }

  Future<void> _initPushNotificationsOnce() async {
    if (kIsWeb || Platform.isWindows || _pushInitialized) return;
    _pushInitialized = true;

    try {
      FirebaseMessaging messaging = FirebaseMessaging.instance;
      await messaging.requestPermission();

      String? token = await messaging.getToken();
      if (token != null && _myPhone.isNotEmpty) {
        await FirebaseFirestore.instance
            .collection('employees')
            .doc(_myPhone)
            .set({'fcm_token': token}, SetOptions(merge: true));
      }

      _tokenRefreshSub?.cancel();
      _tokenRefreshSub = messaging.onTokenRefresh.listen((newToken) async {
        if (_myPhone.isNotEmpty) {
          await FirebaseFirestore.instance
              .collection('employees')
              .doc(_myPhone)
              .set({'fcm_token': newToken}, SetOptions(merge: true));
        }
      });

      _fcmOnMessageSub?.cancel();
      _fcmOnMessageSub =
          FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        HapticFeedback.heavyImpact();
      });
    } catch (e, st) {
      _pushInitialized = false;
      debugPrint('Ошибка инициализации Push: $e');
      logWindowsError('DASHBOARD_PUSH_SETUP', e, st);
    }
  }

  Future<void> _syncAdminTopicSubscription() async {
    if (kIsWeb || Platform.isWindows) return;
    final bool shouldSubscribe =
        _hasPermission('manage_clients') || _hasPermission('view_all_orders');
    if (_subscribedToAdminsTopic == shouldSubscribe) return;

    try {
      final messaging = FirebaseMessaging.instance;
      if (shouldSubscribe) {
        await messaging.subscribeToTopic('admins');
      } else {
        await messaging.unsubscribeFromTopic('admins');
      }
      _subscribedToAdminsTopic = shouldSubscribe;
    } catch (e, st) {
      debugPrint('Ошибка подписки на топик admins: $e');
      logWindowsError('DASHBOARD_TOPIC_SYNC', e, st);
    }
  }

  Future<void> _revokePushAccess(String phone) async {
    if (!kIsWeb && !Platform.isWindows) {
      try {
        await FirebaseMessaging.instance.unsubscribeFromTopic('admins');
        _subscribedToAdminsTopic = false;
      } catch (e, st) {
        debugPrint('Ошибка отписки от топика admins: $e');
        logWindowsError('DASHBOARD_UNSUBSCRIBE_TOPIC', e, st);
      }
    }
    final cleanPhone = phone.trim();
    if (cleanPhone.isNotEmpty) {
      try {
        await FirebaseFirestore.instance
            .collection('employees')
            .doc(cleanPhone)
            .update({'fcm_token': FieldValue.delete()});
      } catch (e) {
        // Документ мог быть уже удалён при увольнении
        debugPrint('Не удалось очистить fcm_token для $cleanPhone: $e');
      }
    }
  }

  Future<void> _signOut() async {
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Выход из системы'),
          content: const Text('Вы точно хотите выйти из аккаунта?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text('Отмена', style: TextStyle(color: context.appColors.textSecondary)),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text('Выйти',
                  style: TextStyle(
                      color: context.appColors.danger, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (confirm == true) {
      _isLoggingOut = true;
      _cancelAllSubscriptions();
      if (!kIsWeb && Platform.isWindows) {
        windowsDesktopService.stopEventListeners();
      }
      final prefs = await SharedPreferences.getInstance();
      final phoneToRevoke =
          _myPhone.isNotEmpty ? _myPhone : (prefs.getString('employee_phone') ?? '');
      await _revokePushAccess(phoneToRevoke);
      await prefs.remove('employee_phone');

      if (!mounted) return;

      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const LoginScreen()),
        (route) => false,
      );
    }
  }

  void _openFromSidebar(BuildContext context, bool isDrawer, Widget page) {
    if (isDrawer) Navigator.pop(context);
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  Widget _buildSidebarContent(
    BuildContext context,
    bool isDark, {
    required bool isDrawer,
  }) {
    final c = context.appColors;
    return SafeArea(
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
            decoration: BoxDecoration(
              color: c.surfaceSubtle,
              border: Border(bottom: BorderSide(color: c.border, width: 1)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const BrandMonogram(height: 24, showWordmark: true),
                const SizedBox(height: 12),
                StatusBadge(
                  label: _myRole,
                  tone: StatusBadgeTone.inProgress,
                  compact: true,
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 6),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16.0, vertical: 10.0),
                  child: Text(
                    'ИНСТРУМЕНТЫ',
                    style: TextStyle(
                      color: c.textSecondary,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                if (_hasPermission('view_finance'))
                  ListTile(
                    leading: Icon(Icons.bar_chart_rounded, color: c.accentText),
                    title: Text('Статистика',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const StatisticsScreen()),
                  ),
                if (_hasPermission('view_finance'))
                  ListTile(
                    leading: Icon(Icons.account_balance_wallet_outlined,
                        color: c.success),
                    title: Text('Касса и Долги',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const CashRegisterScreen()),
                  ),
                if (_hasPermission('send_push'))
                  ListTile(
                    leading:
                        Icon(Icons.send_to_mobile_outlined, color: c.accentText),
                    title: Text('Создать рассылку',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const BulkPushScreen()),
                  ),
                if (_hasPermission('manage_settings')) ...[
                  ListTile(
                    leading:
                        Icon(Icons.storefront_outlined, color: c.success),
                    title: Text('Магазин и Склад',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const StoreManagementScreen()),
                  ),
                  ListTile(
                    leading:
                        Icon(Icons.dynamic_feed_outlined, color: c.warning),
                    title: Text('Контент-завод',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const ContentManagerScreen()),
                  ),
                  ListTile(
                    leading:
                        Icon(Icons.business_outlined, color: c.accentText),
                    title: Text('Инфо о компании (FAQ)',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const CompanyEditorScreen()),
                  ),
                ],
                ListTile(
                  leading:
                      Icon(Icons.settings_outlined, color: c.textSecondary),
                  title: Text('Настройки',
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary)),
                  onTap: () => _openFromSidebar(
                      context, isDrawer, const SettingsScreen()),
                ),
              ],
            ),
          ),
          if (_myRole == 'Владелец') ...[
            Divider(height: 1, color: c.border),
            ListTile(
              tileColor: c.danger.withOpacity(isDark ? 0.14 : 0.06),
              leading: Icon(Icons.delete_sweep_outlined, color: c.danger),
              title: Text(
                'Очистка базы данных',
                style: TextStyle(
                  color: c.danger,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
              onTap: () => _openFromSidebar(
                  context, isDrawer, const DatabaseCleanupScreen()),
            ),
          ],
          Divider(height: 1, color: c.border),
          ListTile(
            leading: Icon(Icons.logout_rounded, color: c.danger),
            title: Text(
              'Выйти из аккаунта',
              style: TextStyle(
                color: c.danger,
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            onTap: () {
              if (isDrawer) Navigator.pop(context);
              _signOut();
            },
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget _buildDrawer(BuildContext context, bool isDark) {
    final c = context.appColors;
    return Drawer(
      backgroundColor: c.surface,
      child: _buildSidebarContent(context, isDark, isDrawer: true),
    );
  }

  Widget _buildStatCard({
    required BuildContext context,
    required String title,
    required IconData icon,
    required Color color,
    required Widget child,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    final c = context.appColors;
    return Card(
      elevation: 0,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border, width: 1),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        child: Padding(
          padding: const EdgeInsets.all(14.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withOpacity(isDark ? 0.16 : 0.11),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 22, color: color),
              ),
              const SizedBox(height: 10),
              child,
              const SizedBox(height: 6),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCountWidget({
    required bool loaded,
    required int count,
    required Color color,
    int unreadCount = 0,
  }) {
    final c = context.appColors;
    if (!loaded) {
      return SizedBox(
        height: 24,
        width: 24,
        child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
      );
    }

    final Widget numberWidget = Text(
      count.toString(),
      style: AppTheme.displayStyle(
        fontSize: 28,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    );

    if (unreadCount > 0) {
      return Badge(
        label: Text(
          unreadCount.toString(),
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
        backgroundColor: c.danger,
        offset: const Offset(12, -8),
        child: numberWidget,
      );
    }

    return numberWidget;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool canViewAllOrders = _hasPermission('view_all_orders');

    // Вычисляем метрики заказов из единой подписки _ordersDocs
    final visibleOrders = _ordersDocs.where((doc) {
      if (canViewAllOrders) return true;
      final data = doc.data() as Map<String, dynamic>;
      return data['assigned_to'] == _myPhone;
    }).toList();

    final incomingOrders = visibleOrders.where((d) {
      final s = (d.data() as Map<String, dynamic>)['status'];
      return s == 'new' || s == 'awaiting_approval';
    }).toList();
    final incomingUnread = incomingOrders
        .where((d) =>
            (d.data() as Map<String, dynamic>)['has_unread_update'] == true)
        .length;

    final inProgressOrders = visibleOrders
        .where((d) => (d.data() as Map<String, dynamic>)['status'] == 'in_progress')
        .toList();
    final inProgressUnread = inProgressOrders
        .where((d) =>
            (d.data() as Map<String, dynamic>)['has_unread_update'] == true)
        .length;

    final archiveOrders = visibleOrders.where((d) {
      final s = (d.data() as Map<String, dynamic>)['status'];
      return s == 'completed' || s == 'canceled';
    }).toList();
    final archiveUnread = archiveOrders
        .where((d) =>
            (d.data() as Map<String, dynamic>)['has_unread_update'] == true)
        .length;

    final bool canViewDebtors = canManageOrdersAndDebts(_myRole, _myPermissions);
    final debtorsOrders = canViewDebtors
        ? _ordersDocs.where((d) {
            final data = d.data() as Map<String, dynamic>;
            return data['status'] == 'completed' && getOrderDebt(data) > 0;
          }).toList()
        : <QueryDocumentSnapshot>[];

    // Срочные задачи из единой подписки _tasksDocs
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final int urgentTasks = _tasksDocs.where((doc) {
      final date =
          ((doc.data() as Map<String, dynamic>)['due_date'] as Timestamp?)
              ?.toDate();
      if (date == null) return false;
      return DateTime(date.year, date.month, date.day).difference(today).inDays <=
          0;
    }).length;

    // Активные заказы с назначенными мастерами (для точной видимости клиентских чатов, 0 индексов)
    final Map<String, Set<String>> activeMastersByClient =
        buildActiveClientMastersMap(_ordersDocs);
    final bool canOpenClientChats = _myRole == 'Владелец' ||
        _hasPermission('manage_clients') ||
        hasAssignedActiveOrderForEmployee(
          employeePhone: _myPhone,
          activeMastersByClient: activeMastersByClient,
        );

    // Непрочитанные чаты из единой подписки _chatRoomDocs
    int unreadClientChats = 0;
    int unreadTeamChats = 0;
    for (var doc in _chatRoomDocs) {
      final data = doc.data() as Map<String, dynamic>;
      final int count = data['unread_count'] as int? ?? 0;
      if (count <= 0) continue;

      final lastSender = data['last_sender']?.toString();
      final participants = (data['participants'] as List? ?? [])
          .map((e) => e.toString())
          .toList();

      if (data['type'] == 'private' || doc.id.startsWith('private_')) {
        final clientPhone = extractClientPhoneFromRoom(data, roomId: doc.id);
        if (clientPhone.isNotEmpty &&
            canEmployeeSeeClientChat(
              role: _myRole,
              permissions: _myPermissions,
              employeePhone: _myPhone,
              clientPhone: clientPhone,
              activeMastersByClient: activeMastersByClient,
            )) {
          final lastNorm =
              normalizeTmPhone(lastSender ?? '') ?? (lastSender ?? '');
          if (lastNorm == clientPhone) {
            unreadClientChats += count;
          }
        }
      }
      if (data['type'] == 'team' &&
          lastSender != _myPhone &&
          (doc.id == 'team_general' ||
              data['is_general'] == true ||
              participants.contains(_myPhone))) {
        unreadTeamChats += count;
      }
    }

    // Клиенты из единой подписки _clientsDocs
    int pendingClientsCount = 0;
    int offlineClientsCount = 0;
    int appClientsCount = 0;
    int rejectedClientsCount = 0;
    for (var doc in _clientsDocs) {
      final data = doc.data() as Map<String, dynamic>;
      final isApproved = data['is_approved'] == true;
      final isOffline = data['is_offline'] == true;
      final hasRejection = data['rejection_reason'] != null;

      if (!isApproved && !hasRejection && !isOffline) pendingClientsCount++;
      if (isOffline) offlineClientsCount++;
      if (isApproved && !isOffline) appClientsCount++;
      if (!isApproved && hasRejection) rejectedClientsCount++;
    }

    final c = context.appColors;
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool showPermanentSidebar =
        ResponsiveBreakpoints.showPermanentSidebar(screenWidth);
    final double contentWidth =
        showPermanentSidebar ? (screenWidth - 256.0) : screenWidth;
    final int gridCols = contentWidth >= 760 ? 4 : 2;
    final double gridAspect = contentWidth >= 760 ? 1.25 : 1.12;

    final Widget tasksBellButton = IconButton(
      icon: Badge(
        isLabelVisible: urgentTasks > 0,
        label: Text(
          '$urgentTasks',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
        backgroundColor: c.danger,
        child: Icon(Icons.notifications_none_rounded, color: c.textPrimary),
      ),
      tooltip: 'Задачи и напоминания',
      onPressed: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const TasksScreen()),
      ),
    );

    final Widget dashboardContent = SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          left: 16.0,
          right: 16.0,
          top: showPermanentSidebar ? 20.0 : 18.0,
          bottom: MediaQuery.of(context).padding.bottom + 140.0,
        ),
        child: ResponsiveBody(
          preset: ResponsivePreset.wide,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.home_repair_service_outlined,
                      size: 20, color: c.accentText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Заказы',
                      style: AppTheme.displayStyle(
                        fontSize: 19,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                  if (showPermanentSidebar) tasksBellButton,
                ],
              ),
              const SizedBox(height: 12),
              GridView.count(
                crossAxisCount: gridCols,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: gridAspect,
                children: [
                  _buildStatCard(
                    context: context,
                    isDark: isDark,
                    title: 'Поступившие',
                    icon: Icons.inbox_outlined,
                    color: c.accent,
                    child: _buildCountWidget(
                      loaded: _ordersLoaded,
                      count: incomingOrders.length,
                      color: c.accentText,
                      unreadCount: incomingUnread,
                    ),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const OrdersScreen(
                          status: 'incoming',
                          title: 'Поступившие',
                        ),
                      ),
                    ),
                  ),
                  _buildStatCard(
                    context: context,
                    isDark: isDark,
                    title: 'В работе',
                    icon: Icons.build_circle_outlined,
                    color: c.warning,
                    child: _buildCountWidget(
                      loaded: _ordersLoaded,
                      count: inProgressOrders.length,
                      color: c.warning,
                      unreadCount: inProgressUnread,
                    ),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const OrdersScreen(
                          status: 'in_progress',
                          title: 'В работе',
                        ),
                      ),
                    ),
                  ),
                  _buildStatCard(
                    context: context,
                    isDark: isDark,
                    title: 'Архив',
                    icon: Icons.archive_outlined,
                    color: c.success,
                    child: _buildCountWidget(
                      loaded: _ordersLoaded,
                      count: archiveOrders.length,
                      color: c.success,
                      unreadCount: archiveUnread,
                    ),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const OrdersScreen(
                          status: 'archive',
                          title: 'Архив',
                        ),
                      ),
                    ),
                  ),
                  if (canViewDebtors)
                    _buildStatCard(
                      context: context,
                      isDark: isDark,
                      title: 'Должники',
                      icon: Icons.money_off_csred_outlined,
                      color: c.danger,
                      child: _buildCountWidget(
                        loaded: _ordersLoaded,
                        count: debtorsOrders.length,
                        color: c.danger,
                      ),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const DebtorsScreen()),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 28),
              if (_hasPermission('manage_clients')) ...[
                Row(
                  children: [
                    Icon(Icons.people_outline_rounded,
                        size: 20, color: c.accentText),
                    const SizedBox(width: 8),
                    Text(
                      'Клиенты',
                      style: AppTheme.displayStyle(
                        fontSize: 19,
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                GridView.count(
                  crossAxisCount: gridCols,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: gridAspect,
                  children: [
                    _buildStatCard(
                      context: context,
                      isDark: isDark,
                      title: 'Ждут одобрения',
                      icon: Icons.schedule_rounded,
                      color: c.warning,
                      child: _buildCountWidget(
                        loaded: _clientsLoaded,
                        count: pendingClientsCount,
                        color: c.warning,
                      ),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const UsersScreen(
                            tabType: 0,
                            title: 'Ждут одобрения',
                          ),
                        ),
                      ),
                    ),
                    _buildStatCard(
                      context: context,
                      isDark: isDark,
                      title: 'Без приложения',
                      icon: Icons.person_outline_rounded,
                      color: c.textSecondary,
                      child: _buildCountWidget(
                        loaded: _clientsLoaded,
                        count: offlineClientsCount,
                        color: c.textPrimary,
                      ),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const UsersScreen(
                            tabType: 1,
                            title: 'Без приложения',
                          ),
                        ),
                      ),
                    ),
                    _buildStatCard(
                      context: context,
                      isDark: isDark,
                      title: 'С приложением',
                      icon: Icons.verified_user_outlined,
                      color: c.success,
                      child: _buildCountWidget(
                        loaded: _clientsLoaded,
                        count: appClientsCount,
                        color: c.success,
                      ),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const UsersScreen(
                            tabType: 2,
                            title: 'С приложением',
                          ),
                        ),
                      ),
                    ),
                    _buildStatCard(
                      context: context,
                      isDark: isDark,
                      title: 'Отклонённые',
                      icon: Icons.block_rounded,
                      color: c.danger,
                      child: _buildCountWidget(
                        loaded: _clientsLoaded,
                        count: rejectedClientsCount,
                        color: c.danger,
                      ),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const UsersScreen(
                            tabType: 3,
                            title: 'Отклонённые',
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
            ],
          ),
        ),
      ),
    );

    return Scaffold(
      backgroundColor: c.background,
      appBar: showPermanentSidebar
          ? null
          : AppBar(
              automaticallyImplyLeading: false,
              title: const BrandMonogram(height: 20, showWordmark: true),
              leading: Builder(
                builder: (ctx) => IconButton(
                  icon: Badge(
                    isLabelVisible: incomingUnread > 0,
                    label: Text(
                      '$incomingUnread',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    backgroundColor: c.danger,
                    child: const Icon(Icons.menu_rounded),
                  ),
                  onPressed: () => Scaffold.of(ctx).openDrawer(),
                ),
              ),
              actions: [
                tasksBellButton,
                const SizedBox(width: 8),
              ],
            ),
      drawer: showPermanentSidebar ? null : _buildDrawer(context, isDark),
      floatingActionButton: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (canOpenClientChats)
            Badge(
              isLabelVisible: unreadClientChats > 0,
              label: Text(
                unreadClientChats.toString(),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              backgroundColor: c.danger,
              offset: const Offset(-4, -4),
              child: FloatingActionButton.extended(
                heroTag: 'client_chat_btn',
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const ClientChatsListScreen()),
                ),
                backgroundColor: c.accent,
                foregroundColor: Colors.white,
                elevation: 2,
                icon: const Icon(Icons.support_agent_rounded),
                label: const Text(
                  'Чаты с клиентами',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          const SizedBox(height: 12),
          Badge(
            isLabelVisible: unreadTeamChats > 0,
            label: Text(
              unreadTeamChats.toString(),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            backgroundColor: c.danger,
            offset: const Offset(-4, -4),
            child: FloatingActionButton.extended(
              heroTag: 'team_chat_btn',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const TeamChatsListScreen()),
              ),
              backgroundColor: c.surface,
              foregroundColor: c.textPrimary,
              elevation: 2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: c.border, width: 1.2),
              ),
              icon: Icon(Icons.groups_outlined, color: c.accentText),
              label: Text(
                'Чат команды',
                style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
              ),
            ),
          ),
        ],
      ),
      body: showPermanentSidebar
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: 256,
                  decoration: BoxDecoration(
                    color: c.surface,
                    border: Border(right: BorderSide(color: c.border, width: 1)),
                  ),
                  child: _buildSidebarContent(context, isDark, isDrawer: false),
                ),
                Expanded(child: dashboardContent),
              ],
            )
          : dashboardContent,
    );
  }
}
