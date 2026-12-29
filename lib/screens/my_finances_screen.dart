import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/app_theme.dart';
import '../utils/analytics_helper.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/debt_helper.dart';
import '../widgets/responsive_layout.dart';

/// Личный финансовый экран сотрудника (Этап 5.16).
///
/// Строгий RBAC и конфиденциальность:
/// - Обычный сотрудник видит СТРОГО только свои данные (`currentUserPhone`).
/// - Владелец может открыть экран глазами конкретного сотрудника из карточки его
///   зарплатного конверта в Сейфе (`employeePhone`, `employeeName`).
/// - НЕ отображает список/историю отдельных заказов и ссылки на них.
/// - НЕ отображает себестоимость (`cost_price`), закупочные цены (`purchase_price`),
///   остатки Сейфа, Общей кассы или чужие заработки.
/// - 0 новых составных индексов Firestore: все запросы строго однопольные,
///   агрегации и группировки выполняются в памяти Dart, стримы создаются в `initState()`.
class MyFinancesScreen extends StatefulWidget {
  final String? employeePhone;
  final String? employeeName;

  const MyFinancesScreen({
    super.key,
    this.employeePhone,
    this.employeeName,
  });

  @override
  State<MyFinancesScreen> createState() => _MyFinancesScreenState();
}

class _CategoryEarningRow {
  final String name;
  final double amount;
  final int ordersCount;

  const _CategoryEarningRow({
    required this.name,
    required this.amount,
    required this.ordersCount,
  });

  double get averagePerOrder =>
      ordersCount > 0 ? roundCashAmount(amount / ordersCount) : 0.0;
}

class _PayoutEntry {
  final String id;
  final double amount;
  final String comment;
  final DateTime? createdAt;

  const _PayoutEntry({
    required this.id,
    required this.amount,
    required this.comment,
    required this.createdAt,
  });
}

class _MyFinancesScreenState extends State<MyFinancesScreen> {
  static const List<Color> _chartPalette = <Color>[
    Color(0xFF0066FF),
    Color(0xFF10B981),
    Color(0xFFF59E0B),
    Color(0xFF8B5CF6),
    Color(0xFFEF4444),
    Color(0xFF06B6D4),
    Color(0xFFEC4899),
    Color(0xFF84CC16),
    Color(0xFFF97316),
    Color(0xFF14B8A6),
  ];

  bool _isLoadingIdentity = true;
  bool _accessDenied = false;
  bool _isViewingAsOwner = false;

  String _targetPhone = '';
  String _targetName = 'Сотрудник';

  late DateTime _selectedMonth;

  // Подписки Firestore (все инициализируются строго 1 раз после резолва targetPhone,
  // 0 составных индексов, 0 пересозданий в build()).
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _employeeDocSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _safeConfigSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _envelopeOpsSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _assignedOrdersSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _commissionOrdersSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _debtOrdersSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _dictSub;

  double? _safeEnvelopeBalance;
  double? _employeeDocBalance;
  bool _hasLoadedBalance = false;

  AnalyticsDictionary _dictionary = AnalyticsDictionary.defaults();

  List<QueryDocumentSnapshot<Map<String, dynamic>>> _envelopeOpDocs = const [];
  final Map<String, Map<String, dynamic>> _assignedOrdersById = {};
  final Map<String, Map<String, dynamic>> _commissionOrdersById = {};
  final Map<String, Map<String, dynamic>> _debtOrdersById = {};

