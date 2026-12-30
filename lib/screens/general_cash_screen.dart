import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/analytics_helper.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/debt_helper.dart';
import '../utils/store_helper.dart';
import '../widgets/responsive_layout.dart';
import 'cash_closing_reports_screen.dart';
import 'order_details_screen.dart';

/// Открывает `OrderDetailsScreen` по `orderId` (для кликабельных номеров `MS-...`).
Future<void> openOrderDetailsById(
  BuildContext context,
  String orderId,
) async {
  final cleanId = orderId.trim();
  if (cleanId.isEmpty) return;
  try {
    final doc = await FirebaseFirestore.instance
        .collection('orders')
        .doc(cleanId)
        .get();
    if (!context.mounted) return;
    if (!doc.exists || doc.data() == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Заказ не найден в базе данных')),
      );
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => OrderDetailsScreen(
          orderId: doc.id,
          orderData: doc.data()!,
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось открыть заказ: $e')),
      );
    }
  }
}

/// Диалог закрытия Общей кассы (вызывается строго из `GeneralCashScreen`).
/// Без автозаполнения суммы — владелец сам видит чистый остаток и распределяет
/// между Сейфом и Личными расходами. Поддерживает также закрытие при 0 TMT
/// (например, выходной день или нулевой остаток после всех переводов).
Future<bool> showCloseGeneralCashDialog({
  required BuildContext context,
  required double currentDailyCash,
  required String staffPhone,
  required String staffName,
}) async {
  if (currentDailyCash < -0.009) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Остаток Общей кассы отрицательный — закрытие невозможно'),
        backgroundColor: Colors.red,
      ),
    );
    return false;
  }

  final double safeDailyCash =
      currentDailyCash > 0.009 ? roundCashAmount(currentDailyCash) : 0.0;
  final toSafeCtrl = TextEditingController(text: '0');
  final commentCtrl = TextEditingController();
  bool isSaving = false;
  bool didClose = false;
  String? errorText;

  String friendlyErr(Object e) {
    if (e is CashWalletException) return e.message;
    if (e is FirebaseException) {
      return 'Ошибка операции: ${e.message ?? e.code}';
    }
    return e.toString().replaceFirst('Exception: ', '');
  }

  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => SafeArea(
      child: StatefulBuilder(
        builder: (dCtx, setDlgState) {
          final c = dCtx.appColors;
          final double rawToSafe =
              safeDailyCash > 0.009 ? parseOrderAmount(toSafeCtrl.text) : 0.0;
          final bool isNegative = rawToSafe < 0;
          final bool isOver = rawToSafe > safeDailyCash + 0.009;
          final double validToSafe =
              (isNegative || isOver) ? 0.0 : roundCashAmount(rawToSafe);
          double personalExpenses =
              roundCashAmount(safeDailyCash - validToSafe);
          if (personalExpenses < 0.01) personalExpenses = 0.0;
          final bool canSubmit = !isSaving && !isNegative && !isOver;

          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.assignment_turned_in_outlined, color: c.warning),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Закрыть кассу',
                    style: AppTheme.displayStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.success.withOpacity(0.10),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.success.withOpacity(0.45)),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Остаток Общей кассы:',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
                          ),
                          Text(
                            '${formatCashAmount(safeDailyCash)} TMT',
                            style: AppTheme.displayStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: c.success,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    if (safeDailyCash > 0.009) ...[
                      TextField(
                        controller: toSafeCtrl,
                        enabled: !isSaving,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (_) => setDlgState(() => errorText = null),
                        decoration: InputDecoration(
                          labelText: 'Перевести в сейф (TMT)',
                          helperText:
                              'От 0 до ${formatCashAmount(safeDailyCash)} TMT',
                          prefixIcon:
                              const Icon(Icons.account_balance_outlined),
                          suffixIcon: TextButton(
                            onPressed: isSaving
                                ? null
                                : () => setDlgState(() {
                                      toSafeCtrl.text =
                                          formatCashAmount(safeDailyCash);
                                      errorText = null;
                                    }),
                            child: const Text(
                              'Всё',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                          errorText: isOver
                              ? 'Не больше остатка (${formatCashAmount(safeDailyCash)} TMT)'
                              : (isNegative
                                  ? 'Сумма не может быть отрицательной'
                                  : null),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.person_outline_rounded,
                              size: 18,
                              color: c.warning,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Остаток → Личные расходы: ${formatCashAmount(isOver ? 0.0 : personalExpenses)} TMT',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: c.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else ...[
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border),
                        ),
                        child: Text(
                          'Остаток наличных — 0 TMT. Смена будет закрыта, счётчики смены сбросятся и сформируется Z-отчёт за день.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: commentCtrl,
                      enabled: !isSaving,
                      style: TextStyle(color: c.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'Комментарий (необязательно)',
                        prefixIcon: Icon(Icons.edit_note_rounded),
                      ),
                    ),
                    if (errorText != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        errorText!,
                        style: TextStyle(
                          color: c.danger,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(ctx),
                child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: c.warning,
                  foregroundColor: Colors.white,
                ),
                onPressed: !canSubmit
                    ? null
                    : () async {
                        setDlgState(() {
                          errorText = null;
                          isSaving = true;
                        });
                        try {
                          await performDailyEncashment(
                            db: FirebaseFirestore.instance,
                            toSafe: validToSafe,
                            withdrawn: personalExpenses,
                            comment: commentCtrl.text.trim(),
                            staffPhone: staffPhone,
                            staffName: staffName,
                          );
                          didClose = true;
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  safeDailyCash > 0.009
                                      ? 'Касса закрыта и Z-отчёт сохранён! В сейф: ${formatCashAmount(validToSafe)} TMT • Личные расходы: ${formatCashAmount(personalExpenses)} TMT'
                                      : 'Смена закрыта и Z-отчёт сохранён!',
                                ),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        } catch (e) {
                          setDlgState(() {
                            isSaving = false;
                            errorText = friendlyErr(e);
                          });
                        }
                      },
                icon: isSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_circle_outline, size: 18),
                label: const Text('Провести закрытие'),
              ),
            ],
          );
        },
      ),
    ),
  );

  toSafeCtrl.dispose();
  commentCtrl.dispose();
  return didClose;
}

/// Единая карточка операции для ленты истории (Касса / Общая касса / Сейф).
Widget buildSharedCashOperationTile(
  BuildContext context,
  Map<String, dynamic> op, {
  bool isCashlessView = false,
  bool forSafeView = false,
}) {
  final c = context.appColors;
  final String type = (op['type'] ?? '').toString();
  final String wallet = (op['wallet'] ?? '').toString();
  final String toWallet = (op['to_wallet'] ?? '').toString();
  final String walletLabel = (op['wallet_label'] ?? '').toString().trim();
  final String method =
      CashPaymentMethod.normalize(op['payment_method']?.toString());
  final String direction = (op['direction'] ?? 'in').toString();
  final double amount = roundCashAmount(parseOrderAmount(op['amount']));
  final bool isIncomingEnvelopeTransferInSafe = forSafeView &&
      wallet != CashWalletType.safeCash &&
      toWallet == CashWalletType.safeCash;
  final double delta = isIncomingEnvelopeTransferInSafe
      ? amount
      : roundCashAmount(parseOrderAmount(op['delta']));
  final double before = isIncomingEnvelopeTransferInSafe
      ? roundCashAmount(parseOrderAmount(op['safe_balance_before']))
      : roundCashAmount(parseOrderAmount(op['balance_before']));
  final double after = isIncomingEnvelopeTransferInSafe
      ? roundCashAmount(parseOrderAmount(op['safe_balance_after']))
      : roundCashAmount(parseOrderAmount(op['balance_after']));
  final String rawComment = (op['comment'] ?? '').toString().trim();
  final String byName = (op['created_by_name'] ?? 'Сотрудник').toString();
  final String masterName = (op['master_name'] ?? '').toString().trim();
  final String debtOwnerName = (op['debt_owner_name'] ?? '').toString().trim();
  final String orderId = (op['order_id'] ?? '').toString().trim();
  final String orderNum = (op['order_number_label'] ?? '').toString().trim();
  final ts = op['created_at'] as Timestamp?;
  final String dateStr = ts != null
      ? DateFormat('dd.MM.yyyy HH:mm').format(ts.toDate())
      : 'сейчас';

  // Для операций погашения долга: убираем имя клиента и показываем «Мастер: [Имя]»
  String comment = rawComment;
  if (type == CashOperationType.debtPayment) {
    final String ownerLabel =
        debtOwnerName.isNotEmpty ? debtOwnerName : masterName;
    if (orderNum.isNotEmpty || ownerLabel.isNotEmpty) {
      comment =
          'Погашение долга${orderNum.isNotEmpty ? ' ($orderNum)' : ''}${ownerLabel.isNotEmpty ? ' • Мастер: $ownerLabel' : ''}';
    }
  }

  final bool isPositive = isCashlessView
      ? true
      : (delta > 0.009 || (delta == 0 && direction == 'in'));
  final Color amountColor = isCashlessView
      ? c.accentText
      : (delta == 0
          ? c.textSecondary
          : (isPositive ? c.success : c.danger));

  IconData opIcon;
  switch (type) {
    case CashOperationType.income:
      opIcon = Icons.add_circle_outline_rounded;
      break;
    case CashOperationType.expense:
      opIcon = Icons.remove_circle_outline_rounded;
      break;
    case CashOperationType.orderPayment:
      opIcon = Icons.receipt_long_outlined;
      break;
    case CashOperationType.debtPayment:
      opIcon = Icons.payments_outlined;
      break;
    case CashOperationType.transfer:
      opIcon = Icons.swap_horiz_rounded;
      break;
    case CashOperationType.settleField:
      opIcon = Icons.handshake_outlined;
      break;
    case CashOperationType.encashment:
      opIcon = Icons.assignment_turned_in_outlined;
      break;
    case CashOperationType.safeInit:
      opIcon = Icons.account_balance_outlined;
      break;
    case CashOperationType.safeRefundableExpense:
      opIcon = Icons.assignment_return_outlined;
      break;
    case CashOperationType.safeRefundReturn:
      opIcon = Icons.assignment_returned_outlined;
      break;
    case CashOperationType.safeEnvelopeSpend:
    case CashOperationType.safeEnvelopeTransfer:
      opIcon = Icons.folder_special_outlined;
      break;
    case CashOperationType.safeBillPayment:
      opIcon = Icons.calendar_month_outlined;
      break;
    default:
      opIcon = Icons.monetization_on_outlined;
  }

  final String signPrefix = isCashlessView
      ? '+'
      : (delta > 0.009 ? '+' : (delta < -0.009 ? '-' : ''));
  final String opDeltaStr = '$signPrefix${formatCashAmount(amount)} TMT';

  return Card(
    elevation: 0,
    margin: const EdgeInsets.only(bottom: 8),
    color: c.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: c.border, width: 1),
    ),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: amountColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(opIcon, color: amountColor, size: 19),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          CashOperationType.label(
                            type,
                            masterName: masterName,
                          ),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                            color: c.textPrimary,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: c.surfaceSubtle,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: c.border),
                          ),
                          child: Text(
                            walletLabel.isNotEmpty
                                ? walletLabel
                                : CashWalletType.label(
                                    wallet,
                                    paymentMethod: method,
                                  ),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: c.textSecondary,
                            ),
                          ),
                        ),
                        if (orderNum.isNotEmpty)
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: orderId.isNotEmpty
                                ? () => openOrderDetailsById(context, orderId)
                                : null,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: c.accent.withOpacity(0.14),
                                borderRadius: BorderRadius.circular(6),
                                border: orderId.isNotEmpty
                                    ? Border.all(
                                        color: c.accent.withOpacity(0.45),
                                      )
                                    : null,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    orderNum,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: c.accentText,
                                      decoration: orderId.isNotEmpty
                                          ? TextDecoration.underline
                                          : null,
                                    ),
                                  ),
                                  if (orderId.isNotEmpty) ...[
                                    const SizedBox(width: 2),
                                    Icon(
                                      Icons.open_in_new_rounded,
                                      size: 11,
                                      color: c.accentText,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (comment.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        comment,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: c.textPrimary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                opDeltaStr,
                style: AppTheme.displayStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: amountColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (!isCashlessView && wallet != CashWalletType.cashless)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: c.surfaceSubtle,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.trending_flat_rounded,
                    size: 16,
                    color: c.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Было: ${formatCashAmount(before)}  →  $opDeltaStr  →  Стало: ${formatCashAmount(after)} TMT',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Провёл: $byName',
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                dateStr,
                style: TextStyle(fontSize: 11.5, color: c.textSecondary),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// Строит сгруппированный по дням список виджетов истории операций.
List<Widget> buildGroupedCashHistoryList(
  BuildContext context,
  List<Map<String, dynamic>> ops, {
  bool forSafeView = false,
}) {
  final c = context.appColors;
  final List<Widget> widgets = [];
  String? lastDayKey;

  for (final op in ops) {
    final ts = op['created_at'] as Timestamp?;
    final DateTime dt = ts != null ? ts.toDate() : DateTime.now();
    final DateTime day = DateTime(dt.year, dt.month, dt.day);
    final String dayKey = '${day.year}-${day.month}-${day.day}';
    if (dayKey != lastDayKey) {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 8),
          child: Row(
            children: [
              Expanded(child: Divider(height: 1, color: c.border)),
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 10),
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
                decoration: BoxDecoration(
                  color: c.surfaceSubtle,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: c.border),
                ),
                child: Text(
                  formatCashHistoryDayHeader(day),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: c.textSecondary,
                  ),
                ),
              ),
              Expanded(child: Divider(height: 1, color: c.border)),
            ],
          ),
        ),
      );
      lastDayKey = dayKey;
    }
    widgets.add(
      buildSharedCashOperationTile(
        context,
        op,
        forSafeView: forSafeView,
      ),
    );
  }

  return widgets;
}

