import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/debt_helper.dart';
import '../widgets/responsive_layout.dart';
import 'general_cash_screen.dart';

class SafeScreen extends StatefulWidget {
  const SafeScreen({super.key});

  @override
  State<SafeScreen> createState() => _SafeScreenState();
}

class _SafeScreenState extends State<SafeScreen> {
  String _myPhone = '';
  String _myName = 'Сотрудник';
  String _myRole = 'Исполнитель (Мастер)';
  List<dynamic> _myPermissions = [];
  bool _isLoadingRole = true;

  // Второй слой по умолчанию свёрнут, чтобы сначала была чистая общая картина
  bool _isDetailsExpanded = false;
  bool _isPaidBillsExpanded = false;
  bool _didSyncBills = false;

  // Ленивая история операций Сейфа (по умолчанию скрыта и НЕ подписывается на Firestore)
  bool _isHistoryVisible = false;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _safeHistoryStream;
  DateTimeRange? _historyDateRange;
  String _historyTypeFilter = 'all'; // 'all' | 'income' | 'expense'

  // Все основные стримы строго в initState() (0 новых составных индексов Firestore)
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _walletsStream;
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _safeConfigStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _refundablesStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _monthlyBillsStream;

  bool get _isOwner => isOwnerRole(_myRole);
  bool get _canManageSafe => canViewFullCashRegister(_myRole, _myPermissions);

  @override
  void initState() {
    super.initState();
    final db = FirebaseFirestore.instance;
    _walletsStream = cashWalletsDocRef(db).snapshots();
    _safeConfigStream = safeConfigDocRef(db).snapshots();
    _refundablesStream = safeRefundableExpensesColRef(db).snapshots();
    _monthlyBillsStream = safeMonthlyBillsColRef(db).snapshots();
    _loadUserRole();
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

      if (canViewFullCashRegister(role, perms) && !_didSyncBills) {
        _didSyncBills = true;
        try {
          await syncSafeMonthlyBills(db: FirebaseFirestore.instance);
        } catch (e) {
          debugPrint('Ошибка синхронизации обязательных платежей: $e');
        }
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
      switch (e.code) {
        case 'unavailable':
          return 'Нет связи с сервером. Проверьте интернет.';
        case 'permission-denied':
          return 'Недостаточно прав для выполнения операции.';
        case 'aborted':
          return 'Данные были одновременно изменены. Попробуйте ещё раз.';
        default:
          return 'Ошибка операции: ${e.message ?? e.code}';
      }
    }
    return e.toString().replaceFirst('Exception: ', '');
  }

  // ==================== ПИКЕР ЗАКАЗА ДЛЯ ПРИВЯЗКИ ВОЗВРАТНОГО РАСХОДА ====================
  Future<Map<String, String>?> _showOrderLinkPickerDialog() async {
    final searchCtrl = TextEditingController();
    final ordersFuture = FirebaseFirestore.instance.collection('orders').get();
    Map<String, String>? picked;

    await showDialog(
      context: context,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            final query = searchCtrl.text.trim().toLowerCase();

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.link_rounded, color: c.accentText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Привязать к заказу',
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
                width: 460,
                height: 420,
                child: Column(
                  children: [
                    TextField(
                      controller: searchCtrl,
                      style: TextStyle(color: c.textPrimary),
                      onChanged: (_) => setDlgState(() {}),
                      decoration: InputDecoration(
                        hintText: 'Поиск по MS-..., имени или телефону...',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: query.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close_rounded, size: 18),
                                onPressed: () => setDlgState(() {
                                  searchCtrl.clear();
                                }),
                              )
                            : null,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: FutureBuilder<QuerySnapshot<Map<String, dynamic>>>(
                        future: ordersFuture,
                        builder: (context, snap) {
                          if (snap.connectionState == ConnectionState.waiting) {
                            return Center(
                              child:
                                  CircularProgressIndicator(color: c.accent),
                            );
                          }
                          final allDocs = (snap.data?.docs ?? const []).toList()
                            ..sort((a, b) {
                              final aTs = a.data()['created_at'] as Timestamp?;
                              final bTs = b.data()['created_at'] as Timestamp?;
                              if (aTs == null && bTs == null) return 0;
                              if (aTs == null) return 1;
                              if (bTs == null) return -1;
                              return bTs.compareTo(aTs);
                            });

                          final filtered = allDocs.where((doc) {
                            final d = doc.data();
                            if (d['is_just_delayed'] == true) return false;
                            if (d['status'] == 'canceled') return false;
                            if (query.isEmpty) return true;
                            final docNum =
                                (d['doc_number'] ?? '').toString().toLowerCase();
                            final orderNum = (d['order_number'] ?? '')
                                .toString()
                                .toLowerCase();
                            final client = (d['client_name'] ?? '')
                                .toString()
                                .toLowerCase();
                            final phone =
                                (d['phone'] ?? '').toString().toLowerCase();
                            final problem =
                                (d['problem'] ?? '').toString().toLowerCase();
                            return docNum.contains(query) ||
                                orderNum.contains(query) ||
                                client.contains(query) ||
                                phone.contains(query) ||
                                problem.contains(query) ||
                                doc.id.toLowerCase().contains(query);
                          }).take(50).toList();

                          if (filtered.isEmpty) {
                            return Center(
                              child: Text(
                                'Заказы не найдены',
                                style: TextStyle(color: c.textSecondary),
                              ),
                            );
                          }

                          return ListView.separated(
                            itemCount: filtered.length,
                            separatorBuilder: (_, __) =>
                                Divider(height: 1, color: c.border),
                            itemBuilder: (context, idx) {
                              final doc = filtered[idx];
                              final d = doc.data();
                              final rawDocNum =
                                  (d['doc_number'] ?? '').toString().trim();
                              final shortId = doc.id.length > 6
                                  ? '#${doc.id.substring(0, 6).toUpperCase()}'
                                  : '#${doc.id.toUpperCase()}';
                              final numberLabel =
                                  rawDocNum.isNotEmpty ? rawDocNum : shortId;
                              final clientName =
                                  (d['client_name'] ?? 'Клиент')
                                      .toString()
                                      .trim();
                              final phone =
                                  (d['phone'] ?? '').toString().trim();
                              final problem =
                                  (d['problem'] ?? d['device_type'] ?? '')
                                      .toString()
                                      .trim();

                              return ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                title: Text(
                                  '$numberLabel • $clientName',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: c.textPrimary,
                                  ),
                                ),
                                subtitle: Text(
                                  [phone, problem]
                                      .where((s) => s.isNotEmpty)
                                      .join(' • '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: c.textSecondary,
                                  ),
                                ),
                                onTap: () {
                                  picked = {
                                    'id': doc.id,
                                    'number': numberLabel,
                                    'client': clientName,
                                  };
                                  Navigator.pop(ctx);
                                },
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child:
                      Text('Отмена', style: TextStyle(color: c.textSecondary)),
                ),
              ],
            );
          },
        ),
      ),
    );

