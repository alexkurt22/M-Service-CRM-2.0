import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import '../utils/debt_helper.dart';
import '../utils/phone_helper.dart';
import '../widgets/responsive_layout.dart';
import 'order_details_screen.dart';
import 'offline_order_screen.dart';

class OrdersScreen extends StatefulWidget {
  final String status;
  final String title;

  const OrdersScreen({
    super.key,
    required this.status,
    required this.title,
  });

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  String _myPhone = '';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _isLoadingUser = true;
  late Stream<QuerySnapshot> _ordersStream;

  Stream<QuerySnapshot> _createOrdersStream(String statusKey) {
    Query query = FirebaseFirestore.instance.collection('orders');
    if (statusKey == 'incoming') {
      query = query.where('status', whereIn: ['new', 'awaiting_approval']);
    } else if (statusKey == 'in_progress') {
      query = query.where('status',
          whereIn: ['in_progress', 'В доставке', 'Выполняется']);
    } else if (statusKey == 'archive') {
      query = query.where('status', whereIn: ['completed', 'canceled']);
    } else {
      query = query.where('status', isEqualTo: statusKey);
    }
    return query.snapshots();
  }

  @override
  void initState() {
    super.initState();
    _ordersStream = _createOrdersStream(widget.status);
    _loadUserData();
  }

  @override
  void didUpdateWidget(covariant OrdersScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status != widget.status) {
      _ordersStream = _createOrdersStream(widget.status);
    }
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
    final phone = rawPhone.isNotEmpty
        ? (normalizeTmPhone(rawPhone) ?? rawPhone)
        : '';

