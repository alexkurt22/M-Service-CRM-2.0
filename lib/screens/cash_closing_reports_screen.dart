import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/debt_helper.dart';
import '../widgets/responsive_layout.dart';
import 'general_cash_screen.dart';

/// Единые «Отчёты закрытия (Z-отчёты)» с интерактивным календарём месяца.
/// Доступ строго для Владельца и сотрудников с правом `view_finance`.
/// 0 новых составных индексов Firestore: однопольный запрос `orderBy('closed_at', descending: true).limit(200)`
/// и группировка по `date_key` в памяти Dart.
class CashClosingReportsScreen extends StatefulWidget {
  const CashClosingReportsScreen({super.key});

  @override
  State<CashClosingReportsScreen> createState() =>
      _CashClosingReportsScreenState();
}

class _CashClosingReportsScreenState extends State<CashClosingReportsScreen> {
  String _myRole = 'Исполнитель (Мастер)';
  List<dynamic> _myPermissions = [];
  bool _isLoadingRole = true;

  late final Stream<QuerySnapshot<Map<String, dynamic>>> _reportsStream;
  late DateTime _displayedMonth;
  String? _selectedDateKey;
  int _selectedReportIndex = 0;
  bool _didAutoSelectInitial = false;

  static const List<String> _weekdaysShort = [
    'Пн',
    'Вт',
    'Ср',
    'Чт',
    'Пт',
    'Сб',
    'Вс',
  ];

