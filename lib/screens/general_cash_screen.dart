import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/debt_helper.dart';
import '../widgets/responsive_layout.dart';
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

/// Общий упрощённый диалог закрытия Общей кассы (используется и в `GeneralCashScreen`,
/// и с карточки «Общая касса» на главном экране `CashRegisterScreen`).
Future<bool> showCloseGeneralCashDialog({
  required BuildContext context,
  required double currentDailyCash,
  required String staffPhone,
  required String staffName,
}) async {
  if (currentDailyCash <= 0.009) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Общая касса пуста (0 TMT) — закрытие не требуется'),
      ),
    );
    return false;
  }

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
          final double rawToSafe = parseOrderAmount(toSafeCtrl.text);
          final bool isNegative = rawToSafe < 0;
          final bool isOver = rawToSafe > currentDailyCash + 0.009;
          final double validToSafe =
              (isNegative || isOver) ? 0.0 : roundCashAmount(rawToSafe);
          double personalExpenses =
              roundCashAmount(currentDailyCash - validToSafe);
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
                            '${formatCashAmount(currentDailyCash)} TMT',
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
                            'От 0 до ${formatCashAmount(currentDailyCash)} TMT',
                        prefixIcon: const Icon(Icons.account_balance_outlined),
                        suffixIcon: TextButton(
                          onPressed: isSaving
                              ? null
                              : () => setDlgState(() {
                                    toSafeCtrl.text =
                                        formatCashAmount(currentDailyCash);
                                    errorText = null;
                                  }),
                          child: const Text(
                            'Всё',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        errorText: isOver
                            ? 'Не больше остатка (${formatCashAmount(currentDailyCash)} TMT)'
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
                                  'Касса закрыта! В сейф: ${formatCashAmount(validToSafe)} TMT • Личные расходы: ${formatCashAmount(personalExpenses)} TMT',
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
                  Icon(Icons.trending_flat_rounded,
                      size: 16, color: c.textSecondary),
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

class _LinkedOrderPaymentAnalysis {
  final double cashInGeneralPaid;
  final double unsettledMasterPaid;
  final String unsettledMasterName;
  final double cashlessPaid;
  final double totalPaid;
  final double debt;

  const _LinkedOrderPaymentAnalysis({
    required this.cashInGeneralPaid,
    required this.unsettledMasterPaid,
    required this.unsettledMasterName,
    required this.cashlessPaid,
    required this.totalPaid,
    required this.debt,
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

  // Ленивая история текущей смены (по умолчанию скрыта и НЕ подписывается на Firestore)
  bool _isHistoryVisible = false;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _operationsStream;

  // Основные стримы экрана строго в initState() (0 составных индексов)
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _walletsStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _refundablesStream;

  // Кэш точечных стримов ТОЛЬКО для привязанных заказов открытых возвратных расходов
  final Map<String, Stream<DocumentSnapshot<Map<String, dynamic>>>>
      _linkedOrderStreams = {};

  bool get _canViewFullCash =>
      canViewFullCashRegister(_myRole, _myPermissions);

  @override
  void initState() {
    super.initState();
    final db = FirebaseFirestore.instance;
    _walletsStream = cashWalletsDocRef(db).snapshots();
    _refundablesStream = safeRefundableExpensesColRef(db).snapshots();
    _loadUserRole();
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> _getOrderStream(
      String orderId) {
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

  void _toggleHistory() {
    setState(() {
      if (_isHistoryVisible) {
        _isHistoryVisible = false;
        _operationsStream = null;
      } else {
        _operationsStream =
            cashOperationsColRef(FirebaseFirestore.instance).snapshots();
        _isHistoryVisible = true;
      }
    });
  }

  /// Анализирует оплаты привязанного заказа относительно текущих сдач касс мастеров.
  _LinkedOrderPaymentAnalysis _analyzeLinkedOrder({
    required Map<String, dynamic> orderData,
    required CashWalletsState wallets,
  }) {
    final double totalPaid = getOrderPaidCash(orderData);
    final double debt = getOrderDebt(orderData);
    if (totalPaid <= 0.009) {
      return _LinkedOrderPaymentAnalysis(
        cashInGeneralPaid: 0.0,
        unsettledMasterPaid: 0.0,
        unsettledMasterName: '',
        cashlessPaid: 0.0,
        totalPaid: 0.0,
        debt: debt,
      );
    }

    double cashInGeneral = 0.0;
    double unsettledMaster = 0.0;
    String unsettledMasterName = '';
    double cashless = 0.0;

    void classifyPayment({
      required double amount,
      required String wallet,
      required String paymentMethod,
      required Timestamp? paidAt,
      required String masterPhone,
      required String masterName,
    }) {
      if (amount <= 0.009) return;
      final bool isCashless = wallet == CashWalletType.cashless ||
          (wallet.isEmpty && !CashPaymentMethod.isCash(paymentMethod));
      if (isCashless) {
        cashless += amount;
        return;
      }

      if (wallet == CashWalletType.fieldCash) {
        final normPhone = normalizeCashMasterPhone(masterPhone);
        final Timestamp? settledAt = wallets.fieldSettledAtOf(normPhone);
        final bool isSettled = settledAt != null &&
            (paidAt == null ||
                settledAt.millisecondsSinceEpoch >=
                    paidAt.millisecondsSinceEpoch);
        if (isSettled) {
          cashInGeneral += amount;
        } else {
          unsettledMaster += amount;
          if (unsettledMasterName.isEmpty) {
            final cleanName = masterName.trim();
            unsettledMasterName = cleanName.isNotEmpty
                ? cleanName
                : (wallets.fieldNames[normPhone] ??
                    (normPhone.isNotEmpty ? normPhone : 'Мастер'));
          }
        }
        return;
      }

      // Наличные в Общей кассе
      cashInGeneral += amount;
    }

    // 1. История погашений долга
    double debtHistorySum = 0.0;
    final rawDebtHist = orderData['debt_payments_history'];
    if (rawDebtHist is List) {
      for (final item in rawDebtHist) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        final amt = roundCashAmount(parseOrderAmount(m['amount']));
        if (amt <= 0.009) continue;
        debtHistorySum += amt;
        final w = (m['wallet'] ?? '').toString().trim();
        final pm = (m['payment_method'] ?? CashPaymentMethod.cash).toString();
        final ts = m['paid_at'] is Timestamp ? m['paid_at'] as Timestamp : null;
        final mPhone = (m['master_phone'] ??
                orderData['assigned_to'] ??
                m['by_phone'] ??
                '')
            .toString();
        final mName = (m['master_name'] ??
                orderData['assigned_name'] ??
                m['by_name'] ??
                '')
            .toString();
        classifyPayment(
          amount: amt,
          wallet: w,
          paymentMethod: pm,
          paidAt: ts,
          masterPhone: mPhone,
          masterName: mName,
        );
      }
    }

    // 2. Первичная оплата при закрытии заказа
    final double creditedAmt =
        roundCashAmount(parseOrderAmount(orderData['cash_credited_amount']));
    final double residualInitial = roundCashAmount(totalPaid - debtHistorySum);
    final double initialAmt =
        creditedAmt > 0.009 ? creditedAmt : (residualInitial > 0.009 ? residualInitial : 0.0);

    if (initialAmt > 0.009) {
      final initWallet = (orderData['cash_credited_wallet'] ?? '').toString().trim();
      final initMethod =
          (orderData['payment_method'] ?? CashPaymentMethod.cash).toString();
      final initTs = (orderData['cash_credited_at'] ?? orderData['completed_at'])
          is Timestamp
          ? (orderData['cash_credited_at'] ?? orderData['completed_at'])
              as Timestamp
          : null;
      final initMasterPhone = (orderData['cash_credited_master_phone'] ??
              orderData['assigned_to'] ??
              '')
          .toString();
      final initMasterName = (orderData['cash_credited_master_name'] ??
              orderData['assigned_name'] ??
              '')
          .toString();
      classifyPayment(
        amount: initialAmt,
        wallet: initWallet,
        paymentMethod: initMethod,
        paidAt: initTs,
        masterPhone: initMasterPhone,
        masterName: initMasterName,
      );
    }

    return _LinkedOrderPaymentAnalysis(
      cashInGeneralPaid: roundCashAmount(cashInGeneral),
      unsettledMasterPaid: roundCashAmount(unsettledMaster),
      unsettledMasterName: unsettledMasterName,
      cashlessPaid: roundCashAmount(cashless),
      totalPaid: totalPaid,
      debt: debt,
    );
  }

  /// Диалог возврата из Общей кассы в Сейф (полного или частичного).
  Future<void> _showReturnFromGeneralCashDialog({
    required SafeRefundableExpense expense,
    required double currentDailyCash,
    double? suggestedAmount,
  }) async {
    final double remaining = expense.remainingAmount;
    if (remaining <= 0.009) return;

    final double dailyAvail =
        currentDailyCash > 0 ? currentDailyCash : 0.0;
    double initialAmt = suggestedAmount != null && suggestedAmount > 0.009
        ? (suggestedAmount < remaining ? suggestedAmount : remaining)
        : remaining;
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
                      'Вернуть в сейф',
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
                          'В Общей кассе 0 TMT — недостаточно наличных для перевода в Сейф.',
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
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Переведено из Общей кассы в Сейф: ${formatCashAmount(amt)} TMT',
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

  /// Подтверждение и закрытие возвратного расхода как безнал (без добавления наличных в Сейф).
  Future<void> _confirmCloseAsCashless(
    SafeRefundableExpense expense,
    String orderLabel,
  ) async {
    final c = context.appColors;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: AlertDialog(
          title: const Text('Закрыть как безнал?'),
          content: Text(
            'Возвратный расход по заказу $orderLabel (${formatCashAmount(expense.remainingAmount)} TMT) будет закрыт и убран из «Ожидают возврата».\n\nФизические наличные в Сейф добавлены НЕ будут, баланс Общей кассы не изменится.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Закрыть как безнал'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    try {
      await closeSafeRefundableAsCashless(
        db: FirebaseFirestore.instance,
        expenseId: expense.id,
        comment: 'Заказ $orderLabel оплачен безналом',
        staffPhone: _myPhone,
        staffName: _myName,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Возвратный расход по заказу $orderLabel закрыт как безнал',
            ),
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
    }
  }

  /// Шторка со списком открытых непривязанных возвратных расходов.
  void _showUnlinkedRefundablesSheet({
    required List<SafeRefundableExpense> unlinked,
    required double currentDailyCash,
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
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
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
                  Text(
                    'Открытые возвратные расходы',
                    style: AppTheme.displayStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Доступно в Общей кассе: ${formatCashAmount(currentDailyCash)} TMT',
                    style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: unlinked.length,
                      itemBuilder: (context, idx) {
                        final exp = unlinked[idx];
                        final dateStr = exp.createdAt != null
                            ? DateFormat('dd.MM.yyyy HH:mm')
                                .format(exp.createdAt!.toDate())
                            : 'сейчас';
                        return Card(
                          elevation: 0,
                          margin: const EdgeInsets.only(bottom: 8),
                          color: c.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: c.border),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        exp.comment.isNotEmpty
                                            ? exp.comment
                                            : 'Возвратный расход',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        dateStr,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Остаток: ${formatCashAmount(exp.remainingAmount)} TMT',
                                        style: AppTheme.displayStyle(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w800,
                                          color: c.warning,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: c.success,
                                    foregroundColor: Colors.white,
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    _showReturnFromGeneralCashDialog(
                                      expense: exp,
                                      currentDailyCash: currentDailyCash,
                                    );
                                  },
                                  child: const Text(
                                    'Вернуть в сейф',
                                    style:
                                        TextStyle(fontWeight: FontWeight.w700),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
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

  /// Строит умную плашку для конкретного возвратного расхода, привязанного к заказу.
  Widget _buildLinkedRefundBanner({
    required SafeRefundableExpense expense,
    required CashWalletsState wallets,
  }) {
    final String orderId = expense.linkedOrderId!;
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _getOrderStream(orderId),
      builder: (context, orderSnap) {
        if (!orderSnap.hasData ||
            !orderSnap.data!.exists ||
            orderSnap.data!.data() == null) {
          return const SizedBox.shrink();
        }
        final orderData = orderSnap.data!.data()!;
        final analysis = _analyzeLinkedOrder(
          orderData: orderData,
          wallets: wallets,
        );

        // Заказ ещё не оплачен / закрыт полностью в долг (оплачено 0) — не показываем плашку
        if (analysis.totalPaid <= 0.009) {
          return const SizedBox.shrink();
        }

        final c = context.appColors;
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final String docNum = (orderData['doc_number'] ?? '').toString().trim();
        final String shortId = orderId.length > 6
            ? '#${orderId.substring(0, 6).toUpperCase()}'
            : '#${orderId.toUpperCase()}';
        final String orderLabel = (expense.linkedOrderNumber != null &&
                expense.linkedOrderNumber!.isNotEmpty)
            ? expense.linkedOrderNumber!
            : (docNum.isNotEmpty ? docNum : shortId);

        // 1. В Общую кассу поступила оплата (полная или частичная, напрямую или после сдачи кассы мастером)
        if (analysis.cashInGeneralPaid > 0.009) {
          final bool isPartial = analysis.debt > 0.009;
          final Color tone = isPartial ? c.warning : c.success;
          final String bannerText = isPartial
              ? 'Заказ $orderLabel • Частичная оплата (${formatCashAmount(analysis.cashInGeneralPaid)} TMT) • Остаток возврата: ${formatCashAmount(expense.remainingAmount)} TMT'
              : 'Заказ $orderLabel оплачен • Возвратный расход: остаток ${formatCashAmount(expense.remainingAmount)} TMT';

          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                tone.withOpacity(isDark ? 0.16 : 0.09),
                c.surface,
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tone.withOpacity(0.55), width: 1.2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.assignment_returned_outlined,
                        color: tone, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        bannerText,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: c.success,
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 9,
                      ),
                    ),
                    onPressed: () => _showReturnFromGeneralCashDialog(
                      expense: expense,
                      currentDailyCash: wallets.dailyCash,
                      suggestedAmount: isPartial
                          ? analysis.cashInGeneralPaid
                          : expense.remainingAmount,
                    ),
                    icon: const Icon(Icons.account_balance_outlined, size: 17),
                    label: const Text(
                      'Вернуть в сейф',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        // 2. Оплачен мастеру на выезде, мастер ещё не сдал кассу
        if (analysis.unsettledMasterPaid > 0.009) {
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: c.surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                Icon(Icons.engineering_outlined,
                    size: 19, color: c.textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Заказ $orderLabel • Оплачен мастеру ${analysis.unsettledMasterName}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        // 3. Оплачен безналом (карта / перечисление)
        if (analysis.cashlessPaid > 0.009) {
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                c.accent.withOpacity(isDark ? 0.16 : 0.08),
                c.surface,
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.accent.withOpacity(0.5), width: 1.2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.credit_card_outlined,
                        color: c.accentText, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Заказ $orderLabel (возвратный расход ${formatCashAmount(expense.remainingAmount)} TMT) оплачен безналом',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: c.accentText,
                        side: BorderSide(color: c.accent.withOpacity(0.6)),
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () =>
                          _confirmCloseAsCashless(expense, orderLabel),
                      child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'Закрыть как безнал',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: c.success,
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => _showReturnFromGeneralCashDialog(
                        expense: expense,
                        currentDailyCash: wallets.dailyCash,
                      ),
                      child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'Возместить из Общей кассы',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }

        return const SizedBox.shrink();
      },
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
                            QuerySnapshot<Map<String, dynamic>>>(
                          stream: _refundablesStream,
                          builder: (context, refundsSnap) {
                            if (walletsSnap.connectionState ==
                                    ConnectionState.waiting &&
                                !walletsSnap.hasData) {
                              return Center(
                                child: CircularProgressIndicator(
                                    color: c.accent),
                              );
                            }

                            final wallets = CashWalletsState.fromDoc(
                              walletsSnap.data?.data(),
                            );
                            final allOpenRefundables =
                                (refundsSnap.data?.docs ?? const [])
                                    .map((d) => SafeRefundableExpense.fromDoc(
                                        d.id, d.data()))
                                    .where((e) => e.isOpen)
                                    .toList()
                                  ..sort((a, b) {
                                    final aMs =
                                        a.createdAt?.millisecondsSinceEpoch ??
                                            0;
                                    final bMs =
                                        b.createdAt?.millisecondsSinceEpoch ??
                                            0;
                                    return bMs.compareTo(aMs);
                                  });

                            final linkedRefundables = allOpenRefundables
                                .where((e) => e.hasLinkedOrder)
                                .toList();
                            final unlinkedRefundables = allOpenRefundables
                                .where((e) => !e.hasLinkedOrder)
                                .toList();
                            double unlinkedTotal = 0.0;
                            for (final u in unlinkedRefundables) {
                              unlinkedTotal += u.remainingAmount;
                            }
                            unlinkedTotal = roundCashAmount(unlinkedTotal);

                            return ListView(
                              padding: EdgeInsets.fromLTRB(
                                16,
                                14,
                                16,
                                MediaQuery.of(context).padding.bottom + 36,
                              ),
                              children: [
                                // 1. Верхняя карточка баланса Общей кассы
                                Card(
                                  elevation: 0,
                                  margin: EdgeInsets.zero,
                                  color: Color.alphaBlend(
                                    c.success.withOpacity(isDark ? 0.14 : 0.06),
                                    c.surface,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                        AppTheme.radiusCard),
                                    side: BorderSide(
                                      color: c.success.withOpacity(0.5),
                                      width: 1.2,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.all(18),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.all(9),
                                              decoration: BoxDecoration(
                                                color: c.success.withOpacity(
                                                    isDark ? 0.24 : 0.14),
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              child: Icon(
                                                Icons.point_of_sale_rounded,
                                                color: c.success,
                                                size: 22,
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Text(
                                                'Общая касса',
                                                style: AppTheme.displayStyle(
                                                  fontSize: 17,
                                                  fontWeight: FontWeight.w800,
                                                  color: c.textPrimary,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 16),
                                        Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text(
                                              'Приход',
                                              style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: c.textSecondary,
                                              ),
                                            ),
                                            Text(
                                              '${formatCashAmount(wallets.effectiveDailyShiftIncome)} TMT',
                                              style: AppTheme.displayStyle(
                                                fontSize: 16.5,
                                                fontWeight: FontWeight.w800,
                                                color: c.accentText,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text(
                                              'Расход',
                                              style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: c.textSecondary,
                                              ),
                                            ),
                                            Text(
                                              '${formatCashAmount(wallets.dailyShiftExpense)} TMT',
                                              style: AppTheme.displayStyle(
                                                fontSize: 16.5,
                                                fontWeight: FontWeight.w800,
                                                color: c.danger,
                                              ),
                                            ),
                                          ],
                                        ),
                                        Divider(height: 22, color: c.border),
                                        Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text(
                                              'Итог',
                                              style: AppTheme.displayStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w800,
                                                color: c.textPrimary,
                                              ),
                                            ),
                                            Text(
                                              '${formatCashAmount(wallets.dailyCash)} TMT',
                                              style: AppTheme.displayStyle(
                                                fontSize: 24,
                                                fontWeight: FontWeight.w800,
                                                color: wallets.dailyCash < 0
                                                    ? c.danger
                                                    : c.success,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 16),

                                // 2. Умные плашки возвратных расходов (строго над кнопкой «Закрыть кассу»)
                                ...linkedRefundables.map(
                                  (exp) => _buildLinkedRefundBanner(
                                    expense: exp,
                                    wallets: wallets,
                                  ),
                                ),

                                if (unlinkedRefundables.isNotEmpty)
                                  InkWell(
                                    borderRadius: BorderRadius.circular(12),
                                    onTap: () => _showUnlinkedRefundablesSheet(
                                      unlinked: unlinkedRefundables,
                                      currentDailyCash: wallets.dailyCash,
                                    ),
                                    child: Container(
                                      margin: const EdgeInsets.only(bottom: 12),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 11,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Color.alphaBlend(
                                          c.warning
                                              .withOpacity(isDark ? 0.16 : 0.09),
                                          c.surface,
                                        ),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: c.warning.withOpacity(0.55),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.assignment_return_outlined,
                                            color: c.warning,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              'Есть открытые возвратные расходы (${unlinkedRefundables.length} шт. на ${formatCashAmount(unlinkedTotal)} TMT)',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w700,
                                                color: c.textPrimary,
                                              ),
                                            ),
                                          ),
                                          Icon(
                                            Icons.chevron_right_rounded,
                                            color: c.textSecondary,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),

                                // 3. Кнопка «Закрыть кассу»
                                ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: c.warning,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 13,
                                    ),
                                  ),
                                  onPressed: wallets.dailyCash > 0.009
                                      ? () => showCloseGeneralCashDialog(
                                            context: context,
                                            currentDailyCash: wallets.dailyCash,
                                            staffPhone: _myPhone,
                                            staffName: _myName,
                                          )
                                      : null,
                                  icon: const Icon(
                                    Icons.assignment_turned_in_outlined,
                                    size: 20,
                                  ),
                                  label: const FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      'Закрыть кассу',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 12),

                                // 4. Ленивая кнопка «Показать историю» / «Скрыть историю»
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: c.accentText,
                                    side: BorderSide(
                                      color: c.accent.withOpacity(0.55),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                  ),
                                  onPressed: _toggleHistory,
                                  icon: Icon(
                                    _isHistoryVisible
                                        ? Icons.visibility_off_outlined
                                        : Icons.history_rounded,
                                    size: 19,
                                  ),
                                  label: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      _isHistoryVisible
                                          ? 'Скрыть историю'
                                          : 'Показать историю',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),

                                // 5. История текущей смены Общей кассы (подписывается ТОЛЬКО после нажатия)
                                if (_isHistoryVisible &&
                                    _operationsStream != null) ...[
                                  const SizedBox(height: 18),
                                  StreamBuilder<
                                      QuerySnapshot<Map<String, dynamic>>>(
                                    stream: _operationsStream,
                                    builder: (context, opsSnap) {
                                      if (opsSnap.connectionState ==
                                              ConnectionState.waiting &&
                                          !opsSnap.hasData) {
                                        return Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 24,
                                          ),
                                          child: Center(
                                            child: CircularProgressIndicator(
                                              color: c.accent,
                                            ),
                                          ),
                                        );
                                      }

                                      final sortedOps =
                                          (opsSnap.data?.docs ?? const [])
                                              .map((d) => d.data())
                                              .toList()
                                            ..sort((a, b) {
                                              final aTs =
                                                  a['created_at'] as Timestamp?;
                                              final bTs =
                                                  b['created_at'] as Timestamp?;
                                              if (aTs == null && bTs == null) {
                                                return 0;
                                              }
                                              if (aTs == null) return -1;
                                              if (bTs == null) return 1;
                                              return bTs.compareTo(aTs);
                                            });

                                      final shiftOps =
                                          computeGeneralCashShiftOps(
                                        wallets: wallets,
                                        sortedOps: sortedOps,
                                      );

                                      return Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Text(
                                            'ИСТОРИЯ ТЕКУЩЕЙ СМЕНЫ (${shiftOps.length})',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w800,
                                              letterSpacing: 0.9,
                                              color: c.textSecondary,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          if (shiftOps.isEmpty)
                                            Card(
                                              elevation: 0,
                                              color: c.surface,
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                side:
                                                    BorderSide(color: c.border),
                                              ),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.all(20),
                                                child: Center(
                                                  child: Text(
                                                    'Операций за текущую смену пока нет.',
                                                    style: TextStyle(
                                                      color: c.textSecondary,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            )
                                          else
                                            ...buildGroupedCashHistoryList(
                                              context,
                                              shiftOps,
                                            ),
                                        ],
                                      );
                                    },
                                  ),
                                ],
                              ],
                            );
                          },
                        );
                      },
                    ),
                  ),
      ),
    );
  }
}