class _UnsettledMasterAlert {
  final String phone;
  final String name;
  final double balance;
  final int daysCount;

  const _UnsettledMasterAlert({
    required this.phone,
    required this.name,
    required this.balance,
    required this.daysCount,
  });
}

class _MasterReviewGroup {
  final String phone;
  final String name;
  final String? employeeDocId;
  final double defaultDailySalary;
  final bool isOwnerGroup;
  final List<EnrichedAnalyticsOrder> unreviewedOrders;
  final List<EnrichedAnalyticsOrder> pendingTransferOrders;

  const _MasterReviewGroup({
    required this.phone,
    required this.name,
    this.employeeDocId,
    required this.defaultDailySalary,
    required this.isOwnerGroup,
    required this.unreviewedOrders,
    required this.pendingTransferOrders,
  });
}

class GeneralCashScreen extends StatefulWidget {
  const GeneralCashScreen({super.key});

  @override
  State<GeneralCashScreen> createState() => _GeneralCashScreenState();
}

class _GeneralCashScreenState extends State<GeneralCashScreen> {
  String _myPhone = '';
  String _myName = 'Сотрудник';
  String _myRole = 'Исполнитель (Мастер)';
  List<dynamic> _myPermissions = [];
  bool _isLoadingRole = true;

  bool _isHistoryVisible = false;

  // Контроллеры блока разбора заказов
  final Map<String, TextEditingController> _costControllers = {};
  final Map<String, TextEditingController> _commissionControllers = {};
  final Map<String, TextEditingController> _clientBonusControllers = {};
  final Map<String, Set<String>> _selectedCatsByOrder = {};
  final Map<String, TextEditingController> _dailySalaryControllers = {};
  final Set<String> _savingOrderIds = {};
  final Set<String> _transferringMasterPhones = {};
  final Set<String> _busyRefundableIds = {};

  // Все стримы строго в initState() (0 новых составных индексов Firestore)
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _walletsStream;
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _safeConfigStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _refundablesStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _employeesStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _completedOrdersStream;
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _dictionaryStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _productsStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _shopCategoriesStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _shiftOpsStream;

  final Map<String, Stream<DocumentSnapshot<Map<String, dynamic>>>>
      _linkedOrderStreams = {};

  bool get _canViewFullCash =>
      canViewFullCashRegister(_myRole, _myPermissions);

  @override
  void initState() {
    super.initState();
    final db = FirebaseFirestore.instance;
    _walletsStream = cashWalletsDocRef(db).snapshots();
    _safeConfigStream = safeConfigDocRef(db).snapshots();
    _refundablesStream = safeRefundableExpensesColRef(db).snapshots();
    _employeesStream = db.collection('employees').snapshots();
    _completedOrdersStream = db
        .collection('orders')
        .where('status', isEqualTo: 'completed')
        .snapshots();
    _dictionaryStream = analyticsDictionaryDocRef(db).snapshots();
    _productsStream = db.collection('products').snapshots();
    _shopCategoriesStream = db.collection('shop_categories').snapshots();
    _shiftOpsStream = cashOperationsColRef(db)
        .orderBy('created_at', descending: true)
        .limit(300)
        .snapshots();
    _loadUserRole();
  }

  @override
  void dispose() {
    for (final ctrl in _costControllers.values) {
      ctrl.dispose();
    }
    for (final ctrl in _commissionControllers.values) {
      ctrl.dispose();
    }
    for (final ctrl in _clientBonusControllers.values) {
      ctrl.dispose();
    }
    for (final ctrl in _dailySalaryControllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> _getOrderStream(
    String orderId,
  ) {
    return _linkedOrderStreams.putIfAbsent(
      orderId,
      () => FirebaseFirestore.instance
          .collection('orders')
          .doc(orderId)
          .snapshots(),
    );
  }

  Future<void> _loadUserRole() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = (prefs.getString('employee_phone') ?? '').trim();
      String name = 'Сотрудник';
      String role = 'Исполнитель (Мастер)';
      List<dynamic> perms = [];

      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && doc.data() != null) {
          final data = doc.data()!;
          name = (data['name'] ?? 'Сотрудник').toString().trim();
          role = (data['role'] ?? 'Исполнитель (Мастер)').toString().trim();
          perms = (data['permissions'] as List<dynamic>?) ?? [];
        }
      }