  bool get _canViewFinance =>
      canViewFullCashRegister(_myRole, _myPermissions);

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _displayedMonth = DateTime(now.year, now.month, 1);
    _selectedDateKey = formatCashDateKey(now);
    _reportsStream = cashClosingReportsColRef(FirebaseFirestore.instance)
        .orderBy('closed_at', descending: true)
        .limit(200)
        .snapshots();
    _loadUserRole();
  }

  Future<void> _loadUserRole() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = (prefs.getString('employee_phone') ?? '').trim();
      String role = 'Исполнитель (Мастер)';
      List<dynamic> perms = [];

      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && doc.data() != null) {
          final data = doc.data()!;
          role = (data['role'] ?? 'Исполнитель (Мастер)').toString().trim();
          perms = (data['permissions'] as List<dynamic>?) ?? [];
        }
      }

      if (mounted) {
        setState(() {
          _myRole = role;
          _myPermissions = perms;
          _isLoadingRole = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingRole = false);
      }
    }
  }

  void _shiftMonth(int deltaMonths) {
    setState(() {
      _displayedMonth = DateTime(
        _displayedMonth.year,
        _displayedMonth.month + deltaMonths,
        1,
      );
    });
  }

  DateTime? _parseDateKey(String key) {
    final parts = key.trim().split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  String _resolveReportDateKey(Map<String, dynamic> data) {
    final raw = (data['date_key'] ?? '').toString().trim();
    if (raw.isNotEmpty) return raw;
    final ts = data['closed_at'] as Timestamp?;
    if (ts != null) return formatCashDateKey(ts.toDate());
    return formatCashDateKey(DateTime.now());
  }

  List<Map<String, dynamic>> _parseItemsList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Widget _buildCalendarCard({
    required Map<String, List<Map<String, dynamic>>> reportsByDate,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final now = DateTime.now();
    final String todayKey = formatCashDateKey(now);
    final String monthKey = formatSafeMonthKey(_displayedMonth);
    final String monthLabel = formatSafeMonthKeyLabel(monthKey);

    final int year = _displayedMonth.year;
    final int month = _displayedMonth.month;
    final int daysInMonth = DateTime(year, month + 1, 0).day;
    final int leadingEmpty = DateTime(year, month, 1).weekday - 1;
    final int totalCells =
        ((leadingEmpty + daysInMonth + 6) ~/ 7) * 7;

    int monthClosingsCount = 0;
    reportsByDate.forEach((k, v) {
      if (k.startsWith('$monthKey-')) {
        monthClosingsCount += v.length;
      }
    });

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border, width: 1.1),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шапка месяца (< Месяц Год >)
            Row(
              children: [
                IconButton(
                  tooltip: 'Предыдущий месяц',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _shiftMonth(-1),
                  icon: Icon(Icons.chevron_left_rounded, color: c.textPrimary),
                ),
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        monthLabel,
                        textAlign: TextAlign.center,
                        style: AppTheme.displayStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: c.textPrimary,
                        ),
                      ),
                      Text(
                        monthClosingsCount > 0
                            ? 'Закрытий за месяц: $monthClosingsCount'
                            : 'В этом месяце закрытий нет',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Следующий месяц',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _shiftMonth(1),
                  icon: Icon(Icons.chevron_right_rounded, color: c.textPrimary),
                ),
              ],
            ),
            const SizedBox(height: 10),

            // Дни недели (Пн..Вс)
            Row(
              children: _weekdaysShort.map((wd) {
                final bool isWeekend = wd == 'Сб' || wd == 'Вс';
                return Expanded(
                  child: Center(
                    child: Text(
                      wd,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: isWeekend ? c.warning : c.textSecondary,
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 6),

            // Сетка дней месяца
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 7,
                mainAxisSpacing: 4,
                crossAxisSpacing: 4,
                childAspectRatio: 1.15,
              ),
              itemCount: totalCells,
              itemBuilder: (context, index) {
                final int dayNum = index - leadingEmpty + 1;
                if (dayNum < 1 || dayNum > daysInMonth) {
                  return const SizedBox.shrink();
                }

                final DateTime cellDate = DateTime(year, month, dayNum);
                final String cellKey = formatCashDateKey(cellDate);
                final List<Map<String, dynamic>> dayReports =
                    reportsByDate[cellKey] ?? const [];
                final bool hasReports = dayReports.isNotEmpty;
                final bool isSelected = _selectedDateKey == cellKey;
                final bool isToday = cellKey == todayKey;

                Color bgColor;
                Color textColor;
                BoxBorder? border;

                if (isSelected) {
                  bgColor = c.accent;
                  textColor = Colors.white;
                } else if (hasReports) {
                  bgColor = c.success.withOpacity(isDark ? 0.24 : 0.14);
                  textColor = c.textPrimary;
                  border = Border.all(
                    color: c.success.withOpacity(0.65),
                    width: 1.2,
                  );
                } else {
                  bgColor = Colors.transparent;
                  textColor = c.textSecondary;
                }

                if (isToday && !isSelected) {
                  border = Border.all(color: c.accent, width: 1.5);
                }

                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    setState(() {
                      _selectedDateKey = cellKey;
                      _selectedReportIndex = 0;
                    });
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(10),
                      border: border,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          '$dayNum',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: (hasReports || isSelected || isToday)
                                ? FontWeight.w800
                                : FontWeight.w500,
                            color: textColor,
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (hasReports)
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: isSelected ? Colors.white : c.success,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              if (dayReports.length > 1) ...[
                                const SizedBox(width: 2),
                                Text(
                                  '${dayReports.length}',
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                    color:
                                        isSelected ? Colors.white : c.success,
                                  ),
                                ),
                              ],
                            ],
                          )
                        else
                          const SizedBox(height: 6),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildClickableOrderChip(String orderId, String orderNum) {
    final c = context.appColors;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: orderId.isNotEmpty
          ? () => openOrderDetailsById(context, orderId)
          : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: c.accent.withOpacity(0.14),
          borderRadius: BorderRadius.circular(6),
          border: orderId.isNotEmpty
              ? Border.all(color: c.accent.withOpacity(0.45))
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              orderNum,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: c.accentText,
                decoration:
                    orderId.isNotEmpty ? TextDecoration.underline : null,
              ),
            ),
            if (orderId.isNotEmpty) ...[
              const SizedBox(width: 2),
              Icon(Icons.open_in_new_rounded, size: 11, color: c.accentText),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildReportLineSection({
    required String title,
    required double total,
    required String signPrefix,
    required Color amountColor,
    required List<Map<String, dynamic>> items,
    required Widget Function(Map<String, dynamic> item) itemBuilder,
  }) {
    if (total <= 0.009 && items.isEmpty) {
      return const SizedBox.shrink();
    }
    final c = context.appColors;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: c.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$signPrefix${formatCashAmount(total)} TMT',
                style: AppTheme.displayStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: amountColor,
                ),
              ),
            ],
          ),
          if (items.isNotEmpty) ...[
            Divider(height: 14, color: c.border),
            ...items.map((item) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: itemBuilder(item),
                )),
          ],
        ],
      ),
    );
  }

  Widget _buildZReportCard(Map<String, dynamic> report) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final Timestamp? closedTs = report['closed_at'] as Timestamp?;
    final Timestamp? shiftStartTs = report['shift_start_at'] as Timestamp?;
    final String closedStr = closedTs != null
        ? DateFormat('dd.MM.yyyy HH:mm').format(closedTs.toDate())
        : _resolveReportDateKey(report);
    final String shiftRangeStr = shiftStartTs != null && closedTs != null
        ? '${DateFormat('dd.MM HH:mm').format(shiftStartTs.toDate())} — ${DateFormat('dd.MM HH:mm').format(closedTs.toDate())}'
        : 'Закрыто: $closedStr';
    final String closedByName =
        (report['closed_by_name'] ?? 'Владелец').toString().trim();
    final String comment = (report['comment'] ?? '').toString().trim();

    // Общая касса
    final double officeOrdersTotal =
        roundCashAmount(parseOrderAmount(report['office_orders_total']));
    final officeOrdersItems = _parseItemsList(report['office_orders_items']);

    final double manualIncomeTotal =
        roundCashAmount(parseOrderAmount(report['manual_income_total']));
    final manualIncomeItems = _parseItemsList(report['manual_income_items']);

    final double acceptedFromMastersTotal = roundCashAmount(
      parseOrderAmount(report['accepted_from_masters_total']),
    );
    final acceptedFromMastersItems =
        _parseItemsList(report['accepted_from_masters_items']);

    final double debtPaymentsTotal =
        roundCashAmount(parseOrderAmount(report['debt_payments_total']));
    final debtPaymentsItems = _parseItemsList(report['debt_payments_items']);

    final double takenFromSafeTotal =
        roundCashAmount(parseOrderAmount(report['taken_from_safe_total']));
    final takenFromSafeItems = _parseItemsList(report['taken_from_safe_items']);

    final double expensesTotal =
        roundCashAmount(parseOrderAmount(report['expenses_total']));
    final expensesItems = _parseItemsList(report['expenses_items']);

    final double issuedToMastersTotal =
        roundCashAmount(parseOrderAmount(report['issued_to_masters_total']));
    final issuedToMastersItems =
        _parseItemsList(report['issued_to_masters_items']);

    final double sentToSafeTotal =
        roundCashAmount(parseOrderAmount(report['sent_to_safe_total']));
    final sentToSafeItems = _parseItemsList(report['sent_to_safe_items']);

    final double totalBeforeClose =
        roundCashAmount(parseOrderAmount(report['total_before_close']));
    final double toSafeOnClose =
        roundCashAmount(parseOrderAmount(report['to_safe_on_close']));
    final double toPersonalOnClose =
        roundCashAmount(parseOrderAmount(report['to_personal_on_close']));
    final double leftAfterClose =
        roundCashAmount(parseOrderAmount(report['left_in_cash_after_close']));

    // Сейф за смену
    final double safeIncomesTotal =
        roundCashAmount(parseOrderAmount(report['safe_incomes_total']));
    final safeIncomesItems = _parseItemsList(report['safe_incomes_items']);

    final double safeNonRefTotal = roundCashAmount(
      parseOrderAmount(report['safe_non_refundable_expenses_total']),
    );
    final safeNonRefItems =
        _parseItemsList(report['safe_non_refundable_expenses_items']);

    final double safeRefTotal = roundCashAmount(
      parseOrderAmount(report['safe_refundable_expenses_total']),
    );
    final safeRefItems =
        _parseItemsList(report['safe_refundable_expenses_items']);

    final double safeEnvSpendsTotal =
        roundCashAmount(parseOrderAmount(report['safe_envelope_spends_total']));
    final safeEnvSpendsItems =
        _parseItemsList(report['safe_envelope_spends_items']);

    final double safeBillPaymentsTotal =
        roundCashAmount(parseOrderAmount(report['safe_bill_payments_total']));
    final safeBillPaymentsItems =
        _parseItemsList(report['safe_bill_payments_items']);

    // Итог в Сейфе на момент закрытия
    final double safeBalanceAfter =
        roundCashAmount(parseOrderAmount(report['safe_balance_after']));
    final double safeEnvelopesAfter =
        roundCashAmount(parseOrderAmount(report['safe_envelopes_after']));
    final double safeAvailableAfter =
        roundCashAmount(parseOrderAmount(report['safe_available_after']));
    final double safePendingReturnsAfter = roundCashAmount(
      parseOrderAmount(report['safe_pending_returns_after']),
    );

    final bool hasAnySafeMovement = safeIncomesTotal > 0.009 ||
        safeIncomesItems.isNotEmpty ||
        safeNonRefTotal > 0.009 ||
        safeRefTotal > 0.009 ||
        safeEnvSpendsTotal > 0.009 ||
        safeBillPaymentsTotal > 0.009;

    Widget buildKeyValueRow(
      String label,
      String value, {
      Color? valueColor,
      bool bold = false,
      double fontSize = 13.5,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
                  color: bold ? c.textPrimary : c.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              value,
              style: AppTheme.displayStyle(
                fontSize: bold ? fontSize + 1.5 : fontSize + 0.5,
                fontWeight: FontWeight.w800,
                color: valueColor ?? c.textPrimary,
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border, width: 1.1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шапка Z-отчёта
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: c.accent.withOpacity(isDark ? 0.22 : 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.receipt_long_rounded,
                    color: c.accentText,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Z-отчёт • $closedStr',
                        style: AppTheme.displayStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          color: c.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Смена: $shiftRangeStr',
                        style: TextStyle(
                          fontSize: 12,
                          color: c.textSecondary,
                        ),
                      ),
                      Text(
                        'Закрыл: $closedByName',
                        style: TextStyle(
                          fontSize: 12,
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (comment.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: c.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.border),
                ),
                child: Text(
                  'Комментарий: $comment',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: c.textPrimary,
                  ),
                ),
              ),
            ],

            const SizedBox(height: 16),

            // ==================== БЛОК 1: ОБЩАЯ КАССА ====================
            Row(
              children: [
                Icon(Icons.point_of_sale_rounded, size: 18, color: c.success),
                const SizedBox(width: 6),
                Text(
                  'ОБЩАЯ КАССА ЗА СМЕНУ',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                    color: c.success,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),

            _buildReportLineSection(
              title: 'Оплата заказов (Офис / Владелец)',
              total: officeOrdersTotal,
              signPrefix: '+',
              amountColor: c.success,
              items: officeOrdersItems,
              itemBuilder: (item) {
                final orderId = (item['order_id'] ?? '').toString().trim();
                final orderNum =
                    (item['order_number_label'] ?? '').toString().trim();
                final amt = roundCashAmount(parseOrderAmount(item['amount']));
                final note = (item['comment'] ?? '').toString().trim();
                return Row(
                  children: [
                    if (orderNum.isNotEmpty) ...[
                      _buildClickableOrderChip(orderId, orderNum),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(
                        note.isNotEmpty ? note : 'Оплата заказа',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: c.textPrimary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '+${formatCashAmount(amt)} TMT',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.success,
                      ),
                    ),
                  ],
                );
              },
            ),

            _buildReportLineSection(
              title: 'Прочий приход в Общую кассу',
              total: manualIncomeTotal,
              signPrefix: '+',
              amountColor: c.success,
              items: manualIncomeItems,
              itemBuilder: (item) {
                final amt = roundCashAmount(parseOrderAmount(item['amount']));
                final note = (item['comment'] ?? '').toString().trim();
                return Row(
                  children: [
                    Expanded(
                      child: Text(
                        note.isNotEmpty ? note : 'Приход',
                        style: TextStyle(fontSize: 12, color: c.textPrimary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '+${formatCashAmount(amt)} TMT',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.success,
                      ),
                    ),
                  ],
                );
              },
            ),

            _buildReportLineSection(
              title: 'Принято от мастеров',
              total: acceptedFromMastersTotal,
              signPrefix: '+',
              amountColor: c.success,
              items: acceptedFromMastersItems,
              itemBuilder: (item) {
                final mName =
                    (item['master_name'] ?? 'Мастер').toString().trim();
                final amt = roundCashAmount(parseOrderAmount(item['amount']));
                return Row(
                  children: [
                    Expanded(
                      child: Text(
                        mName,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      '+${formatCashAmount(amt)} TMT',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.success,
                      ),
                    ),
                  ],
                );
              },
            ),

            _buildReportLineSection(
              title: 'Погашение долгов',
              total: debtPaymentsTotal,
              signPrefix: '+',
              amountColor: c.success,
              items: debtPaymentsItems,
              itemBuilder: (item) {
                final orderId = (item['order_id'] ?? '').toString().trim();
                final orderNum =
                    (item['order_number_label'] ?? '').toString().trim();
                final amt = roundCashAmount(parseOrderAmount(item['amount']));
                final acceptedBy =
                    (item['accepted_by_name'] ?? '').toString().trim();
                final ownerName =
                    (item['debt_owner_name'] ?? '').toString().trim();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (orderNum.isNotEmpty) ...[
                          _buildClickableOrderChip(orderId, orderNum),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            ownerName.isNotEmpty
                                ? 'Мастер: $ownerName'
                                : 'Погашение долга',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        Text(
                          '+${formatCashAmount(amt)} TMT',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: c.success,
                          ),
                        ),
                      ],
                    ),
                    if (acceptedBy.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          'Принял: $acceptedBy',
                          style: TextStyle(
                            fontSize: 11,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),

            _buildReportLineSection(
              title: 'Взято из Сейфа',
              total: takenFromSafeTotal,
              signPrefix: '+',
              amountColor: c.accentText,
              items: takenFromSafeItems,
              itemBuilder: (item) {
                final amt = roundCashAmount(parseOrderAmount(item['amount']));
                final note = (item['comment'] ?? '').toString().trim();
                return Row(
                  children: [
                    Expanded(
                      child: Text(
                        note.isNotEmpty ? note : 'Перевод из Сейфа',
                        style: TextStyle(fontSize: 12, color: c.textPrimary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '+${formatCashAmount(amt)} TMT',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.accentText,
                      ),
                    ),
                  ],
                );
              },
            ),

            _buildReportLineSection(
              title: 'Расходы из общей кассы',
              total: expensesTotal,
              signPrefix: '−',
              amountColor: c.danger,
              items: expensesItems,
              itemBuilder: (item) {
                final amt = roundCashAmount(parseOrderAmount(item['amount']));
                final note = (item['comment'] ?? '').toString().trim();
                return Row(
                  children: [
                    Expanded(
                      child: Text(
                        note.isNotEmpty ? note : 'Расход',
                        style: TextStyle(fontSize: 12, color: c.textPrimary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '−${formatCashAmount(amt)} TMT',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.danger,
                      ),
                    ),
                  ],
                );
              },
            ),

            _buildReportLineSection(
              title: 'Выдано мастерам из общей кассы',
              total: issuedToMastersTotal,
              signPrefix: '−',
              amountColor: c.warning,
              items: issuedToMastersItems,
              itemBuilder: (item) {
                final mName =
                    (item['master_name'] ?? 'Мастер').toString().trim();
                final amt = roundCashAmount(parseOrderAmount(item['amount']));
                final note = (item['comment'] ?? '').toString().trim();
                return Row(
                  children: [
                    Expanded(
                      child: Text(
                        note.isNotEmpty ? '$mName — $note' : mName,
                        style: TextStyle(fontSize: 12, color: c.textPrimary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '−${formatCashAmount(amt)} TMT',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.warning,
                      ),
                    ),
                  ],
                );
              },
            ),

            _buildReportLineSection(
              title: 'Отправлено в Сейф',
              total: sentToSafeTotal,
              signPrefix: '−',
              amountColor: c.accentText,
              items: sentToSafeItems,
              itemBuilder: (item) {
                final label = (item['label'] ?? 'Перевод в Сейф').toString();
                final amt = roundCashAmount(parseOrderAmount(item['amount']));
                final note = (item['comment'] ?? '').toString().trim();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        Text(
                          '−${formatCashAmount(amt)} TMT',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: c.accentText,
                          ),
                        ),
                      ],
                    ),
                    if (note.isNotEmpty && note != label)
                      Text(
                        note,
                        style: TextStyle(fontSize: 11, color: c.textSecondary),
                      ),
                  ],
                );
              },
            ),

            // Итоги закрытия Общей кассы
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.success.withOpacity(isDark ? 0.14 : 0.07),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.success.withOpacity(0.45)),
              ),
              child: Column(
                children: [
                  buildKeyValueRow(
                    'Итог в кассе перед закрытием',
                    '${formatCashAmount(totalBeforeClose)} TMT',
                    valueColor: c.success,
                    bold: true,
                  ),
                  Divider(height: 14, color: c.border),
                  buildKeyValueRow(
                    'Переведено в Сейф при закрытии',
                    '${formatCashAmount(toSafeOnClose)} TMT',
                    valueColor: c.accentText,
                  ),
                  buildKeyValueRow(
                    'Личные расходы при закрытии',
                    '${formatCashAmount(toPersonalOnClose)} TMT',
                    valueColor: c.warning,
                  ),
                  buildKeyValueRow(
                    'Осталось в кассе после закрытия',
                    '${formatCashAmount(leftAfterClose)} TMT',
                    valueColor: c.textSecondary,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 18),

            // ==================== БЛОК 2: СЕЙФ ЗА СМЕНУ ====================
            Row(
              children: [
                Icon(
                  Icons.account_balance_outlined,
                  size: 18,
                  color: c.accentText,
                ),
                const SizedBox(width: 6),
                Text(
                  'СЕЙФ ЗА ЭТУ ЖЕ СМЕНУ',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                    color: c.accentText,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),

            if (!hasAnySafeMovement)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  'Движений по Сейфу за эту смену не было.',
                  style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                ),
              )
            else ...[
              _buildReportLineSection(
                title: 'Поступления и возвраты в Сейф',
                total: safeIncomesTotal,
                signPrefix: '+',
                amountColor: c.success,
                items: safeIncomesItems,
                itemBuilder: (item) {
                  final amt = roundCashAmount(parseOrderAmount(item['amount']));
                  final note = (item['comment'] ?? '').toString().trim();
                  final isReserve = item['type'] == 'reserve_only';
                  final orderId = (item['order_id'] ?? '').toString().trim();
                  final orderNum =
                      (item['order_number_label'] ?? '').toString().trim();
                  return Row(
                    children: [
                      if (orderNum.isNotEmpty) ...[
                        _buildClickableOrderChip(orderId, orderNum),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          note.isNotEmpty ? note : 'Поступление в Сейф',
                          style: TextStyle(fontSize: 12, color: c.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isReserve
                            ? 'Бронь ${formatCashAmount(amt)} TMT'
                            : '+${formatCashAmount(amt)} TMT',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: isReserve ? c.accentText : c.success,
                        ),
                      ),
                    ],
                  );
                },
              ),

              _buildReportLineSection(
                title: 'Расходы из Сейфа (безвозвратные)',
                total: safeNonRefTotal,
                signPrefix: '−',
                amountColor: c.danger,
                items: safeNonRefItems,
                itemBuilder: (item) {
                  final amt = roundCashAmount(parseOrderAmount(item['amount']));
                  final note = (item['comment'] ?? '').toString().trim();
                  return Row(
                    children: [
                      Expanded(
                        child: Text(
                          note.isNotEmpty ? note : 'Расход из Сейфа',
                          style: TextStyle(fontSize: 12, color: c.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '−${formatCashAmount(amt)} TMT',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.danger,
                        ),
                      ),
                    ],
                  );
                },
              ),

              _buildReportLineSection(
                title: 'Расходы из Сейфа (возвратные)',
                total: safeRefTotal,
                signPrefix: '−',
                amountColor: c.warning,
                items: safeRefItems,
                itemBuilder: (item) {
                  final amt = roundCashAmount(parseOrderAmount(item['amount']));
                  final note = (item['comment'] ?? '').toString().trim();
                  final orderId = (item['order_id'] ?? '').toString().trim();
                  final orderNum =
                      (item['order_number_label'] ?? '').toString().trim();
                  return Row(
                    children: [
                      if (orderNum.isNotEmpty) ...[
                        _buildClickableOrderChip(orderId, orderNum),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          note.isNotEmpty ? note : 'Возвратный расход',
                          style: TextStyle(fontSize: 12, color: c.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '−${formatCashAmount(amt)} TMT',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.warning,
                        ),
                      ),
                    ],
                  );
                },
              ),

              _buildReportLineSection(
                title: 'Выдачи из конвертов',
                total: safeEnvSpendsTotal,
                signPrefix: '−',
                amountColor: c.danger,
                items: safeEnvSpendsItems,
                itemBuilder: (item) {
                  final amt = roundCashAmount(parseOrderAmount(item['amount']));
                  final note = (item['comment'] ?? '').toString().trim();
                  return Row(
                    children: [
                      Expanded(
                        child: Text(
                          note.isNotEmpty ? note : 'Выдача из конверта',
                          style: TextStyle(fontSize: 12, color: c.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '−${formatCashAmount(amt)} TMT',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.danger,
                        ),
                      ),
                    ],
                  );
                },
              ),

              _buildReportLineSection(
                title: 'Оплата счетов месяца из Сейфа',
                total: safeBillPaymentsTotal,
                signPrefix: '−',
                amountColor: c.danger,
                items: safeBillPaymentsItems,
                itemBuilder: (item) {
                  final amt = roundCashAmount(parseOrderAmount(item['amount']));
                  final note = (item['comment'] ?? '').toString().trim();
                  return Row(
                    children: [
                      Expanded(
                        child: Text(
                          note.isNotEmpty ? note : 'Обязательный платёж',
                          style: TextStyle(fontSize: 12, color: c.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '−${formatCashAmount(amt)} TMT',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.danger,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],

            // ==================== БЛОК 3: ИТОГ В СЕЙФЕ ====================
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.accent.withOpacity(isDark ? 0.14 : 0.07),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.accent.withOpacity(0.45)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'ИТОГ В СЕЙФЕ НА МОМЕНТ ЗАКРЫТИЯ',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.7,
                      color: c.accentText,
                    ),
                  ),
                  const SizedBox(height: 6),
                  buildKeyValueRow(
                    'В наличии',
                    '${formatCashAmount(safeBalanceAfter)} TMT',
                    valueColor: c.accentText,
                    bold: true,
                  ),
                  buildKeyValueRow(
                    'В конвертах',
                    '${formatCashAmount(safeEnvelopesAfter)} TMT',
                    valueColor: c.textPrimary,
                  ),
                  buildKeyValueRow(
                    'Доступно',
                    '${formatCashAmount(safeAvailableAfter)} TMT',
                    valueColor:
                        safeAvailableAfter < -0.009 ? c.warning : c.success,
                    bold: true,
                  ),
                  buildKeyValueRow(
                    'Ожидают возврата',
                    '${formatCashAmount(safePendingReturnsAfter)} TMT',
                    valueColor: safePendingReturnsAfter > 0.009
                        ? c.warning
                        : c.textSecondary,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Отчёты закрытия (Z-отчёты)'),
      ),
      body: SafeArea(
        top: false,
        child: _isLoadingRole
            ? Center(child: CircularProgressIndicator(color: c.accent))
            : !_canViewFinance
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Доступ к Отчётам закрытия есть только у Владельца и сотрудников с правом управления финансами.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 15, color: c.textSecondary),
                      ),
                    ),
                  )
                : ResponsiveBody(
                    preset: ResponsivePreset.details,
                    child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: _reportsStream,
                      builder: (context, snap) {
                        if (snap.connectionState == ConnectionState.waiting &&
                            !snap.hasData) {
                          return Center(
                            child: CircularProgressIndicator(color: c.accent),
                          );
                        }

                        final docs = snap.data?.docs ?? const [];
                        final Map<String, List<Map<String, dynamic>>>
                            reportsByDate = {};
                        for (final doc in docs) {
                          final data = Map<String, dynamic>.from(doc.data());
                          data['_id'] = doc.id;
                          final key = _resolveReportDateKey(data);
                          reportsByDate
                              .putIfAbsent(key, () => <Map<String, dynamic>>[])
                              .add(data);
                        }

                        // Одноразовый автовыбор последнего дня с Z-отчётом
                        if (!_didAutoSelectInitial && docs.isNotEmpty) {
                          _didAutoSelectInitial = true;
                          final latestKey =
                              _resolveReportDateKey(docs.first.data());
                          final parsed = _parseDateKey(latestKey);
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (!mounted) return;
                            setState(() {
                              _selectedDateKey = latestKey;
                              _selectedReportIndex = 0;
                              if (parsed != null) {
                                _displayedMonth =
                                    DateTime(parsed.year, parsed.month, 1);
                              }
                            });
                          });
                        }

                        final String activeKey = _selectedDateKey ??
                            formatCashDateKey(DateTime.now());
                        final List<Map<String, dynamic>> selectedDayReports =
                            reportsByDate[activeKey] ?? const [];
                        final int safeIdx = selectedDayReports.isEmpty
                            ? 0
                            : (_selectedReportIndex < selectedDayReports.length
                                ? _selectedReportIndex
                                : 0);

                        final DateTime? parsedActiveDate =
                            _parseDateKey(activeKey);
                        final String selectedDateLabel = parsedActiveDate !=
                                null
                            ? DateFormat('dd.MM.yyyy').format(parsedActiveDate)
                            : activeKey;

                        return ListView(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            14,
                            16,
                            MediaQuery.of(context).padding.bottom + 36,
                          ),
                          children: [
                            // 1. Интерактивный календарь месяца
                            _buildCalendarCard(reportsByDate: reportsByDate),
                            const SizedBox(height: 16),

                            // 2. Переключатель времени (если за день было 2+ закрытия)
                            if (selectedDayReports.length > 1) ...[
                              Text(
                                'ЗАКРЫТИЯ ЗА $selectedDateLabel (${selectedDayReports.length})',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.7,
                                  color: c.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: List.generate(
                                  selectedDayReports.length,
                                  (idx) {
                                    final ts = selectedDayReports[idx]
                                        ['closed_at'] as Timestamp?;
                                    final timeLabel = ts != null
                                        ? DateFormat('HH:mm')
                                            .format(ts.toDate())
                                        : 'Отчёт ${idx + 1}';
                                    final selected = idx == safeIdx;
                                    return ChoiceChip(
                                      showCheckmark: false,
                                      selected: selected,
                                      selectedColor: c.accent,
                                      backgroundColor: c.surface,
                                      side: BorderSide(
                                        color: selected ? c.accent : c.border,
                                      ),
                                      label: Text(
                                        timeLabel,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: selected
                                              ? Colors.white
                                              : c.textPrimary,
                                        ),
                                      ),
                                      onSelected: (_) => setState(
                                        () => _selectedReportIndex = idx,
                                      ),
                                    );
                                  },
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],

                            // 3. Электронный Z-отчёт за выбранную дату
                            if (selectedDayReports.isEmpty)
                              Card(
                                elevation: 0,
                                margin: EdgeInsets.zero,
                                color: c.surface,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  side: BorderSide(color: c.border),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(22),
                                  child: Column(
                                    children: [
                                      Icon(
                                        Icons.event_note_outlined,
                                        size: 32,
                                        color: c.textSecondary,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        docs.isEmpty
                                            ? 'Отчётов закрытия пока нет — первый Z-отчёт появится после закрытия Общей кассы.'
                                            : 'За $selectedDateLabel закрытия кассы не было.\nВыберите дату с зелёным маркером в календаре.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              _buildZReportCard(selectedDayReports[safeIdx]),
                          ],
                        );
                      },
                    ),
                  ),
      ),
    );
  }
}
