import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import '../main.dart' show crmThemeNotifier, logWindowsError;
import '../services/push_navigation_service.dart';
import '../services/windows_desktop_service.dart';
import '../theme/app_theme.dart';
import '../utils/auth_helper.dart';
import '../utils/chat_helper.dart';
import '../utils/debt_helper.dart';
import '../utils/phone_helper.dart';
import '../widgets/brand_widgets.dart';
import '../widgets/responsive_layout.dart';
import 'users_screen.dart';
import 'orders_screen.dart';
import 'order_details_screen.dart';
import 'debtors_screen.dart';
import 'database_cleanup_screen.dart';
import 'settings_screen.dart';
import 'admin_notes_screen.dart';
import 'chat_lists_screen.dart';
import 'statistics_screen.dart';
import 'tasks_screen.dart';
import 'bulk_push_screen.dart';
import 'content_manager_screen.dart';
import 'store_management_screen.dart';
import 'cash_register_screen.dart';
import 'my_finances_screen.dart';
import 'login_screen.dart';
import 'company_editor_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  String _myPhone = '';
  String _myName = 'Сотрудник';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];

  // Единые стабильные подписки (включая живую подписку на права сотрудника)
  StreamSubscription<DocumentSnapshot>? _employeeSub;
  StreamSubscription<QuerySnapshot>? _ordersSub;
  StreamSubscription<QuerySnapshot>? _clientsSub;
  StreamSubscription<QuerySnapshot>? _tasksSub;
  StreamSubscription<QuerySnapshot>? _chatsSub;
  Timer? _streamsRetryTimer;
  Timer? _employeeRetryTimer;
  Timer? _reminderTickTimer;
  DateTime _nowTick = DateTime.now();
  final Set<String> _completingReminderIds = <String>{};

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
    _reminderTickTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) {
        setState(() => _nowTick = DateTime.now());
      }
    });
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
    _streamsRetryTimer?.cancel();
    _employeeRetryTimer?.cancel();
    _reminderTickTimer?.cancel();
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
      final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
      final phone = rawPhone.isNotEmpty
          ? (normalizeTmPhone(rawPhone) ?? rawPhone)
          : '';
      if (phone.isNotEmpty && phone != rawPhone) {
        await prefs.setString('employee_phone', phone);
      }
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
            await clearEmployeeSessionPrefs(prefs);
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Доступ к аккаунту не подтверждён или отозван'),
                  backgroundColor: Colors.red,
                ),
              );
              Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const LoginScreen()),
                (route) => false,
              );
            }
            return;
          }

          if (doc.exists) {
            final data = doc.data();
            final name = (data?['name'] ?? 'Сотрудник').toString().trim();
            final role = (data?['role'] ?? 'Сотрудник').toString();
            final permissions = (data?['permissions'] as List<dynamic>?) ?? [];
            if (mounted) {
              setState(() {
                _myName = name.isNotEmpty ? name : 'Сотрудник';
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
            if (mounted) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  CrmPushNavigationService.instance.markDashboardReady();
                }
              });
            }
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

  bool get _isAdminSettingsRole {
    return _myRole == 'Владелец' ||
        _myRole == 'Администратор' ||
        _myRole == 'Менеджер' ||
        _hasPermission('manage_settings');
  }

  Future<void> _toggleThemeFromSidebar() async {
    final nextDark = crmThemeNotifier.value != ThemeMode.dark;
    crmThemeNotifier.value = nextDark ? ThemeMode.dark : ThemeMode.light;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_dark_mode', nextDark);
  }

  Future<void> _initPushNotificationsOnce() async {
    if (kIsWeb || Platform.isWindows || _pushInitialized) return;
    if (_myPhone.isEmpty) return;
    _pushInitialized = true;

    try {
      await CrmPushNavigationService.instance.syncEmployeeFcmToken(_myPhone);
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
    _subscribedToAdminsTopic = false;
    await CrmPushNavigationService.instance.clearSession();
    await revokeEmployeePushAccessSafely(phone);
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
    final bool isAdminSettings = _isAdminSettingsRole;
    return SafeArea(
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(20, 18, 12, 18),
            decoration: BoxDecoration(
              color: c.surfaceSubtle,
              border: Border(bottom: BorderSide(color: c.border, width: 1)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Expanded(
                      child: BrandMonogram(height: 24, showWordmark: true),
                    ),
                    IconButton(
                      tooltip: isDark ? 'Светлая тема' : 'Тёмная тема',
                      onPressed: _toggleThemeFromSidebar,
                      icon: Icon(
                        isDark
                            ? Icons.light_mode_outlined
                            : Icons.dark_mode_outlined,
                        color: isDark ? c.warning : c.accentText,
                        size: 22,
                      ),
                    ),
                  ],
                ),
                if (isAdminSettings) ...[
                  const SizedBox(height: 10),
                  StatusBadge(
                    label: _myRole,
                    tone: StatusBadgeTone.inProgress,
                    compact: true,
                  ),
                ],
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
                    title: Text('Касса',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const CashRegisterScreen()),
                  )
                else if (_hasPermission('view_own_orders') ||
                    _hasPermission('view_all_orders'))
                  ListTile(
                    leading: Icon(Icons.account_balance_wallet_outlined,
                        color: c.success),
                    title: Text('Касса',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const CashRegisterScreen()),
                  ),
                if (_myRole != 'Владелец')
                  ListTile(
                    leading: Icon(Icons.bar_chart_outlined,
                        color: c.accentText),
                    title: Text('Мои финансы',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary)),
                    onTap: () => _openFromSidebar(
                        context, isDrawer, const MyFinancesScreen()),
                  ),
                ListTile(
                  leading: Icon(Icons.help_outline_rounded,
                      color: c.accentText),
                  title: Text('Помощь',
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary)),
                  onTap: () => _openFromSidebar(
                      context, isDrawer, const AdminNotesScreen()),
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
                  leading: Icon(
                    isAdminSettings
                        ? Icons.settings_outlined
                        : Icons.person_outline_rounded,
                    color: c.textSecondary,
                  ),
                  title: Text(
                    isAdminSettings ? 'Настройки' : 'Информация о профиле',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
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

  Future<int?> _showSnoozeMinutesDialog() async {
    final ctrl = TextEditingController();
    String? errorText;

    final int? minutes = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDlgState) {
          final c = dialogCtx.appColors;
          void submit() {
            final parsed = int.tryParse(ctrl.text.trim()) ?? 0;
            if (parsed <= 0) {
              setDlgState(
                () => errorText = 'Введите количество минут больше 0',
              );
              return;
            }
            Navigator.pop(ctx, parsed);
          }

          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.snooze_rounded, color: c.accentText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Отложить напоминание',
                    style: AppTheme.displayStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            content: TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: TextStyle(color: c.textPrimary),
              onChanged: (_) {
                if (errorText != null) setDlgState(() => errorText = null);
              },
              onSubmitted: (_) => submit(),
              decoration: InputDecoration(
                labelText: 'На сколько минут отложить?',
                hintText: '10, 15, 20...',
                suffixText: 'мин',
                errorText: errorText,
                prefixIcon: const Icon(Icons.schedule_rounded),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
              ),
              ElevatedButton(
                onPressed: submit,
                child: const Text('Отложить'),
              ),
            ],
          );
        },
      ),
    );

    Future.delayed(const Duration(milliseconds: 250), ctrl.dispose);
    return minutes;
  }

  Future<void> _snoozeOrderReminderFromBanner(String orderId) async {
    if (_completingReminderIds.contains(orderId)) return;
    final minutes = await _showSnoozeMinutesDialog();
    if (minutes == null || minutes <= 0 || !mounted) return;

    setState(() => _completingReminderIds.add(orderId));
    try {
      final nextDt = DateTime.now().add(Duration(minutes: minutes));
      final ts = Timestamp.fromDate(nextDt);
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(orderId)
          .update({
        'remind_at': ts,
        'reminder_at': ts,
        'reminder_done': false,
        'push_sent': false,
        'last_reminded_at': FieldValue.delete(),
      });
      if (mounted) {
        setState(() => _nowTick = DateTime.now());
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Отложено на $minutes мин (до ${DateFormat('HH:mm').format(nextDt)})',
            ),
            backgroundColor: context.appColors.accent,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось отложить напоминание: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _completingReminderIds.remove(orderId));
      }
    }
  }

  Future<void> _snoozeTaskFromBanner(String taskId) async {
    final key = 'task_$taskId';
    if (_completingReminderIds.contains(key)) return;
    final minutes = await _showSnoozeMinutesDialog();
    if (minutes == null || minutes <= 0 || !mounted) return;

    setState(() => _completingReminderIds.add(key));
    try {
      final nextDt = DateTime.now().add(Duration(minutes: minutes));
      await FirebaseFirestore.instance.collection('tasks').doc(taskId).update({
        'due_date': Timestamp.fromDate(nextDt),
        'is_completed': false,
      });
      if (mounted) {
        setState(() => _nowTick = DateTime.now());
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Отложено на $minutes мин (до ${DateFormat('HH:mm').format(nextDt)})',
            ),
            backgroundColor: context.appColors.accent,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось отложить задачу: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _completingReminderIds.remove(key));
      }
    }
  }

  Future<void> _completeOrderReminderFromBanner(String orderId) async {
    if (_completingReminderIds.contains(orderId)) return;
    setState(() => _completingReminderIds.add(orderId));
    try {
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(orderId)
          .update({
        'reminder_done': true,
        'push_sent': true,
        'reminder_completed_at': FieldValue.serverTimestamp(),
        'reminder_completed_by': _myName,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Напоминание отмечено выполненным'),
            backgroundColor: context.appColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось закрыть напоминание: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _completingReminderIds.remove(orderId));
      }
    }
  }

  Future<void> _completeTaskFromBanner(String taskId) async {
    final key = 'task_$taskId';
    if (_completingReminderIds.contains(key)) return;
    setState(() => _completingReminderIds.add(key));
    try {
      await FirebaseFirestore.instance.collection('tasks').doc(taskId).update({
        'is_completed': true,
        'completed_at': FieldValue.serverTimestamp(),
        'completed_by': _myName,
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось закрыть задачу: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _completingReminderIds.remove(key));
      }
    }
  }

  Widget _buildDueRemindersBanner({
    required List<QueryDocumentSnapshot> dueOrderReminders,
    required List<QueryDocumentSnapshot> dueTaskReminders,
  }) {
    final totalDue = dueOrderReminders.length + dueTaskReminders.length;
    if (totalDue == 0) return const SizedBox.shrink();

    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          c.danger.withOpacity(isDark ? 0.16 : 0.08),
          c.surface,
        ),
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        border: Border.all(color: c.danger.withOpacity(0.65), width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.danger.withOpacity(isDark ? 0.28 : 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  Icons.alarm_on_rounded,
                  color: c.danger,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Созвониться сейчас',
                  style: AppTheme.displayStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: c.danger,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: c.danger,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$totalDue',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...dueOrderReminders.map((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final remindTs =
                (data['remind_at'] ?? data['reminder_at']) as Timestamp?;
            final dt = remindTs?.toDate();
            final timeStr =
                dt != null ? DateFormat('dd.MM HH:mm').format(dt) : '';
            final note = (data['reminder_note'] ?? '').toString().trim();
            final clientName =
                (data['client_name'] ?? 'Клиент').toString().trim();
            final phone = (data['phone'] ?? '').toString().trim();
            final docNum = (data['doc_number'] ?? '').toString().trim();
            final shortId = doc.id.length > 6
                ? '#${doc.id.substring(0, 6).toUpperCase()}'
                : '#${doc.id.toUpperCase()}';
            final orderLabel = docNum.isNotEmpty ? docNum : shortId;
            final bool busy = _completingReminderIds.contains(doc.id);

            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.border),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => OrderDetailsScreen(
                        orderId: doc.id,
                        orderData: data,
                      ),
                    ),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        note.isNotEmpty ? note : 'Созвониться с клиентом',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '$clientName${phone.isNotEmpty ? ' • $phone' : ''} • $orderLabel${timeStr.isNotEmpty ? ' • $timeStr' : ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: c.success,
                              foregroundColor: Colors.white,
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                            ),
                            onPressed: busy
                                ? null
                                : () =>
                                    _completeOrderReminderFromBanner(doc.id),
                            icon: busy
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.check_rounded, size: 17),
                            label: const Text(
                              'Выполнено',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.accentText,
                              side: BorderSide(
                                color: c.accent.withOpacity(0.55),
                              ),
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                            ),
                            onPressed: busy
                                ? null
                                : () => _snoozeOrderReminderFromBanner(doc.id),
                            icon: const Icon(Icons.snooze_rounded, size: 16),
                            label: const Text(
                              'Отложить',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
          ...dueTaskReminders.map((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final dueTs = data['due_date'] as Timestamp?;
            final dt = dueTs?.toDate();
            final timeStr =
                dt != null ? DateFormat('dd.MM HH:mm').format(dt) : '';
            final title = (data['title'] ?? 'Напоминание').toString().trim();
            final desc = (data['description'] ?? '').toString().trim();
            final bool busy = _completingReminderIds.contains('task_${doc.id}');

            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.border),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const TasksScreen()),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                      if (desc.isNotEmpty || timeStr.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          [desc, timeStr]
                              .where((s) => s.isNotEmpty)
                              .join(' • '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: c.success,
                              foregroundColor: Colors.white,
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                            ),
                            onPressed: busy
                                ? null
                                : () => _completeTaskFromBanner(doc.id),
                            icon: busy
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.check_rounded, size: 17),
                            label: const Text(
                              'Выполнено',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.accentText,
                              side: BorderSide(
                                color: c.accent.withOpacity(0.55),
                              ),
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                            ),
                            onPressed: busy
                                ? null
                                : () => _snoozeTaskFromBanner(doc.id),
                            icon: const Icon(Icons.snooze_rounded, size: 16),
                            label: const Text(
                              'Отложить',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool canViewAllOrders = _hasPermission('view_all_orders');
    final bool canOpenHistory = canViewOrderHistory(_myRole, _myPermissions);

    // Вычисляем метрики заказов из единой подписки _ordersDocs
    final myNormPhone = normalizeTmPhone(_myPhone) ?? _myPhone.trim();
    final visibleOrders = _ordersDocs.where((doc) {
      if (canViewAllOrders) return true;
      final data = doc.data() as Map<String, dynamic>;
      final assignedRaw = (data['assigned_to'] ?? '').toString().trim();
      final assignedNorm = normalizeTmPhone(assignedRaw) ?? assignedRaw;
      return assignedNorm.isNotEmpty && assignedNorm == myNormPhone;
    }).toList();

    final incomingOrders = visibleOrders.where((d) {
      final s = (d.data() as Map<String, dynamic>)['status'];
      return s == 'new' || s == 'awaiting_approval';
    }).toList();
    final incomingUnread = incomingOrders
        .where((d) =>
            (d.data() as Map<String, dynamic>)['has_unread_update'] == true)
        .length;

    final inProgressOrders = visibleOrders.where((d) {
      final s = (d.data() as Map<String, dynamic>)['status'];
      return s == 'in_progress' || s == 'В доставке' || s == 'Выполняется';
    }).toList();
    final inProgressUnread = inProgressOrders
        .where((d) =>
            (d.data() as Map<String, dynamic>)['has_unread_update'] == true)
        .length;

    final archiveOrders = canOpenHistory
        ? visibleOrders.where((d) {
            final s = (d.data() as Map<String, dynamic>)['status'];
            return s == 'completed' || s == 'canceled';
          }).toList()
        : <QueryDocumentSnapshot>[];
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

    // Сработавшие напоминания по заказам (remind_at <= now и не завершено)
    final now = _nowTick;
    final dueOrderReminders = visibleOrders.where((doc) {
      final data = doc.data() as Map<String, dynamic>;
      if (data['reminder_done'] == true) return false;
      final ts = (data['remind_at'] ?? data['reminder_at']) as Timestamp?;
      if (ts == null) return false;
      return !ts.toDate().isAfter(now);
    }).toList()
      ..sort((a, b) {
        final aTs = ((a.data() as Map<String, dynamic>)['remind_at'] ??
            (a.data() as Map<String, dynamic>)['reminder_at']) as Timestamp?;
        final bTs = ((b.data() as Map<String, dynamic>)['remind_at'] ??
            (b.data() as Map<String, dynamic>)['reminder_at']) as Timestamp?;
        if (aTs == null || bTs == null) return 0;
        return aTs.compareTo(bTs);
      });

    // Сработавшие задачи из коллекции tasks (фильтруем по правам)
    final dueTaskReminders = _tasksDocs.where((doc) {
      final data = doc.data() as Map<String, dynamic>;
      final assignedRaw = (data['assigned_to'] ?? '').toString().trim();
      final assignedNorm = normalizeTmPhone(assignedRaw) ?? assignedRaw;
      final bool isVisibleTask = canViewAllOrders ||
          assignedNorm.isEmpty ||
          assignedNorm == myNormPhone;
      if (!isVisibleTask) return false;
      final date = (data['due_date'] as Timestamp?)?.toDate();
      if (date == null) return false;
      return !date.isAfter(now);
    }).toList()
      ..sort((a, b) {
        final aTs = (a.data() as Map<String, dynamic>)['due_date'] as Timestamp?;
        final bTs = (b.data() as Map<String, dynamic>)['due_date'] as Timestamp?;
        if (aTs == null || bTs == null) return 0;
        return aTs.compareTo(bTs);
      });

    final int urgentTasks = dueOrderReminders.length + dueTaskReminders.length;

    // Активные заказы с назначенными мастерами (для точной фильтрации клиентских чатов, 0 индексов).
    // Кнопка «Чат с клиентами» отображается стабильно для каждого одобренного сотрудника
    // (не исчезает при временном отсутствии активных заказов или гонке загрузки стримов),
    // а внутри списка и бейджа непрочитанных действует строгий фильтр canEmployeeSeeClientChat.
    final Map<String, Set<String>> activeMastersByClient =
        buildActiveClientMastersMap(_ordersDocs);
    final bool canOpenClientChats = _myPhone.isNotEmpty;

    // Непрочитанные чаты из единой подписки _chatRoomDocs
    int unreadClientChats = 0;
    int unreadTeamChats = 0;
    for (var doc in _chatRoomDocs) {
      final data = doc.data() as Map<String, dynamic>;
      final int count = (data['unread_count'] as num?)?.toInt() ?? 0;
      if (count <= 0) continue;

      final lastSender = data['last_sender']?.toString();
      final lastSenderNorm =
          normalizeTmPhone(lastSender ?? '') ?? (lastSender ?? '').trim();
      final participants = (data['participants'] as List? ?? [])
          .map((e) => normalizeTmPhone(e.toString()) ?? e.toString().trim())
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
          if (lastSenderNorm == clientPhone) {
            unreadClientChats += count;
          }
        }
      }
      if (data['type'] == 'team' &&
          doc.id != kTeamGeneralChatRoomId &&
          data['is_general'] != true &&
          lastSenderNorm.isNotEmpty &&
          lastSenderNorm != myNormPhone &&
          participants.contains(myNormPhone)) {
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
              // Сработавшие напоминания — строго в самом верху Дашборда (смещают блоки вниз)
              _buildDueRemindersBanner(
                dueOrderReminders: dueOrderReminders,
                dueTaskReminders: dueTaskReminders,
              ),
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
                  if (canOpenHistory)
                    _buildStatCard(
                      context: context,
                      isDark: isDark,
                      title: 'История',
                      icon: Icons.history_rounded,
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
                            title: 'История',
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
                      title: 'Ждут авторизации',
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
                            title: 'Ждут авторизации',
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
                      title: 'Отклонённые авторизации',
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
                            title: 'Отклонённые авторизации',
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
                  'Чат с клиентами',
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