    if (phone.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists) {
          _myRole = (doc.data()?['role'] ?? 'Сотрудник').toString();
          _myPermissions = (doc.data()?['permissions'] as List<dynamic>?) ?? [];
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _myPhone = phone;
        _isLoadingUser = false;
      });
    }
  }

  bool _hasPermission(String permission) {
    if (_myRole == 'Владелец') return true;
    return _myPermissions.contains(permission);
  }

  bool get _isHistoryStatus =>
      widget.status == 'archive' ||
      widget.status == 'completed' ||
      widget.status == 'canceled';

  bool get _isHistoryBlocked =>
      !_isLoadingUser &&
      _isHistoryStatus &&
      !canViewOrderHistory(_myRole, _myPermissions);

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _formatTime(Timestamp? timestamp) {
    if (timestamp == null) return 'Время неизвестно';
    final date = timestamp.toDate();
    final now = DateTime.now();
    final isToday =
        date.year == now.year && date.month == now.month && date.day == now.day;

    if (isToday) {
      return 'Сегодня в ${DateFormat('HH:mm').format(date)}';
    } else {
      return DateFormat('dd.MM.yy в HH:mm').format(date);
    }
  }

  String _formatOrderNumberLabel(String orderId, Map<String, dynamic> data) {
    final docNum = (data['doc_number'] ?? '').toString().trim();
    if (docNum.isNotEmpty) return docNum;
    final cleanId = orderId.trim();
    if (cleanId.isEmpty) return '#—';
    final shortId = cleanId.length > 6
        ? cleanId.substring(0, 6).toUpperCase()
        : cleanId.toUpperCase();
    return '#$shortId';
  }

  String _formatClientLine(Map<String, dynamic> data) {
    final phone = (data['phone'] ?? '').toString().trim();
    final name = (data['client_name'] ?? '').toString().trim();
    final lowerName = name.toLowerCase();
    final hasValidName = name.isNotEmpty &&
        lowerName != 'без имени' &&
        lowerName != 'неизвестный клиент' &&
        lowerName != 'неизвестный пользователь';

    if (phone.isNotEmpty && hasValidName) return '$phone • $name';
    if (phone.isNotEmpty) return phone;
    return hasValidName ? name : 'Клиент не указан';
  }

  Map<String, dynamic> _getOrderTypeMeta(Map<String, dynamic> data) {
    final c = context.appColors;
    if (data['is_delayed_copy'] == true) {
      return {
        'label': 'Перенесённый заказ',
        'icon': Icons.keyboard_return,
        'color': c.warning,
      };
    }
    if (data['is_from_store'] == true) {
      return {
        'label': 'Магазин',
        'icon': Icons.local_mall_outlined,
        'color': c.warning,
      };
    }
    if (data['is_offline'] == true ||
        (data['source'] ?? '').toString().toLowerCase() == 'оффлайн') {
      return {
        'label': 'Оффлайн',
        'icon': Icons.storefront_outlined,
        'color': c.accentText,
      };
    }
    return {
      'label': 'Онлайн',
      'icon': Icons.phone_android,
      'color': c.success,
    };
  }

  Widget _buildPill({
    required String label,
    required Color color,
    IconData? icon,
    bool filled = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: filled ? color : color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(6),
        border: filled ? null : Border.all(color: color.withOpacity(0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: filled ? Colors.white : color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: filled ? Colors.white : color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrdersList(String statusKey, bool isDark) {
    if (_isLoadingUser) {
      return const Center(child: CircularProgressIndicator());
    }

    return StreamBuilder<QuerySnapshot>(
      stream: _ordersStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Text(
              'Ошибка базы данных',
              style: TextStyle(color: Colors.red[700]),
            ),
          );
        }
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return _buildEmptyState(isDark);
        }

        var docs = snapshot.data!.docs.toList();

        // Фильтр по правам доступа (с нормализацией телефона)
        if (!_hasPermission('view_all_orders')) {
          final myNorm = normalizeTmPhone(_myPhone) ?? _myPhone.trim();
          docs = docs.where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final assignedRaw = (data['assigned_to'] ?? '').toString().trim();
            final assignedNorm = normalizeTmPhone(assignedRaw) ?? assignedRaw;
            return assignedNorm.isNotEmpty && assignedNorm == myNorm;
          }).toList();
        }

        if (docs.isEmpty) {
          return _buildEmptyState(isDark);
        }

        // Умный поиск
        if (_searchQuery.isNotEmpty) {
          final queryText = _searchQuery.toLowerCase();
          docs = docs.where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final name = (data['client_name'] ?? '').toString().toLowerCase();
            final phone = (data['phone'] ?? '').toString().toLowerCase();
            final device = (data['device_type'] ?? '').toString().toLowerCase();
            final problem = (data['problem'] ?? '').toString().toLowerCase();
            final address = (data['address'] ?? '').toString().toLowerCase();
            final docNumber =
                (data['doc_number'] ?? '').toString().toLowerCase();
            final orderIdLower = doc.id.toLowerCase();
            final reminderNote =
                (data['reminder_note'] ?? '').toString().toLowerCase();

            return name.contains(queryText) ||
                phone.contains(queryText) ||
                device.contains(queryText) ||
                problem.contains(queryText) ||
                address.contains(queryText) ||
                docNumber.contains(queryText) ||
                orderIdLower.contains(queryText) ||
                reminderNote.contains(queryText);
          }).toList();
        }

        if (docs.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.search_off_rounded,
                  size: 64,
                  color: context.appColors.textSecondary.withOpacity(0.55),
                ),
                const SizedBox(height: 16),
                Text(
                  'Ничего не найдено',
                  style: TextStyle(
                    color: context.appColors.textSecondary,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
          );
        }

        // Сортировка: сначала с непрочитанными обновлениями, затем новые сверху
        docs.sort((a, b) {
          final aData = a.data() as Map<String, dynamic>;
          final bData = b.data() as Map<String, dynamic>;

          bool aUnread = aData['has_unread_update'] == true;
          bool bUnread = bData['has_unread_update'] == true;
          if (aUnread && !bUnread) return -1;
          if (!aUnread && bUnread) return 1;

          final aTime = aData['created_at'] as Timestamp?;
          final bTime = bData['created_at'] as Timestamp?;
          if (aTime == null && bTime == null) return 0;
          if (aTime == null) return 1;
          if (bTime == null) return -1;
          return bTime.compareTo(aTime);
        });

        return SafeArea(
          top: false,
          child: ListView.builder(
          padding: EdgeInsets.only(
            top: 12.0,
            left: 12.0,
            right: 12.0,
            bottom: MediaQuery.of(context).padding.bottom + 120.0,
          ),
          itemCount: docs.length,
          itemBuilder: (context, index) {
            final doc = docs[index];
            final data = doc.data() as Map<String, dynamic>;

            final currentStatus = (data['status'] ?? 'new').toString();
            final hasUnreadUpdate = data['has_unread_update'] == true;
            final createdAt = data['created_at'] as Timestamp?;
            final bool isJustDelayed = data['is_just_delayed'] == true;
            final double debtAmount = getOrderDebt(data);
            final typeMeta = _getOrderTypeMeta(data);
            final String orderNumLabel = _formatOrderNumberLabel(doc.id, data);
            final bool hasDocNumber =
                (data['doc_number'] ?? '').toString().trim().isNotEmpty;
            final Timestamp? reminderTs =
                (data['remind_at'] ?? data['reminder_at']) as Timestamp?;
            final bool hasActiveReminder =
                reminderTs != null && data['reminder_done'] != true;
            final DateTime? reminderDt =
                hasActiveReminder ? reminderTs.toDate() : null;
            final bool isReminderOverdue =
                reminderDt != null && !reminderDt.isAfter(DateTime.now());
            final String reminderNote =
                (data['reminder_note'] ?? '').toString().trim();

            // 1-я строка (главная): чистая суть работы / причина заказа
            final rawProblem = (data['problem'] ?? '').toString().trim();
            final rawDevice = (data['device_type'] ?? '').toString().trim();
            final String mainTitle = rawProblem.isNotEmpty
                ? rawProblem
                : (rawDevice.isNotEmpty ? rawDevice : 'Заказ без описания');

            // 2-я строка: номер + имя (если есть)
            final String clientLine = _formatClientLine(data);

            final c = context.appColors;
            // Левая иконка по статусу / 4 типам входящих
            Color iconColor = typeMeta['color'] as Color;
            IconData statusIcon = typeMeta['icon'] as IconData;

            if (currentStatus == 'awaiting_approval') {
              iconColor = c.warning;
              statusIcon = Icons.local_offer_outlined;
            } else if (currentStatus == 'in_progress') {
              iconColor = c.inProgress;
              statusIcon = data['is_from_store'] == true
                  ? Icons.local_shipping_outlined
                  : Icons.build_circle_outlined;
            } else if (currentStatus == 'completed') {
              iconColor = isJustDelayed ? c.warning : c.success;
              statusIcon =
                  isJustDelayed ? Icons.redo_rounded : Icons.check_circle_outline_rounded;
            } else if (currentStatus == 'canceled') {
              iconColor = c.danger;
              statusIcon = Icons.cancel_outlined;
            }

            Color cardColor = c.surface;
            BorderSide borderSide = BorderSide(color: c.border, width: 1);

            if (hasUnreadUpdate) {
              cardColor = c.danger.withOpacity(isDark ? 0.16 : 0.06);
              borderSide = BorderSide(color: c.danger, width: 1.5);
            } else if (debtAmount > 0) {
              borderSide = BorderSide(color: c.danger.withOpacity(0.65), width: 1.4);
            } else if (isReminderOverdue) {
              borderSide = BorderSide(color: c.danger.withOpacity(0.55), width: 1.3);
            } else if (hasActiveReminder) {
              borderSide = BorderSide(color: c.warning.withOpacity(0.55), width: 1.2);
            } else if (currentStatus == 'completed') {
              borderSide = BorderSide(
                color: (isJustDelayed ? c.warning : c.success).withOpacity(0.45),
                width: 1,
              );
            } else if (currentStatus == 'canceled') {
              borderSide = BorderSide(color: c.danger.withOpacity(0.35), width: 1);
            }

            final assignedName = (data['assigned_name'] ?? '').toString().trim();
            final bool isDelayedCopy = data['is_delayed_copy'] == true;
            final String delayReason =
                (data['delay_reason'] ?? '').toString().trim();
            final String deferredNextTask =
                (data['deferred_next_task'] ?? '').toString().trim();
            final String completedJobDetails =
                (data['job_details'] ?? data['admin_comment'] ?? '')
                    .toString()
                    .trim();
            final bool isCompletedWithDeferred =
                currentStatus == 'completed' &&
                    !isJustDelayed &&
                    (deferredNextTask.isNotEmpty || delayReason.isNotEmpty);

            return Card(
              elevation: 0,
              color: cardColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                side: borderSide,
              ),
              margin: const EdgeInsets.only(bottom: 10.0),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () async {
                  if (hasUnreadUpdate) {
                    await FirebaseFirestore.instance
                        .collection('orders')
                        .doc(doc.id)
                        .update({'has_unread_update': false});
                  }
                  if (context.mounted) {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => OrderDetailsScreen(
                          orderId: doc.id,
                          orderData: data,
                        ),
                      ),
                    );
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.all(14.0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: iconColor.withOpacity(0.12),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(statusIcon, color: iconColor, size: 26),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // 1-Я СТРОКА: СУТЬ РАБОТЫ / ПРИЧИНА ЗАКАЗА (ГЛАВНАЯ, КРУПНО И ЖИРНО)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
                                    mainTitle,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 16,
                                      color: context.appColors.textPrimary,
                                    ),
                                  ),
                                ),
                                if (hasUnreadUpdate) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.red,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: const Text(
                                      'НОВОЕ',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 5),

                            // 2-Я СТРОКА: НОМЕР ТЕЛЕФОНА (+ ИМЯ, ЕСЛИ ЕСТЬ)
                            Text(
                              clientLine,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: context.appColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 8),

                            // 3-Я СТРОКА: ПЛАШКИ (НОМЕР, ТИП ЗАКАЗА, ДАТА/ВРЕМЯ, СТАТУС/МАСТЕР, ДОЛГ)
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                _buildPill(
                                  label: orderNumLabel,
                                  color: hasDocNumber
                                      ? c.accentText
                                      : c.textSecondary,
                                  icon: Icons.tag_rounded,
                                ),
                                _buildPill(
                                  label: typeMeta['label'] as String,
                                  color: typeMeta['color'] as Color,
                                  icon: typeMeta['icon'] as IconData,
                                ),
                                if (isDelayedCopy &&
                                    data['is_from_store'] == true)
                                  _buildPill(
                                    label: 'Магазин',
                                    color: c.warning,
                                    icon: Icons.local_mall_outlined,
                                  ),
                                if (currentStatus == 'awaiting_approval')
                                  _buildPill(
                                    label: 'Торг',
                                    color: c.warning,
                                  ),
                                if ((currentStatus == 'in_progress' ||
                                        currentStatus == 'В доставке' ||
                                        currentStatus == 'Выполняется') &&
                                    data['is_from_store'] == true)
                                  _buildPill(
                                    label: 'Выполняется',
                                    color: c.accentText,
                                    icon: Icons.inventory_2_outlined,
                                  )
                                else if (assignedName.isNotEmpty &&
                                    (currentStatus == 'in_progress' ||
                                        currentStatus == 'В доставке' ||
                                        currentStatus == 'Выполняется'))
                                  _buildPill(
                                    label: assignedName,
                                    color: c.accentText,
                                    icon: Icons.engineering_outlined,
                                  ),
                                if (currentStatus == 'completed' &&
                                    !isJustDelayed &&
                                    data['is_from_store'] == true)
                                  _buildPill(
                                    label: 'Доставлен',
                                    color: c.success,
                                  ),
                                if (currentStatus == 'completed' && isJustDelayed)
                                  _buildPill(
                                    label: 'Перенесён',
                                    color: c.warning,
                                  ),
                                Builder(
                                  builder: (_) {
                                    final int bonusesUsed =
                                        ((data['bonuses_used'] ?? 0) as num?)
                                                ?.toInt() ??
                                            0;
                                    final bool bonusesRefunded =
                                        data['bonuses_refunded'] == true;

                                    if (bonusesUsed > 0 && !isJustDelayed) {
                                      final double cashVal = currentStatus ==
                                              'completed'
                                          ? parseOrderAmount(data['paid_cash'] ??
                                              data['paid_amount_num'] ??
                                              data['paid_amount'] ??
                                              data['cash_due'] ??
                                              data['price'])
                                          : parseOrderAmount(data['cash_due'] ??
                                              data['price_num'] ??
                                              data['price']);
                                      final String label = bonusesRefunded
                                          ? 'Деньгами: ${formatOrderAmount(cashVal)} TMT • Бонусы возвращены ($bonusesUsed)'
                                          : 'Деньгами: ${formatOrderAmount(cashVal)} TMT • Бонусами: $bonusesUsed';
                                      return _buildPill(
                                        label: label,
                                        color: bonusesRefunded
                                            ? c.textSecondary
                                            : c.success,
                                      );
                                    }

                                    if (currentStatus == 'completed' &&
                                        !isJustDelayed &&
                                        data['price'] != null &&
                                        data['price']
                                            .toString()
                                            .trim()
                                            .isNotEmpty) {
                                      return _buildPill(
                                        label: '${data['price']} TMT',
                                        color: c.success,
                                      );
                                    }

                                    return const SizedBox.shrink();
                                  },
                                ),
                                if (debtAmount > 0)
                                  _buildPill(
                                    label: 'Долг: ${formatOrderAmount(debtAmount)} TMT',
                                    color: c.danger,
                                    icon: Icons.warning_amber_rounded,
                                    filled: true,
                                  ),
                                if (hasActiveReminder && reminderDt != null)
                                  _buildPill(
                                    label:
                                        '${isReminderOverdue ? 'Пора созвониться' : 'Созвониться'}: ${DateFormat('dd.MM HH:mm').format(reminderDt)}',
                                    color:
                                        isReminderOverdue ? c.danger : c.warning,
                                    icon: isReminderOverdue
                                        ? Icons.alarm_on_rounded
                                        : Icons.alarm_rounded,
                                    filled: isReminderOverdue,
                                  ),
                                Text(
                                  _formatTime(createdAt),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: c.textSecondary,
                                  ),
                                ),
                              ],
                            ),

                            if (hasActiveReminder && reminderNote.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6.0),
                                child: Text(
                                  'Напоминание: $reminderNote',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isReminderOverdue
                                        ? c.danger
                                        : c.warning,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ),

                            if (isDelayedCopy && delayReason.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6.0),
                                child: Text(
                                  'Причина переноса: $delayReason',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: c.warning,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ),

                            if (isCompletedWithDeferred) ...[
                              if (completedJobDetails.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6.0),
                                  child: Text(
                                    'Выполнено: $completedJobDetails',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: c.success,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              Padding(
                                padding: const EdgeInsets.only(top: 4.0),
                                child: Text(
                                  '+ Перенос: ${deferredNextTask.isNotEmpty ? deferredNextTask : delayReason}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: c.warning,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],

                            if (currentStatus == 'canceled' &&
                                data['cancel_reason'] != null &&
                                data['cancel_reason'].toString().trim().isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6.0),
                                child: Text(
                                  'Причина отмены: ${data['cancel_reason']}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: context.appColors.danger,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Icon(Icons.chevron_right_rounded, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        );
      },
    );
  }

  Widget _buildEmptyState(bool isDark) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.inbox_outlined,
            size: 64,
            color: context.appColors.textSecondary.withOpacity(0.55),
          ),
          const SizedBox(height: 16),
          Text(
            'В этой категории пока пусто',
            style: TextStyle(
              color: context.appColors.textSecondary,
              fontSize: 16,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAccessDeniedState() {
    final c = context.appColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: 64,
              color: c.danger.withOpacity(0.75),
            ),
            const SizedBox(height: 16),
            Text(
              'Доступ к «Истории» закрыт',
              textAlign: TextAlign.center,
              style: AppTheme.displayStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Просмотр истории выполненных и отменённых заказов доступен только Владельцу и сотрудникам с расширенными правами.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: c.textSecondary,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.appColors;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: Text(widget.title),
      ),
      floatingActionButton: !_isHistoryBlocked &&
              widget.status == 'incoming' &&
              _hasPermission('view_all_orders')
          ? Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).padding.bottom + 8.0,
              ),
              child: FloatingActionButton.extended(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const OfflineOrderScreen(),
                    ),
                  );
                },
                backgroundColor: c.accent,
                foregroundColor: Colors.white,
                icon: const Icon(Icons.add_rounded),
                label: const Text(
                  'Оффлайн заказ',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            )
          : null,
      body: _isLoadingUser
          ? Center(child: CircularProgressIndicator(color: c.accent))
          : _isHistoryBlocked
              ? ResponsiveBody(
                  preset: ResponsivePreset.list,
                  child: _buildAccessDeniedState(),
                )
              : Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: c.surface,
                        border: Border(
                            bottom: BorderSide(color: c.border, width: 1)),
                      ),
                      child: ResponsiveBody(
                        preset: ResponsivePreset.list,
                        child: TextField(
                          controller: _searchController,
                          style: TextStyle(color: c.textPrimary),
                          onChanged: (val) {
                            setState(() {
                              _searchQuery = val.trim();
                            });
                          },
                          decoration: InputDecoration(
                            hintText:
                                'Поиск по № MS-..., задаче, телефону, имени или адресу...',
                            prefixIcon: Icon(Icons.search_rounded,
                                color: c.textSecondary),
                            suffixIcon: _searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: Icon(Icons.clear_rounded,
                                        color: c.danger),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _searchQuery = '');
                                    },
                                  )
                                : null,
                            isDense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 11),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ResponsiveBody(
                        preset: ResponsivePreset.list,
                        child: _buildOrdersList(widget.status, isDark),
                      ),
                    ),
                  ],
                ),
    );
  }
}