      if (mounted) {
        setState(() {
          _myPhone = normalizeCashMasterPhone(phone);
          _myName = name.isNotEmpty ? name : 'Сотрудник';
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

  String _friendlyError(Object e) {
    if (e is CashWalletException) return e.message;
    if (e is FirebaseException) {
      return 'Ошибка операции: ${e.message ?? e.code}';
    }
    return e.toString().replaceFirst('Exception: ', '');
  }

  // ==================== ШТОРКИ [ПОДРОБНЕЕ] ПО СТРОКАМ СВОДКИ ====================
  void _showBreakdownDetailsSheet({
    required String title,
    required double total,
    required Color accentColor,
    required String signPrefix,
    required List<Map<String, dynamic>> items,
    required Widget Function(BuildContext sheetCtx, Map<String, dynamic> item)
        itemBuilder,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final c = ctx.appColors;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.75,
              ),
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
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: AppTheme.displayStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '$signPrefix${formatCashAmount(total)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: accentColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      child: Center(
                        child: Text(
                          'Подробных записей нет.',
                          style: TextStyle(color: c.textSecondary),
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) => itemBuilder(ctx, items[idx]),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSummaryRow({
    required String label,
    required double amount,
    required String signPrefix,
    required Color amountColor,
    VoidCallback? onDetailsTap,
  }) {
    final c = context.appColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
                if (onDetailsTap != null)
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: onDetailsTap,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: c.accent.withOpacity(0.11),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: c.accent.withOpacity(0.35),
                        ),
                      ),
                      child: Text(
                        'Подробнее',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: c.accentText,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$signPrefix${formatCashAmount(amount)} TMT',
            style: AppTheme.displayStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: amountColor,
            ),
          ),
        ],
      ),
    );
  }

  // ==================== ДЕЙСТВИЯ ПО БЛОКУ «ВОЗВРАТ В СЕЙФ» ====================
  Future<void> _showReturnFromGeneralCashDialog({
    required SafeRefundableExpense expense,
    required double currentDailyCash,
  }) async {
    final double remaining = expense.remainingAmount;
    if (remaining <= 0.009) return;

    final double dailyAvail =
        currentDailyCash > 0 ? currentDailyCash : 0.0;
    double initialAmt = remaining;
    if (dailyAvail > 0.009 && initialAmt > dailyAvail) {
      initialAmt = dailyAvail;
    }

    final amountCtrl = TextEditingController(
      text: initialAmt > 0.009 ? formatCashAmount(initialAmt) : '',
    );
    final commentCtrl = TextEditingController();
    bool isSaving = false;
    String? errorText;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            final double entered = parseOrderAmount(amountCtrl.text);
            final bool overRem = entered > remaining + 0.009;
            final bool overDaily = entered > dailyAvail + 0.009;
            final bool dailyEmpty = dailyAvail <= 0.009;

            String? fieldError;
            if (overRem) {
              fieldError =
                  'Не больше остатка (${formatCashAmount(remaining)} TMT)';
            } else if (overDaily) {
              fieldError =
                  'В Общей кассе доступно только ${formatCashAmount(dailyAvail)} TMT';
            }

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.assignment_returned_outlined, color: c.success),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Вернуть в Сейф',
                      style: AppTheme.displayStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (expense.linkedOrderNumber != null &&
                                expense.linkedOrderNumber!.isNotEmpty) ...[
                              Text(
                                'Заказ ${expense.linkedOrderNumber}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: c.accentText,
                                ),
                              ),
                              const SizedBox(height: 2),
                            ],
                            Text(
                              expense.comment.isNotEmpty
                                  ? expense.comment
                                  : 'Возвратный расход',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Остаток возврата: ${formatCashAmount(remaining)} TMT  •  В Общей кассе: ${formatCashAmount(dailyAvail)} TMT',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: c.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: amountCtrl,
                        enabled: !isSaving,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (_) => setDlgState(() => errorText = null),
                        decoration: InputDecoration(
                          labelText: 'Сумма возврата (TMT) *',
                          helperText:
                              'Полный или частичный возврат из Общей кассы в Сейф',
                          errorText: fieldError,
                          prefixIcon:
                              Icon(Icons.payments_outlined, color: c.success),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: commentCtrl,
                        enabled: !isSaving,
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Комментарий (необязательно)',
                          prefixIcon: Icon(Icons.edit_note_rounded),
                        ),
                      ),
                      if (dailyEmpty && errorText == null) ...[
                        const SizedBox(height: 10),
                        Text(
                          'В Общей кассе 0 TMT — недостаточно наличных. Если возврат позже, нажмите «Отложить».',
                          style: TextStyle(
                            color: c.danger,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      if (errorText != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          errorText!,
                          style: TextStyle(
                            color: c.danger,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isSaving ? null : () => Navigator.pop(ctx),
                  child:
                      Text('Отмена', style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.success,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving || overRem || overDaily || dailyEmpty)
                      ? null
                      : () async {
                          final amt = parseOrderAmount(amountCtrl.text);
                          if (amt <= 0) {
                            setDlgState(
                                () => errorText = 'Введите сумму больше 0 TMT');
                            return;
                          }
                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            await returnSafeRefundableExpense(
                              db: FirebaseFirestore.instance,
                              expenseId: expense.id,
                              amount: amt,
                              fromDailyCash: true,
                              comment: commentCtrl.text.trim(),
                              staffPhone: _myPhone,
                              staffName: _myName,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              final bool wasPartial = amt < remaining - 0.009;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    wasPartial
                                        ? 'Возвращено ${formatCashAmount(amt)} TMT в Сейф. Остаток можно вернуть сейчас или нажать «Отложить».'
                                        : 'Переведено из Общей кассы в Сейф: ${formatCashAmount(amt)} TMT',
                                  ),
                                  backgroundColor: Colors.green,
                                ),
                              );
                            }
                          } catch (e) {
                            setDlgState(() {
                              isSaving = false;
                              errorText = _friendlyError(e);
                            });
                          }
                        },
                  icon: isSaving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.check_rounded, size: 18),
                  label: const Text('ВЕРНУТЬ'),
                ),
              ],
            );
          },
        ),
      ),
    );

    amountCtrl.dispose();
    commentCtrl.dispose();
  }

  Future<void> _postponeRefundable({
    required SafeRefundableExpense expense,
    required String shiftMarker,
  }) async {
    setState(() => _busyRefundableIds.add(expense.id));
    try {
      await postponeSafeRefundableExpense(
        db: FirebaseFirestore.instance,
        expenseId: expense.id,
        shiftMarker: shiftMarker,
        staffPhone: _myPhone,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Возврат отложен на следующую смену — блокировка закрытия для этой смены снята.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_friendlyError(e)),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyRefundableIds.remove(expense.id));
      }
    }
  }

  Future<void> _confirmIrrevocableRefundable(
    SafeRefundableExpense expense,
  ) async {
    final c = context.appColors;
    final commentCtrl = TextEditingController();
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: AlertDialog(
          title: const Text('Закрыть как безвозвратный?'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Запись «${expense.comment.isNotEmpty ? expense.comment : 'Возвратный расход'}» (${formatCashAmount(expense.remainingAmount)} TMT) будет закрыта и убрана из «Ожидают возврата».\n\nНаличные из Общей кассы в Сейф переводиться НЕ будут (например, если оплата прошла перечислением).',
                  style: TextStyle(fontSize: 13, color: c.textPrimary),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: commentCtrl,
                  style: TextStyle(color: c.textPrimary),
                  decoration: const InputDecoration(
                    labelText: 'Причина / комментарий (необязательно)',
                    hintText: 'Например: оплата перечислением',
                    prefixIcon: Icon(Icons.edit_note_rounded),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Безвозвратный'),
            ),
          ],
        ),
      ),
    );

    final String note = commentCtrl.text.trim();
    commentCtrl.dispose();
    if (confirmed != true) return;

    setState(() => _busyRefundableIds.add(expense.id));
    try {
      await closeSafeRefundableAsIrrevocable(
        db: FirebaseFirestore.instance,
        expenseId: expense.id,
        comment: note,
        staffPhone: _myPhone,
        staffName: _myName,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Запись закрыта как безвозвратный расход'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_friendlyError(e)),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyRefundableIds.remove(expense.id));
      }
    }
  }

  // ==================== ХЕЛПЕРЫ БЛОКА РАЗБОРА ЗАКАЗОВ ====================
  TextEditingController _costControllerFor(
    EnrichedAnalyticsOrder order,
    double autoSuggestedCost,
  ) {
    return _costControllers.putIfAbsent(order.orderId, () {
      final hasExplicitCost = order.data['cost_price'] != null ||
          order.data['cost_price_confirmed'] == true;
      final double initCost = hasExplicitCost
          ? order.costPrice
          : (autoSuggestedCost > 0.009 ? autoSuggestedCost : 0.0);
      return TextEditingController(
        text: (initCost > 0.009 || hasExplicitCost)
            ? formatCashAmount(initCost)
            : '',
      );
    });
  }

  TextEditingController _commissionControllerFor(
    EnrichedAnalyticsOrder order, {
    required bool isDebtFollowup,
  }) {
    final String key =
        '${order.orderId}_${isDebtFollowup ? 'debt' : 'init'}';
    return _commissionControllers.putIfAbsent(key, () {
      if (isDebtFollowup) {
        // При погашении долга вводим ДОПОЛНИТЕЛЬНОЕ начисление (прибавляется к ранее начисленному)
        return TextEditingController(text: '');
      }
      final double existing = roundCashAmount(
        parseOrderAmount(order.data['master_commission_amount']),
      );
      return TextEditingController(
        text: existing > 0.009 ? formatCashAmount(existing) : '',
      );
    });
  }

  TextEditingController _clientBonusControllerFor(
    EnrichedAnalyticsOrder order, {
    required bool isDebtFollowup,
  }) {
    final String key =
        '${order.orderId}_${isDebtFollowup ? 'debt' : 'init'}';
    return _clientBonusControllers.putIfAbsent(
      key,
      () => TextEditingController(text: ''),
    );
  }

  Set<String> _selectedCatsFor(EnrichedAnalyticsOrder order) {
    return _selectedCatsByOrder.putIfAbsent(
      order.orderId,
      () => order.categories.where((c) => c != kUncategorizedLabel).toSet(),
    );
  }

  TextEditingController _dailySalaryControllerFor(
    String masterPhone,
    double defaultDailySalary,
  ) {
    return _dailySalaryControllers.putIfAbsent(
      masterPhone,
      () => TextEditingController(
        text: defaultDailySalary > 0.009
            ? formatCashAmount(defaultDailySalary)
            : '0',
      ),
    );
  }

  double _computeAutoSuggestedCost({
    required EnrichedAnalyticsOrder order,
    required Map<String, double> productPurchaseById,
    required Map<String, double> linkedRefundCostByOrderId,
  }) {
    double storeCost = 0.0;
    if (order.isStore) {
      final rawItems = order.data['store_items'];
      if (rawItems is List) {
        for (final item in rawItems) {
          if (item is! Map) continue;
          final m = Map<String, dynamic>.from(item);
          final int qty = math.max(1, ((m['quantity'] ?? 1) as num).toInt());
          final String pid = (m['product_id'] ?? '').toString().trim();
          double unitPurchase =
              pid.isNotEmpty ? (productPurchaseById[pid] ?? 0.0) : 0.0;
          if (unitPurchase <= 0.009) {
            unitPurchase = parseStorePrice(m['purchase_price']);
          }
          if (unitPurchase > 0.009) {
            storeCost += unitPurchase * qty;
          }
        }
      }
    }
    final double safeRefundCost =
        linkedRefundCostByOrderId[order.orderId] ?? 0.0;
    return roundCashAmount(storeCost + safeRefundCost);
  }

  String _formatWorkSummary(Map<String, dynamic> data, bool isStore) {
    final String job = (data['job_details'] ?? '').toString().trim();
    if (job.isNotEmpty) return job;
    if (isStore) {
      final rawItems = data['store_items'];
      if (rawItems is List && rawItems.isNotEmpty) {
        final names = rawItems
            .whereType<Map>()
            .map((m) => (m['name'] ?? m['title'] ?? '').toString().trim())
            .where((s) => s.isNotEmpty)
            .toList();
        if (names.isNotEmpty) return names.join(', ');
      }
      return 'Заказ из магазина';
    }
    final String fallback =
        (data['problem'] ?? data['device_type'] ?? '').toString().trim();
    return fallback.isNotEmpty ? fallback : 'Без описания работ';
  }

  String _orderLabel(EnrichedAnalyticsOrder order) {
    final String docNum = (order.data['doc_number'] ?? '').toString().trim();
    if (docNum.isNotEmpty) return docNum;
    return order.orderId.length > 6
        ? '#${order.orderId.substring(0, 6).toUpperCase()}'
        : '#${order.orderId.toUpperCase()}';
  }

  double _pendingCommissionOfOrder(Map<String, dynamic> data) {
    if (data['commission_pending_transfer_amount'] != null) {
      return roundCashAmount(
        math.max(
          0.0,
          parseOrderAmount(data['commission_pending_transfer_amount']),
        ),
      );
    }
    return roundCashAmount(
      math.max(0.0, parseOrderAmount(data['master_commission_amount'])),
    );
  }

  Future<void> _saveOrderReview({
    required EnrichedAnalyticsOrder order,
    required bool isOwnerOrder,
    required String masterPhone,
    required String masterName,
    required double defaultDailySalary,
    required double autoSuggestedCost,
    required bool isDebtFollowup,
  }) async {
    final selectedCats = _selectedCatsFor(order);
    if (selectedCats.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Выберите хотя бы одну категорию для заказа'),
          backgroundColor: context.appColors.warning,
        ),
      );
      return;
    }

    final costCtrl = _costControllerFor(order, autoSuggestedCost);
    final rawCost = costCtrl.text.trim();
    final double parsedCost = rawCost.isEmpty
        ? 0.0
        : roundCashAmount(math.max(0.0, parseOrderAmount(rawCost)));

    double enteredCommission = 0.0;
    if (!isOwnerOrder) {
      final commCtrl = _commissionControllerFor(
        order,
        isDebtFollowup: isDebtFollowup,
      );
      final rawComm = commCtrl.text.trim();
      enteredCommission = rawComm.isEmpty
          ? 0.0
          : roundCashAmount(math.max(0.0, parseOrderAmount(rawComm)));
    }

    final bonusCtrl = _clientBonusControllerFor(
      order,
      isDebtFollowup: isDebtFollowup,
    );
    final String rawBonusDigits =
        bonusCtrl.text.trim().replaceAll(RegExp(r'\D'), '');
    final int enteredClientBonus =
        rawBonusDigits.isEmpty ? 0 : (int.tryParse(rawBonusDigits) ?? 0);
    final String orderClientPhone =
        (order.data['phone'] ?? order.data['client_phone'] ?? '')
            .toString()
            .trim();
    final String orderClientName =
        (order.data['client_name'] ?? '').toString().trim();

    if (enteredClientBonus > 0 && orderClientPhone.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Невозможно начислить бонус: у заказа не указан телефон клиента',
          ),
          backgroundColor: context.appColors.warning,
        ),
      );
      return;
    }

    setState(() => _savingOrderIds.add(order.orderId));
    try {
      final Map<String, dynamic> updatePayload = {
        'analytics_categories': selectedCats.toList(),
        'cost_price': parsedCost,
        'cost_price_missing': false,
        'cost_price_confirmed': true,
        'cost_updated_by': _myName,
        'cost_updated_at': FieldValue.serverTimestamp(),
        'review_completed': true,
        'reviewed_at': FieldValue.serverTimestamp(),
        'reviewed_by': _myName,
        'debt_review_pending': false,
        'last_debt_payment_amount': 0.0,
      };

      if (!isOwnerOrder) {
        if (isDebtFollowup) {
          final double prevComm = roundCashAmount(
            math.max(
              0.0,
              parseOrderAmount(order.data['master_commission_amount']),
            ),
          );
          final double newTotalComm =
              roundCashAmount(prevComm + enteredCommission);
          final bool wasAlreadyTransferred =
              order.data['commission_transferred'] == true;
          final double prevPending = wasAlreadyTransferred
              ? 0.0
              : _pendingCommissionOfOrder(order.data);
          final double newPending =
              roundCashAmount(prevPending + enteredCommission);
          final bool keepPendingForAccrual =
              newPending > 0.009 || (!wasAlreadyTransferred && defaultDailySalary > 0.009);

          updatePayload['master_commission_amount'] = newTotalComm;
          updatePayload['commission_pending_transfer_amount'] = newPending;
          updatePayload['commission_owner_phone'] = masterPhone;
          updatePayload['commission_owner_name'] = masterName;
          updatePayload['commission_transferred'] = !keepPendingForAccrual;
          updatePayload['debt_reviewed_at'] = FieldValue.serverTimestamp();
        } else {
          final bool keepPendingForAccrual =
              enteredCommission > 0.009 || defaultDailySalary > 0.009;
          updatePayload['master_commission_amount'] = enteredCommission;
          updatePayload['commission_pending_transfer_amount'] =
              enteredCommission;
          updatePayload['commission_owner_phone'] = masterPhone;
          updatePayload['commission_owner_name'] = masterName;
          updatePayload['commission_transferred'] = !keepPendingForAccrual;
        }
      }

      final int awardedBonus = await saveOrderReviewWithClientBonus(
        db: FirebaseFirestore.instance,
        orderId: order.orderId,
        orderUpdatePayload: updatePayload,
        orderLabel: _orderLabel(order),
        rawClientPhone: orderClientPhone,
        clientName: orderClientName,
        clientBonusToAward: enteredClientBonus,
        awardedBy: _myName,
      );

      // Сбрасываем контроллеры после сохранения, чтобы при повторном разборе поля снова были пустыми
      if (isDebtFollowup) {
        final ctrl = _commissionControllers.remove('${order.orderId}_debt');
        ctrl?.dispose();
      }
      final bCtrl = _clientBonusControllers.remove(
        '${order.orderId}_${isDebtFollowup ? 'debt' : 'init'}',
      );
      bCtrl?.dispose();

      if (mounted) {
        final String bonusNote = awardedBonus > 0
            ? ' • Клиенту начислено +$awardedBonus TMT бонусов'
            : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              (isDebtFollowup
                      ? 'Погашение долга по ${_orderLabel(order)} разобрано и начисление обновлено'
                      : 'Заказ ${_orderLabel(order)} разобран и сохранён') +
                  bonusNote,
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка сохранения: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _savingOrderIds.remove(order.orderId));
      }
    }
  }

  Future<void> _dismissZeroAccrualOrders(_MasterReviewGroup group) async {
    if (group.pendingTransferOrders.isEmpty) return;
    setState(() => _transferringMasterPhones.add(group.phone));
    try {
      final batch = FirebaseFirestore.instance.batch();
      for (final o in group.pendingTransferOrders) {
        batch.update(
          FirebaseFirestore.instance.collection('orders').doc(o.orderId),
          {
            'commission_transferred': true,
            'commission_pending_transfer_amount': 0.0,
          },
        );
      }
      await batch.commit();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _transferringMasterPhones.remove(group.phone));
      }
    }
  }

  Future<void> _transferMasterAccrual({
    required _MasterReviewGroup group,
    required double ordersCommissionTotal,
    required double dailySalary,
    required bool fromDailyCash,
  }) async {
    final double total = roundCashAmount(ordersCommissionTotal + dailySalary);
    if (total <= 0.009) return;

    setState(() => _transferringMasterPhones.add(group.phone));
    try {
      await transferMasterAccrualToSafeEnvelope(
        db: FirebaseFirestore.instance,
        masterPhone: group.phone,
        masterName: group.name,
        employeeDocId: group.employeeDocId,
        ordersCommissionTotal: ordersCommissionTotal,
        dailySalary: dailySalary,
        orderIds: group.pendingTransferOrders.map((o) => o.orderId).toList(),
        fromDailyCash: fromDailyCash,
        staffPhone: _myPhone,
        staffName: _myName,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              fromDailyCash
                  ? 'Переведено ${formatCashAmount(total)} TMT в конверт «Зарплата • ${group.name}» в Сейфе!'
                  : 'Забронировано ${formatCashAmount(total)} TMT из Сейфа в конверт «Зарплата • ${group.name}»!',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is CashWalletException
                  ? e.message
                  : 'Ошибка перевода начисления: $e',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _transferringMasterPhones.remove(group.phone));
      }
    }
  }

  // ==================== ОБРАБОТКА НАЖАТИЯ «ЗАКРЫТЬ КАССУ» ====================
  Future<void> _handleCloseCashTap({
    required double currentDailyCash,
    required List<String> unaccruedMasterNames,
  }) async {
    if (unaccruedMasterNames.isNotEmpty) {
      final c = context.appColors;
      final bool? proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => SafeArea(
          child: AlertDialog(
            title: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: c.warning),
                const SizedBox(width: 8),
                const Expanded(child: Text('Начисления мастерам')),
              ],
            ),
            content: Text(
              'Мастерам не начислены / не переведены проценты с окладом (${unaccruedMasterNames.join(', ')}). Продолжить закрытие кассы?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Нет'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: c.warning,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Да, закрыть'),
              ),
            ],
          ),
        ),
      );
      if (proceed != true || !mounted) return;
    }

    await showCloseGeneralCashDialog(
      context: context,
      currentDailyCash: currentDailyCash,
      staffPhone: _myPhone,
      staffName: _myName,
    );
  }

  // ==================== КАРТОЧКА ОДНОГО ВОЗВРАТА В СЕЙФ ====================
  Widget _buildRefundableActionCard({
    required SafeRefundableExpense expense,
    required CashWalletsState wallets,
    required String shiftMarker,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool isPostponed = expense.isPostponedForShift(shiftMarker);
    final bool isBusy = _busyRefundableIds.contains(expense.id);
    final String dateStr = expense.createdAt != null
        ? DateFormat('dd.MM.yyyy HH:mm').format(expense.createdAt!.toDate())
        : 'сейчас';
    final bool hasPartial = expense.returnedAmount > 0.009;
    final Color borderColor =
        isPostponed ? c.border : c.warning.withOpacity(0.6);

    Widget buildOrderPaymentHint() {
      if (!expense.hasLinkedOrder) return const SizedBox.shrink();
      return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: _getOrderStream(expense.linkedOrderId!),
        builder: (context, orderSnap) {
          if (!orderSnap.hasData ||
              !orderSnap.data!.exists ||
              orderSnap.data!.data() == null) {
            return const SizedBox.shrink();
          }
          final d = orderSnap.data!.data()!;
          final double paid = getOrderPaidCash(d);
          final double debt = getOrderDebt(d);
          final String method =
              CashPaymentMethod.normalize(d['payment_method']?.toString());
          String hint;
          Color hintColor;
          if (d['status'] != 'completed') {
            hint = 'Заказ ещё не завершён';
            hintColor = c.textSecondary;
          } else if (paid <= 0.009 && debt > 0.009) {
            hint = 'Заказ закрыт в долг (оплачено 0 TMT)';
            hintColor = c.danger;
          } else if (!CashPaymentMethod.isCash(method)) {
            hint = 'Заказ оплачен безналом ($method)';
            hintColor = c.accentText;
          } else if (debt > 0.009) {
            hint = 'Частичная оплата заказа (${formatCashAmount(paid)} TMT)';
            hintColor = c.warning;
          } else {
            hint = 'Заказ оплачен (${formatCashAmount(paid)} TMT)';
            hintColor = c.success;
          }
          return Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              hint,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: hintColor,
              ),
            ),
          );
        },
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isPostponed
            ? c.surfaceSubtle
            : Color.alphaBlend(
                c.warning.withOpacity(isDark ? 0.13 : 0.06),
                c.surface,
              ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: isPostponed ? 1.0 : 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (expense.recipientLabel != null &&
                            expense.recipientLabel!.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: c.warning.withOpacity(0.16),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              expense.recipientLabel!,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.warning,
                              ),
                            ),
                          ),
                        if (expense.hasLinkedOrder)
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () => openOrderDetailsById(
                              context,
                              expense.linkedOrderId!,
                            ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: c.accent.withOpacity(0.14),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: c.accent.withOpacity(0.45),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    expense.linkedOrderNumber != null &&
                                            expense
                                                .linkedOrderNumber!.isNotEmpty
                                        ? expense.linkedOrderNumber!
                                        : 'Заказ',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: c.accentText,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Icon(
                                    Icons.open_in_new_rounded,
                                    size: 11,
                                    color: c.accentText,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (isPostponed)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: c.success.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: c.success.withOpacity(0.45),
                              ),
                            ),
                            child: Text(
                              'Отложено на след. смену',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.success,
                              ),
                            ),
                          ),
                        Text(
                          dateStr,
                          style: TextStyle(
                            fontSize: 11,
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      expense.comment.isNotEmpty
                          ? expense.comment
                          : 'Возвратный расход из Сейфа',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    buildOrderPaymentHint(),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${formatCashAmount(expense.remainingAmount)} TMT',
                    style: AppTheme.displayStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: isPostponed ? c.textSecondary : c.warning,
                    ),
                  ),
                  if (hasPartial)
                    Text(
                      'из ${formatCashAmount(expense.amount)}',
                      style: TextStyle(
                        fontSize: 11,
                        color: c.textSecondary,
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: c.success,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                ),
                onPressed: isBusy
                    ? null
                    : () => _showReturnFromGeneralCashDialog(
                          expense: expense,
                          currentDailyCash: wallets.dailyCash,
                        ),
                icon: const Icon(Icons.account_balance_outlined, size: 15),
                label: const FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    'Вернуть в Сейф',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor:
                      isPostponed ? c.success : c.warning,
                  side: BorderSide(
                    color: (isPostponed ? c.success : c.warning)
                        .withOpacity(0.65),
                  ),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                ),
                onPressed: (isBusy || isPostponed)
                    ? null
                    : () => _postponeRefundable(
                          expense: expense,
                          shiftMarker: shiftMarker,
                        ),
                icon: Icon(
                  isPostponed
                      ? Icons.check_circle_outline_rounded
                      : Icons.schedule_rounded,
                  size: 15,
                ),
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    isPostponed ? 'Отложено ✓' : 'Отложить',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.danger,
                  side: BorderSide(color: c.danger.withOpacity(0.55)),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                ),
                onPressed: isBusy
                    ? null
                    : () => _confirmIrrevocableRefundable(expense),
                icon: const Icon(Icons.block_rounded, size: 15),
                label: const FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    'Безвозвратный',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Общая касса'),
        actions: [
          if (!_isLoadingRole && _canViewFullCash)
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: c.accentText,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const CashClosingReportsScreen(),
                  ),
                );
              },
              icon: const Icon(Icons.receipt_long_outlined, size: 19),
              label: const Text(
                'Z-отчёты',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: _isLoadingRole
            ? Center(child: CircularProgressIndicator(color: c.accent))
            : !_canViewFullCash
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Доступ к Общей кассе есть только у Владельца и сотрудников с правом управления финансами.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 15, color: c.textSecondary),
                      ),
                    ),
                  )
                : ResponsiveBody(
                    preset: ResponsivePreset.details,
                    child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                      stream: _walletsStream,
                      builder: (context, walletsSnap) {
                        return StreamBuilder<
                            DocumentSnapshot<Map<String, dynamic>>>(
                          stream: _safeConfigStream,
                          builder: (context, safeConfigSnap) {
                            return StreamBuilder<
                                QuerySnapshot<Map<String, dynamic>>>(
                              stream: _refundablesStream,
                              builder: (context, refundsSnap) {
                                return StreamBuilder<
                                    QuerySnapshot<Map<String, dynamic>>>(
                                  stream: _shiftOpsStream,
                                  builder: (context, opsSnap) {
                                    return StreamBuilder<
                                        QuerySnapshot<Map<String, dynamic>>>(
                                      stream: _employeesStream,
                                      builder: (context, empSnap) {
                                        return StreamBuilder<
                                            QuerySnapshot<
                                                Map<String, dynamic>>>(
                                          stream: _completedOrdersStream,
                                          builder: (context, ordersSnap) {
                                            return StreamBuilder<
                                                DocumentSnapshot<
                                                    Map<String, dynamic>>>(
                                              stream: _dictionaryStream,
                                              builder: (context, dictSnap) {
                                                return StreamBuilder<
                                                    QuerySnapshot<
                                                        Map<String, dynamic>>>(
                                                  stream: _productsStream,
                                                  builder:
                                                      (context, prodSnap) {
                                                    return StreamBuilder<
                                                        QuerySnapshot<
                                                            Map<String,
                                                                dynamic>>>(
                                                      stream:
                                                          _shopCategoriesStream,
                                                      builder: (context,
                                                          shopCatsSnap) {
                                                        if (walletsSnap
                                                                    .connectionState ==
                                                                ConnectionState
                                                                    .waiting &&
                                                            !walletsSnap
                                                                .hasData) {
                                                          return Center(
                                                            child:
                                                                CircularProgressIndicator(
                                                              color: c.accent,
                                                            ),
                                                          );
                                                        }

                                                        return _buildConsoleBody(
                                                          context: context,
                                                          isDark: isDark,
                                                          wallets:
                                                              CashWalletsState
                                                                  .fromDoc(
                                                            walletsSnap.data
                                                                ?.data(),
                                                          ),
                                                          safeConfig:
                                                              SafeConfigState
                                                                  .fromDoc(
                                                            safeConfigSnap.data
                                                                ?.data(),
                                                          ),
                                                          refundableDocs:
                                                              refundsSnap
                                                                      .data
                                                                      ?.docs ??
                                                                  const [],
                                                          sortedOps: (opsSnap
                                                                      .data
                                                                      ?.docs ??
                                                                  const [])
                                                              .map((d) =>
                                                                  d.data())
                                                              .toList(),
                                                          empDocs:
                                                              empSnap.data
                                                                      ?.docs ??
                                                                  const [],
                                                          completedOrderDocs:
                                                              ordersSnap.data
                                                                      ?.docs ??
                                                                  const [],
                                                          dictionary:
                                                              AnalyticsDictionary
                                                                  .fromDoc(
                                                            dictSnap.data
                                                                ?.data(),
                                                          ),
                                                          productDocs:
                                                              prodSnap.data
                                                                      ?.docs ??
                                                                  const [],
                                                          shopCategoryDocs:
                                                              shopCatsSnap.data
                                                                      ?.docs ??
                                                                  const [],
                                                        );
                                                      },
                                                    );
                                                  },
                                                );
                                              },
                                            );
                                          },
                                        );
                                      },
                                    );
                                  },
                                );
                              },
                            );
                          },
                        );
                      },
                    ),
                  ),
      ),
    );
  }

  Widget _buildConsoleBody({
    required BuildContext context,
    required bool isDark,
    required CashWalletsState wallets,
    required SafeConfigState safeConfig,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> refundableDocs,
    required List<Map<String, dynamic>> sortedOps,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> empDocs,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> completedOrderDocs,
    required AnalyticsDictionary dictionary,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> productDocs,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> shopCategoryDocs,
  }) {
    final c = context.appColors;
    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day);
    final String shiftMarker = computeGeneralCashShiftMarker(wallets);

    // 1. Справочники сотрудников
    final Map<String, String> empNameByPhone =
        Map<String, String>.from(wallets.fieldNames);
    final Map<String, String> empDocIdByPhone = {};
    final Map<String, double> empDefaultSalaryByPhone = {};
    final Set<String> ownerPhones = {};
    final Set<String> approvedNonOwnerPhones = {};

    for (final doc in empDocs) {
      final d = doc.data();
      final rawPhone = (d['phone'] ?? doc.id).toString().trim();
      final phone = normalizeCashMasterPhone(
        rawPhone.isNotEmpty ? rawPhone : doc.id,
      );
      if (phone.isEmpty) continue;
      final name = (d['name'] ?? '').toString().trim();
      if (name.isNotEmpty) empNameByPhone[phone] = name;
      empDocIdByPhone[phone] = doc.id;
      empDefaultSalaryByPhone[phone] =
          roundCashAmount(parseOrderAmount(d['default_daily_salary']));
      final bool isOwner = isOwnerRole((d['role'] ?? '').toString());
      if (isOwner) {
        ownerPhones.add(phone);
      } else if (d['is_approved'] != false) {
        approvedNonOwnerPhones.add(phone);
      }
    }

    // 2. Уведомления о несданных кассах мастеров (НЕ блокируют закрытие)
    final List<_UnsettledMasterAlert> unsettledAlerts = [];
    wallets.fieldCash.forEach((phone, bal) {
      if (bal <= 0.009) return;
      final norm = normalizeCashMasterPhone(phone);
      final mSummary = computeMasterShiftSummary(
        masterPhone: norm,
        wallets: wallets,
        sortedOps: sortedOps,
      );
      DateTime? earliestDt;
      for (final op in mSummary.shiftOps) {
        final ts = op['created_at'] as Timestamp?;
        if (ts == null) continue;
        final dt = ts.toDate();
        if (earliestDt == null || dt.isBefore(earliestDt)) {
          earliestDt = dt;
        }
      }
      int daysCount = 1;
      if (earliestDt != null) {
        final earliestDay =
            DateTime(earliestDt.year, earliestDt.month, earliestDt.day);
        final diff = today.difference(earliestDay).inDays;
        daysCount = diff >= 1 ? diff + 1 : 1;
      }
      unsettledAlerts.add(
        _UnsettledMasterAlert(
          phone: norm,
          name: empNameByPhone[norm] ?? norm,
          balance: bal,
          daysCount: daysCount,
        ),
      );
    });
    unsettledAlerts.sort((a, b) {
      if (a.daysCount != b.daysCount) return b.daysCount.compareTo(a.daysCount);
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    // 3. Подробная сводка текущей смены Общей кассы
    final breakdown = computeGeneralCashShiftBreakdown(
      wallets: wallets,
      sortedOps: sortedOps,
    );

    // 4. Открытые возвраты в Сейф
    final List<SafeRefundableExpense> openRefundables = refundableDocs
        .map((d) => SafeRefundableExpense.fromDoc(d.id, d.data()))
        .where((e) => e.isOpen)
        .toList()
      ..sort((a, b) {
        final aPost = a.isPostponedForShift(shiftMarker);
        final bPost = b.isPostponedForShift(shiftMarker);
        if (aPost != bPost) return aPost ? 1 : -1;
        final aMs = a.createdAt?.millisecondsSinceEpoch ?? 0;
        final bMs = b.createdAt?.millisecondsSinceEpoch ?? 0;
        return bMs.compareTo(aMs);
      });

    final int unhandledRefundablesCount = openRefundables
        .where((e) => !e.isPostponedForShift(shiftMarker))
        .length;

    // 5. Справочники для блока разбора заказов
    final Map<String, String> shopCategoryNameById = {};
    final List<String> storeCategoriesList = [];
    for (final doc in shopCategoryDocs) {
      final name = (doc.data()['name'] ?? '').toString().trim();
      if (name.isNotEmpty) {
        shopCategoryNameById[doc.id] = name;
        if (!storeCategoriesList.contains(name)) storeCategoriesList.add(name);
      }
    }

    final Map<String, String> productCategoryById = {};
    final Map<String, double> productPurchaseById = {};
    for (final doc in productDocs) {
      final d = doc.data();
      final double purchase = parseStorePrice(d['purchase_price']);
      if (purchase > 0.009) productPurchaseById[doc.id] = purchase;
      String catName = (d['category_name'] ?? '').toString().trim();
      if (catName.isEmpty) {
        final cid = (d['category_id'] ?? '').toString().trim();
        if (cid.isNotEmpty) catName = shopCategoryNameById[cid] ?? '';
      }
      if (catName.isNotEmpty) {
        productCategoryById[doc.id] = catName;
        if (!storeCategoriesList.contains(catName)) {
          storeCategoriesList.add(catName);
        }
      }
    }
    final Set<String> knownStoreCatsSet = storeCategoriesList.toSet();

    final Map<String, double> linkedRefundCostByOrderId = {};
    for (final doc in refundableDocs) {
      final d = doc.data();
      final oid = (d['linked_order_id'] ?? '').toString().trim();
      if (oid.isEmpty) continue;
      final amt = roundCashAmount(parseOrderAmount(d['amount']));
      if (amt > 0.009) {
        linkedRefundCostByOrderId[oid] =
            roundCashAmount((linkedRefundCostByOrderId[oid] ?? 0.0) + amt);
      }
    }

    // 6. Отбор заказов на разбор (включая полностью в долг, частично оплаченные и погашения долга!)
    final int shiftStartMs =
        breakdown.shiftStartAt?.millisecondsSinceEpoch ?? 0;
    final Map<String, List<EnrichedAnalyticsOrder>> unreviewedByPhone = {};
    final Map<String, List<EnrichedAnalyticsOrder>> pendingTransferByPhone = {};
    final List<EnrichedAnalyticsOrder> ownerUnreviewed = [];
    final Set<String> mastersWithOrdersInShift = {};
    int totalUnreviewedCount = 0;

    for (final doc in completedOrderDocs) {
      final data = doc.data();
      if (isOrderJustDelayed(data)) continue;

      final enriched = enrichOrderForAnalytics(
        orderId: doc.id,
        data: data,
        dictionary: dictionary,
        productCategoryById: productCategoryById,
        shopCategoryNameById: shopCategoryNameById,
        knownStoreCategories: knownStoreCatsSet,
      );

      final String debtOwnerPhone = normalizeCashMasterPhone(
        (data['debt_owner_phone'] ?? '').toString(),
      );
      final String debtOwnerName =
          (data['debt_owner_name'] ?? '').toString().trim();
      final String assignedPhone = normalizeCashMasterPhone(
        (data['assigned_to'] ?? '').toString(),
      );
      final String assignedName =
          (data['assigned_name'] ?? '').toString().trim();
      final String commOwnerPhone = normalizeCashMasterPhone(
        (data['commission_owner_phone'] ?? '').toString(),
      );

      if (assignedPhone.isNotEmpty &&
          assignedName.isNotEmpty &&
          !empNameByPhone.containsKey(assignedPhone)) {
        empNameByPhone[assignedPhone] = assignedName;
      }
      if (debtOwnerPhone.isNotEmpty &&
          debtOwnerName.isNotEmpty &&
          !empNameByPhone.containsKey(debtOwnerPhone)) {
        empNameByPhone[debtOwnerPhone] = debtOwnerName;
      }

      final bool isDebtReviewPending = data['debt_review_pending'] == true;
      final bool reviewCompleted = data['review_completed'] == true;

      // Группировка: при погашении долга — строго по мастеру-продавцу (`debt_owner_phone`, fallback `assigned_to`)
      final String masterKeyPhone = isDebtReviewPending
          ? (debtOwnerPhone.isNotEmpty
              ? debtOwnerPhone
              : (assignedPhone.isNotEmpty ? assignedPhone : commOwnerPhone))
          : (assignedPhone.isNotEmpty
              ? assignedPhone
              : (debtOwnerPhone.isNotEmpty ? debtOwnerPhone : commOwnerPhone));

      final bool isOwnerOrder =
          masterKeyPhone.isEmpty || ownerPhones.contains(masterKeyPhone);

      // Учёт мастеров, у которых были заказы в текущей смене (для мягкого предупреждения о ЗП)
      if (!isOwnerOrder && masterKeyPhone.isNotEmpty) {
        final Timestamp? completedTs = data['completed_at'] as Timestamp?;
        final Timestamp? reviewedTs = data['reviewed_at'] as Timestamp?;
        final int orderEventMs = math.max(
          completedTs?.millisecondsSinceEpoch ?? 0,
          reviewedTs?.millisecondsSinceEpoch ?? 0,
        );
        if (shiftStartMs == 0 || orderEventMs > shiftStartMs) {
          mastersWithOrdersInShift.add(masterKeyPhone);
        }
      }

      final bool explicitUnreviewed = data['review_completed'] == false;
      final bool legacyUnreviewed = !data.containsKey('review_completed') &&
          (enriched.missingCategory ||
              enriched.missingCost ||
              (enriched.date != null &&
                  now.difference(enriched.date!).inHours <= 24));
      final bool needsReview =
          isDebtReviewPending || (!reviewCompleted && (explicitUnreviewed || legacyUnreviewed));

      if (needsReview) {
        totalUnreviewedCount++;
        if (isOwnerOrder) {
          ownerUnreviewed.add(enriched);
        } else {
          unreviewedByPhone
              .putIfAbsent(masterKeyPhone, () => <EnrichedAnalyticsOrder>[])
              .add(enriched);
        }
      } else if (!isOwnerOrder && data['commission_transferred'] == false) {
        final String keyPhone =
            commOwnerPhone.isNotEmpty ? commOwnerPhone : masterKeyPhone;
        if (keyPhone.isNotEmpty) {
          final double pendingAmt = _pendingCommissionOfOrder(data);
          final double defSalary = empDefaultSalaryByPhone[keyPhone] ?? 0.0;
          if (pendingAmt > 0.009 || defSalary > 0.009) {
            pendingTransferByPhone
                .putIfAbsent(keyPhone, () => <EnrichedAnalyticsOrder>[])
                .add(enriched);
          }
        }
      }
    }

    final Set<String> allEmployeePhones = {
      ...unreviewedByPhone.keys,
      ...pendingTransferByPhone.keys,
    };
    final List<_MasterReviewGroup> groups = [];
    for (final phone in allEmployeePhones) {
      final unrev = List<EnrichedAnalyticsOrder>.from(
        unreviewedByPhone[phone] ?? const [],
      )..sort((a, b) =>
          (b.date?.millisecondsSinceEpoch ?? 0)
              .compareTo(a.date?.millisecondsSinceEpoch ?? 0));
      final pend = List<EnrichedAnalyticsOrder>.from(
        pendingTransferByPhone[phone] ?? const [],
      )..sort((a, b) =>
          (b.date?.millisecondsSinceEpoch ?? 0)
              .compareTo(a.date?.millisecondsSinceEpoch ?? 0));

      groups.add(
        _MasterReviewGroup(
          phone: phone,
          name: empNameByPhone[phone] ?? phone,
          employeeDocId: empDocIdByPhone[phone],
          defaultDailySalary: empDefaultSalaryByPhone[phone] ?? 0.0,
          isOwnerGroup: false,
          unreviewedOrders: unrev,
          pendingTransferOrders: pend,
        ),
      );
    }
    groups.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    if (ownerUnreviewed.isNotEmpty) {
      ownerUnreviewed.sort((a, b) =>
          (b.date?.millisecondsSinceEpoch ?? 0)
              .compareTo(a.date?.millisecondsSinceEpoch ?? 0));
      groups.add(
        _MasterReviewGroup(
          phone: '_owner',
          name: 'Заказы Владельца',
          defaultDailySalary: 0.0,
          isOwnerGroup: true,
          unreviewedOrders: ownerUnreviewed,
          pendingTransferOrders: const [],
        ),
      );
    }

    // 7. Проверка мастеров без переведённых начислений за смену (мягкое предупреждение)
    final Set<String> mastersPaidSalaryInShift = {};
    for (final op in sortedOps) {
      if (op['is_salary_accrual'] != true) continue;
      final ts = op['created_at'] as Timestamp?;
      if (shiftStartMs > 0 &&
          ts != null &&
          ts.millisecondsSinceEpoch <= shiftStartMs) {
        continue;
      }
      final mPhone =
          normalizeCashMasterPhone((op['master_phone'] ?? '').toString());
      if (mPhone.isNotEmpty) mastersPaidSalaryInShift.add(mPhone);
    }

    final Set<String> unaccruedMasterPhones = {};
    for (final g in groups) {
      if (g.isOwnerGroup) continue;
      double pendingSum = 0.0;
      for (final o in g.pendingTransferOrders) {
        pendingSum += _pendingCommissionOfOrder(o.data);
      }
      if (pendingSum > 0.009 ||
          (g.pendingTransferOrders.isNotEmpty &&
              g.defaultDailySalary > 0.009)) {
        unaccruedMasterPhones.add(g.phone);
      }
    }
    for (final mPhone in mastersWithOrdersInShift) {
      if (!mastersPaidSalaryInShift.contains(mPhone)) {
        unaccruedMasterPhones.add(mPhone);
      }
    }
    for (final mPhone in approvedNonOwnerPhones) {
      if ((empDefaultSalaryByPhone[mPhone] ?? 0.0) > 0.009 &&
          !mastersPaidSalaryInShift.contains(mPhone)) {
        unaccruedMasterPhones.add(mPhone);
      }
    }
    final List<String> unaccruedMasterNames = unaccruedMasterPhones
        .map((p) => empNameByPhone[p] ?? p)
        .toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    // 8. Жёсткая блокировка кнопки «Закрыть кассу»
    final List<String> blockReasons = [];
    if (totalUnreviewedCount > 0) {
      blockReasons.add('Не разобрано заказов: $totalUnreviewedCount');
    }
    if (unhandledRefundablesCount > 0) {
      blockReasons.add(
        'Не обработано возвратов в Сейф: $unhandledRefundablesCount',
      );
    }
    if (wallets.dailyCash < -0.009) {
      blockReasons.add('Отрицательный остаток в Общей кассе');
    }
    final bool isCloseBlocked = blockReasons.isNotEmpty;

    final List<String> serviceCatChoices = dictionary.allCategoryNames;
    final List<String> storeCatChoices = [
      ...storeCategoriesList,
      if (!storeCategoriesList.contains(kDirectionStore)) kDirectionStore,
    ];
    final double safeAvailable = roundCashAmount(
      wallets.safeCash - safeConfig.totalEnvelopesReserved,
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        14,
        16,
        MediaQuery.of(context).padding.bottom + 36,
      ),
      children: [
        // ==================== 0. МЯГКИЕ ПЛАШКИ НЕСДАННЫХ КАСС МАСТЕРОВ ====================
        if (unsettledAlerts.isNotEmpty) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                c.warning.withOpacity(isDark ? 0.16 : 0.09),
                c.surface,
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.warning.withOpacity(0.55)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: unsettledAlerts.map((alert) {
                final String msg = alert.daysCount >= 2
                    ? 'Мастер ${alert.name} должен сдать кассу за ${alert.daysCount} ${formatRussianDaysWord(alert.daysCount)}'
                    : 'Не принята касса: ${alert.name}';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Icon(
                        alert.daysCount >= 2
                            ? Icons.warning_amber_rounded
                            : Icons.info_outline_rounded,
                        size: 18,
                        color: alert.daysCount >= 2 ? c.danger : c.warning,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          msg,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${formatCashAmount(alert.balance)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: alert.daysCount >= 2 ? c.danger : c.warning,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
        ],

        // ==================== 1. ПОДРОБНАЯ СВОДКА ТЕКУЩЕЙ СМЕНЫ ====================
        Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: Color.alphaBlend(
            c.success.withOpacity(isDark ? 0.12 : 0.05),
            c.surface,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusCard),
            side: BorderSide(
              color: c.success.withOpacity(0.5),
              width: 1.2,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: c.success.withOpacity(isDark ? 0.24 : 0.14),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.point_of_sale_rounded,
                        color: c.success,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Сводка текущей смены',
                            style: AppTheme.displayStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              color: c.textPrimary,
                            ),
                          ),
                          if (breakdown.shiftStartAt != null)
                            Text(
                              'С ${DateFormat('dd.MM.yyyy HH:mm').format(breakdown.shiftStartAt!.toDate())}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: c.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                if (!breakdown.hasAnyRow)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      'Операций за текущую смену пока нет.',
                      style: TextStyle(fontSize: 13, color: c.textSecondary),
                    ),
                  ),

                if (breakdown.officeOrdersTotal > 0.009)
                  _buildSummaryRow(
                    label: 'Оплата заказов (Офис / Владелец)',
                    amount: breakdown.officeOrdersTotal,
                    signPrefix: '+',
                    amountColor: c.success,
                  ),

                if (breakdown.manualIncomeTotal > 0.009)
                  _buildSummaryRow(
                    label: 'Прочий приход',
                    amount: breakdown.manualIncomeTotal,
                    signPrefix: '+',
                    amountColor: c.success,
                  ),

                if (breakdown.acceptedFromMastersTotal > 0.009)
                  _buildSummaryRow(
                    label: 'Принято от мастеров',
                    amount: breakdown.acceptedFromMastersTotal,
                    signPrefix: '+',
                    amountColor: c.success,
                    onDetailsTap: () => _showBreakdownDetailsSheet(
                      title: 'Принято от мастеров',
                      total: breakdown.acceptedFromMastersTotal,
                      accentColor: c.success,
                      signPrefix: '+',
                      items: breakdown.acceptedFromMastersItems,
                      itemBuilder: (sheetCtx, item) {
                        final sc = sheetCtx.appColors;
                        final name =
                            (item['master_name'] ?? 'Мастер').toString();
                        final amt =
                            roundCashAmount(parseOrderAmount(item['amount']));
                        final ts = item['created_at'] as Timestamp?;
                        final timeStr = ts != null
                            ? DateFormat('dd.MM HH:mm').format(ts.toDate())
                            : '';
                        return Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: sc.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: sc.border),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      name,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: sc.textPrimary,
                                      ),
                                    ),
                                    if (timeStr.isNotEmpty)
                                      Text(
                                        timeStr,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: sc.textSecondary,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              Text(
                                '+${formatCashAmount(amt)} TMT',
                                style: AppTheme.displayStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: sc.success,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),

                if (breakdown.debtPaymentsTotal > 0.009)
                  _buildSummaryRow(
                    label: 'Погашение долгов',
                    amount: breakdown.debtPaymentsTotal,
                    signPrefix: '+',
                    amountColor: c.success,
                    onDetailsTap: () => _showBreakdownDetailsSheet(
                      title: 'Погашение долгов',
                      total: breakdown.debtPaymentsTotal,
                      accentColor: c.success,
                      signPrefix: '+',
                      items: breakdown.debtPaymentsItems,
                      itemBuilder: (sheetCtx, item) {
                        final sc = sheetCtx.appColors;
                        final orderId =
                            (item['order_id'] ?? '').toString().trim();
                        final orderNum =
                            (item['order_number_label'] ?? '').toString().trim();
                        final amt =
                            roundCashAmount(parseOrderAmount(item['amount']));
                        final acceptedBy =
                            (item['accepted_by_name'] ?? '').toString().trim();
                        final ownerName =
                            (item['debt_owner_name'] ?? '').toString().trim();
                        return Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: sc.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: sc.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  if (orderNum.isNotEmpty)
                                    InkWell(
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: orderId.isNotEmpty
                                          ? () {
                                              Navigator.pop(sheetCtx);
                                              openOrderDetailsById(
                                                context,
                                                orderId,
                                              );
                                            }
                                          : null,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: sc.accent.withOpacity(0.14),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          border: Border.all(
                                            color: sc.accent.withOpacity(0.45),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              orderNum,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                                color: sc.accentText,
                                                decoration:
                                                    TextDecoration.underline,
                                              ),
                                            ),
                                            const SizedBox(width: 2),
                                            Icon(
                                              Icons.open_in_new_rounded,
                                              size: 11,
                                              color: sc.accentText,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  const Spacer(),
                                  Text(
                                    '+${formatCashAmount(amt)} TMT',
                                    style: AppTheme.displayStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: sc.success,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              if (ownerName.isNotEmpty)
                                Text(
                                  'Мастер: $ownerName',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: sc.textPrimary,
                                  ),
                                ),
                              if (acceptedBy.isNotEmpty)
                                Text(
                                  'Принял: $acceptedBy',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: sc.textSecondary,
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),

                if (breakdown.takenFromSafeTotal > 0.009)
                  _buildSummaryRow(
                    label: 'Взято из Сейфа',
                    amount: breakdown.takenFromSafeTotal,
                    signPrefix: '+',
                    amountColor: c.accentText,
                  ),

                if (breakdown.generalExpensesTotal > 0.009)
                  _buildSummaryRow(
                    label: 'Расходы из общей кассы',
                    amount: breakdown.generalExpensesTotal,
                    signPrefix: '−',
                    amountColor: c.danger,
                    onDetailsTap: () => _showBreakdownDetailsSheet(
                      title: 'Расходы из общей кассы',
                      total: breakdown.generalExpensesTotal,
                      accentColor: c.danger,
                      signPrefix: '−',
                      items: breakdown.generalExpensesItems,
                      itemBuilder: (sheetCtx, item) {
                        final sc = sheetCtx.appColors;
                        final amt =
                            roundCashAmount(parseOrderAmount(item['amount']));
                        final note = (item['comment'] ?? '').toString().trim();
                        final byName =
                            (item['created_by_name'] ?? '').toString().trim();
                        return Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: sc.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: sc.border),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      note.isNotEmpty ? note : 'Расход',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: sc.textPrimary,
                                      ),
                                    ),
                                    if (byName.isNotEmpty)
                                      Text(
                                        'Провёл: $byName',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: sc.textSecondary,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '−${formatCashAmount(amt)} TMT',
                                style: AppTheme.displayStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: sc.danger,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),

                if (breakdown.issuedToMastersTotal > 0.009)
                  _buildSummaryRow(
                    label: 'Выдано мастерам из общей кассы',
                    amount: breakdown.issuedToMastersTotal,
                    signPrefix: '−',
                    amountColor: c.warning,
                    onDetailsTap: () => _showBreakdownDetailsSheet(
                      title: 'Выдано мастерам из общей кассы',
                      total: breakdown.issuedToMastersTotal,
                      accentColor: c.warning,
                      signPrefix: '−',
                      items: breakdown.issuedToMastersItems,
                      itemBuilder: (sheetCtx, item) {
                        final sc = sheetCtx.appColors;
                        final name =
                            (item['master_name'] ?? 'Мастер').toString();
                        final amt =
                            roundCashAmount(parseOrderAmount(item['amount']));
                        final note = (item['comment'] ?? '').toString().trim();
                        return Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: sc.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: sc.border),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      name,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: sc.textPrimary,
                                      ),
                                    ),
                                    if (note.isNotEmpty)
                                      Text(
                                        note,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: sc.textSecondary,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '−${formatCashAmount(amt)} TMT',
                                style: AppTheme.displayStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: sc.warning,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),

                if (breakdown.sentToSafeTotal > 0.009)
                  _buildSummaryRow(
                    label: 'Отправлено в Сейф',
                    amount: breakdown.sentToSafeTotal,
                    signPrefix: '−',
                    amountColor: c.accentText,
                    onDetailsTap: () => _showBreakdownDetailsSheet(
                      title: 'Отправлено в Сейф',
                      total: breakdown.sentToSafeTotal,
                      accentColor: c.accentText,
                      signPrefix: '−',
                      items: breakdown.sentToSafeItems,
                      itemBuilder: (sheetCtx, item) {
                        final sc = sheetCtx.appColors;
                        final label =
                            (item['label'] ?? 'Перевод в Сейф').toString();
                        final amt =
                            roundCashAmount(parseOrderAmount(item['amount']));
                        final note = (item['comment'] ?? '').toString().trim();
                        return Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: sc.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: sc.border),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      label,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: sc.textPrimary,
                                      ),
                                    ),
                                    if (note.isNotEmpty && note != label)
                                      Text(
                                        note,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: sc.textSecondary,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '−${formatCashAmount(amt)} TMT',
                                style: AppTheme.displayStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: sc.accentText,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),

                Divider(height: 22, color: c.border),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Итог в кассе',
                      style: AppTheme.displayStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                        color: c.textPrimary,
                      ),
                    ),
                    Text(
                      '${formatCashAmount(wallets.dailyCash)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: wallets.dailyCash < 0 ? c.danger : c.success,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // ==================== 2. БЛОК «ВОЗВРАТ В СЕЙФ» ====================
        if (openRefundables.isNotEmpty) ...[
          const SizedBox(height: 20),
          Row(
            children: [
              Icon(
                Icons.assignment_return_outlined,
                size: 20,
                color: c.warning,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Возврат в Сейф',
                  style: AppTheme.displayStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (unhandledRefundablesCount > 0 ? c.warning : c.success)
                      .withOpacity(isDark ? 0.24 : 0.15),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color:
                        (unhandledRefundablesCount > 0 ? c.warning : c.success)
                            .withOpacity(0.55),
                  ),
                ),
                child: Text(
                  unhandledRefundablesCount > 0
                      ? 'Осталось: $unhandledRefundablesCount'
                      : 'Готово ✓',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color:
                        unhandledRefundablesCount > 0 ? c.warning : c.success,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...openRefundables.map(
            (exp) => _buildRefundableActionCard(
              expense: exp,
              wallets: wallets,
              shiftMarker: shiftMarker,
            ),
          ),
        ],

        // ==================== 3. БЛОК РАЗБОРА ЗАКАЗОВ И НАЧИСЛЕНИЙ ====================
        if (groups.isNotEmpty) ...[
          const SizedBox(height: 20),
          Row(
            children: [
              Icon(
                Icons.playlist_add_check_circle_outlined,
                size: 20,
                color: c.warning,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Определить категорию, себестоимость и начисления',
                  style: AppTheme.displayStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                  ),
                ),
              ),
              if (totalUnreviewedCount > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: c.warning.withOpacity(isDark ? 0.24 : 0.16),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.warning.withOpacity(0.6)),
                  ),
                  child: Text(
                    '$totalUnreviewedCount',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: c.warning,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          ...groups.map((group) {
            final bool isTransferring =
                _transferringMasterPhones.contains(group.phone);
            double ordersCommissionSum = 0.0;
            for (final o in group.pendingTransferOrders) {
              ordersCommissionSum += _pendingCommissionOfOrder(o.data);
            }
            ordersCommissionSum = roundCashAmount(ordersCommissionSum);

            final TextEditingController? dailySalaryCtrl = !group.isOwnerGroup
                ? _dailySalaryControllerFor(
                    group.phone,
                    group.defaultDailySalary,
                  )
                : null;
            final double dailySalaryVal = dailySalaryCtrl != null
                ? roundCashAmount(
                    math.max(0.0, parseOrderAmount(dailySalaryCtrl.text)),
                  )
                : 0.0;
            final double totalAccrual =
                roundCashAmount(ordersCommissionSum + dailySalaryVal);
            final bool canPayFromDaily =
                wallets.dailyCash >= totalAccrual - 0.009;
            final bool canReserveFromSafe =
                safeAvailable >= totalAccrual - 0.009;

            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 14),
              color: c.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                side: BorderSide(
                  color: group.isOwnerGroup
                      ? c.accent.withOpacity(0.45)
                      : c.warning.withOpacity(0.5),
                  width: 1.1,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          group.isOwnerGroup
                              ? Icons.workspace_premium_outlined
                              : Icons.engineering_outlined,
                          size: 19,
                          color: group.isOwnerGroup ? c.accentText : c.warning,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            group.name,
                            style: AppTheme.displayStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        if (group.unreviewedOrders.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: c.surfaceSubtle,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: c.border),
                            ),
                            child: Text(
                              'На разборе: ${group.unreviewedOrders.length}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (group.unreviewedOrders.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      ...group.unreviewedOrders.map((order) {
                        final bool isSaving =
                            _savingOrderIds.contains(order.orderId);
                        final bool isDebtPending =
                            order.data['debt_review_pending'] == true;
                        final bool wasReviewedBefore =
                            order.data['review_completed'] == true;
                        final bool isDebtFollowup =
                            isDebtPending && wasReviewedBefore;
                        final double lastDebtPayAmt = roundCashAmount(
                          parseOrderAmount(
                            order.data['last_debt_payment_amount'],
                          ),
                        );
                        final double prevCommission = roundCashAmount(
                          math.max(
                            0.0,
                            parseOrderAmount(
                              order.data['master_commission_amount'],
                            ),
                          ),
                        );
                        final double paid = getOrderPaidCash(order.data);
                        final double cashDue = getOrderCashDue(order.data);
                        final double debt = getOrderDebt(order.data);
                        final bool isUnpaidDebt =
                            paid <= 0.009 && debt > 0.009;
                        final bool isPartialPaid =
                            paid > 0.009 && debt > 0.009;

                        final double autoCost = _computeAutoSuggestedCost(
                          order: order,
                          productPurchaseById: productPurchaseById,
                          linkedRefundCostByOrderId: linkedRefundCostByOrderId,
                        );
                        final costCtrl = _costControllerFor(order, autoCost);
                        final commCtrl = !group.isOwnerGroup
                            ? _commissionControllerFor(
                                order,
                                isDebtFollowup: isDebtFollowup,
                              )
                            : null;
                        final bonusCtrl = _clientBonusControllerFor(
                          order,
                          isDebtFollowup: isDebtFollowup,
                        );
                        final int prevClientBonus =
                            ((order.data['client_bonus_awarded'] ?? 0) as num?)
                                    ?.toInt() ??
                                0;
                        final int enteredBonusPreview = int.tryParse(
                              bonusCtrl.text
                                  .trim()
                                  .replaceAll(RegExp(r'\D'), ''),
                            ) ??
                            0;
                        final String orderClientPhone = (order.data['phone'] ??
                                order.data['client_phone'] ??
                                '')
                            .toString()
                            .trim();
                        final selectedCats = _selectedCatsFor(order);
                        final double liveCost = roundCashAmount(
                          math.max(0.0, parseOrderAmount(costCtrl.text)),
                        );
                        final double liveNetProfit =
                            roundCashAmount(order.revenue - liveCost);
                        final double enteredCommPreview = commCtrl != null
                            ? roundCashAmount(
                                math.max(0.0, parseOrderAmount(commCtrl.text)),
                              )
                            : 0.0;
                        final choices = order.isStore
                            ? <String>{
                                ...storeCatChoices,
                                ...serviceCatChoices,
                              }.toList()
                            : serviceCatChoices;
                        final String label = _orderLabel(order);
                        final String dateStr = order.date != null
                            ? DateFormat('dd.MM.yyyy HH:mm').format(order.date!)
                            : '';
                        final String workDesc =
                            _formatWorkSummary(order.data, order.isStore);

                        return Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isDebtPending
                                ? Color.alphaBlend(
                                    c.success.withOpacity(isDark ? 0.14 : 0.07),
                                    c.surfaceSubtle,
                                  )
                                : c.surfaceSubtle,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isDebtPending
                                  ? c.success.withOpacity(0.6)
                                  : (isUnpaidDebt
                                      ? c.danger.withOpacity(0.55)
                                      : (isPartialPaid
                                          ? c.warning.withOpacity(0.55)
                                          : c.border)),
                              width:
                                  (isDebtPending || isUnpaidDebt || isPartialPaid)
                                      ? 1.25
                                      : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Заголовок заказа: кликабельный MS-... + дата + сумма
                              Row(
                                children: [
                                  InkWell(
                                    borderRadius: BorderRadius.circular(6),
                                    onTap: () => openOrderDetailsById(
                                      context,
                                      order.orderId,
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: c.accent.withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: c.accent.withOpacity(0.45),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            label,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w800,
                                              color: c.accentText,
                                              decoration:
                                                  TextDecoration.underline,
                                            ),
                                          ),
                                          const SizedBox(width: 3),
                                          Icon(
                                            Icons.open_in_new_rounded,
                                            size: 12,
                                            color: c.accentText,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      dateStr,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '${formatCashAmount(order.revenue)} TMT',
                                    style: AppTheme.displayStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w800,
                                      color: isUnpaidDebt
                                          ? c.danger
                                          : c.success,
                                    ),
                                  ),
                                ],
                              ),

                              // Статусные бейджи: Погашен долг / Не оплачено / Оплачено частично
                              if (isDebtPending ||
                                  isUnpaidDebt ||
                                  isPartialPaid) ...[
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    if (isDebtPending)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: c.success.withOpacity(
                                            isDark ? 0.25 : 0.16,
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                            color: c.success.withOpacity(0.6),
                                          ),
                                        ),
                                        child: Text(
                                          debt > 0.009
                                              ? 'Доплата долга (+${formatCashAmount(lastDebtPayAmt)} TMT)'
                                              : 'Погашен долг (+${formatCashAmount(lastDebtPayAmt)} TMT)',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: c.success,
                                          ),
                                        ),
                                      ),
                                    if (isUnpaidDebt)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: c.danger.withOpacity(
                                            isDark ? 0.25 : 0.14,
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                            color: c.danger.withOpacity(0.6),
                                          ),
                                        ),
                                        child: Text(
                                          'Не оплачено (долг ${formatCashAmount(debt)} TMT)',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: c.danger,
                                          ),
                                        ),
                                      )
                                    else if (isPartialPaid)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: c.warning.withOpacity(
                                            isDark ? 0.24 : 0.15,
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                            color: c.warning.withOpacity(0.6),
                                          ),
                                        ),
                                        child: Text(
                                          'Оплачено частично (${formatCashAmount(paid)} из ${formatCashAmount(cashDue)} TMT)',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: c.warning,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],

                              const SizedBox(height: 6),
                              Text(
                                workDesc,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: c.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 8),

                              // Выбор 1 или нескольких категорий
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: choices.map((cat) {
                                  final active = selectedCats.contains(cat);
                                  return FilterChip(
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    selected: active,
                                    selectedColor: c.accent.withOpacity(0.18),
                                    checkmarkColor: c.accentText,
                                    backgroundColor: c.surface,
                                    side: BorderSide(
                                      color: active ? c.accent : c.border,
                                    ),
                                    label: Text(
                                      cat,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: active
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: active
                                            ? c.accentText
                                            : c.textPrimary,
                                      ),
                                    ),
                                    onSelected: isSaving
                                        ? null
                                        : (val) => setState(() {
                                              if (val) {
                                                selectedCats.add(cat);
                                              } else {
                                                selectedCats.remove(cat);
                                              }
                                            }),
                                  );
                                }).toList(),
                              ),
                              const SizedBox(height: 10),

                              // Себестоимость + живая подсказка «Чистая прибыль»
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: costCtrl,
                                      enabled: !isSaving,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        color: c.textPrimary,
                                      ),
                                      onChanged: (_) => setState(() {}),
                                      decoration: const InputDecoration(
                                        labelText: 'Себестоимость (TMT)',
                                        hintText: '0',
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: (liveNetProfit >= 0
                                              ? c.success
                                              : c.danger)
                                          .withOpacity(isDark ? 0.18 : 0.11),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: (liveNetProfit >= 0
                                                ? c.success
                                                : c.danger)
                                            .withOpacity(0.45),
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        Text(
                                          'Чистая прибыль',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            color: c.textSecondary,
                                          ),
                                        ),
                                        Text(
                                          '${formatCashAmount(liveNetProfit)} TMT',
                                          style: AppTheme.displayStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w800,
                                            color: liveNetProfit >= 0
                                                ? c.success
                                                : c.danger,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),

                              if (!group.isOwnerGroup && commCtrl != null) ...[
                                const SizedBox(height: 10),
                                if (isDebtFollowup && prevCommission > 0.009)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 6),
                                    child: Text(
                                      'Ранее начислено: ${formatCashAmount(prevCommission)} TMT'
                                      '${enteredCommPreview > 0.009 ? '  →  Станет: ${formatCashAmount(prevCommission + enteredCommPreview)} TMT' : ''}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: c.accentText,
                                      ),
                                    ),
                                  ),
                                TextField(
                                  controller: commCtrl,
                                  enabled: !isSaving,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: c.textPrimary,
                                  ),
                                  onChanged: (_) => setState(() {}),
                                  decoration: InputDecoration(
                                    labelText: isDebtFollowup
                                        ? 'Доп. начисление мастеру (TMT)'
                                        : 'Начисление мастеру (TMT)',
                                    hintText: '0',
                                    helperText: isUnpaidDebt
                                        ? 'Заказ не оплачен — оставьте 0; при оплате долга заказ вернётся сюда'
                                        : null,
                                    helperMaxLines: 2,
                                    isDense: true,
                                    prefixIcon: const Icon(
                                      Icons.payments_outlined,
                                      size: 18,
                                    ),
                                  ),
                                ),
                              ],

                              // Начисление бонусов клиенту (для заказов Владельца и мастеров)
                              const SizedBox(height: 10),
                              if (prevClientBonus > 0)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: Text(
                                    'Ранее начислено бонусов: $prevClientBonus TMT'
                                    '${enteredBonusPreview > 0 ? '  →  Станет: ${prevClientBonus + enteredBonusPreview} TMT' : ''}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: c.warning,
                                    ),
                                  ),
                                ),
                              TextField(
                                controller: bonusCtrl,
                                enabled: !isSaving && orderClientPhone.isNotEmpty,
                                keyboardType: TextInputType.number,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                ],
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: c.textPrimary,
                                ),
                                onChanged: (_) => setState(() {}),
                                decoration: InputDecoration(
                                  labelText: 'Бонус клиенту (TMT)',
                                  hintText: '0',
                                  helperText: orderClientPhone.isEmpty
                                      ? 'У заказа не указан телефон клиента'
                                      : null,
                                  isDense: true,
                                  prefixIcon: Icon(
                                    Icons.stars_rounded,
                                    size: 18,
                                    color: c.warning,
                                  ),
                                ),
                              ),

                              const SizedBox(height: 10),
                              Align(
                                alignment: Alignment.centerRight,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: c.success,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                  ),
                                  onPressed: isSaving
                                      ? null
                                      : () => _saveOrderReview(
                                            order: order,
                                            isOwnerOrder: group.isOwnerGroup,
                                            masterPhone: group.phone,
                                            masterName: group.name,
                                            defaultDailySalary:
                                                group.defaultDailySalary,
                                            autoSuggestedCost: autoCost,
                                            isDebtFollowup: isDebtFollowup,
                                          ),
                                  icon: isSaving
                                      ? const SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Icon(Icons.check_rounded,
                                          size: 17),
                                  label: const Text(
                                    'Готово / Сохранить',
                                    style:
                                        TextStyle(fontWeight: FontWeight.w700),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],

                    // Сводная полоска перевода начислений в конверт сотрудника в Сейфе
                    if (!group.isOwnerGroup && dailySalaryCtrl != null) ...[
                      if (group.unreviewedOrders.isNotEmpty)
                        Divider(height: 20, color: c.border)
                      else
                        const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: c.accent.withOpacity(isDark ? 0.14 : 0.07),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: c.accent.withOpacity(0.4)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: dailySalaryCtrl,
                              enabled: !isTransferring,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              style: TextStyle(
                                fontSize: 13.5,
                                color: c.textPrimary,
                              ),
                              onChanged: (_) => setState(() {}),
                              decoration: const InputDecoration(
                                labelText: 'Дневная ставка (TMT)',
                                hintText: '0',
                                isDense: true,
                                prefixIcon: Icon(
                                  Icons.work_history_outlined,
                                  size: 18,
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'За заказы: ${formatCashAmount(ordersCommissionSum)} TMT + Дневная ставка: ${formatCashAmount(dailySalaryVal)} TMT = Итого: ${formatCashAmount(totalAccrual)} TMT',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 10),
                            if (totalAccrual <= 0.009) ...[
                              ElevatedButton.icon(
                                onPressed: null,
                                icon: const Icon(
                                  Icons.folder_special_outlined,
                                  size: 18,
                                ),
                                label: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    'Перевести в конверт ${group.name} в Сейфе (0 TMT)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              if (group.unreviewedOrders.isEmpty &&
                                  group.pendingTransferOrders.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: TextButton(
                                    onPressed: isTransferring
                                        ? null
                                        : () =>
                                            _dismissZeroAccrualOrders(group),
                                    child: Text(
                                      'Закрыть без начисления',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ] else if (canPayFromDaily) ...[
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: c.accent,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                    horizontal: 12,
                                  ),
                                ),
                                onPressed: isTransferring
                                    ? null
                                    : () => _transferMasterAccrual(
                                          group: group,
                                          ordersCommissionTotal:
                                              ordersCommissionSum,
                                          dailySalary: dailySalaryVal,
                                          fromDailyCash: true,
                                        ),
                                icon: isTransferring
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.folder_special_outlined,
                                        size: 18,
                                      ),
                                label: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    'Перевести в конверт ${group.name} в Сейфе (${formatCashAmount(totalAccrual)} TMT)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ] else ...[
                              Text(
                                'В Общей кассе недостаточно наличных (${formatCashAmount(wallets.dailyCash)} TMT).',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: c.warning,
                                ),
                              ),
                              const SizedBox(height: 8),
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: c.warning,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                    horizontal: 12,
                                  ),
                                ),
                                onPressed:
                                    (isTransferring || !canReserveFromSafe)
                                        ? null
                                        : () => _transferMasterAccrual(
                                              group: group,
                                              ordersCommissionTotal:
                                                  ordersCommissionSum,
                                              dailySalary: dailySalaryVal,
                                              fromDailyCash: false,
                                            ),
                                icon: isTransferring
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.account_balance_outlined,
                                        size: 18,
                                      ),
                                label: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    'Забронировать из наличных Сейфа (${formatCashAmount(totalAccrual)} TMT)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                              if (!canReserveFromSafe) ...[
                                const SizedBox(height: 6),
                                Text(
                                  'Доступно в Сейфе: ${formatCashAmount(safeAvailable)} TMT — пополните Сейф или Общую кассу.',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: c.danger,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }),
        ],

        // ==================== 4. КНОПКА «ЗАКРЫТЬ КАССУ» ====================
        const SizedBox(height: 20),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: c.warning,
            foregroundColor: Colors.white,
            disabledBackgroundColor: c.border,
            disabledForegroundColor: c.textSecondary,
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
          onPressed: isCloseBlocked
              ? null
              : () => _handleCloseCashTap(
                    currentDailyCash: wallets.dailyCash,
                    unaccruedMasterNames: unaccruedMasterNames,
                  ),
          icon: const Icon(Icons.assignment_turned_in_outlined, size: 20),
          label: const FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              'Закрыть кассу',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),

        if (isCloseBlocked) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: c.danger.withOpacity(isDark ? 0.16 : 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.danger.withOpacity(0.45)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_outline_rounded, size: 17, color: c.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Закрытие кассы заблокировано. Осталось:\n• ${blockReasons.join('\n• ')}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: c.danger,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: 12),

        // ==================== 5. ЛЕНИВАЯ ИСТОРИЯ ТЕКУЩЕЙ СМЕНЫ ====================
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: c.accentText,
            side: BorderSide(color: c.accent.withOpacity(0.55)),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          onPressed: () =>
              setState(() => _isHistoryVisible = !_isHistoryVisible),
          icon: Icon(
            _isHistoryVisible
                ? Icons.visibility_off_outlined
                : Icons.history_rounded,
            size: 19,
          ),
          label: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              _isHistoryVisible ? 'Скрыть историю' : 'Показать историю',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),

        if (_isHistoryVisible) ...[
          const SizedBox(height: 18),
          Text(
            'ИСТОРИЯ ТЕКУЩЕЙ СМЕНЫ (${breakdown.shiftOps.length})',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.9,
              color: c.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          if (breakdown.shiftOps.isEmpty)
            Card(
              elevation: 0,
              color: c.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: c.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Center(
                  child: Text(
                    'Операций за текущую смену пока нет.',
                    style: TextStyle(color: c.textSecondary),
                  ),
                ),
              ),
            )
          else
            ...buildGroupedCashHistoryList(context, breakdown.shiftOps),
        ],
      ],
    );
  }
}