  bool _opsLoaded = false;
  bool _ordersLoaded = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedMonth = DateTime(now.year, now.month, 1);
    _initIdentityAndStreams();
  }

  @override
  void dispose() {
    _cancelSubscriptions();
    super.dispose();
  }

  void _cancelSubscriptions() {
    _employeeDocSub?.cancel();
    _safeConfigSub?.cancel();
    _envelopeOpsSub?.cancel();
    _assignedOrdersSub?.cancel();
    _commissionOrdersSub?.cancel();
    _debtOrdersSub?.cancel();
    _dictSub?.cancel();
  }

  Future<void> _initIdentityAndStreams() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawMyPhone = (prefs.getString('employee_phone') ?? '').trim();
      final myPhone = normalizeCashMasterPhone(rawMyPhone);

      String myRole = 'Сотрудник';
      String myName = 'Сотрудник';

      if (myPhone.isNotEmpty) {
        final myDoc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(myPhone)
            .get();
        if (myDoc.exists && myDoc.data() != null) {
          final data = myDoc.data()!;
          myRole = (data['role'] ?? 'Сотрудник').toString().trim();
          final dbName = (data['name'] ?? '').toString().trim();
          if (dbName.isNotEmpty) myName = dbName;
        }
      }

      final bool isOwner = isOwnerRole(myRole);
      final String requestedPhone =
          normalizeCashMasterPhone(widget.employeePhone ?? '');
      final String requestedName = (widget.employeeName ?? '').trim();

      // Строгий RBAC:
      // - не-Владелец всегда привязан строго к своему телефону;
      // - Владелец открывает экран конкретного сотрудника (из Сейфа).
      String resolvedPhone;
      String resolvedName;
      bool viewingAsOwner = false;

      if (requestedPhone.isNotEmpty) {
        if (!isOwner && requestedPhone != myPhone) {
          if (mounted) {
            setState(() {
              _accessDenied = true;
              _isLoadingIdentity = false;
            });
          }
          return;
        }
        resolvedPhone = requestedPhone;
        resolvedName =
            requestedName.isNotEmpty ? requestedName : requestedPhone;
        viewingAsOwner = isOwner && requestedPhone != myPhone;
      } else {
        resolvedPhone = myPhone;
        resolvedName = myName;
      }

      if (resolvedPhone.isEmpty) {
        if (mounted) {
          setState(() {
            _accessDenied = true;
            _isLoadingIdentity = false;
          });
        }
        return;
      }

      if (!mounted) return;
      setState(() {
        _targetPhone = resolvedPhone;
        _targetName = resolvedName;
        _isViewingAsOwner = viewingAsOwner;
        _isLoadingIdentity = false;
      });

      _startStreams(resolvedPhone);
    } catch (e) {
      debugPrint('Ошибка инициализации MyFinancesScreen: $e');
      if (mounted) {
        setState(() {
          _isLoadingIdentity = false;
        });
      }
    }
  }

  void _startStreams(String targetPhone) {
    _cancelSubscriptions();
    final db = FirebaseFirestore.instance;
    final String envId = salaryEnvelopeIdForPhone(targetPhone);

    // 1. Документ сотрудника (имя + синхронизированный fallback остатка конверта)
    _employeeDocSub =
        db.collection('employees').doc(targetPhone).snapshots().listen(
      (doc) {
        if (!mounted) return;
        final data = doc.data();
        if (data != null) {
          final dbName = (data['name'] ?? '').toString().trim();
          final hasBalanceField = data.containsKey('salary_envelope_balance');
          final double? syncedBal = hasBalanceField
              ? roundCashAmount(
                  parseOrderAmount(data['salary_envelope_balance']),
                )
              : null;
          setState(() {
            if (dbName.isNotEmpty) _targetName = dbName;
            if (syncedBal != null) {
              _employeeDocBalance = syncedBal > 0 ? syncedBal : 0.0;
            }
            _hasLoadedBalance = true;
          });
        } else {
          setState(() => _hasLoadedBalance = true);
        }
      },
      onError: (e) {
        debugPrint('MyFinances employee stream error: $e');
        if (mounted) setState(() => _hasLoadedBalance = true);
      },
    );

    // 2. Авторитетный остаток персонального конверта из settings/safe_config
    // (если права на safe_config ограничены, onError тихо переключится на employeeDocBalance)
    _safeConfigSub = safeConfigDocRef(db).snapshots().listen(
      (doc) {
        if (!mounted) return;
        final config = SafeConfigState.fromDoc(doc.data());
        final env = config.envelopesById[envId];
        setState(() {
          _safeEnvelopeBalance = env != null ? env.reservedAmount : 0.0;
          _hasLoadedBalance = true;
        });
      },
      onError: (e) {
        debugPrint('MyFinances safe_config fallback: $e');
        if (mounted) {
          setState(() {
            _safeEnvelopeBalance = null;
            _hasLoadedBalance = true;
          });
        }
      },
    );

    // 3. Операции строго личного зарплатного конверта (однопольный запрос, 0 составных индексов)
    _envelopeOpsSub = cashOperationsColRef(db)
        .where('envelope_id', isEqualTo: envId)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted) return;
        setState(() {
          _envelopeOpDocs = snap.docs;
          _opsLoaded = true;
        });
      },
      onError: (e) {
        debugPrint('MyFinances envelope ops stream error: $e');
        if (mounted) setState(() => _opsLoaded = true);
      },
    );

    // 4. Заказы сотрудника — 3 однопольных запроса (0 составных индексов),
    // объединяются по doc.id в памяти Dart, чужие заказы никогда не загружаются.
    _assignedOrdersSub = db
        .collection('orders')
        .where('assigned_to', isEqualTo: targetPhone)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted) return;
        setState(() {
          _assignedOrdersById
            ..clear()
            ..addEntries(snap.docs.map((d) => MapEntry(d.id, d.data())));
          _ordersLoaded = true;
        });
      },
      onError: (e) {
        debugPrint('MyFinances assigned orders error: $e');
        if (mounted) setState(() => _ordersLoaded = true);
      },
    );

    _commissionOrdersSub = db
        .collection('orders')
        .where('commission_owner_phone', isEqualTo: targetPhone)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted) return;
        setState(() {
          _commissionOrdersById
            ..clear()
            ..addEntries(snap.docs.map((d) => MapEntry(d.id, d.data())));
          _ordersLoaded = true;
        });
      },
      onError: (e) {
        debugPrint('MyFinances commission orders error: $e');
        if (mounted) setState(() => _ordersLoaded = true);
      },
    );

    _debtOrdersSub = db
        .collection('orders')
        .where('debt_owner_phone', isEqualTo: targetPhone)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted) return;
        setState(() {
          _debtOrdersById
            ..clear()
            ..addEntries(snap.docs.map((d) => MapEntry(d.id, d.data())));
          _ordersLoaded = true;
        });
      },
      onError: (e) {
        debugPrint('MyFinances debt orders error: $e');
        if (mounted) setState(() => _ordersLoaded = true);
      },
    );

    // 5. Словарь категорий для fallback-разметки старых заказов (при ошибке — defaults)
    _dictSub = analyticsDictionaryDocRef(db).snapshots().listen(
      (doc) {
        if (!mounted) return;
        setState(() {
          _dictionary = AnalyticsDictionary.fromDoc(doc.data());
        });
      },
      onError: (_) {},
    );
  }

  Map<String, Map<String, dynamic>> _mergedOrders() {
    final merged = <String, Map<String, dynamic>>{};
    merged.addAll(_assignedOrdersById);
    merged.addAll(_debtOrdersById);
    merged.addAll(_commissionOrdersById);
    return merged;
  }

  double get _currentPayoutBalance {
    if (_safeEnvelopeBalance != null) {
      return _safeEnvelopeBalance! > 0 ? _safeEnvelopeBalance! : 0.0;
    }
    if (_employeeDocBalance != null) {
      return _employeeDocBalance! > 0 ? _employeeDocBalance! : 0.0;
    }
    return 0.0;
  }

  bool get _canGoNextMonth {
    final now = DateTime.now();
    return _selectedMonth.year < now.year ||
        (_selectedMonth.year == now.year && _selectedMonth.month < now.month);
  }

  void _shiftMonth(int delta) {
    final candidate =
        DateTime(_selectedMonth.year, _selectedMonth.month + delta, 1);
    final now = DateTime.now();
    final currentMonthStart = DateTime(now.year, now.month, 1);
    if (candidate.isAfter(currentMonthStart)) return;
    setState(() => _selectedMonth = candidate);
  }

  String _monthTitle(DateTime dt) {
    final idx = (dt.month - 1).clamp(0, 11);
    return '${kMonthFullRu[idx]} ${dt.year}';
  }

  bool _isInSelectedMonth(DateTime? dt) {
    if (dt == null) return false;
    return dt.year == _selectedMonth.year && dt.month == _selectedMonth.month;
  }

  DateTime? _resolveOrderCommissionDate(Map<String, dynamic> data) {
    final raw = data['completed_at'] ?? data['reviewed_at'] ?? data['created_at'];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    return null;
  }

  String _formatOrdersCountWord(int count) {
    final int absN = count.abs();
    final int mod100 = absN % 100;
    final int mod10 = absN % 10;
    if (mod100 >= 11 && mod100 <= 14) return '$count заказов';
    if (mod10 == 1) return '$count заказ';
    if (mod10 >= 2 && mod10 <= 4) return '$count заказа';
    return '$count заказов';
  }

  String _sanitizePayoutComment(Map<String, dynamic> op) {
    final explicit = (op['user_comment'] ?? '').toString().trim();
    if (explicit.isNotEmpty) return explicit;
    final raw = (op['comment'] ?? '').toString().trim();
    if (raw.isEmpty) return 'Выдача зарплаты / аванс';
    final colonIdx = raw.indexOf(':');
    if (raw.startsWith('Конверт «') && colonIdx >= 0) {
      final cleaned = raw.substring(colonIdx + 1).trim();
      if (cleaned.isNotEmpty) return cleaned;
      return 'Выдача зарплаты / аванс';
    }
    return raw;
  }

  /// Подсчитывает закрытые в долг заказы сотрудника (без сумм и без списка).
  int _countUnpaidDebtOrders(Map<String, Map<String, dynamic>> orders) {
    int count = 0;
    for (final data in orders.values) {
      if (data['status'] != 'completed') continue;
      if (isOrderJustDelayed(data)) continue;
      if (getOrderDebt(data) <= 0.009) continue;

      final debtOwner =
          normalizeCashMasterPhone((data['debt_owner_phone'] ?? '').toString());
      final assignedOwner =
          normalizeCashMasterPhone((data['assigned_to'] ?? '').toString());
      final effectiveOwner =
          debtOwner.isNotEmpty ? debtOwner : assignedOwner;

      if (effectiveOwner == _targetPhone) {
        count++;
      }
    }
    return count;
  }

  /// Считает сводку за выбранный месяц и разбивку по категориям.
  ({
    double ordersCommissionTotal,
    int reviewedOrdersCount,
    double dailySalaryTotal,
    double payoutsTotal,
    List<_PayoutEntry> monthPayouts,
    List<_PayoutEntry> allPayouts,
    List<_CategoryEarningRow> categoryRows,
  }) _computeMonthMetrics(Map<String, Map<String, dynamic>> orders) {
    double ordersCommissionTotal = 0.0;
    int reviewedOrdersCount = 0;
    final Map<String, double> catAmountRaw = {};
    final Map<String, int> catOrdersCount = {};

    for (final data in orders.values) {
      if (data['status'] != 'completed') continue;
      if (isOrderJustDelayed(data)) continue;
      if (data['review_completed'] != true) continue;

      final commOwner = normalizeCashMasterPhone(
        (data['commission_owner_phone'] ?? '').toString(),
      );
      final assignedOwner = normalizeCashMasterPhone(
        (data['assigned_to'] ?? '').toString(),
      );
      final effectiveOwner = commOwner.isNotEmpty ? commOwner : assignedOwner;
      if (effectiveOwner != _targetPhone) continue;

      final double commission =
          roundCashAmount(parseOrderAmount(data['master_commission_amount']));
      if (commission <= 0.009) continue;

      final DateTime? orderDate = _resolveOrderCommissionDate(data);
      if (!_isInSelectedMonth(orderDate)) continue;

      ordersCommissionTotal += commission;
      reviewedOrdersCount++;

      final List<String> categories = resolveOrderAnalyticsCategories(
        data: data,
        dictionary: _dictionary,
      );
      final List<String> safeCats =
          categories.isNotEmpty ? categories : const [kUncategorizedLabel];
      final double share = commission / safeCats.length;

      for (final cat in safeCats) {
        catAmountRaw[cat] = (catAmountRaw[cat] ?? 0.0) + share;
        catOrdersCount[cat] = (catOrdersCount[cat] ?? 0) + 1;
      }
    }

    ordersCommissionTotal = roundCashAmount(ordersCommissionTotal);

    final List<_CategoryEarningRow> categoryRows = catAmountRaw.entries
        .map(
          (e) => _CategoryEarningRow(
            name: e.key,
            amount: roundCashAmount(e.value),
            ordersCount: catOrdersCount[e.key] ?? 0,
          ),
        )
        .where((row) => row.amount > 0.009)
        .toList()
      ..sort((a, b) {
        final cmp = b.amount.compareTo(a.amount);
        if (cmp != 0) return cmp;
        return b.ordersCount.compareTo(a.ordersCount);
      });

    // Корректируем возможную погрешность округления (0.01 TMT) при делении на 3+ категории,
    // чтобы сумма легенды и диаграммы на 100% сходилась с «За заказы (проценты)».
    if (categoryRows.isNotEmpty) {
      final double sumRounded = roundCashAmount(
        categoryRows.fold<double>(0.0, (acc, r) => acc + r.amount),
      );
      final double diff = roundCashAmount(ordersCommissionTotal - sumRounded);
      if (diff.abs() >= 0.009 && diff.abs() <= 0.15) {
        final first = categoryRows.first;
        final adjusted = roundCashAmount(first.amount + diff);
        if (adjusted > 0.009) {
          categoryRows[0] = _CategoryEarningRow(
            name: first.name,
            amount: adjusted,
            ordersCount: first.ordersCount,
          );
        }
      }
    }

    // Считаем оклад и выдачи строго из операций личного зарплатного конверта
    double dailySalaryTotal = 0.0;
    double payoutsTotal = 0.0;
    final List<_PayoutEntry> monthPayouts = [];
    final List<_PayoutEntry> allPayouts = [];

    for (final doc in _envelopeOpDocs) {
      final op = doc.data();
      final String type = (op['type'] ?? '').toString();
      final Timestamp? ts =
          op['created_at'] is Timestamp ? op['created_at'] as Timestamp : null;
      final DateTime? dt = ts?.toDate();

      if (type == CashOperationType.safeEnvelopeTransfer &&
          op['is_salary_accrual'] == true) {
        if (_isInSelectedMonth(dt)) {
          final double daily =
              roundCashAmount(parseOrderAmount(op['daily_salary']));
          if (daily > 0.009) {
            dailySalaryTotal += daily;
          }
        }
      } else if (type == CashOperationType.safeEnvelopeSpend) {
        final double amt = roundCashAmount(parseOrderAmount(op['amount']));
        if (amt <= 0.009) continue;
        final entry = _PayoutEntry(
          id: doc.id,
          amount: amt,
          comment: _sanitizePayoutComment(op),
          createdAt: dt,
        );
        allPayouts.add(entry);
        if (_isInSelectedMonth(dt)) {
          payoutsTotal += amt;
          monthPayouts.add(entry);
        }
      }
    }

    int comparePayoutDesc(_PayoutEntry a, _PayoutEntry b) {
      if (a.createdAt == null && b.createdAt == null) return 0;
      if (a.createdAt == null) return 1;
      if (b.createdAt == null) return -1;
      return b.createdAt!.compareTo(a.createdAt!);
    }

    monthPayouts.sort(comparePayoutDesc);
    allPayouts.sort(comparePayoutDesc);

    return (
      ordersCommissionTotal: ordersCommissionTotal,
      reviewedOrdersCount: reviewedOrdersCount,
      dailySalaryTotal: roundCashAmount(dailySalaryTotal),
      payoutsTotal: roundCashAmount(payoutsTotal),
      monthPayouts: monthPayouts,
      allPayouts: allPayouts,
      categoryRows: categoryRows,
    );
  }

  void _showPayoutHistorySheet({
    required List<_PayoutEntry> monthPayouts,
    required List<_PayoutEntry> allPayouts,
  }) {
    bool showAllTime = false;
    final dateFmt = DateFormat('dd.MM.yyyy, HH:mm');

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final c = ctx.appColors;
          final items = showAllTime ? allPayouts : monthPayouts;
          final double totalSum = roundCashAmount(
            items.fold<double>(0.0, (acc, e) => acc + e.amount),
          );

          return SafeArea(
            top: false,
            child: Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.78,
              ),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
                border: Border(top: BorderSide(color: c.border)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: c.border,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
                    child: Row(
                      children: [
                        Icon(Icons.history_rounded, color: c.accentText),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'История выдач',
                                style: AppTheme.displayStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: c.textPrimary,
                                ),
                              ),
                              Text(
                                showAllTime
                                    ? 'За всё время • −${formatCashAmount(totalSum)} TMT'
                                    : '${_monthTitle(_selectedMonth)} • −${formatCashAmount(totalSum)} TMT',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(sheetCtx),
                          icon: Icon(Icons.close_rounded, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            label: Text(
                              _monthTitle(_selectedMonth),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            selected: !showAllTime,
                            showCheckmark: false,
                            selectedColor: c.accent,
                            backgroundColor: c.surfaceSubtle,
                            side: BorderSide(
                              color: !showAllTime ? c.accent : c.border,
                            ),
                            labelStyle: TextStyle(
                              color: !showAllTime
                                  ? Colors.white
                                  : c.textPrimary,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                            onSelected: (_) =>
                                setSheetState(() => showAllTime = false),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ChoiceChip(
                            label: const Text(
                              'За всё время',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            selected: showAllTime,
                            showCheckmark: false,
                            selectedColor: c.accent,
                            backgroundColor: c.surfaceSubtle,
                            side: BorderSide(
                              color: showAllTime ? c.accent : c.border,
                            ),
                            labelStyle: TextStyle(
                              color:
                                  showAllTime ? Colors.white : c.textPrimary,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                            onSelected: (_) =>
                                setSheetState(() => showAllTime = true),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Divider(height: 1, color: c.border),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 36,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            Icons.receipt_long_outlined,
                            size: 40,
                            color: c.textSecondary.withOpacity(0.6),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            showAllTime
                                ? 'Выдач пока не было'
                                : 'За ${_monthTitle(_selectedMonth)} выдач не было',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: c.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                        itemCount: items.length,
                        separatorBuilder: (_, __) =>
                            Divider(height: 1, color: c.border),
                        itemBuilder: (_, idx) {
                          final item = items[idx];
                          final dateLabel = item.createdAt != null
                              ? dateFmt.format(item.createdAt!)
                              : 'Только что';
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    color: c.danger.withOpacity(0.11),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(
                                    Icons.payments_outlined,
                                    size: 18,
                                    color: c.danger,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.comment,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        dateLabel,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  '−${formatCashAmount(item.amount)} TMT',
                                  style: AppTheme.displayStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: c.danger,
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBalanceCard({
    required double balance,
    required int unpaidDebtOrdersCount,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            c.surface,
            Color.alphaBlend(
              c.accent.withOpacity(isDark ? 0.12 : 0.06),
              c.surface,
            ),
          ],
        ),
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        border: Border.all(
          color: c.accent.withOpacity(isDark ? 0.45 : 0.35),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: c.accent.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.account_balance_wallet_outlined,
                  color: c.accentText,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'К выдаче сейчас',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${formatCashAmount(balance)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (unpaidDebtOrdersCount > 0) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: c.warning.withOpacity(isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.warning.withOpacity(0.45)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 18,
                    color: c.warning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Имеются неоплаченные заказы ($unpaidDebtOrdersCount) — процент с них ещё не учтён',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMonthSwitcher() {
    final c = context.appColors;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Предыдущий месяц',
              onPressed: () => _shiftMonth(-1),
              icon: Icon(Icons.chevron_left_rounded, color: c.textPrimary),
            ),
            Expanded(
              child: Text(
                _monthTitle(_selectedMonth),
                textAlign: TextAlign.center,
                style: AppTheme.displayStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Следующий месяц',
              onPressed: _canGoNextMonth ? () => _shiftMonth(1) : null,
              icon: Icon(
                Icons.chevron_right_rounded,
                color: _canGoNextMonth
                    ? c.textPrimary
                    : c.textSecondary.withOpacity(0.35),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMonthSummaryCard({
    required double ordersCommissionTotal,
    required double dailySalaryTotal,
    required double payoutsTotal,
    required List<_PayoutEntry> monthPayouts,
    required List<_PayoutEntry> allPayouts,
  }) {
    final c = context.appColors;

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'СВОДКА ЗА МЕСЯЦ',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.0,
                color: c.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(Icons.work_outline_rounded, size: 19, color: c.success),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'За заказы (проценты):',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                Text(
                  '+${formatCashAmount(ordersCommissionTotal)} TMT',
                  style: AppTheme.displayStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: c.success,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(
                  Icons.calendar_today_outlined,
                  size: 18,
                  color: c.accentText,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'Оклад (рабочие дни):',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                Text(
                  '+${formatCashAmount(dailySalaryTotal)} TMT',
                  style: AppTheme.displayStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: c.accentText,
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Divider(height: 1, color: c.border),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.outbox_rounded, size: 19, color: c.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Выдано (авансы / зарплата):',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '−${formatCashAmount(payoutsTotal)} TMT',
                  style: AppTheme.displayStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: c.danger,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.accentText,
                  side: BorderSide(color: c.accent.withOpacity(0.55)),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                ),
                onPressed: () => _showPayoutHistorySheet(
                  monthPayouts: monthPayouts,
                  allPayouts: allPayouts,
                ),
                icon: const Icon(Icons.history_rounded, size: 17),
                label: const Text(
                  'История выдач',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMotivationCategoriesCard({
    required double ordersCommissionTotal,
    required int reviewedOrdersCount,
    required List<_CategoryEarningRow> categoryRows,
  }) {
    final c = context.appColors;

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.pie_chart_outline_rounded, color: c.accentText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'На чём я зарабатываю больше всего',
                    style: AppTheme.displayStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (categoryRows.isEmpty || ordersCommissionTotal <= 0.009)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
                child: Column(
                  children: [
                    Icon(
                      Icons.donut_large_rounded,
                      size: 46,
                      color: c.textSecondary.withOpacity(0.45),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'За ${_monthTitle(_selectedMonth)} пока нет начислений за заказы',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Диаграмма и рейтинг категорий появятся после разбора завершённых заказов.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: c.textSecondary.withOpacity(0.85),
                      ),
                    ),
                  ],
                ),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final bool isWide = constraints.maxWidth >= 560;

                  final List<PieChartSectionData> sections = [];
                  for (int i = 0; i < categoryRows.length; i++) {
                    final row = categoryRows[i];
                    final color = _chartPalette[i % _chartPalette.length];
                    sections.add(
                      PieChartSectionData(
                        value: row.amount,
                        color: color,
                        radius: 28,
                        showTitle: false,
                      ),
                    );
                  }

                  final Widget donutWidget = SizedBox(
                    width: 184,
                    height: 184,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        PieChart(
                          PieChartData(
                            sectionsSpace: 2.5,
                            centerSpaceRadius: 52,
                            sections: sections,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '${formatCashAmount(ordersCommissionTotal)} TMT',
                                  style: AppTheme.displayStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: c.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _formatOrdersCountWord(reviewedOrdersCount),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );

                  final Widget legendWidget = Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: List.generate(categoryRows.length, (i) {
                      final row = categoryRows[i];
                      final color = _chartPalette[i % _chartPalette.length];
                      final double pct = ordersCommissionTotal > 0.009
                          ? (row.amount / ordersCommissionTotal * 100.0)
                          : 0.0;

                      return Container(
                        margin: EdgeInsets.only(
                          bottom: i == categoryRows.length - 1 ? 0 : 10,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 12,
                              height: 12,
                              margin: const EdgeInsets.only(top: 4),
                              decoration: BoxDecoration(
                                color: color,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          row.name,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: c.textPrimary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '${formatCashAmount(row.amount)} TMT',
                                        style: AppTheme.displayStyle(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w700,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '${_formatOrdersCountWord(row.ordersCount)} • в среднем ${formatCashAmount(row.averagePerOrder)} TMT / заказ',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: c.textSecondary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '${pct.round()}%',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: color,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  );

                  if (isWide) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 6, right: 20),
                          child: donutWidget,
                        ),
                        Expanded(child: legendWidget),
                      ],
                    );
                  }

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(child: donutWidget),
                      const SizedBox(height: 16),
                      legendWidget,
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;

    if (_isLoadingIdentity) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Мои финансы')),
        body: Center(child: CircularProgressIndicator(color: c.accent)),
      );
    }

    if (_accessDenied) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Мои финансы')),
        body: ResponsiveBody(
          preset: ResponsivePreset.details,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Доступ ограничен. Вы можете просматривать только свои финансы.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: c.textSecondary,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final mergedOrders = _mergedOrders();
    final int unpaidDebtOrdersCount = _countUnpaidDebtOrders(mergedOrders);
    final metrics = _computeMonthMetrics(mergedOrders);
    final bool isInitialLoading =
        !_hasLoadedBalance && !_opsLoaded && !_ordersLoaded;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: Text(
          _isViewingAsOwner ? 'Финансы • $_targetName' : 'Мои финансы',
        ),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.details,
        child: SafeArea(
          top: false,
          child: isInitialLoading
              ? Center(child: CircularProgressIndicator(color: c.accent))
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_isViewingAsOwner) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: c.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.border),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.visibility_outlined,
                                size: 17,
                                color: c.accentText,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Просмотр глазами сотрудника: $_targetName',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: c.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      _buildBalanceCard(
                        balance: _currentPayoutBalance,
                        unpaidDebtOrdersCount: unpaidDebtOrdersCount,
                      ),
                      const SizedBox(height: 14),
                      _buildMonthSwitcher(),
                      const SizedBox(height: 14),
                      _buildMonthSummaryCard(
                        ordersCommissionTotal: metrics.ordersCommissionTotal,
                        dailySalaryTotal: metrics.dailySalaryTotal,
                        payoutsTotal: metrics.payoutsTotal,
                        monthPayouts: metrics.monthPayouts,
                        allPayouts: metrics.allPayouts,
                      ),
                      const SizedBox(height: 14),
                      _buildMotivationCategoriesCard(
                        ordersCommissionTotal: metrics.ordersCommissionTotal,
                        reviewedOrdersCount: metrics.reviewedOrdersCount,
                        categoryRows: metrics.categoryRows,
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
