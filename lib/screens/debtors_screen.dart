import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/debt_helper.dart';
import '../widgets/responsive_layout.dart';
import 'order_details_screen.dart';

class DebtorsScreen extends StatefulWidget {
  const DebtorsScreen({super.key});

  @override
  State<DebtorsScreen> createState() => _DebtorsScreenState();
}

class _DebtorsScreenState extends State<DebtorsScreen> {
  final TextEditingController _searchController = TextEditingController();
  late final Stream<QuerySnapshot> _completedOrdersStream;

  String _searchQuery = '';
  String _myPhone = '';
  String _myName = 'Сотрудник';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _loadingUser = true;

  @override
  void initState() {
    super.initState();
    _completedOrdersStream = FirebaseFirestore.instance
        .collection('orders')
        .where('status', isEqualTo: 'completed')
        .snapshots();
    _loadUser();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadUser() async {
    final prefs = await SharedPreferences.getInstance();
    final phone = (prefs.getString('employee_phone') ?? '').trim();
    String name = 'Сотрудник';
    String role = 'Сотрудник';
    List<dynamic> perms = [];

    if (phone.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists) {
          name = (doc.data()?['name'] ?? 'Сотрудник').toString();
          role = (doc.data()?['role'] ?? 'Сотрудник').toString();
          perms = (doc.data()?['permissions'] as List<dynamic>?) ?? [];
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _myPhone = phone;
        _myName = name;
        _myRole = role;
        _myPermissions = perms;
        _loadingUser = false;
      });
    }
  }

  String _formatClientLine(Map<String, dynamic> data) {
    final phone = (data['phone'] ?? '').toString().trim();
    final name = (data['client_name'] ?? '').toString().trim();
    final hasName = name.isNotEmpty &&
        name.toLowerCase() != 'без имени' &&
        name.toLowerCase() != 'неизвестный клиент' &&
        name.toLowerCase() != 'неизвестный пользователь';
    if (phone.isNotEmpty && hasName) return '$phone • $name';
    if (phone.isNotEmpty) return phone;
    return hasName ? name : 'Клиент не указан';
  }

  @override
  Widget build(BuildContext context) {
    final bool hasAccess = canManageOrdersAndDebts(_myRole, _myPermissions);
    final c = context.appColors;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Должники'),
      ),
      body: SafeArea(
        top: false,
        child: ResponsiveBody(
          preset: ResponsivePreset.list,
          child: _loadingUser
              ? const Center(child: CircularProgressIndicator())
              : !hasAccess
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24.0),
                        child: Text(
                          'Доступ к списку должников есть только у Владельца, Администратора и Менеджера.',
                          textAlign: TextAlign.center,
                          style:
                              TextStyle(color: c.textSecondary, fontSize: 16),
                        ),
                      ),
                    )
                  : StreamBuilder<QuerySnapshot>(
                      stream: _completedOrdersStream,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState ==
                            ConnectionState.waiting) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        if (snapshot.hasError) {
                          return Center(
                            child: Text(
                              'Ошибка загрузки: ${snapshot.error}',
                              style: TextStyle(color: c.danger),
                            ),
                          );
                        }

                        final allDocs = snapshot.data?.docs ?? [];
                        // Отсекаем перенесённых родителей (is_just_delayed == true)
                        // и заказы, полностью оплаченные бонусами (cash_due == 0):
                        // getOrderDebt строго возвращает cash_due - paid_cash.
                        final allDebtDocs = allDocs.where((doc) {
                          final data = doc.data() as Map<String, dynamic>;
                          if (isOrderJustDelayed(data)) return false;
                          return getOrderDebt(data) > 0;
                        }).toList();

                        double totalDebt = 0;
                        final Set<String> uniqueDebtors = {};
                        for (final doc in allDebtDocs) {
                          final data = doc.data() as Map<String, dynamic>;
                          totalDebt += getOrderDebt(data);
                          final p = (data['phone'] ?? '').toString().trim();
                          if (p.isNotEmpty) uniqueDebtors.add(p);
                        }

                        var debtDocs = allDebtDocs;
                        if (_searchQuery.isNotEmpty) {
                          final q = _searchQuery.toLowerCase();
                          debtDocs = allDebtDocs.where((doc) {
                            final d = doc.data() as Map<String, dynamic>;
                            return (d['client_name'] ?? '')
                                    .toString()
                                    .toLowerCase()
                                    .contains(q) ||
                                (d['phone'] ?? '')
                                    .toString()
                                    .toLowerCase()
                                    .contains(q) ||
                                (d['problem'] ?? '')
                                    .toString()
                                    .toLowerCase()
                                    .contains(q) ||
                                (d['device_type'] ?? '')
                                    .toString()
                                    .toLowerCase()
                                    .contains(q) ||
                                (d['doc_number'] ?? '')
                                    .toString()
                                    .toLowerCase()
                                    .contains(q);
                          }).toList();
                        }

                        debtDocs.sort((a, b) {
                          final aMap = a.data() as Map<String, dynamic>;
                          final bMap = b.data() as Map<String, dynamic>;
                          final aTs = (aMap['completed_at'] ??
                              aMap['created_at']) as Timestamp?;
                          final bTs = (bMap['completed_at'] ??
                              bMap['created_at']) as Timestamp?;
                          if (aTs == null && bTs == null) return 0;
                          if (aTs == null) return 1;
                          if (bTs == null) return -1;
                          return bTs.compareTo(aTs);
                        });

                        return Column(
                          children: [
                            Container(
                              margin: const EdgeInsets.all(12),
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: c.danger,
                                borderRadius:
                                    BorderRadius.circular(AppTheme.radiusCard),
                              ),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'ОБЩАЯ СУММА ДОЛГОВ',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 1.0,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${formatOrderAmount(totalDebt)} TMT',
                                        style: AppTheme.displayStyle(
                                          color: Colors.white,
                                          fontSize: 26,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ],
                                  ),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text(
                                        'Заказов: ${allDebtDocs.length}',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        'Клиентов: ${uniqueDebtors.length}',
                                        style: TextStyle(
                                          color: Colors.white.withOpacity(0.85),
                                          fontSize: 12,
                                        ),
                                      ),
                                      if (_searchQuery.isNotEmpty)
                                        Text(
                                          'Найдено: ${debtDocs.length}',
                                          style: TextStyle(
                                            color:
                                                Colors.white.withOpacity(0.9),
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              child: TextField(
                                controller: _searchController,
                                style: TextStyle(color: c.textPrimary),
                                onChanged: (v) =>
                                    setState(() => _searchQuery = v.trim()),
                                decoration: InputDecoration(
                                  hintText:
                                      'Поиск по номеру, имени, № заказа или описанию...',
                                  prefixIcon: const Icon(Icons.search),
                                  suffixIcon: _searchQuery.isNotEmpty
                                      ? IconButton(
                                          icon: Icon(
                                            Icons.clear,
                                            color: c.danger,
                                          ),
                                          onPressed: () {
                                            _searchController.clear();
                                            setState(() => _searchQuery = '');
                                          },
                                        )
                                      : null,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Expanded(
                              child: debtDocs.isEmpty
                                  ? Center(
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            _searchQuery.isNotEmpty
                                                ? Icons.search_off_rounded
                                                : Icons.verified_outlined,
                                            size: 64,
                                            color: _searchQuery.isNotEmpty
                                                ? c.textSecondary
                                                : c.success,
                                          ),
                                          const SizedBox(height: 12),
                                          Text(
                                            _searchQuery.isNotEmpty
                                                ? 'По запросу должников не найдено'
                                                : 'Незакрытых долгов нет!',
                                            style: TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.bold,
                                              color: c.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  : ListView.builder(
                                      padding: EdgeInsets.only(
                                        left: 12,
                                        right: 12,
                                        bottom:
                                            MediaQuery.of(context)
                                                    .padding
                                                    .bottom +
                                                24,
                                      ),
                                      itemCount: debtDocs.length,
                                      itemBuilder: (context, index) {
                                        final doc = debtDocs[index];
                                        final data =
                                            doc.data() as Map<String, dynamic>;
                                        final double debt = getOrderDebt(data);
                                        final double totalPrice =
                                            getOrderTotalPrice(data);
                                        final double bonusesUsed =
                                            getOrderBonusesUsed(data);
                                        final double cashDue =
                                            getOrderCashDue(data);
                                        final double paidCash =
                                            getOrderPaidCash(data);

                                        final problem = (data['problem'] ?? '')
                                            .toString()
                                            .trim();
                                        final titleText = problem.isNotEmpty
                                            ? problem
                                            : (data['device_type'] ?? 'Заказ')
                                                .toString();
                                        final docNumber =
                                            (data['doc_number'] ?? '')
                                                .toString()
                                                .trim();
                                        final ts = (data['completed_at'] ??
                                            data['created_at']) as Timestamp?;
                                        final dateStr = ts != null
                                            ? DateFormat('dd.MM.yy HH:mm')
                                                .format(ts.toDate())
                                            : '—';

                                        final String paymentSummary =
                                            bonusesUsed > 0
                                                ? 'Внесено ${formatOrderAmount(paidCash)} из ${formatOrderAmount(cashDue)} TMT (бонусами ${formatOrderAmount(bonusesUsed)} Б из ${formatOrderAmount(totalPrice)} TMT) • $dateStr'
                                                : 'Внесено ${formatOrderAmount(paidCash)} из ${formatOrderAmount(cashDue)} TMT • $dateStr';

                                        return Card(
                                          color: c.surface,
                                          elevation: 0,
                                          margin:
                                              const EdgeInsets.only(bottom: 10),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              AppTheme.radiusCard,
                                            ),
                                            side: BorderSide(
                                              color: c.danger.withOpacity(0.45),
                                              width: 1.4,
                                            ),
                                          ),
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(
                                              AppTheme.radiusCard,
                                            ),
                                            onTap: () => Navigator.push(
                                              context,
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    OrderDetailsScreen(
                                                  orderId: doc.id,
                                                  orderData: data,
                                                ),
                                              ),
                                            ),
                                            child: Padding(
                                              padding: const EdgeInsets.all(14),
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Row(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Expanded(
                                                        child: Column(
                                                          crossAxisAlignment:
                                                              CrossAxisAlignment
                                                                  .start,
                                                          children: [
                                                            if (docNumber
                                                                .isNotEmpty)
                                                              Padding(
                                                                padding:
                                                                    const EdgeInsets
                                                                        .only(
                                                                  bottom: 3,
                                                                ),
                                                                child: Text(
                                                                  docNumber,
                                                                  style:
                                                                      TextStyle(
                                                                    fontSize:
                                                                        11.5,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w700,
                                                                    color: c
                                                                        .textSecondary,
                                                                  ),
                                                                ),
                                                              ),
                                                            Text(
                                                              titleText,
                                                              maxLines: 2,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: AppTheme
                                                                  .displayStyle(
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                                fontSize: 15,
                                                                color: c
                                                                    .textPrimary,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                      const SizedBox(width: 8),
                                                      Container(
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                          horizontal: 8,
                                                          vertical: 4,
                                                        ),
                                                        decoration:
                                                            BoxDecoration(
                                                          color: c.danger,
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(8),
                                                        ),
                                                        child: Text(
                                                          'Долг: ${formatOrderAmount(debt)} TMT',
                                                          style: AppTheme
                                                              .displayStyle(
                                                            color: Colors.white,
                                                            fontWeight:
                                                                FontWeight.w700,
                                                            fontSize: 12,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  const SizedBox(height: 6),
                                                  Text(
                                                    _formatClientLine(data),
                                                    style: TextStyle(
                                                      fontSize: 14,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: c.accentText,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 6),
                                                  Text(
                                                    paymentSummary,
                                                    style: TextStyle(
                                                      fontSize: 11.5,
                                                      color: c.textSecondary,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 10),
                                                  Align(
                                                    alignment:
                                                        Alignment.centerRight,
                                                    child: ElevatedButton.icon(
                                                      style: ElevatedButton
                                                          .styleFrom(
                                                        backgroundColor:
                                                            c.success,
                                                        foregroundColor:
                                                            Colors.white,
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                          horizontal: 14,
                                                          vertical: 8,
                                                        ),
                                                      ),
                                                      onPressed: () =>
                                                          showPayDebtDialog(
                                                        context: context,
                                                        orderId: doc.id,
                                                        orderData: data,
                                                        staffPhone: _myPhone,
                                                        staffName: _myName,
                                                        staffRole: _myRole,
                                                        staffPermissions:
                                                            _myPermissions,
                                                      ),
                                                      icon: const Icon(
                                                        Icons.check,
                                                        size: 18,
                                                      ),
                                                      label: const Text(
                                                        'ОПЛАТИЛ ДОЛГ',
                                                        style: TextStyle(
                                                          fontWeight:
                                                              FontWeight.bold,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                            ),
                          ],
                        );
                      },
                    ),
        ),
      ),
    );
  }
}
