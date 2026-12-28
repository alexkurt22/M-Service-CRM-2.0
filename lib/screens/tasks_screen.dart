import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/phone_helper.dart';
import '../widgets/responsive_layout.dart';
import 'order_details_screen.dart';

class TasksScreen extends StatefulWidget {
  const TasksScreen({super.key});

  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late final Stream<QuerySnapshot> _activeTasksStream;
  late final Stream<QuerySnapshot> _completedTasksStream;
  late final Stream<QuerySnapshot> _ordersStream;

  Timer? _tickTimer;
  DateTime _nowTick = DateTime.now();

  String _myPhone = '';
  String _myName = 'Сотрудник';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _isLoadingStaff = true;

  bool get _canViewAllOrders =>
      _myRole == 'Владелец' || _myPermissions.contains('view_all_orders');

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    final db = FirebaseFirestore.instance;
    final tasksCol = db.collection('tasks');
    _activeTasksStream =
        tasksCol.where('is_completed', isEqualTo: false).snapshots();
    _completedTasksStream =
        tasksCol.where('is_completed', isEqualTo: true).snapshots();
    // Однопольная подписка без составных индексов — фильтрация напоминаний в Dart
    _ordersStream = db.collection('orders').snapshots();
    _loadStaffData();
    _tickTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _nowTick = DateTime.now());
    });
  }

  Future<void> _loadStaffData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
      final phone =
          rawPhone.isNotEmpty ? (normalizeTmPhone(rawPhone) ?? rawPhone) : '';
      String name = 'Сотрудник';
      String role = 'Сотрудник';
      List<dynamic> perms = [];

      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && doc.data() != null) {
          final d = doc.data()!;
          name = (d['name'] ?? 'Сотрудник').toString().trim();
          role = (d['role'] ?? 'Сотрудник').toString().trim();
          perms = (d['permissions'] as List<dynamic>?) ?? [];
        }
      }

      if (mounted) {
        setState(() {
          _myPhone = phone;
          _myName = name.isNotEmpty ? name : 'Сотрудник';
          _myRole = role;
          _myPermissions = perms;
          _isLoadingStaff = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingStaff = false);
    }
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  Timestamp? _extractRemindTs(Map<String, dynamic> data) {
    final raw = data['remind_at'] ?? data['reminder_at'];
    return raw is Timestamp ? raw : null;
  }

  bool _canSeeOrder(Map<String, dynamic> data) {
    if (_canViewAllOrders) return true;
    final myNorm = normalizeTmPhone(_myPhone) ?? _myPhone.trim();
    if (myNorm.isEmpty) return false;
    final assignedRaw = (data['assigned_to'] ?? '').toString().trim();
    final assignedNorm = normalizeTmPhone(assignedRaw) ?? assignedRaw;
    return assignedNorm.isNotEmpty && assignedNorm == myNorm;
  }

  bool _canSeeTask(Map<String, dynamic> data) {
    if (_canViewAllOrders) return true;
    final myNorm = normalizeTmPhone(_myPhone) ?? _myPhone.trim();
    final assignedRaw = (data['assigned_to'] ?? '').toString().trim();
    if (assignedRaw.isEmpty) return true;
    final assignedNorm = normalizeTmPhone(assignedRaw) ?? assignedRaw;
    return assignedNorm == myNorm;
  }

  String _formatDateTimeBadge(DateTime date, bool isCompleted) {
    final now = _nowTick;
    final bool isDue = !isCompleted && !date.isAfter(now);
    final String timeStr = DateFormat('dd.MM.yyyy в HH:mm').format(date);
    if (isDue) return 'ПОРА СОЗВОНИТЬСЯ • $timeStr';
    return timeStr;
  }

  String _getFriendlyTaskDate(DateTime date) {
    final now = _nowTick;
    final today = DateTime(now.year, now.month, now.day);
    final taskDate = DateTime(date.year, date.month, date.day);
    final diff = taskDate.difference(today).inDays;

    if (diff == 0) return 'СЕГОДНЯ';
    if (diff == 1) return 'ЗАВТРА';
    if (diff == -1) return 'ВЧЕРА';
    if (diff < 0) return 'ПРОСРОЧЕНО (${-diff} дн.)';

    return DateFormat('dd.MM.yyyy').format(date);
  }

  Color _getTaskDateColor(DateTime date, bool isCompleted) {
    final c = context.appColors;
    if (isCompleted) return c.textSecondary;

    final now = _nowTick;
    final today = DateTime(now.year, now.month, now.day);
    final taskDate = DateTime(date.year, date.month, date.day);
    final diff = taskDate.difference(today).inDays;

    if (diff < 0) return c.danger;
    if (diff == 0) return c.warning;
    return c.accentText;
  }

  Future<void> _setOrderReminderDone(String orderId, bool done) async {
    try {
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(orderId)
          .update({
        'reminder_done': done,
        if (done) 'push_sent': true,
        if (!done) 'push_sent': false,
        if (done) 'reminder_completed_at': FieldValue.serverTimestamp(),
        if (done) 'reminder_completed_by': _myName,
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка обновления напоминания: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    }
  }

  Future<void> _deleteOrderReminder(String orderId) async {
    try {
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(orderId)
          .update({
        'remind_at': FieldValue.delete(),
        'reminder_at': FieldValue.delete(),
        'reminder_note': FieldValue.delete(),
        'reminder_done': FieldValue.delete(),
        'push_sent': FieldValue.delete(),
        'reminder_updated_by': FieldValue.delete(),
        'reminder_updated_by_phone': FieldValue.delete(),
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка удаления напоминания: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    }
  }

  void _showAddTaskSheet() {
    final titleController = TextEditingController();
    final descController = TextEditingController();
    DateTime selectedDate = DateTime.now();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
            left: 16,
            right: 16,
            top: 16,
          ),
          child: StatefulBuilder(
            builder: (context, setSheetState) {
              final c = context.appColors;
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 4,
                        decoration: BoxDecoration(
                          color: c.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Новое напоминание',
                      style: AppTheme.displayStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: titleController,
                      style: TextStyle(color: c.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'Что нужно сделать? (Напр: Забрать долг)',
                        prefixIcon: Icon(Icons.task_alt),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: descController,
                      style: TextStyle(color: c.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'Детали / Клиент (Необязательно)',
                        prefixIcon: Icon(Icons.notes),
                      ),
                      maxLines: 2,
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: context,
                                initialDate: selectedDate,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2030),
                              );
                              if (picked != null) {
                                setSheetState(() {
                                  selectedDate = DateTime(
                                    picked.year,
                                    picked.month,
                                    picked.day,
                                    selectedDate.hour,
                                    selectedDate.minute,
                                  );
                                });
                              }
                            },
                            icon: const Icon(Icons.calendar_month, size: 18),
                            label: Text(
                              DateFormat('dd.MM.yyyy').format(selectedDate),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await showTimePicker(
                                context: context,
                                initialTime:
                                    TimeOfDay.fromDateTime(selectedDate),
                              );
                              if (picked != null) {
                                setSheetState(() {
                                  selectedDate = DateTime(
                                    selectedDate.year,
                                    selectedDate.month,
                                    selectedDate.day,
                                    picked.hour,
                                    picked.minute,
                                  );
                                });
                              }
                            },
                            icon: const Icon(Icons.schedule_outlined, size: 18),
                            label:
                                Text(DateFormat('HH:mm').format(selectedDate)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        backgroundColor: c.accent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () async {
                        if (titleController.text.trim().isEmpty) return;

                        await FirebaseFirestore.instance
                            .collection('tasks')
                            .add({
                          'title': titleController.text.trim(),
                          'description': descController.text.trim(),
                          'due_date': Timestamp.fromDate(selectedDate),
                          'is_completed': false,
                          'assigned_to': _myPhone,
                          'created_at': FieldValue.serverTimestamp(),
                        });

                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: const Text('Напоминание добавлено!'),
                              backgroundColor: c.success,
                            ),
                          );
                        }
                      },
                      child: const Text(
                        'СОХРАНИТЬ',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.1,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  void _toggleTaskStatus(String id, bool currentStatus) {
    FirebaseFirestore.instance.collection('tasks').doc(id).update({
      'is_completed': !currentStatus,
    });
  }

  void _deleteTask(String id) {
    FirebaseFirestore.instance.collection('tasks').doc(id).delete();
  }

  Widget _buildOrderReminderCard(
    QueryDocumentSnapshot doc, {
    required bool isCompleted,
  }) {
    final c = context.appColors;
    final data = doc.data() as Map<String, dynamic>;
    final remindTs = _extractRemindTs(data);
    final DateTime remindDt = remindTs?.toDate() ?? DateTime.now();
    final bool isDue = !isCompleted && !remindDt.isAfter(_nowTick);
    final String note = (data['reminder_note'] ?? '').toString().trim();
    final String clientName =
        (data['client_name'] ?? 'Клиент').toString().trim();
    final String phone = (data['phone'] ?? '').toString().trim();
    final String docNum = (data['doc_number'] ?? '').toString().trim();
    final String shortId = doc.id.length > 6
        ? '#${doc.id.substring(0, 6).toUpperCase()}'
        : '#${doc.id.toUpperCase()}';
    final String orderLabel = docNum.isNotEmpty ? docNum : shortId;
    final Color tone =
        isCompleted ? c.textSecondary : (isDue ? c.danger : c.accentText);

    return Card(
      elevation: 0,
      color: isCompleted ? c.surfaceSubtle : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(
          color: isCompleted
              ? c.border
              : (isDue ? c.danger.withOpacity(0.75) : c.accent.withOpacity(0.4)),
          width: isDue ? 1.5 : 1.0,
        ),
      ),
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => OrderDetailsScreen(
              orderId: doc.id,
              orderData: data,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                value: isCompleted,
                activeColor: c.success,
                shape: const CircleBorder(),
                onChanged: (val) =>
                    _setOrderReminderDone(doc.id, val ?? !isCompleted),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      note.isNotEmpty ? note : 'Созвониться с клиентом',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: isCompleted ? c.textSecondary : c.textPrimary,
                        decoration:
                            isCompleted ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$clientName${phone.isNotEmpty ? ' • $phone' : ''} • $orderLabel',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: tone.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isDue
                                ? Icons.alarm_on_rounded
                                : Icons.phone_callback_outlined,
                            size: 13,
                            color: tone,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _formatDateTimeBadge(remindDt, isCompleted),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: tone,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(Icons.delete_outline, color: c.textSecondary),
                tooltip: 'Удалить напоминание',
                onPressed: () => _deleteOrderReminder(doc.id),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTaskCard(QueryDocumentSnapshot doc, bool isCompleted) {
    final c = context.appColors;
    final data = doc.data() as Map<String, dynamic>;
    final title = (data['title'] ?? 'Без названия').toString();
    final desc = (data['description'] ?? '').toString();
    final dueDate = (data['due_date'] as Timestamp?)?.toDate() ?? DateTime.now();

    final dateColor = _getTaskDateColor(dueDate, isCompleted);
    final dateText =
        '${_getFriendlyTaskDate(dueDate)} • ${DateFormat('HH:mm').format(dueDate)}';

    return Card(
      elevation: 0,
      color: isCompleted ? c.surfaceSubtle : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(
          color: isCompleted ? c.border : dateColor.withOpacity(0.45),
          width: isCompleted ? 1 : 1.2,
        ),
      ),
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        leading: Checkbox(
          value: isCompleted,
          activeColor: c.success,
          shape: const CircleBorder(),
          onChanged: (_) => _toggleTaskStatus(doc.id, isCompleted),
        ),
        title: Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 15,
            color: isCompleted ? c.textSecondary : c.textPrimary,
            decoration: isCompleted ? TextDecoration.lineThrough : null,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (desc.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(desc, style: TextStyle(color: c.textSecondary)),
            ],
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: dateColor.withOpacity(0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                dateText,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: dateColor,
                ),
              ),
            ),
          ],
        ),
        trailing: IconButton(
          icon: Icon(Icons.delete_outline, color: c.textSecondary),
          onPressed: () => _deleteTask(doc.id),
          tooltip: 'Удалить задачу',
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String label, Color color) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.9,
          color: color,
        ),
      ),
    );
  }

  Widget _buildCombinedTab(bool showCompleted) {
    final c = context.appColors;

    if (_isLoadingStaff) {
      return Center(child: CircularProgressIndicator(color: c.accent));
    }

    return StreamBuilder<QuerySnapshot>(
      stream: _ordersStream,
      builder: (context, ordersSnap) {
        return StreamBuilder<QuerySnapshot>(
          stream: showCompleted ? _completedTasksStream : _activeTasksStream,
          builder: (context, tasksSnap) {
            if ((ordersSnap.connectionState == ConnectionState.waiting &&
                    !ordersSnap.hasData) ||
                (tasksSnap.connectionState == ConnectionState.waiting &&
                    !tasksSnap.hasData)) {
              return Center(child: CircularProgressIndicator(color: c.accent));
            }

            // 1. Напоминания по заказам («Созвониться позже»)
            final orderReminders = (ordersSnap.data?.docs ?? const [])
                .where((doc) {
              final data = doc.data() as Map<String, dynamic>;
              if (!_canSeeOrder(data)) return false;
              final ts = _extractRemindTs(data);
              if (ts == null) return false;
              final bool isDone = data['reminder_done'] == true;
              return showCompleted ? isDone : !isDone;
            }).toList();

            orderReminders.sort((a, b) {
              final aData = a.data() as Map<String, dynamic>;
              final bData = b.data() as Map<String, dynamic>;
              if (showCompleted) {
                final aTs = (aData['reminder_completed_at'] ??
                    _extractRemindTs(aData)) as Timestamp?;
                final bTs = (bData['reminder_completed_at'] ??
                    _extractRemindTs(bData)) as Timestamp?;
                if (aTs == null || bTs == null) return 0;
                return bTs.compareTo(aTs);
              }
              final aTs = _extractRemindTs(aData);
              final bTs = _extractRemindTs(bData);
              if (aTs == null || bTs == null) return 0;
              return aTs.compareTo(bTs);
            });

            final dueOrderReminders = showCompleted
                ? const <QueryDocumentSnapshot>[]
                : orderReminders.where((doc) {
                    final ts =
                        _extractRemindTs(doc.data() as Map<String, dynamic>);
                    return ts != null && !ts.toDate().isAfter(_nowTick);
                  }).toList();

            final upcomingOrderReminders = showCompleted
                ? orderReminders
                : orderReminders.where((doc) {
                    final ts =
                        _extractRemindTs(doc.data() as Map<String, dynamic>);
                    return ts != null && ts.toDate().isAfter(_nowTick);
                  }).toList();

            // 2. Обычные задачи из коллекции tasks
            final taskDocs = (tasksSnap.data?.docs ?? const [])
                .where((doc) => _canSeeTask(doc.data() as Map<String, dynamic>))
                .toList();

            taskDocs.sort((a, b) {
              final aDate =
                  (a.data() as Map<String, dynamic>)['due_date'] as Timestamp?;
              final bDate =
                  (b.data() as Map<String, dynamic>)['due_date'] as Timestamp?;
              if (aDate == null || bDate == null) return 0;
              return showCompleted
                  ? bDate.compareTo(aDate)
                  : aDate.compareTo(bDate);
            });

            if (orderReminders.isEmpty && taskDocs.isEmpty) {
              return Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      showCompleted
                          ? Icons.task_alt_rounded
                          : Icons.notifications_none_rounded,
                      size: 64,
                      color: c.textSecondary.withOpacity(0.55),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      showCompleted
                          ? 'Нет выполненных напоминаний'
                          : 'Нет предстоящих напоминаний',
                      style: TextStyle(color: c.textSecondary, fontSize: 16),
                    ),
                  ],
                ),
              );
            }

            return SafeArea(
              top: false,
              child: ListView(
                padding: EdgeInsets.only(
                  top: 12,
                  left: 12,
                  right: 12,
                  bottom: MediaQuery.of(context).padding.bottom + 84,
                ),
                children: [
                  if (!showCompleted && dueOrderReminders.isNotEmpty) ...[
                    _buildSectionHeader(
                      'ПОРА СОЗВОНИТЬСЯ (${dueOrderReminders.length})',
                      c.danger,
                    ),
                    ...dueOrderReminders.map(
                      (doc) => _buildOrderReminderCard(doc, isCompleted: false),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (upcomingOrderReminders.isNotEmpty) ...[
                    _buildSectionHeader(
                      showCompleted
                          ? 'ВЫПОЛНЕННЫЕ ПО ЗАКАЗАМ (${upcomingOrderReminders.length})'
                          : 'ПРЕДСТОЯЩИЕ СОЗВОНЫ (${upcomingOrderReminders.length})',
                      showCompleted ? c.textSecondary : c.accentText,
                    ),
                    ...upcomingOrderReminders.map(
                      (doc) => _buildOrderReminderCard(
                        doc,
                        isCompleted: showCompleted,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (taskDocs.isNotEmpty) ...[
                    _buildSectionHeader(
                      showCompleted
                          ? 'ВЫПОЛНЕННЫЕ ЗАДАЧИ (${taskDocs.length})'
                          : 'ЛИЧНЫЕ ЗАДАЧИ (${taskDocs.length})',
                      c.textSecondary,
                    ),
                    ...taskDocs.map(
                      (doc) => _buildTaskCard(doc, showCompleted),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Напоминания'),
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: c.accent,
          indicatorWeight: 2.5,
          labelColor: c.accentText,
          unselectedLabelColor: c.textSecondary,
          dividerColor: c.border,
          tabs: const [
            Tab(text: 'Предстоящие'),
            Tab(text: 'Выполненные'),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddTaskSheet,
        backgroundColor: c.accent,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text(
          'Добавить',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.list,
        child: TabBarView(
          controller: _tabController,
          children: [
            _buildCombinedTab(false),
            _buildCombinedTab(true),
          ],
        ),
      ),
    );
  }
}