    searchCtrl.dispose();
    return picked;
  }

  // ==================== ДИАЛОГ: РАСХОД ИЗ СЕЙФА ====================
  Future<void> _showSafeExpenseDialog(
    CashWalletsState wallets, {
    required double envelopesSum,
  }) async {
    if (!_canManageSafe) return;

    final amountCtrl = TextEditingController();
    final commentCtrl = TextEditingController();
    bool isRefundable = false;
    String? linkedOrderId;
    String? linkedOrderNumber;
    String? linkedOrderClient;
    bool isSaving = false;
    String? errorText;

    final double physicalSafe =
        wallets.safeCash > 0 ? wallets.safeCash : 0.0;
    final double availableSafe =
        roundCashAmount(wallets.safeCash - envelopesSum);

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            final double entered = parseOrderAmount(amountCtrl.text);
            final bool isOver = entered > physicalSafe + 0.009;
            final bool isZero = physicalSafe <= 0.009;
            final bool willBorrowFromEnvelopes =
                !isOver && entered > 0.009 && entered > availableSafe + 0.009;
            final double borrowExceed = willBorrowFromEnvelopes
                ? roundCashAmount(
                    entered - (availableSafe > 0 ? availableSafe : 0.0),
                  )
                : 0.0;

            return AlertDialog(
              title: Row(
                children: [
                  Icon(
                    isRefundable
                        ? Icons.assignment_return_outlined
                        : Icons.remove_circle_outline_rounded,
                    color: isRefundable ? c.warning : c.danger,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Расход из сейфа',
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
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: (isOver || isZero)
                              ? c.danger.withOpacity(0.10)
                              : c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: (isOver || isZero)
                                ? c.danger.withOpacity(0.5)
                                : c.border,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'В наличии: ${formatCashAmount(physicalSafe)} TMT',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: (isOver || isZero)
                                          ? c.danger
                                          : c.textPrimary,
                                    ),
                                  ),
                                  Text(
                                    'Доступно: ${formatCashAmount(availableSafe)} TMT',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: availableSafe < -0.009
                                          ? c.warning
                                          : c.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (physicalSafe > 0.009)
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                ),
                                onPressed: isSaving
                                    ? null
                                    : () => setDlgState(() {
                                          amountCtrl.text =
                                              formatCashAmount(physicalSafe);
                                          errorText = null;
                                        }),
                                child: const Text(
                                  'Вся сумма',
                                  style: TextStyle(fontWeight: FontWeight.w700),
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
                          labelText: 'Сумма (TMT) *',
                          prefixIcon: Icon(
                            Icons.payments_outlined,
                            color: isRefundable ? c.warning : c.danger,
                          ),
                          errorText: isOver
                              ? 'Недостаточно средств: в наличии ${formatCashAmount(physicalSafe)} TMT'
                              : null,
                        ),
                      ),
                      if (willBorrowFromEnvelopes) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: c.warning.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: c.warning.withOpacity(0.55),
                            ),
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
                                  availableSafe >= -0.009
                                      ? 'Превышает «Доступно» на ${formatCashAmount(borrowExceed)} TMT — будет временно взято из конвертов'
                                      : '«Доступно» уже в минусе — ${formatCashAmount(borrowExceed)} TMT будет временно взято из конвертов',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: c.warning,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: isRefundable
                              ? c.warning.withOpacity(0.10)
                              : c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isRefundable
                                ? c.warning.withOpacity(0.55)
                                : c.border,
                          ),
                        ),
                        child: CheckboxListTile(
                          value: isRefundable,
                          activeColor: c.warning,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 2,
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            'Возвратный расход',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Спишется из «В наличии» и попадёт в «Ожидают возврата».',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: c.textSecondary,
                            ),
                          ),
                          onChanged: isSaving
                              ? null
                              : (val) => setDlgState(() {
                                    isRefundable = val == true;
                                    if (!isRefundable) {
                                      linkedOrderId = null;
                                      linkedOrderNumber = null;
                                      linkedOrderClient = null;
                                    }
                                  }),
                        ),
                      ),
                      if (isRefundable) ...[
                        const SizedBox(height: 12),
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: isSaving
                              ? null
                              : () async {
                                  final sel =
                                      await _showOrderLinkPickerDialog();
                                  if (sel != null) {
                                    setDlgState(() {
                                      linkedOrderId = sel['id'];
                                      linkedOrderNumber = sel['number'];
                                      linkedOrderClient = sel['client'];
                                    });
                                  }
                                },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 11,
                            ),
                            decoration: BoxDecoration(
                              color: linkedOrderId != null
                                  ? c.accent.withOpacity(0.08)
                                  : c.surfaceSubtle,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: linkedOrderId != null
                                    ? c.accent
                                    : c.border,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.link_rounded,
                                  size: 18,
                                  color: linkedOrderId != null
                                      ? c.accentText
                                      : c.textSecondary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    linkedOrderId != null
                                        ? 'Заказ: $linkedOrderNumber${(linkedOrderClient ?? '').isNotEmpty ? ' • $linkedOrderClient' : ''}'
                                        : 'Привязать к заказу (необязательно)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: linkedOrderId != null
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: linkedOrderId != null
                                          ? c.accentText
                                          : c.textSecondary,
                                    ),
                                  ),
                                ),
                                if (linkedOrderId != null)
                                  GestureDetector(
                                    onTap: isSaving
                                        ? null
                                        : () => setDlgState(() {
                                              linkedOrderId = null;
                                              linkedOrderNumber = null;
                                              linkedOrderClient = null;
                                            }),
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                      color: c.danger,
                                    ),
                                  )
                                else
                                  Icon(
                                    Icons.search_rounded,
                                    size: 18,
                                    color: c.textSecondary,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      TextField(
                        controller: commentCtrl,
                        enabled: !isSaving,
                        maxLines: 2,
                        minLines: 1,
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (_) {
                          if (errorText != null) {
                            setDlgState(() => errorText = null);
                          }
                        },
                        decoration: const InputDecoration(
                          labelText: 'Комментарий / Подробности *',
                          prefixIcon: Icon(Icons.edit_note_rounded),
                        ),
                      ),
                      if (isZero && errorText == null) ...[
                        const SizedBox(height: 10),
                        Text(
                          'Недостаточно средств: в наличии в Сейфе 0 TMT',
                          style: TextStyle(
                            color: c.danger,
                            fontSize: 12.5,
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isRefundable ? c.warning : c.danger,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving || isOver || isZero)
                      ? null
                      : () async {
                          final amount = parseOrderAmount(amountCtrl.text);
                          final comment = commentCtrl.text.trim();
                          if (amount <= 0) {
                            setDlgState(() => errorText =
                                'Введите корректную сумму больше 0 TMT');
                            return;
                          }
                          if (amount > physicalSafe + 0.009) {
                            setDlgState(() => errorText =
                                'Недостаточно средств: в наличии ${formatCashAmount(physicalSafe)} TMT');
                            return;
                          }
                          if (comment.isEmpty) {
                            setDlgState(() => errorText =
                                'Укажите комментарий к расходу');
                            return;
                          }

                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });

                          try {
                            if (isRefundable) {
                              await recordSafeRefundableExpense(
                                db: FirebaseFirestore.instance,
                                amount: amount,
                                comment: comment,
                                staffPhone: _myPhone,
                                staffName: _myName,
                                linkedOrderId: linkedOrderId,
                                linkedOrderNumber: linkedOrderNumber,
                              );
                            } else {
                              await recordManualCashOperation(
                                db: FirebaseFirestore.instance,
                                isIncome: false,
                                wallet: CashWalletType.safeCash,
                                amount: amount,
                                comment: comment,
                                staffPhone: _myPhone,
                                staffName: _myName,
                              );
                            }
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    isRefundable
                                        ? 'Возвратный расход ${formatCashAmount(amount)} TMT записан!'
                                        : 'Расход ${formatCashAmount(amount)} TMT из Сейфа записан!',
                                  ),
                                  backgroundColor: Colors.orange,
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('СПИСАТЬ'),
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

  // ==================== ДИАЛОГ: ВЕРНУТЬ ВОЗВРАТНЫЙ РАСХОД ====================
  Future<void> _showReturnRefundableDialog({
    required SafeRefundableExpense expense,
    required CashWalletsState wallets,
  }) async {
    final double remaining = expense.remainingAmount;
    if (remaining <= 0.009) return;

    final amountCtrl =
        TextEditingController(text: formatCashAmount(remaining));
    final commentCtrl = TextEditingController();
    bool fromDailyCash = true; // По умолчанию «Из Общей кассы»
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
            final double dailyAvail =
                wallets.dailyCash > 0 ? wallets.dailyCash : 0.0;
            final bool overRemaining = entered > remaining + 0.009;
            final bool overDaily =
                fromDailyCash && entered > dailyAvail + 0.009;
            final bool dailyEmpty = fromDailyCash && dailyAvail <= 0.009;

            String? amountError;
            if (overRemaining) {
              amountError =
                  'Не больше остатка (${formatCashAmount(remaining)} TMT)';
            } else if (overDaily) {
              amountError =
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
                width: 450,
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
                            Text(
                              expense.comment.isNotEmpty
                                  ? expense.comment
                                  : 'Возвратный расход',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Осталось вернуть: ${formatCashAmount(remaining)} TMT'
                              '${expense.returnedAmount > 0.009 ? ' (из ${formatCashAmount(expense.amount)} TMT)' : ''}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: c.warning,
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
                              'Можно вернуть частично или всю сумму (${formatCashAmount(remaining)} TMT)',
                          errorText: amountError,
                          prefixIcon: Icon(Icons.payments_outlined,
                              color: c.success),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Источник возврата',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      _buildRadioOptionCard(
                        selected: fromDailyCash,
                        title: 'Из Общей кассы',
                        subtitle:
                            'Доступно в Общей кассе: ${formatCashAmount(dailyAvail)} TMT (переложим в Сейф)',
                        icon: Icons.point_of_sale_rounded,
                        accent: c.success,
                        onTap: isSaving
                            ? null
                            : () => setDlgState(() {
                                  fromDailyCash = true;
                                  errorText = null;
                                }),
                      ),
                      const SizedBox(height: 8),
                      _buildRadioOptionCard(
                        selected: !fromDailyCash,
                        title: 'Напрямую в Сейф',
                        subtitle:
                            'Возврат поставщика / на руки мимо Общей кассы — просто пополнит Сейф',
                        icon: Icons.account_balance_outlined,
                        accent: c.accentText,
                        onTap: isSaving
                            ? null
                            : () => setDlgState(() {
                                  fromDailyCash = false;
                                  errorText = null;
                                }),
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
                          'В Общей кассе 0 TMT — выберите «Напрямую в Сейф» или пополните Общую кассу.',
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.success,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving ||
                          overRemaining ||
                          overDaily ||
                          dailyEmpty)
                      ? null
                      : () async {
                          final amount = parseOrderAmount(amountCtrl.text);
                          if (amount <= 0) {
                            setDlgState(() => errorText =
                                'Введите сумму больше 0 TMT');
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
                              amount: amount,
                              fromDailyCash: fromDailyCash,
                              comment: commentCtrl.text.trim(),
                              staffPhone: _myPhone,
                              staffName: _myName,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Возвращено в Сейф: ${formatCashAmount(amount)} TMT',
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

  // ==================== ШТОРКА: ПОДРОБНЕЕ О ВОЗВРАТАХ ====================
  Future<void> _showRefundablesBottomSheet({
    required List<SafeRefundableExpense> openRefundables,
    required CashWalletsState wallets,
  }) async {
    double totalRemaining = 0.0;
    for (final item in openRefundables) {
      totalRemaining += item.remainingAmount;
    }
    totalRemaining = roundCashAmount(totalRemaining);

    await showModalBottomSheet(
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
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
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
                      Icon(
                        Icons.assignment_return_outlined,
                        color: c.warning,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Ожидают возврата (${openRefundables.length})',
                          style: AppTheme.displayStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                      Text(
                        '${formatCashAmount(totalRemaining)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: c.warning,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (openRefundables.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(
                          'Открытых возвратных расходов нет.',
                          style: TextStyle(color: c.textSecondary),
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: openRefundables.length,
                        itemBuilder: (_, idx) {
                          final item = openRefundables[idx];
                          final String dateStr = item.createdAt != null
                              ? DateFormat('dd.MM.yyyy HH:mm')
                                  .format(item.createdAt!.toDate())
                              : 'сейчас';
                          final bool hasPartial = item.returnedAmount > 0.009;

                          return Card(
                            elevation: 0,
                            margin: const EdgeInsets.only(bottom: 8),
                            color: c.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: BorderSide(
                                color: c.warning.withOpacity(0.5),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            if (item.hasLinkedOrder)
                                              InkWell(
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                                onTap: () {
                                                  Navigator.pop(ctx);
                                                  openOrderDetailsById(
                                                    context,
                                                    item.linkedOrderId!,
                                                  );
                                                },
                                                child: Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 7,
                                                    vertical: 2,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: c.accent
                                                        .withOpacity(0.14),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                    border: Border.all(
                                                      color: c.accent
                                                          .withOpacity(0.45),
                                                    ),
                                                  ),
                                                  child: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Text(
                                                        item.linkedOrderNumber !=
                                                                    null &&
                                                                item
                                                                    .linkedOrderNumber!
                                                                    .isNotEmpty
                                                            ? 'Заказ ${item.linkedOrderNumber}'
                                                            : 'Заказ',
                                                        style: TextStyle(
                                                          fontSize: 11,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          color: c.accentText,
                                                          decoration:
                                                              TextDecoration
                                                                  .underline,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 2),
                                                      Icon(
                                                        Icons
                                                            .open_in_new_rounded,
                                                        size: 11,
                                                        color: c.accentText,
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              )
                                            else
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: c.surfaceSubtle,
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                  border: Border.all(
                                                    color: c.border,
                                                  ),
                                                ),
                                                child: Text(
                                                  'Без заказа',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    color: c.textSecondary,
                                                  ),
                                                ),
                                              ),
                                            Text(
                                              dateStr,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: c.textSecondary,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 5),
                                        Text(
                                          item.comment.isNotEmpty
                                              ? item.comment
                                              : 'Возвратный расход',
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                            color: c.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 2,
                                          children: [
                                            Text(
                                              'Остаток: ${formatCashAmount(item.remainingAmount)} TMT',
                                              style: AppTheme.displayStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w800,
                                                color: c.warning,
                                              ),
                                            ),
                                            if (hasPartial)
                                              Text(
                                                '(из ${formatCashAmount(item.amount)} TMT)',
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  color: c.textSecondary,
                                                ),
                                              ),
                                          ],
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
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 10,
                                      ),
                                    ),
                                    onPressed: () {
                                      Navigator.pop(ctx);
                                      _showReturnRefundableDialog(
                                        expense: item,
                                        wallets: wallets,
                                      );
                                    },
                                    child: const Text(
                                      'Вернуть',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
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

  // ==================== ДИАЛОГИ КОНВЕРТА ====================
  Future<void> _showEnvelopeReserveDialog({
    required SafeEnvelope envelope,
    required CashWalletsState wallets,
    required double availableSafe,
  }) async {
    final amountCtrl = TextEditingController();
    final commentCtrl = TextEditingController();
    final double safeAvailPositive = availableSafe > 0 ? availableSafe : 0.0;
    final double dailyAvail =
        wallets.dailyCash > 0 ? wallets.dailyCash : 0.0;
    bool fromDailyCash =
        safeAvailPositive <= 0.009 && dailyAvail > 0.009;
    bool isSaving = false;
    String? errorText;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            final double activeLimit =
                fromDailyCash ? dailyAvail : safeAvailPositive;
            final double entered = parseOrderAmount(amountCtrl.text);
            final bool isOver = entered > activeLimit + 0.009;
            final bool isZero = activeLimit <= 0.009;

            return AlertDialog(
              title: Text(
                'Отложить в «${envelope.title}»',
                style: AppTheme.displayStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Источник средств',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      _buildRadioOptionCard(
                        selected: !fromDailyCash,
                        title: 'Из доступных в Сейфе',
                        subtitle: safeAvailPositive > 0.009
                            ? 'Доступно в Сейфе: ${formatCashAmount(safeAvailPositive)} TMT (бронь внутри Сейфа)'
                            : 'Недоступно (Доступно: ${formatCashAmount(availableSafe)} TMT)',
                        icon: Icons.account_balance_outlined,
                        accent: c.accentText,
                        onTap: (isSaving || safeAvailPositive <= 0.009)
                            ? null
                            : () => setDlgState(() {
                                  fromDailyCash = false;
                                  errorText = null;
                                }),
                      ),
                      const SizedBox(height: 8),
                      _buildRadioOptionCard(
                        selected: fromDailyCash,
                        title: 'Из Общей кассы',
                        subtitle:
                            'В Общей кассе: ${formatCashAmount(dailyAvail)} TMT — одной операцией переведёт в Сейф и в этот конверт',
                        icon: Icons.point_of_sale_rounded,
                        accent: c.success,
                        onTap: (isSaving || dailyAvail <= 0.009)
                            ? null
                            : () => setDlgState(() {
                                  fromDailyCash = true;
                                  errorText = null;
                                }),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: (isOver || isZero)
                              ? c.danger.withOpacity(0.10)
                              : c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: (isOver || isZero)
                                ? c.danger.withOpacity(0.5)
                                : c.border,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                fromDailyCash
                                    ? 'В Общей кассе: ${formatCashAmount(dailyAvail)} TMT'
                                    : 'Доступно в Сейфе: ${formatCashAmount(safeAvailPositive)} TMT',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: (isOver || isZero)
                                      ? c.danger
                                      : c.textPrimary,
                                ),
                              ),
                            ),
                            if (activeLimit > 0.009)
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: isSaving
                                    ? null
                                    : () => setDlgState(() {
                                          amountCtrl.text =
                                              formatCashAmount(activeLimit);
                                          errorText = null;
                                        }),
                                child: const Text('Всё'),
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
                          labelText: fromDailyCash
                              ? 'Сумма перевода в конверт (TMT) *'
                              : 'Сумма брони (TMT) *',
                          helperText: fromDailyCash
                              ? 'Вычтет из Общей кассы, пополнит «В наличии» Сейфа и сразу положит в конверт.'
                              : 'Бронирует сумму из доступных в Сейфе, физические купюры не списываются.',
                          helperMaxLines: 2,
                          errorText: isOver
                              ? 'Недостаточно средств (доступно ${formatCashAmount(activeLimit)} TMT)'
                              : null,
                          prefixIcon: const Icon(Icons.account_balance_outlined),
                        ),
                      ),
                      if (fromDailyCash) ...[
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: (isSaving || isOver || isZero)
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
                            if (fromDailyCash) {
                              await transferDailyCashToSafeEnvelope(
                                db: FirebaseFirestore.instance,
                                envelopeId: envelope.id,
                                amount: amt,
                                comment: commentCtrl.text.trim(),
                                staffPhone: _myPhone,
                                staffName: _myName,
                              );
                            } else {
                              await reserveToSafeEnvelope(
                                db: FirebaseFirestore.instance,
                                envelopeId: envelope.id,
                                amount: amt,
                                staffPhone: _myPhone,
                              );
                            }
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    fromDailyCash
                                        ? 'Переведено из Общей кассы ${formatCashAmount(amt)} TMT в «${envelope.title}»'
                                        : 'Отложено ${formatCashAmount(amt)} TMT в «${envelope.title}»',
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(fromDailyCash ? 'ПЕРЕВЕСТИ' : 'ОТЛОЖИТЬ'),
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

  Future<void> _showEnvelopeReleaseDialog(SafeEnvelope envelope) async {
    if (envelope.reservedAmount <= 0.009) return;
    final amountCtrl = TextEditingController(
      text: formatCashAmount(envelope.reservedAmount),
    );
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
            final bool isOver = entered > envelope.reservedAmount + 0.009;

            return AlertDialog(
              title: Text(
                'Убрать бронь: «${envelope.title}»',
                style: AppTheme.displayStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Отложено в конверте: ${formatCashAmount(envelope.reservedAmount)} TMT',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.textSecondary,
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
                          labelText: 'Сколько вернуть в общий пул (TMT) *',
                          errorText: isOver
                              ? 'Не больше ${formatCashAmount(envelope.reservedAmount)} TMT'
                              : null,
                          prefixIcon: const Icon(Icons.undo_rounded),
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: (isSaving || isOver)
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
                            await releaseFromSafeEnvelope(
                              db: FirebaseFirestore.instance,
                              envelopeId: envelope.id,
                              amount: amt,
                              staffPhone: _myPhone,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Бронь ${formatCashAmount(amt)} TMT возвращена в общий пул сейфа',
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('УБРАТЬ БРОНЬ'),
                ),
              ],
            );
          },
        ),
      ),
    );

    amountCtrl.dispose();
  }

  Future<void> _showEnvelopeSpendDialog({
    required SafeEnvelope envelope,
    required CashWalletsState wallets,
  }) async {
    final double physicalSafe =
        wallets.safeCash > 0 ? wallets.safeCash : 0.0;
    final double maxSpend = envelope.reservedAmount < physicalSafe
        ? envelope.reservedAmount
        : physicalSafe;
    if (maxSpend <= 0.009) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            physicalSafe <= 0.009
                ? 'Физически в Сейфе 0 TMT — сначала верните возвратные расходы или пополните Сейф.'
                : 'В конверте 0 TMT — нечего выдать.',
          ),
        ),
      );
      return;
    }

    final amountCtrl =
        TextEditingController(text: formatCashAmount(maxSpend));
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
            final bool overEnv = entered > envelope.reservedAmount + 0.009;
            final bool overPhys = entered > physicalSafe + 0.009;

            String? err;
            if (overEnv) {
              err =
                  'В конверте только ${formatCashAmount(envelope.reservedAmount)} TMT';
            } else if (overPhys) {
              err =
                  'Физически в Сейфе доступно только ${formatCashAmount(physicalSafe)} TMT';
            }

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.outbox_rounded, color: c.danger),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Выдать / Списать: «${envelope.title}»',
                      style: AppTheme.displayStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 430,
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
                            Text(
                              'В конверте: ${formatCashAmount(envelope.reservedAmount)} TMT  •  Физически в Сейфе: ${formatCashAmount(physicalSafe)} TMT',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Реальный невозвратный расход: спишется и из конверта, и из физического Сейфа.',
                              style: TextStyle(
                                fontSize: 11.5,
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
                          labelText: 'Сумма выдачи / списания (TMT) *',
                          errorText: err,
                          prefixIcon:
                              Icon(Icons.payments_outlined, color: c.danger),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: commentCtrl,
                        enabled: !isSaving,
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Комментарий (необязательно)',
                          hintText: 'Например: выдача зарплаты, покупка стола',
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.danger,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving || overEnv || overPhys)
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
                            await spendFromSafeEnvelope(
                              db: FirebaseFirestore.instance,
                              envelopeId: envelope.id,
                              amount: amt,
                              comment: commentCtrl.text.trim(),
                              staffPhone: _myPhone,
                              staffName: _myName,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Списано ${formatCashAmount(amt)} TMT из конверта «${envelope.title}»',
                                  ),
                                  backgroundColor: Colors.orange,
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('ВЫДАТЬ / СПИСАТЬ'),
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

  // ==================== ДИАЛОГ: ЗАПЛАНИРОВАТЬ ПЕРЕЧИСЛЕНИЕМ ====================
  Future<void> _showPlanNonCashBillDialog({
    required SafeMonthlyBill bill,
  }) async {
    if (!bill.isUnpaid) return;
    final double remaining = bill.remainingAmount > 0.009
        ? bill.remainingAmount
        : bill.amount;
    if (remaining <= 0.009) return;

    final bool hadPlan = bill.hasPlannedNonCash;
    final double initialAmount =
        hadPlan ? bill.effectivePlannedNonCash : remaining;
    final amountCtrl = TextEditingController(
      text: formatCashAmount(initialAmount),
    );
    bool isSaving = false;
    String? errorText;

    final String monthLabel = formatSafeMonthKeyLabel(bill.monthKey);

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            final double entered = parseOrderAmount(amountCtrl.text);
            final bool isOver = entered > remaining + 0.009;
            final double previewCashLoad = !isOver && entered > 0.009
                ? roundCashAmount(remaining - entered)
                : remaining;
            final double clampedCashLoad =
                previewCashLoad > 0.009 ? previewCashLoad : 0.0;

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.credit_card_outlined, color: c.success),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'План оплаты перечислением',
                      style: AppTheme.displayStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 430,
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
                            Text(
                              '${bill.title} • $monthLabel',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Остаток к оплате: ${formatCashAmount(remaining)} TMT',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                  ),
                                  onPressed: isSaving
                                      ? null
                                      : () => setDlgState(() {
                                            amountCtrl.text =
                                                formatCashAmount(remaining);
                                            errorText = null;
                                          }),
                                  child: const Text(
                                    'Весь остаток',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Счёт останется в чек-листе до фактической оплаты, но сразу разгрузит наличный Сейф.',
                              style: TextStyle(
                                fontSize: 11.5,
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
                          labelText: 'Сумма перечислением (TMT) *',
                          helperText: !isOver && entered > 0.009
                              ? 'Безнал: ${formatCashAmount(entered)} TMT • В нагрузке на Сейф: ${formatCashAmount(clampedCashLoad)} TMT'
                              : 'Укажите всю сумму остатка или часть',
                          helperMaxLines: 2,
                          errorText: isOver
                              ? 'Не больше остатка (${formatCashAmount(remaining)} TMT)'
                              : null,
                          prefixIcon: Icon(
                            Icons.credit_card_outlined,
                            color: c.success,
                          ),
                        ),
                      ),
                      if (hadPlan) ...[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: c.danger,
                            side: BorderSide(
                              color: c.danger.withOpacity(0.55),
                            ),
                          ),
                          onPressed: isSaving
                              ? null
                              : () async {
                                  setDlgState(() {
                                    errorText = null;
                                    isSaving = true;
                                  });
                                  try {
                                    await setSafeBillPlannedNonCash(
                                      db: FirebaseFirestore.instance,
                                      billId: bill.id,
                                      plannedAmount: 0.0,
                                      staffPhone: _myPhone,
                                    );
                                    if (ctx.mounted) Navigator.pop(ctx);
                                    if (mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'План безналом по «${bill.title}» снят',
                                          ),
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
                          icon: const Icon(Icons.close_rounded, size: 17),
                          label: const Text(
                            'Снять план',
                            style: TextStyle(fontWeight: FontWeight.w700),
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.success,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving || isOver)
                      ? null
                      : () async {
                          final amt = parseOrderAmount(amountCtrl.text);
                          if (amt <= 0.009) {
                            if (hadPlan) {
                              setDlgState(() {
                                errorText = null;
                                isSaving = true;
                              });
                              try {
                                await setSafeBillPlannedNonCash(
                                  db: FirebaseFirestore.instance,
                                  billId: bill.id,
                                  plannedAmount: 0.0,
                                  staffPhone: _myPhone,
                                );
                                if (ctx.mounted) Navigator.pop(ctx);
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'План безналом по «${bill.title}» снят',
                                      ),
                                    ),
                                  );
                                }
                              } catch (e) {
                                setDlgState(() {
                                  isSaving = false;
                                  errorText = _friendlyError(e);
                                });
                              }
                              return;
                            }
                            setDlgState(() =>
                                errorText = 'Введите сумму больше 0 TMT');
                            return;
                          }
                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            final saved = await setSafeBillPlannedNonCash(
                              db: FirebaseFirestore.instance,
                              billId: bill.id,
                              plannedAmount: amt,
                              staffPhone: _myPhone,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Запланировано безналом: ${formatCashAmount(saved)} TMT («${bill.title}»)',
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('СОХРАНИТЬ'),
                ),
              ],
            );
          },
        ),
      ),
    );

    amountCtrl.dispose();
  }

  // ==================== ДИАЛОГ: ОПЛАТИТЬ ОБЯЗАТЕЛЬНЫЙ ПЛАТЁЖ ====================
  Future<void> _showPayBillDialog({
    required SafeMonthlyBill bill,
    required CashWalletsState wallets,
    required double envelopesSum,
  }) async {
    final double remaining = bill.remainingAmount > 0.009
        ? bill.remainingAmount
        : bill.amount;
    final double plannedNonCash = bill.effectivePlannedNonCash;
    final bool hasPlan = plannedNonCash > 0.009;
    final double defaultPayAmount = hasPlan ? plannedNonCash : remaining;

    final amountCtrl = TextEditingController(
      text: formatCashAmount(defaultPayAmount),
    );
    final commentCtrl = TextEditingController();
    bool payWithSafeCash = !hasPlan;
    bool isSaving = false;
    String? errorText;

    final String monthLabel = formatSafeMonthKeyLabel(bill.monthKey);
    final double availableSafe =
        roundCashAmount(wallets.safeCash - envelopesSum);

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            final double entered = parseOrderAmount(amountCtrl.text);
            final double safeAvail =
                wallets.safeCash > 0 ? wallets.safeCash : 0.0;
            final bool overSafe =
                payWithSafeCash && entered > safeAvail + 0.009;
            final bool safeZero = payWithSafeCash && safeAvail <= 0.009;
            final bool willBorrowFromEnvelopes = payWithSafeCash &&
                !overSafe &&
                entered > 0.009 &&
                entered > availableSafe + 0.009;
            final double borrowExceed = willBorrowFromEnvelopes
                ? roundCashAmount(
                    entered - (availableSafe > 0 ? availableSafe : 0.0),
                  )
                : 0.0;
            final bool isPartialEntry =
                entered > 0.009 && entered < remaining - 0.009;

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.receipt_long_outlined, color: c.accentText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Оплатить платёж',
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
                width: 450,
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
                            Text(
                              bill.title,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              bill.isPartiallyPaid
                                  ? '$monthLabel • Осталось ${formatCashAmount(remaining)} из ${formatCashAmount(bill.amount)} TMT (внесено ${formatCashAmount(bill.paidTotal)} TMT)'
                                  : '$monthLabel • к оплате ${formatCashAmount(bill.amount)} TMT',
                              style: TextStyle(
                                fontSize: 12,
                                color: bill.isPartiallyPaid
                                    ? c.warning
                                    : c.textSecondary,
                                fontWeight: bill.isPartiallyPaid
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                            if (hasPlan) ...[
                              const SizedBox(height: 4),
                              Text(
                                bill.cashRemainingAmount > 0.009
                                    ? 'План безналом: ${formatCashAmount(plannedNonCash)} TMT • Наличные: ${formatCashAmount(bill.cashRemainingAmount)} TMT'
                                    : 'Запланировано перечислением: ${formatCashAmount(plannedNonCash)} TMT',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: c.success,
                                ),
                              ),
                            ],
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
                          labelText: 'Сумма взноса (TMT) *',
                          helperText: isPartialEntry
                              ? 'Частичная оплата: останется ${formatCashAmount(roundCashAmount(remaining - entered))} TMT'
                              : 'Можно оплатить полностью или частично',
                          errorText: overSafe
                              ? 'В наличии в Сейфе только ${formatCashAmount(safeAvail)} TMT'
                              : null,
                          prefixIcon: const Icon(Icons.payments_outlined),
                        ),
                      ),
                      if (willBorrowFromEnvelopes) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: c.warning.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: c.warning.withOpacity(0.55),
                            ),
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
                                  availableSafe >= -0.009
                                      ? 'Превышает «Доступно» на ${formatCashAmount(borrowExceed)} TMT — будет временно взято из конвертов'
                                      : '«Доступно» уже в минусе — ${formatCashAmount(borrowExceed)} TMT будет временно взято из конвертов',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: c.warning,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Text(
                        'Способ оплаты',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      _buildRadioOptionCard(
                        selected: payWithSafeCash,
                        title: 'Наличными из Сейфа',
                        subtitle:
                            'В наличии: ${formatCashAmount(safeAvail)} TMT (Доступно: ${formatCashAmount(availableSafe)} TMT)',
                        icon: Icons.account_balance_outlined,
                        accent: c.warning,
                        onTap: isSaving
                            ? null
                            : () => setDlgState(() {
                                  payWithSafeCash = true;
                                  errorText = null;
                                }),
                      ),
                      const SizedBox(height: 8),
                      _buildRadioOptionCard(
                        selected: !payWithSafeCash,
                        title: 'Перечислением / Картой',
                        subtitle:
                            'Наличные в Сейфе НЕ трогает — уменьшит остаток платежа',
                        icon: Icons.credit_card_outlined,
                        accent: c.success,
                        onTap: isSaving
                            ? null
                            : () => setDlgState(() {
                                  payWithSafeCash = false;
                                  errorText = null;
                                }),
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
                      if (safeZero && errorText == null) ...[
                        const SizedBox(height: 10),
                        Text(
                          'В наличии в Сейфе 0 TMT — выберите «Перечислением / Картой» или пополните Сейф.',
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.success,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving || overSafe || safeZero)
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
                            final bool becameFullyPaid =
                                await paySafeMonthlyBill(
                              db: FirebaseFirestore.instance,
                              billId: bill.id,
                              actualAmount: amt,
                              payWithSafeCash: payWithSafeCash,
                              comment: commentCtrl.text.trim(),
                              staffPhone: _myPhone,
                              staffName: _myName,
                            );
                            final double remAfter =
                                roundCashAmount(remaining - amt);
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    becameFullyPaid
                                        ? (payWithSafeCash
                                            ? 'Платёж «${bill.title}» полностью оплачен из Сейфа (${formatCashAmount(amt)} TMT)'
                                            : 'Платёж «${bill.title}» полностью закрыт безналом (${formatCashAmount(amt)} TMT)')
                                        : 'Внесено ${formatCashAmount(amt)} TMT по «${bill.title}». Осталось: ${formatCashAmount(remAfter > 0 ? remAfter : 0.0)} TMT',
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
                      : const Icon(Icons.check_circle_outline, size: 18),
                  label: const Text('ОПЛАТИТЬ'),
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

  Widget _buildRadioOptionCard({
    required bool selected,
    required String title,
    required String subtitle,
    required IconData icon,
    required Color accent,
    VoidCallback? onTap,
  }) {
    final c = context.appColors;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected ? accent.withOpacity(0.10) : c.surfaceSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? accent : c.border,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              color: selected ? accent : c.textSecondary,
              size: 20,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 16, color: selected ? accent : c.textSecondary),
                      const SizedBox(width: 5),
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
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== СЛОЙ 1: ВЕРХНЯЯ СВОДНАЯ КАРТОЧКА ====================
  Widget _buildLayer1SummaryCard({
    required double safeBalance,
    required double envelopesSum,
    required double pendingRefunds,
    required List<SafeRefundableExpense> openRefundables,
    required CashWalletsState wallets,
    required double cashBillsRemaining,
    required double totalPlannedNonCash,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final double available = roundCashAmount(safeBalance - envelopesSum);
    final double borrowedFromEnvelopes = roundCashAmount(
      math.max(0.0, envelopesSum - safeBalance),
    );
    final double totalUnpaidBills =
        roundCashAmount(cashBillsRemaining + totalPlannedNonCash);

    final bool isMonthCovered = available >= cashBillsRemaining - 0.009;
    final double gap = roundCashAmount(cashBillsRemaining - available);
    final double freeRemainder =
        roundCashAmount(available - cashBillsRemaining);

    // Честный прогресс-бар: при available <= 0 строго 0%, иначе available / cashBillsRemaining
    final double progress;
    if (available <= 0.009) {
      progress = 0.0;
    } else if (cashBillsRemaining <= 0.009) {
      progress = 1.0;
    } else {
      progress = (available / cashBillsRemaining).clamp(0.0, 1.0);
    }

    final Color statusColor = isMonthCovered ? c.success : c.warning;
    final Color availableColor = available < -0.009
        ? c.danger
        : (available > 0.009 ? c.success : c.textPrimary);

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.accent.withOpacity(0.4), width: 1.2),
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
                    color: c.accent.withOpacity(isDark ? 0.22 : 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.account_balance_outlined,
                    color: c.accentText,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Сейф',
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

            // 1. В наличии (все реальные физические наличные в сейфе)
            _buildSummaryRow(
              label: 'В наличии',
              value: '${formatCashAmount(safeBalance)} TMT',
              valueColor: c.textPrimary,
              valueSize: 17,
            ),
            const SizedBox(height: 9),

            // 2. В конвертах (сумма reserved_amount всех конвертов, включая зарплаты)
            _buildSummaryRow(
              label: 'В конвертах',
              value: '${formatCashAmount(envelopesSum)} TMT',
              valueColor: envelopesSum > 0.009 ? c.accentText : c.textSecondary,
              valueSize: 16.5,
            ),
            const SizedBox(height: 9),

            // 3. Доступно = В наличии − В конвертах
            _buildSummaryRow(
              label: 'Доступно',
              value: '${formatCashAmount(available)} TMT',
              valueColor: availableColor,
              valueSize: 19,
            ),

            // Оранжевая плашка перерасхода (когда В наличии < В конвертах)
            if (borrowedFromEnvelopes > 0.009) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.warning.withOpacity(isDark ? 0.20 : 0.13),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: c.warning.withOpacity(0.75),
                    width: 1.2,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: c.warning,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Заимствование из конвертов: ${formatCashAmount(borrowedFromEnvelopes)} TMT — нужно возместить',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: c.warning,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Ближайшие поступления в Сейф в первую очередь перекроют этот перерасход.',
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
              ),
            ],

            Divider(height: 24, color: c.border),

            // Строка «Ожидают возврата» с компактной кнопкой «Подробнее» справа
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Ожидают возврата',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                Text(
                  '${formatCashAmount(pendingRefunds)} TMT',
                  style: AppTheme.displayStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color:
                        pendingRefunds > 0.009 ? c.warning : c.textSecondary,
                  ),
                ),
                if (openRefundables.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.accentText,
                      side: BorderSide(color: c.accent.withOpacity(0.55)),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => _showRefundablesBottomSheet(
                      openRefundables: openRefundables,
                      wallets: wallets,
                    ),
                    child: const Text(
                      'Подробнее',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),

            Divider(height: 24, color: c.border),

            // Обязательства за месяц (общая сумма + разбивка Наличные / Безналичный расчёт)
            _buildSummaryRow(
              label: 'Обязательства за месяц',
              value: '${formatCashAmount(totalUnpaidBills)} TMT',
              valueColor: c.textPrimary,
              valueSize: 17.5,
            ),
            if (totalPlannedNonCash > 0.009) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Наличными:',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: c.textSecondary,
                          ),
                        ),
                        Text(
                          '${formatCashAmount(cashBillsRemaining)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Безналичный расчёт:',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: c.success,
                          ),
                        ),
                        Text(
                          '${formatCashAmount(totalPlannedNonCash)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: c.success,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),

            // Честный прогресс-бар (от Доступно против Наличных обязательств)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 10,
                backgroundColor: c.surfaceSubtle,
                valueColor: AlwaysStoppedAnimation<Color>(statusColor),
              ),
            ),
            const SizedBox(height: 10),

            // Итоговая плашка-индикатор
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: statusColor.withOpacity(isDark ? 0.18 : 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: statusColor.withOpacity(0.55)),
              ),
              child: Row(
                children: [
                  Icon(
                    isMonthCovered
                        ? Icons.check_circle_rounded
                        : Icons.trending_up_rounded,
                    color: statusColor,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isMonthCovered
                          ? 'Месяц перекрыт • Свободный остаток: +${formatCashAmount(freeRemainder > 0 ? freeRemainder : 0.0)} TMT'
                          : 'До закрытия месяца нужно дособрать: ${formatCashAmount(gap > 0 ? gap : 0.0)} TMT',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: statusColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryRow({
    required String label,
    String? subtitle,
    required String value,
    required Color valueColor,
    double valueSize = 16,
  }) {
    final c = context.appColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              if (subtitle != null && subtitle.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 10),
        Text(
          value,
          style: AppTheme.displayStyle(
            fontSize: valueSize,
            fontWeight: FontWeight.w800,
            color: valueColor,
          ),
        ),
      ],
    );
  }

  // ==================== СЛОЙ 2: БЛОК 1 — ОЖИДАЮТ ВОЗВРАТА ====================
  Widget _buildRefundablesSection({
    required List<SafeRefundableExpense> openRefundables,
    required CashWalletsState wallets,
  }) {
    if (openRefundables.isEmpty) return const SizedBox.shrink();
    final c = context.appColors;

    double totalRemaining = 0.0;
    for (final item in openRefundables) {
      totalRemaining += item.remainingAmount;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        Row(
          children: [
            Icon(Icons.assignment_return_outlined, size: 17, color: c.warning),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'ОЖИДАЮТ ВОЗВРАТА (${formatCashAmount(totalRemaining)} TMT)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: c.warning,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...openRefundables.map((item) {
          final String dateStr = item.createdAt != null
              ? DateFormat('dd.MM.yyyy HH:mm').format(item.createdAt!.toDate())
              : 'сейчас';
          final bool hasPartial = item.returnedAmount > 0.009;

          return Card(
            elevation: 0,
            margin: const EdgeInsets.only(bottom: 8),
            color: c.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: c.warning.withOpacity(0.5)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (item.linkedOrderNumber != null &&
                            item.linkedOrderNumber!.isNotEmpty) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 4),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: c.accent.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Заказ ${item.linkedOrderNumber}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.accentText,
                              ),
                            ),
                          ),
                        ],
                        Text(
                          item.comment.isNotEmpty
                              ? item.comment
                              : 'Возвратный расход',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          dateStr,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: c.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              'К возврату: ${formatCashAmount(item.remainingAmount)} TMT',
                              style: AppTheme.displayStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: c.warning,
                              ),
                            ),
                            if (hasPartial)
                              Text(
                                '(из ${formatCashAmount(item.amount)} TMT • возвращено ${formatCashAmount(item.returnedAmount)} TMT)',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: c.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: c.success,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                    ),
                    onPressed: () => _showReturnRefundableDialog(
                      expense: item,
                      wallets: wallets,
                    ),
                    child: const Text(
                      'Вернуть',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  // ==================== СЛОЙ 2: БЛОК 2 — КОНВЕРТЫ ====================
  Widget _buildEnvelopesSection({
    required List<SafeEnvelope> envelopes,
    required double envelopesSum,
    required double availableSafe,
    required CashWalletsState wallets,
  }) {
    final c = context.appColors;
    final bool canDepositFromAnySource =
        availableSafe > 0.009 || wallets.dailyCash > 0.009;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        Row(
          children: [
            Icon(Icons.folder_special_outlined,
                size: 17, color: c.accentText),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'КОНВЕРТЫ (${formatCashAmount(envelopesSum)} TMT)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: c.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Доступно в Сейфе: ${formatCashAmount(availableSafe)} TMT',
          style: TextStyle(
            fontSize: 12,
            fontWeight:
                availableSafe < -0.009 ? FontWeight.w700 : FontWeight.w400,
            color: availableSafe < -0.009 ? c.warning : c.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        if (envelopes.isEmpty)
          Card(
            elevation: 0,
            color: c.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: c.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(Icons.info_outline_rounded,
                      size: 18, color: c.textSecondary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Конвертов пока нет. Создайте накопительные конверты в настройках сейфа (⚙️).',
                      style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          ...envelopes.map((env) {
            final double? target = env.targetAmount;
            final bool hasTarget = target != null && target > 0.009;
            final double envProgress = hasTarget
                ? (env.reservedAmount / target).clamp(0.0, 1.0)
                : 0.0;

            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 10),
              color: c.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: c.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            env.title,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        Text(
                          '${formatCashAmount(env.reservedAmount)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: c.accentText,
                          ),
                        ),
                      ],
                    ),
                    if (hasTarget) ...[
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Цель: ${formatCashAmount(target)} TMT',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: c.textSecondary,
                            ),
                          ),
                          Text(
                            '${(envProgress * 100).round()}%',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: envProgress >= 1.0
                                  ? c.success
                                  : c.accentText,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: envProgress,
                          minHeight: 7,
                          backgroundColor: c.surfaceSubtle,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            envProgress >= 1.0 ? c.success : c.accent,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: c.accentText,
                            side: BorderSide(color: c.accent.withOpacity(0.6)),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: canDepositFromAnySource
                              ? () => _showEnvelopeReserveDialog(
                                    envelope: env,
                                    wallets: wallets,
                                    availableSafe: availableSafe,
                                  )
                              : null,
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: const Text('Отложить'),
                        ),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: c.textSecondary,
                            side: BorderSide(color: c.border),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: env.reservedAmount > 0.009
                              ? () => _showEnvelopeReleaseDialog(env)
                              : null,
                          icon: const Icon(Icons.undo_rounded, size: 16),
                          label: const Text('Убрать бронь'),
                        ),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: c.danger,
                            foregroundColor: Colors.white,
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: (env.reservedAmount > 0.009 &&
                                  wallets.safeCash > 0.009)
                              ? () => _showEnvelopeSpendDialog(
                                    envelope: env,
                                    wallets: wallets,
                                  )
                              : null,
                          icon: const Icon(Icons.outbox_rounded, size: 16),
                          label: const Text('Выдать / Списать'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  // ==================== СЛОЙ 2: БЛОК 3 — ОБЯЗАТЕЛЬНЫЕ ПЛАТЕЖИ МЕСЯЦА ====================
  Widget _buildMonthlyBillsSection({
    required List<SafeMonthlyBill> allBills,
    required List<SafeBillTemplate> templates,
    required CashWalletsState wallets,
    required double envelopesSum,
  }) {
    final c = context.appColors;
    final DateTime now = DateTime.now();
    final String currentMonthKey = formatSafeMonthKey(now);

    final unpaidBills = allBills.where((b) => b.isUnpaid).toList()
      ..sort((a, b) {
        final mCmp = a.monthKey.compareTo(b.monthKey);
        if (mCmp != 0) return mCmp;
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      });

    final paidThisMonthBills = allBills.where((b) {
      if (b.isUnpaid) return false;
      return b.monthKey == currentMonthKey ||
          isTimestampInCalendarMonth(b.paidAt, now);
    }).toList()
      ..sort((a, b) {
        final aMs = a.paidAt?.millisecondsSinceEpoch ?? 0;
        final bMs = b.paidAt?.millisecondsSinceEpoch ?? 0;
        return bMs.compareTo(aMs);
      });

    double unpaidCashTotal = 0.0;
    double plannedNonCashTotal = 0.0;
    for (final b in unpaidBills) {
      unpaidCashTotal += b.cashRemainingAmount;
      plannedNonCashTotal += b.effectivePlannedNonCash;
    }
    unpaidCashTotal = roundCashAmount(unpaidCashTotal);
    plannedNonCashTotal = roundCashAmount(plannedNonCashTotal);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        Row(
          children: [
            Icon(Icons.calendar_month_outlined, size: 17, color: c.accentText),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                plannedNonCashTotal > 0.009
                    ? 'ОБЯЗАТЕЛЬНЫЕ ПЛАТЕЖИ МЕСЯЦА (${formatCashAmount(unpaidCashTotal)} TMT • план безналом ${formatCashAmount(plannedNonCashTotal)} TMT)'
                    : 'ОБЯЗАТЕЛЬНЫЕ ПЛАТЕЖИ МЕСЯЦА (${formatCashAmount(unpaidCashTotal)} TMT)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: c.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        if (unpaidBills.isEmpty)
          Card(
            elevation: 0,
            color: c.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: c.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(
                    templates.isEmpty
                        ? Icons.info_outline_rounded
                        : Icons.check_circle_outline,
                    size: 20,
                    color: templates.isEmpty ? c.textSecondary : c.success,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      templates.isEmpty
                          ? 'Обязательных платежей пока нет. Настройте регулярные платежи в настройках сейфа (⚙️).'
                          : 'Все выставленные обязательные платежи оплачены!',
                      style: TextStyle(fontSize: 13, color: c.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          ...unpaidBills.map((bill) {
            final bool isPastMonth = bill.monthKey.isNotEmpty &&
                bill.monthKey.compareTo(currentMonthKey) < 0;
            final String monthLabel = formatSafeMonthKeyLabel(bill.monthKey);
            final double plannedNonCash = bill.effectivePlannedNonCash;
            final double cashRemaining = bill.cashRemainingAmount;
            final bool hasPlan = plannedNonCash > 0.009;
            final bool isFullyPlannedNonCash =
                hasPlan && cashRemaining <= 0.009;

            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 8),
              color: c.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: isPastMonth
                      ? c.warning.withOpacity(0.75)
                      : isFullyPlannedNonCash
                          ? c.success.withOpacity(0.55)
                          : c.border,
                  width: (isPastMonth || isFullyPlannedNonCash) ? 1.3 : 1.0,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${bill.title} • $monthLabel',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 8,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          bill.isPartiallyPaid
                              ? 'Осталось ${formatCashAmount(bill.remainingAmount)} из ${formatCashAmount(bill.amount)} TMT'
                              : '${formatCashAmount(bill.amount)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: bill.isPartiallyPaid ? 14.5 : 16,
                            fontWeight: FontWeight.w800,
                            color: (isPastMonth || bill.isPartiallyPaid)
                                ? c.warning
                                : c.textPrimary,
                          ),
                        ),
                        if (bill.isPartiallyPaid)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: c.success.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Внесено: ${formatCashAmount(bill.paidTotal)} TMT',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.success,
                              ),
                            ),
                          ),
                        if (hasPlan)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: c.success.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: c.success.withOpacity(0.4),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.credit_card_outlined,
                                  size: 13,
                                  color: c.success,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'План: безнал ${formatCashAmount(plannedNonCash)} TMT',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: c.success,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (hasPlan && cashRemaining > 0.009)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: c.warning.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Наличные: ${formatCashAmount(cashRemaining)} TMT',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.warning,
                              ),
                            ),
                          ),
                        if (isPastMonth)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: c.warning.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Прошлый месяц',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.warning,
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
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor:
                                hasPlan ? c.success : c.textSecondary,
                            backgroundColor: hasPlan
                                ? c.success.withOpacity(0.08)
                                : Colors.transparent,
                            side: BorderSide(
                              color: hasPlan
                                  ? c.success.withOpacity(0.6)
                                  : c.border,
                            ),
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                          ),
                          onPressed: () => _showPlanNonCashBillDialog(
                            bill: bill,
                          ),
                          icon: Icon(
                            hasPlan
                                ? Icons.check_circle_outline_rounded
                                : Icons.credit_card_outlined,
                            size: 16,
                          ),
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              hasPlan ? 'План безнал ✓' : 'План: безнал',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: c.accent,
                            foregroundColor: Colors.white,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 9,
                            ),
                          ),
                          onPressed: () => _showPayBillDialog(
                            bill: bill,
                            wallets: wallets,
                            envelopesSum: envelopesSum,
                          ),
                          child: const FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              'Оплатить',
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
              ),
            );
          }),

        // Сворачиваемый список оплаченных в этом месяце
        if (paidThisMonthBills.isNotEmpty) ...[
          const SizedBox(height: 6),
          Card(
            elevation: 0,
            margin: EdgeInsets.zero,
            color: c.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: c.border),
            ),
            child: Column(
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => setState(
                    () => _isPaidBillsExpanded = !_isPaidBillsExpanded,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.check_circle_outline,
                          size: 18,
                          color: c.success,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Оплаченные в этом месяце (${paidThisMonthBills.length})',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        Icon(
                          _isPaidBillsExpanded
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          color: c.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_isPaidBillsExpanded) ...[
                  Divider(height: 1, color: c.border),
                  ...paidThisMonthBills.map((bill) {
                    final String monthLabel =
                        formatSafeMonthKeyLabel(bill.monthKey);
                    final String paidDateStr = bill.paidAt != null
                        ? DateFormat('dd.MM.yyyy HH:mm')
                            .format(bill.paidAt!.toDate())
                        : '';
                    final String methodLabel = bill.isMixedPayment
                        ? 'Смешанная (Нал: ${formatCashAmount(bill.paidCashTotal)} • Безнал: ${formatCashAmount(bill.paidNonCashTotal)})'
                        : (bill.isPaidCash
                            ? 'Наличные из Сейфа'
                            : 'Перечисление / Карта');

                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            bill.isPaidCash
                                ? Icons.account_balance_outlined
                                : Icons.credit_card_outlined,
                            size: 18,
                            color: c.success,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${bill.title} • $monthLabel',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: c.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '$methodLabel${paidDateStr.isNotEmpty ? ' • $paidDateStr' : ''}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: c.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${formatCashAmount(bill.effectivePaidAmount)} TMT',
                            style: AppTheme.displayStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: c.success,
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ==================== ЛЕНИВАЯ ИСТОРИЯ ОПЕРАЦИЙ СЕЙФА ====================
  bool get _hasActiveSafeHistoryFilter =>
      _historyDateRange != null || _historyTypeFilter != 'all';

  String _buildSafeHistoryFilterSummary() {
    final parts = <String>[];
    if (_historyTypeFilter == 'income') {
      parts.add('Приходы');
    } else if (_historyTypeFilter == 'expense') {
      parts.add('Расходы');
    }
    if (_historyDateRange != null) {
      parts.add(
        '${DateFormat('dd.MM.yy').format(_historyDateRange!.start)}–${DateFormat('dd.MM.yy').format(_historyDateRange!.end)}',
      );
    }
    return parts.isEmpty ? 'Все операции Сейфа' : parts.join(' • ');
  }

  void _toggleSafeHistory() {
    setState(() {
      if (_isHistoryVisible) {
        _isHistoryVisible = false;
        _safeHistoryStream = null;
      } else {
        _safeHistoryStream =
            cashOperationsColRef(FirebaseFirestore.instance).snapshots();
        _isHistoryVisible = true;
      }
    });
  }

  Future<void> _showSafeHistoryFilterSheet() async {
    String draftType = _historyTypeFilter;
    DateTimeRange? draftRange = _historyDateRange;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final c = sheetCtx.appColors;

          Widget buildOption(String label, String key) {
            final selected = draftType == key;
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setSheetState(() => draftType = key),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(
                  color: selected
                      ? c.accent.withOpacity(0.10)
                      : c.surfaceSubtle,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: selected ? c.accent : c.border,
                    width: selected ? 1.4 : 1.0,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      selected
                          ? Icons.check_box_rounded
                          : Icons.check_box_outline_blank_rounded,
                      size: 20,
                      color: selected ? c.accent : c.textSecondary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 14,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 18,
              ),
              child: SingleChildScrollView(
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
                        Icon(Icons.filter_list_rounded, color: c.accentText),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Фильтр истории Сейфа',
                            style: AppTheme.displayStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => setSheetState(() {
                            draftType = 'all';
                            draftRange = null;
                          }),
                          child: Text(
                            'Сбросить',
                            style: TextStyle(color: c.danger),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'ПЕРИОД',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              alignment: Alignment.centerLeft,
                              foregroundColor: draftRange != null
                                  ? c.accentText
                                  : c.textPrimary,
                              backgroundColor: draftRange != null
                                  ? c.accent.withOpacity(0.08)
                                  : c.surface,
                              side: BorderSide(
                                color:
                                    draftRange != null ? c.accent : c.border,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 11,
                              ),
                            ),
                            onPressed: () async {
                              final now = DateTime.now();
                              final picked = await showDateRangePicker(
                                context: sheetCtx,
                                firstDate: DateTime(2020, 1, 1),
                                lastDate: DateTime(now.year + 1, 12, 31),
                                initialDateRange: draftRange,
                                helpText: 'Выберите период',
                                cancelText: 'Отмена',
                                confirmText: 'Применить',
                                saveText: 'Применить',
                              );
                              if (picked != null) {
                                setSheetState(() {
                                  draftRange = DateTimeRange(
                                    start: DateTime(
                                      picked.start.year,
                                      picked.start.month,
                                      picked.start.day,
                                    ),
                                    end: DateTime(
                                      picked.end.year,
                                      picked.end.month,
                                      picked.end.day,
                                    ),
                                  );
                                });
                              }
                            },
                            icon: const Icon(Icons.date_range_rounded, size: 18),
                            label: Text(
                              draftRange != null
                                  ? '${DateFormat('dd.MM.yyyy').format(draftRange!.start)} — ${DateFormat('dd.MM.yyyy').format(draftRange!.end)}'
                                  : 'С даты — По дату',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        if (draftRange != null) ...[
                          const SizedBox(width: 8),
                          IconButton(
                            tooltip: 'Сбросить даты',
                            onPressed: () =>
                                setSheetState(() => draftRange = null),
                            icon: Icon(Icons.close_rounded, color: c.danger),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'ТИП ОПЕРАЦИЙ',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    buildOption('Все', 'all'),
                    buildOption('Приходы', 'income'),
                    buildOption('Расходы', 'expense'),
                    const SizedBox(height: 14),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: c.accent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: () {
                        setState(() {
                          _historyTypeFilter = draftType;
                          _historyDateRange = draftRange;
                        });
                        Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.check_rounded, size: 19),
                      label: const Text(
                        'Сформировать',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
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
    );
  }

  Widget _buildSafeHistorySection() {
    if (!_isHistoryVisible || _safeHistoryStream == null) {
      return const SizedBox.shrink();
    }
    final c = context.appColors;

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _safeHistoryStream,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator(color: c.accent)),
          );
        }

        final sortedSafeOps = (snap.data?.docs ?? const [])
            .map((d) => d.data())
            .where((op) =>
                (op['wallet'] ?? '').toString() == CashWalletType.safeCash ||
                (op['to_wallet'] ?? '').toString() == CashWalletType.safeCash)
            .where((op) {
              if (_historyDateRange != null) {
                final ts = op['created_at'] as Timestamp?;
                final dt = ts != null ? ts.toDate() : DateTime.now();
                final day = DateTime(dt.year, dt.month, dt.day);
                final start = DateTime(
                  _historyDateRange!.start.year,
                  _historyDateRange!.start.month,
                  _historyDateRange!.start.day,
                );
                final end = DateTime(
                  _historyDateRange!.end.year,
                  _historyDateRange!.end.month,
                  _historyDateRange!.end.day,
                );
                if (day.isBefore(start) || day.isAfter(end)) return false;
              }
              final bool isDirectToSafe =
                  (op['wallet'] ?? '').toString() != CashWalletType.safeCash &&
                      (op['to_wallet'] ?? '').toString() ==
                          CashWalletType.safeCash;
              if (_historyTypeFilter == 'income') {
                if (isDirectToSafe) return true;
                final delta = roundCashAmount(parseOrderAmount(op['delta']));
                final dir = (op['direction'] ?? '').toString();
                return delta > 0.009 || (delta == 0 && dir == 'in');
              }
              if (_historyTypeFilter == 'expense') {
                if (isDirectToSafe) return false;
                final delta = roundCashAmount(parseOrderAmount(op['delta']));
                final dir = (op['direction'] ?? '').toString();
                return delta < -0.009 || (delta == 0 && dir == 'out');
              }
              return true;
            })
            .toList()
          ..sort((a, b) {
            final aTs = a['created_at'] as Timestamp?;
            final bTs = b['created_at'] as Timestamp?;
            if (aTs == null && bTs == null) return 0;
            if (aTs == null) return -1;
            if (bTs == null) return 1;
            return bTs.compareTo(aTs);
          });

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 18),
            Text(
              'ИСТОРИЯ СЕЙФА (${sortedSafeOps.length})',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.9,
                color: c.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _hasActiveSafeHistoryFilter
                        ? Colors.white
                        : c.accentText,
                    backgroundColor: _hasActiveSafeHistoryFilter
                        ? c.accent
                        : c.surface,
                    side: BorderSide(
                      color: _hasActiveSafeHistoryFilter
                          ? c.accent
                          : c.accent.withOpacity(0.55),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  onPressed: _showSafeHistoryFilterSheet,
                  icon: const Icon(Icons.filter_list_rounded, size: 18),
                  label: const Text(
                    'Фильтр',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _buildSafeHistoryFilterSummary(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: _hasActiveSafeHistoryFilter
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: _hasActiveSafeHistoryFilter
                          ? c.accentText
                          : c.textSecondary,
                    ),
                  ),
                ),
                if (_hasActiveSafeHistoryFilter)
                  IconButton(
                    tooltip: 'Сбросить фильтр',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _historyTypeFilter = 'all';
                      _historyDateRange = null;
                    }),
                    icon: Icon(Icons.close_rounded, size: 18, color: c.danger),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (sortedSafeOps.isEmpty)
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
                      'Операций по выбранному фильтру пока нет.',
                      style: TextStyle(color: c.textSecondary),
                    ),
                  ),
                ),
              )
            else
              ...buildGroupedCashHistoryList(
                context,
                sortedSafeOps,
                forSafeView: true,
              ),
          ],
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
        title: const Text('Сейф'),
        actions: [
          if (!_isLoadingRole && _canManageSafe)
            IconButton(
              tooltip: 'Настройки сейфа',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => SafeSettingsScreen(
                      myPhone: _myPhone,
                      myName: _myName,
                      isOwner: _isOwner,
                    ),
                  ),
                );
              },
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: _isLoadingRole
            ? Center(child: CircularProgressIndicator(color: c.accent))
            : !_canManageSafe
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Доступ к Сейфу есть только у Владельца и сотрудников с правом управления финансами.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15,
                          color: c.textSecondary,
                        ),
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
                          builder: (context, configSnap) {
                            return StreamBuilder<
                                QuerySnapshot<Map<String, dynamic>>>(
                              stream: _refundablesStream,
                              builder: (context, refundsSnap) {
                                return StreamBuilder<
                                    QuerySnapshot<Map<String, dynamic>>>(
                                  stream: _monthlyBillsStream,
                                  builder: (context, billsSnap) {
                                    if (walletsSnap.connectionState ==
                                            ConnectionState.waiting &&
                                        !walletsSnap.hasData) {
                                      return Center(
                                        child: CircularProgressIndicator(
                                          color: c.accent,
                                        ),
                                      );
                                    }

                                    final wallets = CashWalletsState.fromDoc(
                                      walletsSnap.data?.data(),
                                    );
                                    final config = SafeConfigState.fromDoc(
                                      configSnap.data?.data(),
                                    );

                                    final allRefundables =
                                        (refundsSnap.data?.docs ?? const [])
                                            .map((d) =>
                                                SafeRefundableExpense.fromDoc(
                                                    d.id, d.data()))
                                            .toList();
                                    final openRefundables = allRefundables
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

                                    final allBills =
                                        (billsSnap.data?.docs ?? const [])
                                            .map((d) => SafeMonthlyBill.fromDoc(
                                                d.id, d.data()))
                                            .toList();

                                    final double safeBalance = wallets.safeCash;
                                    double pendingRefunds = 0.0;
                                    for (final r in openRefundables) {
                                      pendingRefunds += r.remainingAmount;
                                    }
                                    pendingRefunds =
                                        roundCashAmount(pendingRefunds);

                                    final envelopes = config.envelopes;
                                    final double envelopesSum =
                                        config.totalEnvelopesReserved;
                                    final double availableSafe =
                                        roundCashAmount(
                                            safeBalance - envelopesSum);

                                    double unpaidCashBillsSum = 0.0;
                                    double totalPlannedNonCash = 0.0;
                                    for (final b in allBills) {
                                      if (b.isUnpaid) {
                                        unpaidCashBillsSum +=
                                            b.cashRemainingAmount;
                                        totalPlannedNonCash +=
                                            b.effectivePlannedNonCash;
                                      }
                                    }
                                    unpaidCashBillsSum =
                                        roundCashAmount(unpaidCashBillsSum);
                                    totalPlannedNonCash =
                                        roundCashAmount(totalPlannedNonCash);

                                    return ListView(
                                      padding: EdgeInsets.fromLTRB(
                                        16,
                                        14,
                                        16,
                                        MediaQuery.of(context).padding.bottom +
                                            36,
                                      ),
                                      children: [
                                        // СЛОЙ 1 — Верхняя сводная карточка
                                        _buildLayer1SummaryCard(
                                          safeBalance: safeBalance,
                                          envelopesSum: envelopesSum,
                                          pendingRefunds: pendingRefunds,
                                          openRefundables: openRefundables,
                                          wallets: wallets,
                                          cashBillsRemaining:
                                              unpaidCashBillsSum,
                                          totalPlannedNonCash:
                                              totalPlannedNonCash,
                                        ),
                                        const SizedBox(height: 12),

                                        // Две компактные кнопки рядом
                                        Row(
                                          children: [
                                            Expanded(
                                              child: ElevatedButton.icon(
                                                style: ElevatedButton.styleFrom(
                                                  backgroundColor: c.danger,
                                                  foregroundColor: Colors.white,
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    vertical: 12,
                                                    horizontal: 10,
                                                  ),
                                                ),
                                                onPressed: () =>
                                                    _showSafeExpenseDialog(
                                                  wallets,
                                                  envelopesSum: envelopesSum,
                                                ),
                                                icon: const Icon(
                                                  Icons.remove_rounded,
                                                  size: 19,
                                                ),
                                                label: const FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  child: Text(
                                                    'Расход из сейфа',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: OutlinedButton.icon(
                                                style: OutlinedButton.styleFrom(
                                                  foregroundColor: c.accentText,
                                                  side: BorderSide(
                                                    color: c.accent
                                                        .withOpacity(0.65),
                                                  ),
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    vertical: 12,
                                                    horizontal: 10,
                                                  ),
                                                ),
                                                onPressed: () => setState(
                                                  () => _isDetailsExpanded =
                                                      !_isDetailsExpanded,
                                                ),
                                                icon: Icon(
                                                  _isDetailsExpanded
                                                      ? Icons
                                                          .keyboard_arrow_up_rounded
                                                      : Icons
                                                          .keyboard_arrow_down_rounded,
                                                  size: 20,
                                                ),
                                                label: FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  child: Text(
                                                    _isDetailsExpanded
                                                        ? 'Свернуть ▴'
                                                        : 'Подробнее ▾',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),

                                        const SizedBox(height: 10),

                                        // Ленивая кнопка «Показать историю» прямо под «Расход из сейфа» и «Подробнее»
                                        OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: c.accentText,
                                            side: BorderSide(
                                              color: c.accent.withOpacity(0.55),
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 11,
                                            ),
                                          ),
                                          onPressed: _toggleSafeHistory,
                                          icon: Icon(
                                            _isHistoryVisible
                                                ? Icons.visibility_off_outlined
                                                : Icons.history_rounded,
                                            size: 19,
                                          ),
                                          label: Text(
                                            _isHistoryVisible
                                                ? 'Скрыть историю'
                                                : 'Показать историю',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),

                                        // Ленивая история Сейфа (показывается только после нажатия)
                                        _buildSafeHistorySection(),

                                        // СЛОЙ 2 — Детальная раскладка
                                        if (_isDetailsExpanded) ...[
                                          // 1. Ожидают возврата (скрыт если пусто)
                                          _buildRefundablesSection(
                                            openRefundables: openRefundables,
                                            wallets: wallets,
                                          ),
                                          // 2. Конверты
                                          _buildEnvelopesSection(
                                            envelopes: envelopes,
                                            envelopesSum: envelopesSum,
                                            availableSafe: availableSafe,
                                            wallets: wallets,
                                          ),
                                          // 3. Обязательные платежи месяца
                                          _buildMonthlyBillsSection(
                                            allBills: allBills,
                                            templates: config.billTemplates,
                                            wallets: wallets,
                                            envelopesSum: envelopesSum,
                                          ),
                                        ],
                                      ],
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
}

// ============================================================================
// НАСТРОЙКИ СЕЙФА (иконка ⚙️ в AppBar экрана «Сейф»)
// ============================================================================

class SafeSettingsScreen extends StatefulWidget {
  final String myPhone;
  final String myName;
  final bool isOwner;

  const SafeSettingsScreen({
    super.key,
    required this.myPhone,
    required this.myName,
    required this.isOwner,
  });

  @override
  State<SafeSettingsScreen> createState() => _SafeSettingsScreenState();
}

class _SafeSettingsScreenState extends State<SafeSettingsScreen> {
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _walletsStream;
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _safeConfigStream;

  @override
  void initState() {
    super.initState();
    final db = FirebaseFirestore.instance;
    _walletsStream = cashWalletsDocRef(db).snapshots();
    _safeConfigStream = safeConfigDocRef(db).snapshots();
  }

  String _friendlyError(Object e) {
    if (e is CashWalletException) return e.message;
    if (e is FirebaseException) {
      return 'Ошибка операции: ${e.message ?? e.code}';
    }
    return e.toString().replaceFirst('Exception: ', '');
  }

  // ---- 1. Задать начальный остаток Сейфа ----
  Future<void> _showSetSafeBalanceDialog(double currentSafe) async {
    if (!widget.isOwner) return;

    final balanceCtrl =
        TextEditingController(text: formatCashAmount(currentSafe));
    final commentCtrl =
        TextEditingController(text: 'Начальный остаток Сейфа');
    bool isSaving = false;
    String? errorText;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.account_balance_outlined, color: c.accentText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Задать начальный остаток Сейфа',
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
                      Text(
                        'Текущий физический остаток Сейфа: ${formatCashAmount(currentSafe)} TMT',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: balanceCtrl,
                        enabled: !isSaving,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Реальная сумма в Сейфе (TMT) *',
                          prefixIcon: Icon(Icons.lock_outline),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: commentCtrl,
                        enabled: !isSaving,
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Комментарий в историю',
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          final raw = balanceCtrl.text.trim();
                          final parsed = double.tryParse(
                            raw.replaceAll(',', '.').replaceAll(' ', ''),
                          );
                          if (parsed == null || parsed < 0) {
                            setDlgState(() => errorText =
                                'Введите корректную сумму от 0 TMT и выше');
                            return;
                          }
                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            await setSafeStartingBalance(
                              db: FirebaseFirestore.instance,
                              newBalance: parsed,
                              comment: commentCtrl.text.trim(),
                              staffPhone: widget.myPhone,
                              staffName: widget.myName,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Остаток Сейфа установлен: ${formatCashAmount(parsed)} TMT',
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('СОХРАНИТЬ'),
                ),
              ],
            );
          },
        ),
      ),
    );

    balanceCtrl.dispose();
    commentCtrl.dispose();
  }

  // ---- 2. Конверты: добавить / редактировать / удалить / перевести в Платежи ----
  Future<void> _showEnvelopeEditorDialog({SafeEnvelope? existing}) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final targetCtrl = TextEditingController(
      text: (existing?.targetAmount != null && existing!.targetAmount! > 0)
          ? formatCashAmount(existing.targetAmount!)
          : '',
    );
    bool isSaving = false;
    String? errorText;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            return AlertDialog(
              title: Text(
                existing == null ? 'Новый конверт' : 'Редактировать конверт',
                style: AppTheme.displayStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: titleCtrl,
                        enabled: !isSaving,
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (_) => setDlgState(() => errorText = null),
                        decoration: const InputDecoration(
                          labelText: 'Название конверта *',
                          hintText: 'Например: Зарплата Кирилла, Покупка стола',
                          prefixIcon: Icon(Icons.folder_special_outlined),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: targetCtrl,
                        enabled: !isSaving,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Целевая сумма (TMT, необязательно)',
                          hintText: 'Оставьте пустым, если цель не нужна',
                          prefixIcon: Icon(Icons.flag_outlined),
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          final title = titleCtrl.text.trim();
                          if (title.isEmpty) {
                            setDlgState(() =>
                                errorText = 'Введите название конверта');
                            return;
                          }
                          final rawTarget = targetCtrl.text.trim();
                          final double? target = rawTarget.isEmpty
                              ? null
                              : parseOrderAmount(rawTarget);
                          if (rawTarget.isNotEmpty &&
                              (target == null || target <= 0)) {
                            setDlgState(() => errorText =
                                'Целевая сумма должна быть больше 0 или пустой');
                            return;
                          }
                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            await upsertSafeEnvelope(
                              db: FirebaseFirestore.instance,
                              envelopeId: existing?.id,
                              title: title,
                              targetAmount: target,
                              staffPhone: widget.myPhone,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    existing == null
                                        ? 'Конверт «$title» создан'
                                        : 'Конверт «$title» обновлён',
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('СОХРАНИТЬ'),
                ),
              ],
            );
          },
        ),
      ),
    );

    titleCtrl.dispose();
    targetCtrl.dispose();
  }

  Future<void> _confirmDeleteEnvelope(SafeEnvelope env) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: AlertDialog(
          title: const Text('Удалить конверт?'),
          content: Text(
            'Конверт «${env.title}» будет удалён.'
            '${env.reservedAmount > 0.009 ? '\n\nОтложенная бронь (${formatCashAmount(env.reservedAmount)} TMT) вернётся в общий пул сейфа. Физический остаток сейфа не изменится.' : ''}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: ctx.appColors.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    try {
      await deleteSafeEnvelope(
        db: FirebaseFirestore.instance,
        envelopeId: env.id,
        staffPhone: widget.myPhone,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Конверт «${env.title}» удалён'),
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

  Future<void> _showConvertEnvelopeToBillDialog(SafeEnvelope env) async {
    final amountCtrl = TextEditingController(
      text: (env.targetAmount != null && env.targetAmount! > 0)
          ? formatCashAmount(env.targetAmount!)
          : '',
    );
    bool isSaving = false;
    String? errorText;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            return AlertDialog(
              title: Text(
                'Перевести в Платежи месяца',
                style: AppTheme.displayStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Конверт «${env.title}» станет активным обязательным платежом месяца.'
                        '${env.reservedAmount > 0.009 ? ' Его текущая бронь (${formatCashAmount(env.reservedAmount)} TMT) вернётся в общий пул сейфа.' : ''}',
                        style: TextStyle(fontSize: 13, color: c.textSecondary),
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
                        decoration: const InputDecoration(
                          labelText: 'Ежемесячная сумма платежа (TMT) *',
                          prefixIcon: Icon(Icons.calendar_month_outlined),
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          final amt = parseOrderAmount(amountCtrl.text);
                          if (amt <= 0) {
                            setDlgState(() => errorText =
                                'Введите ежемесячную сумму больше 0 TMT');
                            return;
                          }
                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            await convertEnvelopeToBillTemplate(
                              db: FirebaseFirestore.instance,
                              envelopeId: env.id,
                              monthlyAmount: amt,
                              staffPhone: widget.myPhone,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    '«${env.title}» переведён в Обязательные платежи месяца (${formatCashAmount(amt)} TMT)',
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('ПЕРЕВЕСТИ'),
                ),
              ],
            );
          },
        ),
      ),
    );

    amountCtrl.dispose();
  }

  // ---- 3. Обязательные платежи месяца: добавить / редактировать / удалить / в Конверт ----
  Future<void> _showBillTemplateEditorDialog({
    SafeBillTemplate? existing,
  }) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final amountCtrl = TextEditingController(
      text: existing != null ? formatCashAmount(existing.amount) : '',
    );
    bool defaultNonCash = existing?.defaultNonCash ?? false;
    bool isSaving = false;
    String? errorText;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            return AlertDialog(
              title: Text(
                existing == null
                    ? 'Новый обязательный платёж'
                    : 'Редактировать платёж',
                style: AppTheme.displayStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: titleCtrl,
                        enabled: !isSaving,
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (_) => setDlgState(() => errorText = null),
                        decoration: const InputDecoration(
                          labelText: 'Название платежа *',
                          hintText: 'Например: Аренда офиса, Интернет, Налог',
                          prefixIcon: Icon(Icons.calendar_month_outlined),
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
                        decoration: const InputDecoration(
                          labelText: 'Ежемесячная сумма (TMT) *',
                          prefixIcon: Icon(Icons.payments_outlined),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: defaultNonCash
                              ? c.success.withOpacity(0.10)
                              : c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: defaultNonCash
                                ? c.success.withOpacity(0.5)
                                : c.border,
                          ),
                        ),
                        child: CheckboxListTile(
                          value: defaultNonCash,
                          activeColor: c.success,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 2,
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            'По умолчанию перечислением',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Новые месяцы будут создаваться в плане безналом и не грузить наличный Сейф.',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: c.textSecondary,
                            ),
                          ),
                          onChanged: isSaving
                              ? null
                              : (val) => setDlgState(
                                    () => defaultNonCash = val == true,
                                  ),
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          final title = titleCtrl.text.trim();
                          final amt = parseOrderAmount(amountCtrl.text);
                          if (title.isEmpty) {
                            setDlgState(
                                () => errorText = 'Введите название платежа');
                            return;
                          }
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
                            await upsertSafeBillTemplate(
                              db: FirebaseFirestore.instance,
                              templateId: existing?.id,
                              title: title,
                              amount: amt,
                              isActive: existing?.isActive ?? true,
                              defaultNonCash: defaultNonCash,
                              staffPhone: widget.myPhone,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    existing == null
                                        ? 'Платёж «$title» добавлен'
                                        : 'Платёж «$title» обновлён',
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
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('СОХРАНИТЬ'),
                ),
              ],
            );
          },
        ),
      ),
    );

    titleCtrl.dispose();
    amountCtrl.dispose();
  }

  Future<void> _confirmDeleteBillTemplate(SafeBillTemplate tmpl) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: AlertDialog(
          title: const Text('Удалить обязательный платёж?'),
          content: Text(
            'Шаблон «${tmpl.title}» (${formatCashAmount(tmpl.amount)} TMT/мес) и его неоплаченные счета будут удалены. Уже оплаченные счета сохранятся в истории.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: ctx.appColors.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    try {
      await deleteSafeBillTemplate(
        db: FirebaseFirestore.instance,
        templateId: tmpl.id,
        removeUnpaidBills: true,
        staffPhone: widget.myPhone,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Платёж «${tmpl.title}» удалён'),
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

  Future<void> _confirmConvertBillToEnvelope(SafeBillTemplate tmpl) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: AlertDialog(
          title: const Text('Перевести в Конверт?'),
          content: Text(
            'Будет создан конверт «${tmpl.title}», а шаблон обязательного платежа будет отключён (новые месяцы выставляться не будут).',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Перевести'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    try {
      await convertBillTemplateToEnvelope(
        db: FirebaseFirestore.instance,
        templateId: tmpl.id,
        staffPhone: widget.myPhone,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Создан конверт «${tmpl.title}», шаблон платежа отключён'),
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

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Настройки сейфа'),
      ),
      body: SafeArea(
        top: false,
        child: ResponsiveBody(
          preset: ResponsivePreset.form,
          child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _walletsStream,
            builder: (context, walletsSnap) {
              return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                stream: _safeConfigStream,
                builder: (context, configSnap) {
                  final wallets =
                      CashWalletsState.fromDoc(walletsSnap.data?.data());
                  final config =
                      SafeConfigState.fromDoc(configSnap.data?.data());
                  final envelopes = config.envelopes;
                  final templates = config.billTemplates;

                  return ListView(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      14,
                      16,
                      MediaQuery.of(context).padding.bottom + 36,
                    ),
                    children: [
                      // 1. Начальный остаток Сейфа
                      Text(
                        'НАЧАЛЬНЫЙ ОСТАТОК СЕЙФА',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.8,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Card(
                        elevation: 0,
                        margin: EdgeInsets.zero,
                        color: c.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: c.border),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Физически в Сейфе сейчас:',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  Text(
                                    '${formatCashAmount(wallets.safeCash)} TMT',
                                    style: AppTheme.displayStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                      color: c.accentText,
                                    ),
                                  ),
                                ],
                              ),
                              if (widget.isOwner) ...[
                                const SizedBox(height: 12),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: c.accentText,
                                    side: BorderSide(
                                      color: c.accent.withOpacity(0.65),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 11,
                                    ),
                                  ),
                                  onPressed: () => _showSetSafeBalanceDialog(
                                      wallets.safeCash),
                                  icon:
                                      const Icon(Icons.tune_rounded, size: 18),
                                  label: const Text(
                                    'Задать начальный остаток Сейфа',
                                    style:
                                        TextStyle(fontWeight: FontWeight.w700),
                                  ),
                                ),
                              ] else ...[
                                const SizedBox(height: 6),
                                Text(
                                  'Корректировка начального остатка Сейфа доступна только Владельцу.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: c.textSecondary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(height: 24),

                      // 2. Конверты
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'КОНВЕРТЫ (${envelopes.length})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.8,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () => _showEnvelopeEditorDialog(),
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: const Text('Добавить'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (envelopes.isEmpty)
                        Card(
                          elevation: 0,
                          color: c.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: c.border),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(
                              'Пока нет конвертов. Добавьте категории накоплений (например: зарплата, покупка оборудования).',
                              style: TextStyle(
                                fontSize: 13,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                        )
                      else
                        ...envelopes.map((env) {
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
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              env.title,
                                              style: TextStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w700,
                                                color: c.textPrimary,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              'Отложено: ${formatCashAmount(env.reservedAmount)} TMT'
                                              '${env.targetAmount != null ? ' • Цель: ${formatCashAmount(env.targetAmount!)} TMT' : ''}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: c.textSecondary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Редактировать',
                                        icon: Icon(Icons.edit_outlined,
                                            size: 20, color: c.textSecondary),
                                        onPressed: () =>
                                            _showEnvelopeEditorDialog(
                                                existing: env),
                                      ),
                                      IconButton(
                                        tooltip: 'Удалить',
                                        icon: Icon(Icons.delete_outline,
                                            size: 20, color: c.danger),
                                        onPressed: () =>
                                            _confirmDeleteEnvelope(env),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton.icon(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                        ),
                                      ),
                                      onPressed: () =>
                                          _showConvertEnvelopeToBillDialog(env),
                                      icon: const Icon(
                                        Icons.swap_horiz_rounded,
                                        size: 17,
                                      ),
                                      label: const Text(
                                        'Перевести в Платежи месяца',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }),

                      const SizedBox(height: 24),

                      // 3. Обязательные платежи месяца
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'ОБЯЗАТЕЛЬНЫЕ ПЛАТЕЖИ МЕСЯЦА (${templates.length})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.8,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () => _showBillTemplateEditorDialog(),
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: const Text('Добавить'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (templates.isEmpty)
                        Card(
                          elevation: 0,
                          color: c.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: c.border),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(
                              'Пока нет регулярных платежей. Добавьте аренду, интернет, налоги и другие ежемесячные обязательства.',
                              style: TextStyle(
                                fontSize: 13,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                        )
                      else
                        ...templates.map((tmpl) {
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
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              tmpl.title,
                                              style: TextStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w700,
                                                color: tmpl.isActive
                                                    ? c.textPrimary
                                                    : c.textSecondary,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '${formatCashAmount(tmpl.amount)} TMT / мес • ${tmpl.isActive ? 'Активен' : 'Выключен'}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: tmpl.isActive
                                                    ? c.accentText
                                                    : c.textSecondary,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            if (tmpl.defaultNonCash) ...[
                                              const SizedBox(height: 4),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: c.success
                                                      .withOpacity(0.12),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                  border: Border.all(
                                                    color: c.success
                                                        .withOpacity(0.35),
                                                  ),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                      Icons
                                                          .credit_card_outlined,
                                                      size: 12,
                                                      color: c.success,
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      'Безнал по умолч.',
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        color: c.success,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      Switch(
                                        value: tmpl.isActive,
                                        onChanged: (val) async {
                                          try {
                                            await toggleSafeBillTemplate(
                                              db: FirebaseFirestore.instance,
                                              templateId: tmpl.id,
                                              isActive: val,
                                              staffPhone: widget.myPhone,
                                            );
                                          } catch (e) {
                                            if (mounted) {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                SnackBar(
                                                  content:
                                                      Text(_friendlyError(e)),
                                                  backgroundColor: Colors.red,
                                                ),
                                              );
                                            }
                                          }
                                        },
                                      ),
                                      IconButton(
                                        tooltip: 'Редактировать',
                                        icon: Icon(Icons.edit_outlined,
                                            size: 20, color: c.textSecondary),
                                        onPressed: () =>
                                            _showBillTemplateEditorDialog(
                                                existing: tmpl),
                                      ),
                                      IconButton(
                                        tooltip: 'Удалить',
                                        icon: Icon(Icons.delete_outline,
                                            size: 20, color: c.danger),
                                        onPressed: () =>
                                            _confirmDeleteBillTemplate(tmpl),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton.icon(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                        ),
                                      ),
                                      onPressed: () =>
                                          _confirmConvertBillToEnvelope(tmpl),
                                      icon: const Icon(
                                        Icons.swap_horiz_rounded,
                                        size: 17,
                                      ),
                                      label: const Text(
                                        'Перевести в Конверт',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }),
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
