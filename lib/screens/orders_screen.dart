import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import '../utils/debt_helper.dart';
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

  String _myPhone = 'admin';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _isLoadingUser = true;

  @override
  void initState() {
    super.initState();
    _loadUserData();
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    final phone = prefs.getString('employee_phone') ?? 'admin';

    if (phone != 'admin') {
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
    } else {
      _myRole = 'admin';
    }

    if (mounted) {
      setState(() {
        _myPhone = phone;
        _isLoadingUser = false;
      });
    }
  }

  bool _hasPermission(String permission) {
    if (_myRole == 'Владелец' || _myRole == 'admin') return true;
    return _myPermissions.contains(permission);
  }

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
    if (data['is_delayed_copy'] == true) {
      return {
        'label': 'Перенесённый заказ',
        'icon': Icons.keyboard_return,
        'color': Colors.orange[700]!,
      };
    }
    if (data['is_from_store'] == true) {
      return {
        'label': 'Магазин',
        'icon': Icons.local_mall,
        'color': Colors.brown[500]!,
      };
    }
    if (data['is_offline'] == true ||
        (data['source'] ?? '').toString().toLowerCase() == 'оффлайн') {
      return {
        'label': 'Оффлайн',
        'icon': Icons.storefront,
        'color': Colors.indigo[500]!,
      };
    }
    return {
      'label': 'Онлайн',
      'icon': Icons.phone_android,
      'color': Colors.green[600]!,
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

    Query query = FirebaseFirestore.instance.collection('orders');

    if (statusKey == 'incoming') {
      query = query.where('status', whereIn: ['new', 'awaiting_approval']);
    } else if (statusKey == 'archive') {
      query = query.where('status', whereIn: ['completed', 'canceled']);
    } else {
      query = query.where('status', isEqualTo: statusKey);
    }

    return StreamBuilder<QuerySnapshot>(
      stream: query.snapshots(),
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

        // Фильтр по правам доступа
        if (!_hasPermission('view_all_orders')) {
          docs = docs.where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            return data['assigned_to'] == _myPhone;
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

            return name.contains(queryText) ||
                phone.contains(queryText) ||
                device.contains(queryText) ||
                problem.contains(queryText) ||
                address.contains(queryText);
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
                  color: isDark ? Colors.grey[700] : Colors.blueGrey[200],
                ),
                const SizedBox(height: 16),
                Text(
                  'Ничего не найдено',
                  style: TextStyle(
                    color: isDark ? Colors.grey[400] : Colors.blueGrey[400],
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

        return ListView.builder(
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

            // 1-я строка (главная): чистая суть работы / причина заказа
            final rawProblem = (data['problem'] ?? '').toString().trim();
            final rawDevice = (data['device_type'] ?? '').toString().trim();
            final String mainTitle = rawProblem.isNotEmpty
                ? rawProblem
                : (rawDevice.isNotEmpty ? rawDevice : 'Заказ без описания');

            // 2-я строка: номер + имя (если есть)
            final String clientLine = _formatClientLine(data);

            // Левая иконка по статусу / 4 типам входящих
            Color iconColor = typeMeta['color'] as Color;
            IconData statusIcon = typeMeta['icon'] as IconData;

            if (currentStatus == 'awaiting_approval') {
              iconColor = Colors.deepPurple;
              statusIcon = Icons.local_offer;
            } else if (currentStatus == 'in_progress') {
              iconColor = Colors.blue;
              statusIcon = data['is_from_store'] == true
                  ? Icons.local_shipping
                  : Icons.build_circle;
            } else if (currentStatus == 'completed') {
              iconColor = isJustDelayed ? Colors.orange : Colors.teal;
              statusIcon =
                  isJustDelayed ? Icons.redo_rounded : Icons.check_circle;
            } else if (currentStatus == 'canceled') {
              iconColor = Colors.red;
              statusIcon = Icons.cancel;
            }

            Color cardColor = Theme.of(context).cardColor;
            BorderSide borderSide =
                BorderSide(color: isDark ? Colors.grey[800]! : Colors.transparent);

            if (hasUnreadUpdate) {
              cardColor = isDark
                  ? Colors.red[900]!.withOpacity(0.3)
                  : Colors.red[50]!;
              borderSide = BorderSide(
                color: isDark ? Colors.red[700]! : Colors.red[300]!,
                width: 2,
              );
            } else if (debtAmount > 0) {
              borderSide = BorderSide(color: Colors.red.withOpacity(0.5), width: 1.5);
            } else if (currentStatus == 'completed') {
              borderSide = BorderSide(
                color: (isJustDelayed ? Colors.orange : Colors.teal).withOpacity(0.5),
                width: 1,
              );
            } else if (currentStatus == 'canceled') {
              borderSide = BorderSide(color: Colors.red.withOpacity(0.3), width: 1);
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
              elevation: hasUnreadUpdate ? 3 : 1,
              color: cardColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: borderSide,
              ),
              margin: const EdgeInsets.only(bottom: 12.0),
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
                                      color: isDark ? Colors.white : Colors.black87,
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
                                color: isDark
                                    ? Colors.blueGrey[200]
                                    : Colors.blueGrey[800],
                              ),
                            ),
                            const SizedBox(height: 8),

                            // 3-Я СТРОКА: ПЛАШКИ (ТИП ЗАКАЗА, ДАТА/ВРЕМЯ, СТАТУС/МАСТЕР, ДОЛГ)
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                _buildPill(
                                  label: typeMeta['label'] as String,
                                  color: typeMeta['color'] as Color,
                                  icon: typeMeta['icon'] as IconData,
                                ),
                                if (isDelayedCopy &&
                                    data['is_from_store'] == true)
                                  _buildPill(
                                    label: 'Магазин',
                                    color: Colors.brown[500]!,
                                    icon: Icons.local_mall,
                                  ),
                                if (currentStatus == 'awaiting_approval')
                                  _buildPill(
                                    label: 'Торг',
                                    color: Colors.deepPurple,
                                  ),
                                if (currentStatus == 'in_progress' &&
                                    data['is_from_store'] == true)
                                  _buildPill(
                                    label: 'В доставке',
                                    color: Colors.blue[700]!,
                                    icon: Icons.local_shipping_outlined,
                                  )
                                else if (assignedName.isNotEmpty &&
                                    currentStatus == 'in_progress')
                                  _buildPill(
                                    label: assignedName,
                                    color: Colors.blue[700]!,
                                    icon: Icons.engineering,
                                  ),
                                if (currentStatus == 'completed' &&
                                    !isJustDelayed &&
                                    data['is_from_store'] == true)
                                  _buildPill(
                                    label: 'Выдан',
                                    color: Colors.green[700]!,
                                  ),
                                if (currentStatus == 'completed' && isJustDelayed)
                                  _buildPill(
                                    label: 'Перенесён',
                                    color: Colors.orange[700]!,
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
                                            ? Colors.grey[700]!
                                            : Colors.teal[700]!,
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
                                        color: Colors.teal[700]!,
                                      );
                                    }

                                    return const SizedBox.shrink();
                                  },
                                ),
                                if (debtAmount > 0)
                                  _buildPill(
                                    label: 'Долг: ${formatOrderAmount(debtAmount)} TMT',
                                    color: Colors.red[700]!,
                                    icon: Icons.warning_amber_rounded,
                                    filled: true,
                                  ),
                                Text(
                                  _formatTime(createdAt),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: isDark ? Colors.white54 : Colors.grey[600],
                                  ),
                                ),
                              ],
                            ),

                            if (isDelayedCopy && delayReason.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6.0),
                                child: Text(
                                  'Причина переноса: $delayReason',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isDark
                                        ? Colors.orange[300]
                                        : Colors.orange[800],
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
                                      color: isDark
                                          ? Colors.teal[200]
                                          : Colors.teal[800],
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
                                    color: isDark
                                        ? Colors.orange[300]
                                        : Colors.orange[800],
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
                                    color: isDark ? Colors.red[300] : Colors.red[600],
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Padding(
                        padding: EdgeInsets.only(top: 10),
                        child: Icon(Icons.chevron_right, color: Colors.blueGrey),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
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
            color: isDark ? Colors.grey[700] : Colors.blueGrey[200],
          ),
          const SizedBox(height: 16),
          Text(
            'В этой категории пока пусто',
            style: TextStyle(
              color: isDark ? Colors.grey[400] : Colors.blueGrey[400],
              fontSize: 16,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: isDark ? Colors.grey[900] : Colors.blueGrey[900],
        foregroundColor: Colors.white,
        title: Text(widget.title),
      ),
      floatingActionButton:
          widget.status == 'incoming' && _hasPermission('view_all_orders')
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
                    backgroundColor: Colors.orange[600],
                    icon: const Icon(Icons.add, color: Colors.white),
                    label: const Text(
                      'ОФФЛАЙН ЗАКАЗ',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                )
              : null,
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(isDark ? 0.3 : 0.05),
                  blurRadius: 5,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: TextField(
              controller: _searchController,
              style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              onChanged: (val) {
                setState(() {
                  _searchQuery = val.trim();
                });
              },
              decoration: InputDecoration(
                hintText: 'Поиск по задаче, номеру, имени или адресу...',
                hintStyle:
                    TextStyle(color: isDark ? Colors.white54 : Colors.grey),
                prefixIcon: Icon(
                  Icons.search,
                  color: isDark ? Colors.white54 : Colors.grey,
                ),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, color: Colors.red),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
                filled: true,
                fillColor: isDark ? Colors.grey[800] : Colors.grey[100],
                contentPadding: const EdgeInsets.symmetric(vertical: 0),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(child: _buildOrdersList(widget.status, isDark)),
        ],
      ),
    );
  }
}
