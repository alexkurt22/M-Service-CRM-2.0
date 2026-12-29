import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/analytics_helper.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/debt_helper.dart';
import '../utils/store_helper.dart';
import '../widgets/responsive_layout.dart';
import 'general_cash_screen.dart';
import 'safe_screen.dart';

class _MasterOption {
  final String phone;
  final String name;
  final double balance;
  final FieldCashHandoverRequest? handoverRequest;

  const _MasterOption({
    required this.phone,
    required this.name,
    required this.balance,
    this.handoverRequest,
  });
}

class CashRegisterScreen extends StatefulWidget {
  const CashRegisterScreen({super.key});

  @override
  State<CashRegisterScreen> createState() => _CashRegisterScreenState();
}

class _CashRegisterScreenState extends State<CashRegisterScreen> {
  String _myPhone = '';
  String _myName = 'Сотрудник';
  String _myRole = 'Исполнитель (Мастер)';
  List<dynamic> _myPermissions = [];
  bool _isLoadingRole = true;

  // 0 = Наличные кошельки, 1 = Безнал (справочно)
  int _activeTab = 0;

  // Локальные фильтры (0 новых составных индексов Firestore)
  bool _isHistoryVisible = false;
  String _historyWalletFilter = 'all'; // 'all' | 'daily_cash' | 'field_cash' (без Сейфа!)
  String? _historySelectedMasterPhone;
  String _historyTypeFilter = 'all'; // 'all' | 'income' | 'expense'
  DateTimeRange? _historyDateRange;
  String _cashlessPeriod = 'За 30 дней';
  String _cashlessMethodFilter = 'Все'; // 'Все' | 'Карта' | 'Перечисление'
  bool _showZeroFieldMasters = false;
  bool _isLoadingMasterSettleOps = false;

  static const List<String> _expenseCategories = [
    'Запчасти',
    'Топливо / проезд',
    'Расходники',
    'Хознужды',
    'Другое',
  ];

  static const List<String> _cashlessPeriods = [
    'Сегодня',
    'За 7 дней',
    'За 30 дней',
    'За всё время',
  ];

  // Основные стримы строго в initState(); история операций — СТРОГО ленивая (подписывается по нажатию)
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _walletsStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _employeesStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _operationsStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _masterOpsStream;

  // Стримы для Владельца / view_finance (конверты Сейфа + блок разбора заказов внизу Кассы)
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _safeConfigStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _completedOrdersStream;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _dictionaryStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _refundablesStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _productsStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _shopCategoriesStream;

  bool get _canViewFullCash =>
      canViewFullCashRegister(_myRole, _myPermissions);

  @override
  void initState() {
    super.initState();
    final db = FirebaseFirestore.instance;
    _walletsStream = cashWalletsDocRef(db).snapshots();
    _employeesStream = db.collection('employees').snapshots();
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

      final normPhone = normalizeCashMasterPhone(phone);
      final bool fullCash = canViewFullCashRegister(role, perms);

      if (mounted) {
        final db = FirebaseFirestore.instance;
        setState(() {
          _myPhone = normPhone;
          _myName = name.isNotEmpty ? name : 'Сотрудник';
          _myRole = role;
          _myPermissions = perms;
          if (!fullCash && normPhone.isNotEmpty) {
            _masterOpsStream = cashOperationsColRef(db)
                .where('master_phone', isEqualTo: normPhone)
                .snapshots();
          } else if (fullCash) {
            _safeConfigStream = safeConfigDocRef(db).snapshots();
            _completedOrdersStream = db
                .collection('orders')
                .where('status', isEqualTo: 'completed')
                .snapshots();
            _dictionaryStream = analyticsDictionaryDocRef(db).snapshots();
            _refundablesStream = safeRefundableExpensesColRef(db).snapshots();
            _productsStream = db.collection('products').snapshots();
            _shopCategoriesStream = db.collection('shop_categories').snapshots();
          }
          _isLoadingRole = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingRole = false);
      }
    }
  }

  bool _isWithinCashlessPeriod(Timestamp? ts) {
    if (_cashlessPeriod == 'За всё время') return true;
    if (ts == null) return false;
    final date = ts.toDate();
    final now = DateTime.now();
    if (_cashlessPeriod == 'Сегодня') {
      return date.year == now.year &&
          date.month == now.month &&
          date.day == now.day;
    }
    if (_cashlessPeriod == 'За 7 дней') {
      return date.isAfter(now.subtract(const Duration(days: 7)));
    }
    if (_cashlessPeriod == 'За 30 дней') {
      return date.isAfter(now.subtract(const Duration(days: 30)));
    }
    return true;
  }

  List<_MasterOption> _buildMasterOptions(
    CashWalletsState wallets,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> empDocs,
  ) {
    final Map<String, String> namesByPhone =
        Map<String, String>.from(wallets.fieldNames);

    for (final doc in empDocs) {
      final data = doc.data();
      if (data['is_approved'] == false) continue;
      final rawPhone = (data['phone'] ?? doc.id).toString().trim();
      final phone = normalizeCashMasterPhone(
        rawPhone.isNotEmpty ? rawPhone : doc.id,
      );
      if (phone.isEmpty) continue;
      final name = (data['name'] ?? '').toString().trim();
      if (name.isNotEmpty) {
        namesByPhone[phone] = name;
      } else {
        namesByPhone.putIfAbsent(phone, () => phone);
      }
    }

    for (final phone in wallets.fieldCash.keys) {
      final norm = normalizeCashMasterPhone(phone);
      if (norm.isNotEmpty) {
        namesByPhone.putIfAbsent(norm, () => norm);
      }
    }

    for (final req in wallets.handoverRequests.values) {
      if (req.masterPhone.isNotEmpty) {
        namesByPhone.putIfAbsent(req.masterPhone, () => req.masterName);
      }
    }

    final result = <_MasterOption>[];
    namesByPhone.forEach((phone, name) {
      result.add(_MasterOption(
        phone: phone,
        name: name,
        balance: wallets.fieldBalanceOf(phone),
        handoverRequest: wallets.handoverRequestOf(phone),
      ));
    });

    result.sort((a, b) {
      final aReq = a.handoverRequest != null && a.balance > 0.009;
      final bReq = b.handoverRequest != null && b.balance > 0.009;
      if (aReq != bReq) return aReq ? -1 : 1;
      final aPos = a.balance > 0.009;
      final bPos = b.balance > 0.009;
      if (aPos != bPos) return aPos ? -1 : 1;
      final aHas = a.balance.abs() > 0.009;
      final bHas = b.balance.abs() > 0.009;
      if (aHas != bHas) return aHas ? -1 : 1;
      final balCmp = b.balance.compareTo(a.balance);
      if (balCmp != 0) return balCmp;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return result;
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
          return 'Баланс был одновременно изменён. Попробуйте ещё раз.';
        default:
          return 'Ошибка операции: ${e.message ?? e.code}';
      }
    }
    return e.toString().replaceFirst('Exception: ', '');
  }

  // ==================== ДИАЛОГ: ПРИХОД / РАСХОД ====================
  Future<void> _showManualOperationDialog({
    required bool isIncome,
    required CashWalletsState wallets,
    required List<_MasterOption> masters,
    SafeConfigState? safeConfig,
    String? initialWallet,
    String? initialMasterPhone,
  }) async {
    final bool lockToMyField = !_canViewFullCash;
    if (lockToMyField && isIncome) return;

    String selectedWallet = lockToMyField
        ? CashWalletType.fieldCash
        : (initialWallet ?? CashWalletType.dailyCash);
    String? selectedMasterPhone = lockToMyField
        ? _myPhone
        : (initialMasterPhone ??
            (masters.isNotEmpty ? masters.first.phone : null));

    final amountCtrl = TextEditingController();
    final commentCtrl = TextEditingController();
    String selectedCategory = _expenseCategories.first;
    bool isRefundable = false;
    bool isSaving = false;
    String? errorText;

    double resolveSelectedSourceBalance() {
      if (selectedWallet == CashWalletType.dailyCash) {
        return wallets.dailyCash > 0 ? wallets.dailyCash : 0.0;
      }
      if (selectedWallet == CashWalletType.safeCash) {
        return wallets.safeCash > 0 ? wallets.safeCash : 0.0;
      }
      final p = lockToMyField
          ? _myPhone
          : (selectedMasterPhone ??
              (masters.isNotEmpty ? masters.first.phone : ''));
      final bal = wallets.fieldBalanceOf(p);
      return bal > 0 ? bal : 0.0;
    }

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            final Color accentColor = isIncome ? c.success : c.danger;
            final String title = isIncome
                ? 'Приход наличных'
                : (lockToMyField
                    ? 'Расход по моей выездной кассе'
                    : 'Расход наличных');
            final double availableBalance = resolveSelectedSourceBalance();
            final double enteredAmount = parseOrderAmount(amountCtrl.text);
            final bool isOverBalance =
                !isIncome && enteredAmount > availableBalance + 0.009;
            final bool isZeroExpenseSource =
                !isIncome && availableBalance <= 0.009;
            final double safeEnvelopesSum =
                safeConfig?.totalEnvelopesReserved ?? 0.0;
            final double safeAvailableNet =
                roundCashAmount(wallets.safeCash - safeEnvelopesSum);
            final bool willBorrowFromEnvelopes = !isIncome &&
                selectedWallet == CashWalletType.safeCash &&
                !isOverBalance &&
                enteredAmount > 0.009 &&
                enteredAmount > safeAvailableNet + 0.009;
            final double borrowExceed = willBorrowFromEnvelopes
                ? roundCashAmount(
                    enteredAmount -
                        (safeAvailableNet > 0 ? safeAvailableNet : 0.0),
                  )
                : 0.0;

            return AlertDialog(
              title: Row(
                children: [
                  Icon(
                    isIncome
                        ? Icons.add_circle_outline_rounded
                        : Icons.remove_circle_outline_rounded,
                    color: accentColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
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
                      if (!lockToMyField) ...[
                        DropdownButtonFormField<String>(
                          value: selectedWallet,
                          dropdownColor: c.surface,
                          style: TextStyle(color: c.textPrimary),
                          decoration: const InputDecoration(
                            labelText: 'Кошелёк',
                            prefixIcon:
                                Icon(Icons.account_balance_wallet_outlined),
                          ),
                          items: [
                            DropdownMenuItem(
                              value: CashWalletType.dailyCash,
                              child: Text(
                                'Общая касса (${formatCashAmount(wallets.dailyCash)} TMT)',
                              ),
                            ),
                            DropdownMenuItem(
                              value: CashWalletType.safeCash,
                              child: Text(
                                'Сейф (${formatCashAmount(wallets.safeCash)} TMT)',
                              ),
                            ),
                            const DropdownMenuItem(
                              value: CashWalletType.fieldCash,
                              child: Text('Касса мастеров'),
                            ),
                          ],
                          onChanged: isSaving
                              ? null
                              : (val) {
                                  if (val != null) {
                                    setDlgState(() {
                                      selectedWallet = val;
                                      if (val != CashWalletType.safeCash) {
                                        isRefundable = false;
                                      }
                                      errorText = null;
                                    });
                                  }
                                },
                        ),
                        if (selectedWallet == CashWalletType.fieldCash) ...[
                          const SizedBox(height: 12),
                          if (masters.isEmpty)
                            Text(
                              'Нет доступных сотрудников для Выездной кассы.',
                              style: TextStyle(color: c.danger, fontSize: 12.5),
                            )
                          else
                            DropdownButtonFormField<String>(
                              value: masters.any(
                                      (m) => m.phone == selectedMasterPhone)
                                  ? selectedMasterPhone
                                  : masters.first.phone,
                              dropdownColor: c.surface,
                              style: TextStyle(color: c.textPrimary),
                              decoration: const InputDecoration(
                                labelText: 'Мастер',
                                prefixIcon: Icon(Icons.engineering_outlined),
                              ),
                              items: masters
                                  .map(
                                    (m) => DropdownMenuItem<String>(
                                      value: m.phone,
                                      child: Text(
                                        '${m.name} (${formatCashAmount(m.balance)} TMT)',
                                      ),
                                    ),
                                  )
                                  .toList(),
                              onChanged: isSaving
                                  ? null
                                  : (val) => setDlgState(() {
                                        selectedMasterPhone = val;
                                        errorText = null;
                                      }),
                            ),
                        ],
                        const SizedBox(height: 12),
                      ] else ...[
                        Container(
                          padding: const EdgeInsets.all(10),
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: c.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.border),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.lock_outline,
                                  size: 18, color: c.textSecondary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Списание строго с вашей Выездной кассы ($_myName)',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: c.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (!isIncome) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: (isOverBalance || isZeroExpenseSource)
                                ? c.danger.withOpacity(0.10)
                                : c.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: (isOverBalance || isZeroExpenseSource)
                                  ? c.danger.withOpacity(0.5)
                                  : c.border,
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Доступно: ${formatCashAmount(availableBalance)} TMT',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: (isOverBalance || isZeroExpenseSource)
                                        ? c.danger
                                        : c.textPrimary,
                                  ),
                                ),
                              ),
                              if (availableBalance > 0.009)
                                TextButton(
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                  ),
                                  onPressed: isSaving
                                      ? null
                                      : () => setDlgState(() {
                                            amountCtrl.text = formatCashAmount(
                                                availableBalance);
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
                      ],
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
                          prefixIcon: Icon(Icons.payments_outlined,
                              color: accentColor),
                          errorText: isOverBalance
                              ? 'Недостаточно средств: доступно ${formatCashAmount(availableBalance)} TMT'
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
                                  safeAvailableNet >= -0.009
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
                      if (!isIncome) ...[
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          value: selectedCategory,
                          dropdownColor: c.surface,
                          style: TextStyle(color: c.textPrimary),
                          decoration: const InputDecoration(
                            labelText: 'Категория / нужды',
                            prefixIcon: Icon(Icons.category_outlined),
                          ),
                          items: _expenseCategories
                              .map(
                                (cat) => DropdownMenuItem<String>(
                                  value: cat,
                                  child: Text(cat),
                                ),
                              )
                              .toList(),
                          onChanged: isSaving
                              ? null
                              : (val) {
                                  if (val != null) {
                                    setDlgState(() => selectedCategory = val);
                                  }
                                },
                        ),
                        if (!lockToMyField &&
                            selectedWallet == CashWalletType.safeCash) ...[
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
                                'Спишется из оборотных средств и попадёт в «Ожидают возврата».',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: c.textSecondary,
                                ),
                              ),
                              onChanged: isSaving
                                  ? null
                                  : (val) => setDlgState(
                                        () => isRefundable = val == true,
                                      ),
                            ),
                          ),
                        ],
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
                        decoration: InputDecoration(
                          labelText: isIncome
                              ? 'Комментарий (источник прихода) *'
                              : 'Комментарий (подробности) *',
                          prefixIcon: const Icon(Icons.edit_note_rounded),
                        ),
                      ),
                      if (isZeroExpenseSource && errorText == null) ...[
                        const SizedBox(height: 10),
                        Text(
                          'Недостаточно средств: доступно 0 TMT',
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
                    backgroundColor: accentColor,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving || isOverBalance || isZeroExpenseSource)
                      ? null
                      : () async {
                          final amount = parseOrderAmount(amountCtrl.text);
                          final comment = commentCtrl.text.trim();
                          if (amount <= 0) {
                            setDlgState(() => errorText =
                                'Введите корректную сумму больше 0 TMT');
                            return;
                          }
                          if (!isIncome && amount > availableBalance + 0.009) {
                            setDlgState(() => errorText =
                                'Недостаточно средств: доступно ${formatCashAmount(availableBalance)} TMT');
                            return;
                          }
                          if (comment.isEmpty) {
                            setDlgState(() => errorText =
                                'Укажите комментарий к операции');
                            return;
                          }
                          String? mPhone;
                          String? mName;
                          if (selectedWallet == CashWalletType.fieldCash) {
                            if (lockToMyField) {
                              mPhone = _myPhone;
                              mName = _myName;
                            } else {
                              mPhone = selectedMasterPhone ??
                                  (masters.isNotEmpty
                                      ? masters.first.phone
                                      : null);
                              if (mPhone == null || mPhone.isEmpty) {
                                setDlgState(() => errorText =
                                    'Выберите мастера для Выездной кассы');
                                return;
                              }
                              final match = masters
                                  .where((m) => m.phone == mPhone)
                                  .toList();
                              mName = match.isNotEmpty
                                  ? match.first.name
                                  : mPhone;
                            }
                          }

                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });

                          try {
                            final String finalComment = isIncome
                                ? comment
                                : '$selectedCategory: $comment';
                            if (!isIncome &&
                                selectedWallet == CashWalletType.safeCash &&
                                isRefundable) {
                              await recordSafeRefundableExpense(
                                db: FirebaseFirestore.instance,
                                amount: amount,
                                comment: finalComment,
                                staffPhone: _myPhone,
                                staffName: _myName,
                              );
                            } else {
                              await recordManualCashOperation(
                                db: FirebaseFirestore.instance,
                                isIncome: isIncome,
                                wallet: selectedWallet,
                                amount: amount,
                                comment: finalComment,
                                staffPhone: _myPhone,
                                staffName: _myName,
                                masterPhone: mPhone,
                                masterName: mName,
                              );
                            }
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    isIncome
                                        ? 'Приход ${formatCashAmount(amount)} TMT записан!'
                                        : ((!isIncome &&
                                                selectedWallet ==
                                                    CashWalletType.safeCash &&
                                                isRefundable)
                                            ? 'Возвратный расход ${formatCashAmount(amount)} TMT из Сейфа записан!'
                                            : 'Расход ${formatCashAmount(amount)} TMT записан!'),
                                  ),
                                  backgroundColor:
                                      isIncome ? Colors.green : Colors.orange,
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
                      : Text(isIncome ? 'ЗАЧИСЛИТЬ' : 'СПИСАТЬ'),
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

  // ==================== ФИЛЬТРЫ ИСТОРИИ ОПЕРАЦИЙ ====================
  bool get _hasActiveHistoryFilter =>
      _historyDateRange != null ||
      _historyWalletFilter != 'all' ||
      _historyTypeFilter != 'all';

  String _buildActiveFilterSummary(
    List<MapEntry<String, String>> masterChoices,
  ) {
    final parts = <String>[];
    if (_historyWalletFilter == CashWalletType.dailyCash) {
      parts.add('Общая касса');
    } else if (_historyWalletFilter == CashWalletType.fieldCash) {
      final m = masterChoices
          .where((e) => e.key == _historySelectedMasterPhone)
          .toList();
      parts.add(
        m.isNotEmpty ? 'Мастер: ${m.first.value}' : 'Касса мастеров',
      );
    }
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
    return parts.isEmpty ? 'Все операции (без Сейфа)' : parts.join(' • ');
  }

  Future<void> _showHistoryFilterSheet({
    required CashWalletsState wallets,
    required List<MapEntry<String, String>> masterChoices,
  }) async {
    String draftWallet = _historyWalletFilter == CashWalletType.safeCash
        ? 'all'
        : _historyWalletFilter;
    String? draftMaster = _historySelectedMasterPhone;
    if (draftWallet == CashWalletType.fieldCash &&
        masterChoices.isNotEmpty &&
        (draftMaster == null ||
            !masterChoices.any((e) => e.key == draftMaster))) {
      draftMaster = masterChoices.first.key;
    }
    String draftType =
        (_historyTypeFilter == 'income' || _historyTypeFilter == 'expense')
            ? _historyTypeFilter
            : 'all';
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

          Widget buildRadioRow({
            required String label,
            required bool selected,
            required VoidCallback onTap,
          }) {
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: onTap,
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
                            'Фильтр истории',
                            style: AppTheme.displayStyle(
                              fontSize: 17.5,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => setSheetState(() {
                            draftWallet = 'all';
                            draftMaster = null;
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

                    // 1. Период по календарю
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

                    // 2. Касса (ТОЛЬКО Все / Общая касса / Касса мастеров — без Сейфа!)
                    Text(
                      'КАССА',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    buildRadioRow(
                      label: 'Все кассы (Общая + Мастера)',
                      selected: draftWallet == 'all',
                      onTap: () => setSheetState(() => draftWallet = 'all'),
                    ),
                    buildRadioRow(
                      label: 'Общая касса',
                      selected: draftWallet == CashWalletType.dailyCash,
                      onTap: () => setSheetState(
                        () => draftWallet = CashWalletType.dailyCash,
                      ),
                    ),
                    buildRadioRow(
                      label: 'Касса мастеров',
                      selected: draftWallet == CashWalletType.fieldCash,
                      onTap: () => setSheetState(() {
                        draftWallet = CashWalletType.fieldCash;
                        if (masterChoices.isNotEmpty &&
                            (draftMaster == null ||
                                !masterChoices
                                    .any((e) => e.key == draftMaster))) {
                          draftMaster = masterChoices.first.key;
                        }
                      }),
                    ),

                    if (draftWallet == CashWalletType.fieldCash) ...[
                      const SizedBox(height: 4),
                      if (masterChoices.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            'Нет сотрудников для отображения Кассы мастеров.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: c.textSecondary,
                            ),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: DropdownButtonFormField<String>(
                            value: masterChoices
                                    .any((e) => e.key == draftMaster)
                                ? draftMaster
                                : masterChoices.first.key,
                            dropdownColor: c.surface,
                            style: TextStyle(color: c.textPrimary),
                            decoration: const InputDecoration(
                              labelText: 'Выберите мастера',
                              prefixIcon: Icon(Icons.engineering_outlined),
                            ),
                            items: masterChoices
                                .map(
                                  (entry) => DropdownMenuItem<String>(
                                    value: entry.key,
                                    child: Text(
                                      '${entry.value} (${formatCashAmount(wallets.fieldBalanceOf(entry.key))} TMT)',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (val) =>
                                setSheetState(() => draftMaster = val),
                          ),
                        ),
                    ],

                    const SizedBox(height: 10),

                    // 3. Тип операций (Все / Приходы / Расходы)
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
                    buildRadioRow(
                      label: 'Все',
                      selected: draftType == 'all',
                      onTap: () => setSheetState(() => draftType = 'all'),
                    ),
                    buildRadioRow(
                      label: 'Приходы',
                      selected: draftType == 'income',
                      onTap: () => setSheetState(() => draftType = 'income'),
                    ),
                    buildRadioRow(
                      label: 'Расходы',
                      selected: draftType == 'expense',
                      onTap: () => setSheetState(() => draftType = 'expense'),
                    ),

                    const SizedBox(height: 14),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: c.accent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: () {
                        setState(() {
                          _historyWalletFilter = draftWallet;
                          _historySelectedMasterPhone = draftMaster;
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

  bool _isWithinHistoryDateRange(Timestamp? ts) {
    final range = _historyDateRange;
    if (range == null) return true;
    final DateTime dt = ts != null ? ts.toDate() : DateTime.now();
    final DateTime dayOnly = DateTime(dt.year, dt.month, dt.day);
    final DateTime startDay =
        DateTime(range.start.year, range.start.month, range.start.day);
    final DateTime endDay =
        DateTime(range.end.year, range.end.month, range.end.day);
    return !dayOnly.isBefore(startDay) && !dayOnly.isAfter(endDay);
  }

  bool _matchesHistoryTypeFilter(Map<String, dynamic> op) {
    if (_historyTypeFilter == 'all') return true;
    final double delta = roundCashAmount(parseOrderAmount(op['delta']));
    final String direction = (op['direction'] ?? '').toString();

    if (_historyTypeFilter == 'income') {
      return delta > 0.009 || (delta == 0 && direction == 'in');
    }

    if (_historyTypeFilter == 'expense') {
      return delta < -0.009 || (delta == 0 && direction == 'out');
    }

    return true;
  }

  void _toggleMainHistory() {
    setState(() {
      if (_isHistoryVisible) {
        _isHistoryVisible = false;
        if (_activeTab != 1) {
          _operationsStream = null;
        }
      } else {
        _operationsStream ??=
            cashOperationsColRef(FirebaseFirestore.instance).snapshots();
        _isHistoryVisible = true;
      }
    });
  }

  List<MapEntry<String, String>> _buildHistoryMasterChoices(
    List<_MasterOption> masters,
    List<Map<String, dynamic>> sortedOps,
  ) {
    final Map<String, String> byPhone = {};
    for (final m in masters) {
      byPhone[m.phone] = m.name;
    }
    for (final op in sortedOps) {
      if ((op['wallet'] ?? '').toString() != CashWalletType.fieldCash) continue;
      final phone = normalizeCashMasterPhone(
        (op['master_phone'] ?? '').toString(),
      );
      if (phone.isEmpty) continue;
      final name = (op['master_name'] ?? '').toString().trim();
      byPhone.putIfAbsent(phone, () => name.isNotEmpty ? name : phone);
    }

    final list = byPhone.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return list;
  }

  // ==================== ДИАЛОГ: ПЕРЕВОД МЕЖДУ КОШЕЛЬКАМИ ====================
  Future<void> _showTransferDialog({
    required CashWalletsState wallets,
    required List<_MasterOption> masters,
    SafeConfigState? safeConfig,
    String initialFromKey = CashWalletType.safeCash,
    String initialToKey = CashWalletType.dailyCash,
    double? initialAmount,
    String? initialComment,
  }) async {
    if (!_canViewFullCash) return;

    final List<SafeEnvelope> envelopes = safeConfig?.envelopes ?? const [];
    final double safeEnvelopesSum = safeConfig?.totalEnvelopesReserved ?? 0.0;
    final double safeAvailableNet =
        roundCashAmount(wallets.safeCash - safeEnvelopesSum);

    // Строим список вариантов вида 'daily_cash', 'safe_cash', 'field:<phone>'
    final List<MapEntry<String, String>> walletChoices = [
      MapEntry(
        CashWalletType.dailyCash,
        'Общая касса (${formatCashAmount(wallets.dailyCash)} TMT)',
      ),
      MapEntry(
        CashWalletType.safeCash,
        'Сейф (${formatCashAmount(wallets.safeCash)} TMT)',
      ),
      ...masters.map(
        (m) => MapEntry(
          'field:${m.phone}',
          'Касса мастера: ${m.name} (${formatCashAmount(m.balance)} TMT)',
        ),
      ),
    ];

    double resolveBalanceForKey(String key) {
      if (key == CashWalletType.dailyCash) {
        return wallets.dailyCash > 0 ? wallets.dailyCash : 0.0;
      }
      if (key == CashWalletType.safeCash) {
        return wallets.safeCash > 0 ? wallets.safeCash : 0.0;
      }
      if (key.startsWith('field:')) {
        final bal = wallets.fieldBalanceOf(key.substring('field:'.length));
        return bal > 0 ? bal : 0.0;
      }
      return 0.0;
    }

    String fromKey = walletChoices.any((e) => e.key == initialFromKey)
        ? initialFromKey
        : CashWalletType.safeCash;
    String toKey = walletChoices.any((e) => e.key == initialToKey)
        ? initialToKey
        : CashWalletType.dailyCash;
    if (fromKey == toKey) {
      toKey = fromKey == CashWalletType.dailyCash
          ? CashWalletType.safeCash
          : CashWalletType.dailyCash;
    }

    String? selectedEnvelopeId;

    final amountCtrl = TextEditingController(
      text: initialAmount != null && initialAmount > 0
          ? formatCashAmount(initialAmount)
          : '',
    );
    final commentCtrl = TextEditingController(text: initialComment ?? '');
    bool isSaving = false;
    String? errorText;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            final double availableFrom = resolveBalanceForKey(fromKey);
            final double enteredAmount = parseOrderAmount(amountCtrl.text);
            final bool isOverBalance = enteredAmount > availableFrom + 0.009;
            final bool isZeroSource = availableFrom <= 0.009;
            final bool isDailyToSafe = fromKey == CashWalletType.dailyCash &&
                toKey == CashWalletType.safeCash;
            final bool willBorrowFromEnvelopes =
                fromKey == CashWalletType.safeCash &&
                    !isOverBalance &&
                    enteredAmount > 0.009 &&
                    enteredAmount > safeAvailableNet + 0.009;
            final double borrowExceed = willBorrowFromEnvelopes
                ? roundCashAmount(
                    enteredAmount -
                        (safeAvailableNet > 0 ? safeAvailableNet : 0.0),
                  )
                : 0.0;

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.swap_horiz_rounded, color: c.accentText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Перевод между кошельками',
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
                      DropdownButtonFormField<String>(
                        value: fromKey,
                        dropdownColor: c.surface,
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Откуда списать',
                          prefixIcon: Icon(Icons.call_made_rounded),
                        ),
                        items: walletChoices
                            .map((e) => DropdownMenuItem(
                                  value: e.key,
                                  child: Text(e.value),
                                ))
                            .toList(),
                        onChanged: isSaving
                            ? null
                            : (val) {
                                if (val != null) {
                                  setDlgState(() {
                                    fromKey = val;
                                    if (fromKey != CashWalletType.dailyCash ||
                                        toKey != CashWalletType.safeCash) {
                                      selectedEnvelopeId = null;
                                    }
                                    errorText = null;
                                  });
                                }
                              },
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        value: toKey,
                        dropdownColor: c.surface,
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Куда зачислить',
                          prefixIcon: Icon(Icons.call_received_rounded),
                        ),
                        items: walletChoices
                            .map((e) => DropdownMenuItem(
                                  value: e.key,
                                  child: Text(e.value),
                                ))
                            .toList(),
                        onChanged: isSaving
                            ? null
                            : (val) {
                                if (val != null) {
                                  setDlgState(() {
                                    toKey = val;
                                    if (fromKey != CashWalletType.dailyCash ||
                                        toKey != CashWalletType.safeCash) {
                                      selectedEnvelopeId = null;
                                    }
                                    errorText = null;
                                  });
                                }
                              },
                      ),
                      if (isDailyToSafe && envelopes.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String?>(
                          value: (selectedEnvelopeId != null &&
                                  envelopes
                                      .any((e) => e.id == selectedEnvelopeId))
                              ? selectedEnvelopeId
                              : null,
                          dropdownColor: c.surface,
                          style: TextStyle(color: c.textPrimary),
                          decoration: const InputDecoration(
                            labelText: 'Конверт (необязательно)',
                            prefixIcon: Icon(Icons.folder_special_outlined),
                          ),
                          items: [
                            const DropdownMenuItem<String?>(
                              value: null,
                              child: Text('Без конверта (в доступные)'),
                            ),
                            ...envelopes.map(
                              (env) => DropdownMenuItem<String?>(
                                value: env.id,
                                child: Text(
                                  '${env.title} (${formatCashAmount(env.reservedAmount)} TMT)',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                          onChanged: isSaving
                              ? null
                              : (val) => setDlgState(() {
                                    selectedEnvelopeId = val;
                                    errorText = null;
                                  }),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: (isOverBalance || isZeroSource)
                              ? c.danger.withOpacity(0.10)
                              : c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: (isOverBalance || isZeroSource)
                                ? c.danger.withOpacity(0.5)
                                : c.border,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                fromKey == CashWalletType.safeCash
                                    ? 'В наличии: ${formatCashAmount(availableFrom)} TMT (Доступно: ${formatCashAmount(safeAvailableNet)} TMT)'
                                    : 'Доступно: ${formatCashAmount(availableFrom)} TMT',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: (isOverBalance || isZeroSource)
                                      ? c.danger
                                      : c.textPrimary,
                                ),
                              ),
                            ),
                            if (availableFrom > 0.009)
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                ),
                                onPressed: isSaving
                                    ? null
                                    : () => setDlgState(() {
                                          amountCtrl.text = formatCashAmount(
                                              availableFrom);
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
                          labelText: 'Сумма перевода (TMT) *',
                          prefixIcon: const Icon(Icons.payments_outlined),
                          errorText: isOverBalance
                              ? 'Недостаточно средств: доступно ${formatCashAmount(availableFrom)} TMT'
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
                                  safeAvailableNet >= -0.009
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
                      TextField(
                        controller: commentCtrl,
                        enabled: !isSaving,
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Комментарий (необязательно)',
                          hintText: 'Например: размен, аванс на запчасти',
                          prefixIcon: Icon(Icons.edit_note_rounded),
                        ),
                      ),
                      if (isZeroSource && errorText == null) ...[
                        const SizedBox(height: 10),
                        Text(
                          'Недостаточно средств: доступно 0 TMT',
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
                ElevatedButton.icon(
                  onPressed: (isSaving || isOverBalance || isZeroSource)
                      ? null
                      : () async {
                          final amount = parseOrderAmount(amountCtrl.text);
                          if (amount <= 0) {
                            setDlgState(() => errorText =
                                'Введите корректную сумму больше 0 TMT');
                            return;
                          }
                          if (amount > availableFrom + 0.009) {
                            setDlgState(() => errorText =
                                'Недостаточно средств: доступно ${formatCashAmount(availableFrom)} TMT');
                            return;
                          }
                          if (fromKey == toKey) {
                            setDlgState(() => errorText =
                                'Выберите разные кошельки для перевода');
                            return;
                          }

                          String resolveWallet(String key) =>
                              key.startsWith('field:')
                                  ? CashWalletType.fieldCash
                                  : key;
                          String? resolvePhone(String key) =>
                              key.startsWith('field:')
                                  ? key.substring('field:'.length)
                                  : null;
                          String? resolveName(String? phone) {
                            if (phone == null) return null;
                            final found = masters
                                .where((m) => m.phone == phone)
                                .toList();
                            return found.isNotEmpty ? found.first.name : phone;
                          }

                          final fromPhone = resolvePhone(fromKey);
                          final toPhone = resolvePhone(toKey);

                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });

                          try {
                            if (isDailyToSafe && selectedEnvelopeId != null) {
                              await transferDailyCashToSafeEnvelope(
                                db: FirebaseFirestore.instance,
                                envelopeId: selectedEnvelopeId!,
                                amount: amount,
                                comment: commentCtrl.text.trim(),
                                staffPhone: _myPhone,
                                staffName: _myName,
                              );
                            } else {
                              await transferBetweenWallets(
                                db: FirebaseFirestore.instance,
                                fromWallet: resolveWallet(fromKey),
                                fromMasterPhone: fromPhone,
                                fromMasterName: resolveName(fromPhone),
                                toWallet: resolveWallet(toKey),
                                toMasterPhone: toPhone,
                                toMasterName: resolveName(toPhone),
                                amount: amount,
                                comment: commentCtrl.text.trim(),
                                staffPhone: _myPhone,
                                staffName: _myName,
                              );
                            }
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Перевод ${formatCashAmount(amount)} TMT выполнен!',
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
                      : const Icon(Icons.swap_horiz_rounded, size: 18),
                  label: const Text('ПЕРЕВЕСТИ'),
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

  // ==================== ДИАЛОГ: ИСТОРИЯ ОПЕРАЦИЙ МАСТЕРА ЗА СМЕНУ ====================
  Future<void> _showMasterShiftHistoryDialog({
    required String masterName,
    required List<Map<String, dynamic>> shiftOps,
  }) async {
    await showDialog(
      context: context,
      builder: (ctx) => SafeArea(
        child: AlertDialog(
          title: Row(
            children: [
              Icon(Icons.history_rounded, color: ctx.appColors.accentText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'История за смену: $masterName',
                  style: AppTheme.displayStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: ctx.appColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 460,
            child: shiftOps.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Операций за текущую смену пока нет.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: ctx.appColors.textSecondary),
                    ),
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children:
                          shiftOps.map((op) => _buildOperationTile(op)).toList(),
                    ),
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== ДИАЛОГ: ПРИНЯТЬ КАССУ У МАСТЕРА ====================
  Future<void> _showSettleMasterDialog({
    required _MasterOption master,
    required CashWalletsState wallets,
  }) async {
    if (!_canViewFullCash) return;
    if (master.balance <= 0.009 || _isLoadingMasterSettleOps) return;

    setState(() => _isLoadingMasterSettleOps = true);
    List<Map<String, dynamic>> masterSortedOps = const [];
    try {
      final db = FirebaseFirestore.instance;
      final snap = await cashOperationsColRef(db)
          .where('master_phone', isEqualTo: master.phone)
          .get();
      masterSortedOps = snap.docs.map((d) => d.data()).toList()
        ..sort((a, b) {
          final aTs = a['created_at'] as Timestamp?;
          final bTs = b['created_at'] as Timestamp?;
          if (aTs == null && bTs == null) return 0;
          if (aTs == null) return -1;
          if (bTs == null) return 1;
          return bTs.compareTo(aTs);
        });
    } catch (_) {
      masterSortedOps = const [];
    } finally {
      if (mounted) {
        setState(() => _isLoadingMasterSettleOps = false);
      }
    }
    if (!mounted) return;

    final summary = computeMasterShiftSummary(
      masterPhone: master.phone,
      wallets: wallets,
      sortedOps: masterSortedOps,
    );

    // Раскладка 100% возврата выданных с офиса / Сейфа средств обратно в исходный кошелёк
    final double toSafeReturn = summary.issuedFromSafe > 0.009
        ? roundCashAmount(math.min(master.balance, summary.issuedFromSafe))
        : 0.0;
    final double remainingAfterSafe =
        roundCashAmount(math.max(0.0, master.balance - toSafeReturn));
    final double toDailyFromIssued = summary.issuedFromDaily > 0.009
        ? roundCashAmount(math.min(remainingAfterSafe, summary.issuedFromDaily))
        : 0.0;
    final double remainderToDaily =
        roundCashAmount(math.max(0.0, remainingAfterSafe - toDailyFromIssued));
    final double totalToDaily =
        roundCashAmount(toDailyFromIssued + remainderToDaily);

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

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.handshake_outlined, color: c.success),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Принять кассу: ${master.name}',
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
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: c.border),
                        ),
                        child: Column(
                          children: [
                            // Приход (выручка смены)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Приход (заказы)',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: c.textSecondary,
                                  ),
                                ),
                                Text(
                                  '${formatCashAmount(summary.orderIncome)} TMT',
                                  style: AppTheme.displayStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: c.accentText,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            // Расход (красным) + компактная кнопка «История»
                            Row(
                              children: [
                                Text(
                                  'Расход',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: c.textSecondary,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: c.accentText,
                                    side: BorderSide(
                                      color: c.accent.withOpacity(0.45),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                  ),
                                  onPressed: () =>
                                      _showMasterShiftHistoryDialog(
                                    masterName: master.name,
                                    shiftOps: summary.shiftOps,
                                  ),
                                  icon: const Icon(Icons.history_rounded,
                                      size: 15),
                                  label: const Text(
                                    'История',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  '${formatCashAmount(summary.expense)} TMT',
                                  style: AppTheme.displayStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: c.danger,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Заработано',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: c.textPrimary,
                                  ),
                                ),
                                Text(
                                  '${formatCashAmount(summary.earned)} TMT',
                                  style: AppTheme.displayStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                    color: summary.earned < 0
                                        ? c.danger
                                        : c.success,
                                  ),
                                ),
                              ],
                            ),
                            if (summary.issuedFromOffice > 0.009) ...[
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Выдано с офиса',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  Text(
                                    '${formatCashAmount(summary.issuedFromOffice)} TMT',
                                    style: AppTheme.displayStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: c.warning,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                            if (summary.debtPaymentsIncome > 0.009) ...[
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Погашение долгов',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  Text(
                                    '${formatCashAmount(summary.debtPaymentsIncome)} TMT',
                                    style: AppTheme.displayStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: c.accentText,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                            Divider(height: 22, color: c.border),
                            // Итог (фактические наличные на руках)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  summary.hasExtraBlock
                                      ? 'Сумма за день'
                                      : 'Итог',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    color: c.textPrimary,
                                  ),
                                ),
                                Text(
                                  '${formatCashAmount(master.balance)} TMT',
                                  style: AppTheme.displayStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    color: c.success,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (summary.issuedFromOffice > 0.009) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: c.warning.withOpacity(0.11),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: c.warning.withOpacity(0.55),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.keyboard_return_rounded,
                                    size: 17,
                                    color: c.warning,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      'Раскладка возврата выданных средств',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w800,
                                        color: c.warning,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              if (toSafeReturn > 0.009)
                                Text(
                                  '• Возврат в Сейф: ${formatCashAmount(toSafeReturn)} TMT',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: c.textPrimary,
                                  ),
                                ),
                              if (toDailyFromIssued > 0.009)
                                Text(
                                  '• Возврат в Общую кассу (выданные): ${formatCashAmount(toDailyFromIssued)} TMT',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: c.textPrimary,
                                  ),
                                ),
                              Text(
                                '• Остаток в Общую кассу: ${formatCashAmount(remainderToDaily)} TMT',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      TextField(
                        controller: commentCtrl,
                        enabled: !isSaving,
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Комментарий (необязательно)',
                          hintText: 'Пометка при приёме кассы',
                          prefixIcon: Icon(Icons.edit_note_rounded),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        toSafeReturn > 0.009
                            ? 'В Сейф вернётся ${formatCashAmount(toSafeReturn)} TMT, в Общую кассу поступит ${formatCashAmount(totalToDaily)} TMT, баланс мастера обнулится до 0 TMT.'
                            : 'Итоговая сумма (${formatCashAmount(master.balance)} TMT) будет переведена в Общую кассу, а баланс мастера обнулится до 0 TMT.',
                        style: TextStyle(fontSize: 11.5, color: c.textSecondary),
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
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.success,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: isSaving
                      ? null
                      : () async {
                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            await settleMasterFieldCash(
                              db: FirebaseFirestore.instance,
                              masterPhone: master.phone,
                              masterName: master.name,
                              toSafe: toSafeReturn,
                              salary: 0.0,
                              comment: commentCtrl.text.trim(),
                              staffPhone: _myPhone,
                              staffName: _myName,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    toSafeReturn > 0.009
                                        ? 'Касса у ${master.name} принята! В Сейф: ${formatCashAmount(toSafeReturn)} TMT • В Общую кассу: ${formatCashAmount(totalToDaily)} TMT'
                                        : 'Касса у ${master.name} принята! В Общую кассу зачислено ${formatCashAmount(master.balance)} TMT',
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
                  label: const Text('Принять кассу'),
                ),
              ],
            );
          },
        ),
      ),
    );

    commentCtrl.dispose();
  }

  // ==================== ДИАЛОГ: ЗАКРЫТИЕ ОБЩЕЙ КАССЫ ====================
  Future<void> _showEncashmentDialog(double currentDailyCash) async {
    if (!_canViewFullCash) return;
    await showCloseGeneralCashDialog(
      context: context,
      currentDailyCash: currentDailyCash,
      staffPhone: _myPhone,
      staffName: _myName,
    );
  }

  // ==================== UI КОМПОНЕНТЫ ====================
  Widget _buildWalletCard({
    required String title,
    String? subtitle,
    required double balance,
    required IconData icon,
    required Color tone,
    Widget? customBody,
    VoidCallback? onTap,
    Widget? footerAction,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color tintedBg = Color.alphaBlend(
      tone.withOpacity(isDark ? 0.14 : 0.06),
      c.surface,
    );

    final Widget cardBody = Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: tone.withOpacity(isDark ? 0.24 : 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: tone, size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: AppTheme.displayStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    if (subtitle != null && subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        style:
                            TextStyle(fontSize: 11.5, color: c.textSecondary),
                      ),
                  ],
                ),
              ),
              if (onTap != null)
                Icon(Icons.chevron_right_rounded, color: c.textSecondary),
            ],
          ),
          const SizedBox(height: 14),
          if (customBody != null)
            customBody
          else
            Text(
              '${formatCashAmount(balance)} TMT',
              style: AppTheme.displayStyle(
                fontSize: 28,
                fontWeight: FontWeight.w800,
                color: balance < 0 ? c.danger : tone,
              ),
            ),
          if (footerAction != null) ...[
            const SizedBox(height: 12),
            footerAction,
          ],
        ],
      ),
    );

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: tintedBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: tone.withOpacity(0.45), width: 1.2),
      ),
      child: onTap != null
          ? InkWell(
              borderRadius: BorderRadius.circular(AppTheme.radiusCard),
              onTap: onTap,
              child: cardBody,
            )
          : cardBody,
    );
  }

  Widget _buildOperationTile(
    Map<String, dynamic> op, {
    bool isCashlessView = false,
  }) {
    return buildSharedCashOperationTile(
      context,
      op,
      isCashlessView: isCashlessView,
    );
  }

  Widget _buildCashWalletsTab({
    required CashWalletsState wallets,
    required List<_MasterOption> masters,
    required SafeConfigState safeConfig,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> empDocs,
  }) {
    final c = context.appColors;

    final List<_MasterOption> nonZeroMasters =
        masters.where((m) => m.balance.abs() > 0.009).toList();
    final List<_MasterOption> zeroMasters =
        masters.where((m) => m.balance.abs() <= 0.009).toList();
    final List<_MasterOption> visibleMasters = _showZeroFieldMasters
        ? masters
        : (nonZeroMasters.isNotEmpty ? nonZeroMasters : const []);

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        14,
        16,
        MediaQuery.of(context).padding.bottom + 36,
      ),
      children: [
        // 1. Общая касса (кликабельная, Приход/Расход/Итог за смену) и Сейф
        LayoutBuilder(
          builder: (context, constraints) {
            final bool twoCols = constraints.maxWidth >= 640;
            final dailyCard = _buildWalletCard(
              title: 'Общая касса',
              balance: wallets.dailyCash,
              icon: Icons.point_of_sale_rounded,
              tone: c.success,
              customBody: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Приход',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: c.textSecondary,
                        ),
                      ),
                      Text(
                        '${formatCashAmount(wallets.effectiveDailyShiftIncome)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          color: c.accentText,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Расход',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: c.textSecondary,
                        ),
                      ),
                      Text(
                        '${formatCashAmount(wallets.dailyShiftExpense)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          color: c.danger,
                        ),
                      ),
                    ],
                  ),
                  Divider(height: 18, color: c.border),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Итог',
                        style: AppTheme.displayStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: c.textPrimary,
                        ),
                      ),
                      Text(
                        '${formatCashAmount(wallets.dailyCash)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: wallets.dailyCash < 0 ? c.danger : c.success,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const GeneralCashScreen(),
                  ),
                );
              },
              footerAction: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.warning,
                    side: BorderSide(color: c.warning.withOpacity(0.7)),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  onPressed: wallets.dailyCash > 0.009
                      ? () => _showEncashmentDialog(wallets.dailyCash)
                      : null,
                  icon: const Icon(Icons.assignment_turned_in_outlined, size: 18),
                  label: const Text(
                    'Закрыть кассу',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            );

            final safeCard = _buildWalletCard(
              title: 'Сейф',
              balance: wallets.safeCash,
              icon: Icons.account_balance_outlined,
              tone: c.accentText,
              onTap: _canViewFullCash
                  ? () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const SafeScreen(),
                        ),
                      );
                    }
                  : null,
              footerAction: _canViewFullCash
                  ? SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: c.accentText,
                          side: BorderSide(color: c.accent.withOpacity(0.65)),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const SafeScreen(),
                            ),
                          );
                        },
                        icon: const Icon(Icons.lock_open_rounded, size: 18),
                        label: const Text(
                          'Открыть сейф',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    )
                  : null,
            );

            if (twoCols) {
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: dailyCard),
                    const SizedBox(width: 12),
                    Expanded(child: safeCard),
                  ],
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                dailyCard,
                const SizedBox(height: 12),
                safeCard,
              ],
            );
          },
        ),

        const SizedBox(height: 16),

        // 2. Панель быстрых операций (строго 3 кнопки: Приход, Расход, Перевод)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.success,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              ),
              onPressed: () => _showManualOperationDialog(
                isIncome: true,
                wallets: wallets,
                masters: masters,
                safeConfig: safeConfig,
              ),
              icon: const Icon(Icons.add_rounded, size: 19),
              label: const Text('Приход',
                  style: TextStyle(fontWeight: FontWeight.w700)),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.danger,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              ),
              onPressed: () => _showManualOperationDialog(
                isIncome: false,
                wallets: wallets,
                masters: masters,
                safeConfig: safeConfig,
              ),
              icon: const Icon(Icons.remove_rounded, size: 19),
              label: const Text('Расход',
                  style: TextStyle(fontWeight: FontWeight.w700)),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: c.accentText,
                side: BorderSide(color: c.accent.withOpacity(0.65)),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              ),
              onPressed: () => _showTransferDialog(
                wallets: wallets,
                masters: masters,
                safeConfig: safeConfig,
              ),
              icon: const Icon(Icons.swap_horiz_rounded, size: 19),
              label: const Text('Перевод',
                  style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ],
        ),

        const SizedBox(height: 24),

        // 3. Блок «Касса мастеров»
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'КАССА МАСТЕРОВ (${formatCashAmount(wallets.totalFieldCash)} TMT)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.9,
                  color: c.textSecondary,
                ),
              ),
            ),
            if (zeroMasters.isNotEmpty)
              TextButton(
                onPressed: () => setState(
                  () => _showZeroFieldMasters = !_showZeroFieldMasters,
                ),
                child: Text(
                  _showZeroFieldMasters
                      ? 'Скрыть нулевые'
                      : 'Показать всех (${masters.length})',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),

        if (visibleMasters.isEmpty)
          Card(
            elevation: 0,
            color: c.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: c.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline,
                      color: c.success, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'У мастеров на руках 0 TMT — все выездные кассы сданы.',
                      style: TextStyle(
                        fontSize: 13,
                        color: c.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          ...visibleMasters.map((m) {
            final bool hasPositive = m.balance > 0.009;
            final bool hasNegative = m.balance < -0.009;
            final FieldCashHandoverRequest? handover =
                hasPositive ? m.handoverRequest : null;
            final bool hasHandoverRequest = handover != null;
            final Color balColor = hasPositive
                ? c.success
                : (hasNegative ? c.danger : c.textSecondary);
            final String? reqTimeStr = handover?.requestedAt != null
                ? DateFormat('dd.MM HH:mm')
                    .format(handover!.requestedAt!.toDate())
                : null;

            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 10),
              color: hasHandoverRequest
                  ? Color.alphaBlend(c.warning.withOpacity(0.08), c.surface)
                  : c.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  width: hasHandoverRequest ? 1.6 : 1.0,
                  color: hasHandoverRequest
                      ? c.warning
                      : (hasPositive
                          ? c.success.withOpacity(0.55)
                          : (hasNegative
                              ? c.danger.withOpacity(0.45)
                              : c.border)),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasHandoverRequest)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: c.warning.withOpacity(0.16),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: c.warning.withOpacity(0.55),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.notifications_active_rounded,
                              size: 16,
                              color: c.warning,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Мастер готов сдать кассу (${formatCashAmount(handover.amount > 0 ? handover.amount : m.balance)} TMT)${reqTimeStr != null ? ' • $reqTimeStr' : ''}',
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
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: balColor.withOpacity(0.14),
                          child: Icon(Icons.engineering_outlined,
                              color: balColor, size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                m.name,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                  color: c.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                m.phone,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${formatCashAmount(m.balance)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: balColor,
                          ),
                        ),
                      ],
                    ),
                    if (hasPositive) ...[
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor:
                                hasHandoverRequest ? c.warning : c.success,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: _isLoadingMasterSettleOps
                              ? null
                              : () => _showSettleMasterDialog(
                                    master: m,
                                    wallets: wallets,
                                  ),
                          icon: const Icon(Icons.handshake_outlined, size: 19),
                          label: Text(
                            'Принять кассу (${formatCashAmount(m.balance)} TMT)',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ] else if (hasNegative) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: c.accentText,
                            side: BorderSide(color: c.accent),
                            padding: const EdgeInsets.symmetric(vertical: 10),
                          ),
                          onPressed: () => _showTransferDialog(
                            wallets: wallets,
                            masters: masters,
                            safeConfig: safeConfig,
                            initialFromKey: CashWalletType.dailyCash,
                            initialToKey: 'field:${m.phone}',
                            initialAmount: m.balance.abs(),
                            initialComment:
                                'Возмещение расходов мастеру ${m.name}',
                          ),
                          icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                          label: const Text(
                            'Возместить перерасход',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ] else ...[
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          'Касса сдана (0 TMT)',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }),

        const SizedBox(height: 24),

        // 4. Ленивая «История операций» (по умолчанию скрыта и НЕ подписывается на Firestore)
        if (!_isHistoryVisible)
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: c.accentText,
              side: BorderSide(color: c.accent.withOpacity(0.55)),
              padding: const EdgeInsets.symmetric(vertical: 13),
            ),
            onPressed: _toggleMainHistory,
            icon: const Icon(Icons.history_rounded, size: 20),
            label: const Text(
              'Показать историю',
              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
            ),
          )
        else if (_operationsStream != null)
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _operationsStream,
            builder: (context, opsSnap) {
              if (opsSnap.connectionState == ConnectionState.waiting &&
                  !opsSnap.hasData) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: CircularProgressIndicator(color: c.accent),
                  ),
                );
              }

              final sortedOps = (opsSnap.data?.docs ?? const [])
                  .map((d) => d.data())
                  .toList()
                ..sort((a, b) {
                  final aTs = a['created_at'] as Timestamp?;
                  final bTs = b['created_at'] as Timestamp?;
                  if (aTs == null && bTs == null) return 0;
                  if (aTs == null) return -1;
                  if (bTs == null) return 1;
                  return bTs.compareTo(aTs);
                });

              final historyMasterChoices =
                  _buildHistoryMasterChoices(masters, sortedOps);
              String? effectiveMasterPhone = _historySelectedMasterPhone;
              if (_historyWalletFilter == CashWalletType.fieldCash &&
                  historyMasterChoices.isNotEmpty) {
                if (effectiveMasterPhone == null ||
                    !historyMasterChoices
                        .any((e) => e.key == effectiveMasterPhone)) {
                  effectiveMasterPhone = historyMasterChoices.first.key;
                }
              }

              // Полностью убираем Безнал и операции Сейфа из истории главного экрана Кассы!
              final cashOps = sortedOps.where((op) {
                final w = (op['wallet'] ?? '').toString();
                if (w == CashWalletType.cashless ||
                    w == CashWalletType.safeCash) {
                  return false;
                }

                if (_historyWalletFilter != 'all') {
                  if (w != _historyWalletFilter) return false;
                  if (_historyWalletFilter == CashWalletType.fieldCash) {
                    if (effectiveMasterPhone == null ||
                        effectiveMasterPhone.isEmpty) {
                      return false;
                    }
                    final opPhone = normalizeCashMasterPhone(
                      (op['master_phone'] ?? '').toString(),
                    );
                    if (opPhone != effectiveMasterPhone) return false;
                  }
                }

                if (!_matchesHistoryTypeFilter(op)) return false;

                final ts = op['created_at'] as Timestamp?;
                if (!_isWithinHistoryDateRange(ts)) return false;

                return true;
              }).toList();

              final String filterSummary =
                  _buildActiveFilterSummary(historyMasterChoices);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'ИСТОРИЯ ОПЕРАЦИЙ (${cashOps.length})',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.9,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: c.textSecondary,
                        ),
                        onPressed: _toggleMainHistory,
                        icon: const Icon(Icons.visibility_off_outlined,
                            size: 16),
                        label: const Text(
                          'Скрыть историю',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  // Компактный фильтр в 1 строку: кнопка «Фильтр» + краткая подпись активного фильтра
                  Row(
                    children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _hasActiveHistoryFilter
                              ? Colors.white
                              : c.accentText,
                          backgroundColor: _hasActiveHistoryFilter
                              ? c.accent
                              : c.surface,
                          side: BorderSide(
                            color: _hasActiveHistoryFilter
                                ? c.accent
                                : c.accent.withOpacity(0.55),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                        ),
                        onPressed: () => _showHistoryFilterSheet(
                          wallets: wallets,
                          masterChoices: historyMasterChoices,
                        ),
                        icon: const Icon(Icons.filter_list_rounded, size: 18),
                        label: const Text(
                          'Фильтр',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          filterSummary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: _hasActiveHistoryFilter
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: _hasActiveHistoryFilter
                                ? c.accentText
                                : c.textSecondary,
                          ),
                        ),
                      ),
                      if (_hasActiveHistoryFilter)
                        IconButton(
                          tooltip: 'Сбросить фильтр',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() {
                            _historyWalletFilter = 'all';
                            _historySelectedMasterPhone = null;
                            _historyTypeFilter = 'all';
                            _historyDateRange = null;
                          }),
                          icon: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: c.danger,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  if (cashOps.isEmpty)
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
                    ...buildGroupedCashHistoryList(context, cashOps),
                ],
              );
            },
          ),

        // 5. Блок разбора заказов: «Определить категорию, себестоимость и начисления»
        if (_canViewFullCash &&
            _completedOrdersStream != null &&
            _dictionaryStream != null &&
            _refundablesStream != null &&
            _productsStream != null &&
            _shopCategoriesStream != null)
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _dictionaryStream,
            builder: (context, dictSnap) {
              return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                stream: _shopCategoriesStream,
                builder: (context, shopCatsSnap) {
                  return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                    stream: _productsStream,
                    builder: (context, prodSnap) {
                      return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                        stream: _refundablesStream,
                        builder: (context, refSnap) {
                          return StreamBuilder<
                              QuerySnapshot<Map<String, dynamic>>>(
                            stream: _completedOrdersStream,
                            builder: (context, ordersSnap) {
                              if (!ordersSnap.hasData) {
                                return const SizedBox.shrink();
                              }
                              return _CashOrderReviewSection(
                                wallets: wallets,
                                safeConfig: safeConfig,
                                empDocs: empDocs,
                                completedOrderDocs:
                                    ordersSnap.data?.docs ?? const [],
                                dictionary: AnalyticsDictionary.fromDoc(
                                  dictSnap.data?.data(),
                                ),
                                refundableDocs: refSnap.data?.docs ?? const [],
                                productDocs: prodSnap.data?.docs ?? const [],
                                shopCategoryDocs:
                                    shopCatsSnap.data?.docs ?? const [],
                                myPhone: _myPhone,
                                myName: _myName,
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
      ],
    );
  }

  Widget _buildCashlessReferenceTab(List<Map<String, dynamic>> sortedOps) {
    final c = context.appColors;

    final periodOps = sortedOps.where((op) {
      if ((op['wallet'] ?? '').toString() != CashWalletType.cashless) {
        return false;
      }
      final ts = op['created_at'] as Timestamp?;
      return _isWithinCashlessPeriod(ts);
    }).toList();

    double cardTotal = 0.0;
    double transferTotal = 0.0;
    for (final op in periodOps) {
      final method =
          CashPaymentMethod.normalize(op['payment_method']?.toString());
      final amt = roundCashAmount(parseOrderAmount(op['amount']));
      if (method == CashPaymentMethod.card) {
        cardTotal += amt;
      } else {
        transferTotal += amt;
      }
    }
    final double totalPeriod = roundCashAmount(cardTotal + transferTotal);

    final visibleOps = periodOps.where((op) {
      if (_cashlessMethodFilter == 'Все') return true;
      final method =
          CashPaymentMethod.normalize(op['payment_method']?.toString());
      return method == _cashlessMethodFilter;
    }).toList();

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        14,
        16,
        MediaQuery.of(context).padding.bottom + 36,
      ),
      children: [
        // Пояснение: Безнал — справочный учёт, НЕ кошелёк
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: c.accent.withOpacity(0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.accent.withOpacity(0.4)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, color: c.accentText, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Безнал (Карта и Перечисление) ведётся справочно и не попадает в наличные кошельки.',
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
        const SizedBox(height: 12),

        // Фильтр периода
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: _cashlessPeriods.map((period) {
              final selected = _cashlessPeriod == period;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  showCheckmark: false,
                  selected: selected,
                  selectedColor: c.accent,
                  backgroundColor: c.surface,
                  side: BorderSide(color: selected ? c.accent : c.border),
                  label: Text(
                    period,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: selected ? Colors.white : c.textPrimary,
                    ),
                  ),
                  onSelected: (_) => setState(() => _cashlessPeriod = period),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 12),

        // Компактная сводка поступлений за период (без фейкового «остатка на счёте»)
        Card(
          elevation: 0,
          color: c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusCard),
            side: BorderSide(color: c.border),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ПОСТУПЛЕНИЯ ЗА ПЕРИОД (СПРАВОЧНО)',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.7,
                    color: c.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Карта',
                              style: TextStyle(
                                  fontSize: 12, color: c.textSecondary)),
                          const SizedBox(height: 2),
                          Text(
                            '${formatCashAmount(cardTotal)} TMT',
                            style: AppTheme.displayStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: c.accentText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Перечисление',
                              style: TextStyle(
                                  fontSize: 12, color: c.textSecondary)),
                          const SizedBox(height: 2),
                          Text(
                            '${formatCashAmount(transferTotal)} TMT',
                            style: AppTheme.displayStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: c.accentText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text('Итого',
                              style: TextStyle(
                                  fontSize: 12, color: c.textSecondary)),
                          const SizedBox(height: 2),
                          Text(
                            '${formatCashAmount(totalPeriod)} TMT',
                            style: AppTheme.displayStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: c.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Фильтр способа (Все / Карта / Перечисление)
        Row(
          children: ['Все', CashPaymentMethod.card, CashPaymentMethod.transfer]
              .map((m) {
            final selected = _cashlessMethodFilter == m;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                showCheckmark: false,
                selected: selected,
                selectedColor: c.accent,
                backgroundColor: c.surface,
                side: BorderSide(color: selected ? c.accent : c.border),
                label: Text(
                  m,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : c.textPrimary,
                  ),
                ),
                onSelected: (_) =>
                    setState(() => _cashlessMethodFilter = m),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),

        if (visibleOps.isEmpty)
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
                  'Безналичных операций за выбранный период нет.',
                  style: TextStyle(color: c.textSecondary),
                ),
              ),
            ),
          )
        else
          ...visibleOps.map(
            (op) => _buildOperationTile(op, isCashlessView: true),
          ),
      ],
    );
  }

  Widget _buildMasterOnlyView({
    required CashWalletsState wallets,
    required List<Map<String, dynamic>> sortedOps,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final String myNormPhone = normalizeCashMasterPhone(_myPhone);
    final summary = computeMasterShiftSummary(
      masterPhone: myNormPhone,
      wallets: wallets,
      sortedOps: sortedOps,
    );
    final double myBalance = summary.net;
    final myShiftOps = summary.shiftOps;

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        MediaQuery.of(context).padding.bottom + 36,
      ),
      children: [
        // Карточка 1 (основная, всегда видна): Приход / Расход / кнопка «Добавить расход» / Заработано
        Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusCard),
            side: BorderSide(color: c.border, width: 1.2),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Заголовок: значок + «Моя выездная касса», подпись «Наличные на руках ([Имя])»
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: c.accent.withOpacity(isDark ? 0.22 : 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.engineering_outlined,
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
                            'Моя выездная касса',
                            style: AppTheme.displayStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: c.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Наличные на руках ($_myName)',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: c.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                // Строка 1: Приход — только выручка от собственных заказов/продаж смены
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Приход',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: c.textSecondary,
                      ),
                    ),
                    Text(
                      '${formatCashAmount(summary.orderIncome)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: c.accentText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // Строка 2: Расход — фактические расходы смены
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Расход',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: c.textSecondary,
                      ),
                    ),
                    Text(
                      '${formatCashAmount(summary.expense)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: c.danger,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Красная кнопка «Добавить расход» (опирается на «Сумма за день» = реальные наличные на руках)
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.danger,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: c.danger.withOpacity(0.35),
                    disabledForegroundColor: Colors.white70,
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: myBalance > 0.009
                      ? () => _showManualOperationDialog(
                            isIncome: false,
                            wallets: wallets,
                            masters: const [],
                          )
                      : null,
                  icon:
                      const Icon(Icons.remove_circle_outline_rounded, size: 19),
                  label: const Text(
                    'Добавить расход',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                ),

                Divider(height: 26, color: c.border),

                // Строка 3: Заработано = Приход − Расход
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Заработано',
                      style: AppTheme.displayStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: c.textPrimary,
                      ),
                    ),
                    Text(
                      '${formatCashAmount(summary.earned)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: summary.earned < 0 ? c.danger : c.success,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // Карточка 2 (появляется ТОЛЬКО при выдаче с офиса / Сейфа или принятом погашении долга)
        if (summary.hasExtraBlock) ...[
          const SizedBox(height: 12),
          Card(
            elevation: 0,
            margin: EdgeInsets.zero,
            color: c.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusCard),
              side: BorderSide(color: c.accent.withOpacity(0.45), width: 1.2),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (summary.issuedFromOffice > 0.009) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Выдано с офиса',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textSecondary,
                          ),
                        ),
                        Text(
                          '${formatCashAmount(summary.issuedFromOffice)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: c.warning,
                          ),
                        ),
                      ],
                    ),
                    if (summary.debtPaymentsIncome > 0.009)
                      const SizedBox(height: 10),
                  ],
                  if (summary.debtPaymentsIncome > 0.009)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Погашение долгов',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.textSecondary,
                          ),
                        ),
                        Text(
                          '${formatCashAmount(summary.debtPaymentsIncome)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: c.accentText,
                          ),
                        ),
                      ],
                    ),
                  Divider(height: 24, color: c.border),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Сумма за день',
                        style: AppTheme.displayStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: c.textPrimary,
                        ),
                      ),
                      Text(
                        '${formatCashAmount(summary.totalForDay)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color:
                              summary.totalForDay < 0 ? c.danger : c.success,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 22),
        Text(
          'ИСТОРИЯ ЗА ДЕНЬ (${myShiftOps.length})',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        if (myShiftOps.isEmpty)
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
          ...myShiftOps.map((op) => _buildOperationTile(op)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Касса'),
      ),
      body: SafeArea(
        top: false,
        child: _isLoadingRole
            ? Center(child: CircularProgressIndicator(color: c.accent))
            : ResponsiveBody(
                preset: ResponsivePreset.wide,
                child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                  stream: _walletsStream,
                  builder: (context, walletsSnap) {
                    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: _employeesStream,
                      builder: (context, empSnap) {
                        if (walletsSnap.connectionState ==
                                ConnectionState.waiting &&
                            !walletsSnap.hasData) {
                          return Center(
                            child: CircularProgressIndicator(color: c.accent),
                          );
                        }

                        final wallets = CashWalletsState.fromDoc(
                          walletsSnap.data?.data(),
                        );
                        final empDocs = empSnap.data?.docs ?? const [];
                        final masters = _buildMasterOptions(wallets, empDocs);

                        if (!_canViewFullCash) {
                          return StreamBuilder<
                              QuerySnapshot<Map<String, dynamic>>>(
                            stream: _masterOpsStream,
                            builder: (context, mOpsSnap) {
                              final masterOps =
                                  (mOpsSnap.data?.docs ?? const [])
                                      .map((d) => d.data())
                                      .toList()
                                    ..sort((a, b) {
                                      final aTs = a['created_at'] as Timestamp?;
                                      final bTs = b['created_at'] as Timestamp?;
                                      if (aTs == null && bTs == null) return 0;
                                      if (aTs == null) return -1;
                                      if (bTs == null) return 1;
                                      return bTs.compareTo(aTs);
                                    });
                              return _buildMasterOnlyView(
                                wallets: wallets,
                                sortedOps: masterOps,
                              );
                            },
                          );
                        }

                        return StreamBuilder<
                            DocumentSnapshot<Map<String, dynamic>>>(
                          stream: _safeConfigStream,
                          builder: (context, safeConfigSnap) {
                            final safeConfig = SafeConfigState.fromDoc(
                              safeConfigSnap.data?.data(),
                            );
                            return Column(
                              children: [
                                // Переключатель вкладок: Наличные кошельки / Безнал (справочно)
                                Container(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 10, 16, 10),
                                  decoration: BoxDecoration(
                                    color: c.surface,
                                    border: Border(
                                      bottom: BorderSide(color: c.border),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: _buildTabButton(
                                          index: 0,
                                          icon: Icons.payments_outlined,
                                          label: 'Наличные кошельки',
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: _buildTabButton(
                                          index: 1,
                                          icon: Icons.credit_card_outlined,
                                          label: 'Безнал (справочно)',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: _activeTab == 0
                                      ? _buildCashWalletsTab(
                                          wallets: wallets,
                                          masters: masters,
                                          safeConfig: safeConfig,
                                          empDocs: empDocs,
                                        )
                                      : StreamBuilder<
                                          QuerySnapshot<Map<String, dynamic>>>(
                                          stream: _operationsStream,
                                          builder: (context, opsSnap) {
                                            if (opsSnap.connectionState ==
                                                    ConnectionState.waiting &&
                                                !opsSnap.hasData) {
                                              return Center(
                                                child:
                                                    CircularProgressIndicator(
                                                  color: c.accent,
                                                ),
                                              );
                                            }
                                            final sortedOps =
                                                (opsSnap.data?.docs ?? const [])
                                                    .map((d) => d.data())
                                                    .toList()
                                                  ..sort((a, b) {
                                                    final aTs = a['created_at']
                                                        as Timestamp?;
                                                    final bTs = b['created_at']
                                                        as Timestamp?;
                                                    if (aTs == null &&
                                                        bTs == null) {
                                                      return 0;
                                                    }
                                                    if (aTs == null) return -1;
                                                    if (bTs == null) return 1;
                                                    return bTs.compareTo(aTs);
                                                  });
                                            return _buildCashlessReferenceTab(
                                              sortedOps,
                                            );
                                          },
                                        ),
                                ),
                              ],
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

  Widget _buildTabButton({
    required int index,
    required IconData icon,
    required String label,
  }) {
    final c = context.appColors;
    final bool active = _activeTab == index;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() {
        _activeTab = index;
        if (index == 1) {
          _operationsStream ??=
              cashOperationsColRef(FirebaseFirestore.instance).snapshots();
        } else if (!_isHistoryVisible) {
          _operationsStream = null;
        }
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
        decoration: BoxDecoration(
          color: active ? c.accent : c.surfaceSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? c.accent : c.border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 17,
              color: active ? Colors.white : c.textSecondary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: active ? Colors.white : c.textPrimary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// БЛОК 3 (Этап 5.14): РАЗБОР ЗАКАЗОВ В КАССЕ + НАЧИСЛЕНИЯ В КОНВЕРТ СЕЙФА
// Виден строго Владельцу и ролям с правом view_finance.
// =============================================================================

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

class _CashOrderReviewSection extends StatefulWidget {
  final CashWalletsState wallets;
  final SafeConfigState safeConfig;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> empDocs;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> completedOrderDocs;
  final AnalyticsDictionary dictionary;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> refundableDocs;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> productDocs;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> shopCategoryDocs;
  final String myPhone;
  final String myName;

  const _CashOrderReviewSection({
    required this.wallets,
    required this.safeConfig,
    required this.empDocs,
    required this.completedOrderDocs,
    required this.dictionary,
    required this.refundableDocs,
    required this.productDocs,
    required this.shopCategoryDocs,
    required this.myPhone,
    required this.myName,
  });

  @override
  State<_CashOrderReviewSection> createState() =>
      _CashOrderReviewSectionState();
}

class _CashOrderReviewSectionState extends State<_CashOrderReviewSection> {
  final Map<String, TextEditingController> _costControllers = {};
  final Map<String, TextEditingController> _commissionControllers = {};
  final Map<String, Set<String>> _selectedCatsByOrder = {};
  final Map<String, TextEditingController> _dailySalaryControllers = {};
  final Set<String> _savingOrderIds = {};
  final Set<String> _transferringMasterPhones = {};

  @override
  void dispose() {
    for (final ctrl in _costControllers.values) {
      ctrl.dispose();
    }
    for (final ctrl in _commissionControllers.values) {
      ctrl.dispose();
    }
    for (final ctrl in _dailySalaryControllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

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

  TextEditingController _commissionControllerFor(EnrichedAnalyticsOrder order) {
    return _commissionControllers.putIfAbsent(order.orderId, () {
      final double existing = roundCashAmount(
        parseOrderAmount(order.data['master_commission_amount']),
      );
      return TextEditingController(
        text: existing > 0.009 ? formatCashAmount(existing) : '',
      );
    });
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

  Future<void> _saveOrderReview({
    required EnrichedAnalyticsOrder order,
    required bool isOwnerOrder,
    required String masterPhone,
    required String masterName,
    required double defaultDailySalary,
    required double autoSuggestedCost,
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

    double parsedCommission = 0.0;
    if (!isOwnerOrder) {
      final commCtrl = _commissionControllerFor(order);
      final rawComm = commCtrl.text.trim();
      parsedCommission = rawComm.isEmpty
          ? 0.0
          : roundCashAmount(math.max(0.0, parseOrderAmount(rawComm)));
    }

    setState(() => _savingOrderIds.add(order.orderId));
    try {
      final bool keepPendingForAccrual = !isOwnerOrder &&
          (parsedCommission > 0.009 || defaultDailySalary > 0.009);
      final Map<String, dynamic> updatePayload = {
        'analytics_categories': selectedCats.toList(),
        'cost_price': parsedCost,
        'cost_price_missing': false,
        'cost_price_confirmed': true,
        'cost_updated_by': widget.myName,
        'cost_updated_at': FieldValue.serverTimestamp(),
        'review_completed': true,
        'reviewed_at': FieldValue.serverTimestamp(),
        'reviewed_by': widget.myName,
      };
      if (!isOwnerOrder) {
        updatePayload['master_commission_amount'] = parsedCommission;
        updatePayload['commission_owner_phone'] = masterPhone;
        updatePayload['commission_owner_name'] = masterName;
        updatePayload['commission_transferred'] = !keepPendingForAccrual;
      }

      await FirebaseFirestore.instance
          .collection('orders')
          .doc(order.orderId)
          .update(updatePayload);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Заказ ${_orderLabel(order)} разобран и сохранён'),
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
          {'commission_transferred': true},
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
        staffPhone: widget.myPhone,
        staffName: widget.myName,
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

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // 1. Справочники сотрудников
    final Map<String, String> empNameByPhone =
        Map<String, String>.from(widget.wallets.fieldNames);
    final Map<String, String> empDocIdByPhone = {};
    final Map<String, double> empDefaultSalaryByPhone = {};
    final Set<String> ownerPhones = {};

    for (final doc in widget.empDocs) {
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
      if (isOwnerRole((d['role'] ?? '').toString())) {
        ownerPhones.add(phone);
      }
    }

    // 2. Справочники категорий и закупки Магазина + возвратных расходов Сейфа
    final Map<String, String> shopCategoryNameById = {};
    final List<String> storeCategoriesList = [];
    for (final doc in widget.shopCategoryDocs) {
      final name = (doc.data()['name'] ?? '').toString().trim();
      if (name.isNotEmpty) {
        shopCategoryNameById[doc.id] = name;
        if (!storeCategoriesList.contains(name)) storeCategoriesList.add(name);
      }
    }

    final Map<String, String> productCategoryById = {};
    final Map<String, double> productPurchaseById = {};
    for (final doc in widget.productDocs) {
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
    for (final doc in widget.refundableDocs) {
      final d = doc.data();
      final oid = (d['linked_order_id'] ?? '').toString().trim();
      if (oid.isEmpty) continue;
      final amt = roundCashAmount(parseOrderAmount(d['amount']));
      if (amt > 0.009) {
        linkedRefundCostByOrderId[oid] =
            roundCashAmount((linkedRefundCostByOrderId[oid] ?? 0.0) + amt);
      }
    }

    // 3. Отбор заказов на разбор и заказов к переводу начислений
    final DateTime now = DateTime.now();
    final Map<String, List<EnrichedAnalyticsOrder>> unreviewedByPhone = {};
    final Map<String, List<EnrichedAnalyticsOrder>> pendingTransferByPhone = {};
    final List<EnrichedAnalyticsOrder> ownerUnreviewed = [];
    int totalUnreviewedCount = 0;

    for (final doc in widget.completedOrderDocs) {
      final data = doc.data();
      if (isOrderJustDelayed(data)) continue;

      final enriched = enrichOrderForAnalytics(
        orderId: doc.id,
        data: data,
        dictionary: widget.dictionary,
        productCategoryById: productCategoryById,
        shopCategoryNameById: shopCategoryNameById,
        knownStoreCategories: knownStoreCatsSet,
      );

      final String assignedPhone = normalizeCashMasterPhone(
        (data['assigned_to'] ?? '').toString(),
      );
      final String assignedName = (data['assigned_name'] ?? '').toString().trim();
      if (assignedPhone.isNotEmpty &&
          assignedName.isNotEmpty &&
          !empNameByPhone.containsKey(assignedPhone)) {
        empNameByPhone[assignedPhone] = assignedName;
      }

      final bool isOwnerOrder =
          assignedPhone.isEmpty || ownerPhones.contains(assignedPhone);

      final bool reviewCompleted = data['review_completed'] == true;
      if (!reviewCompleted) {
        // Для заказов сотрудника, наличные по которым упали в его кассу, ждём сдачи кассы
        bool readyForReview = true;
        if (!isOwnerOrder &&
            (data['cash_credited_wallet'] ?? '').toString() ==
                CashWalletType.fieldCash) {
          final Timestamp? settledAt =
              widget.wallets.fieldSettledAtOf(assignedPhone);
          final Timestamp? creditedAt =
              (data['cash_credited_at'] ?? data['completed_at']) as Timestamp?;
          final bool masterSettled =
              widget.wallets.fieldBalanceOf(assignedPhone) <= 0.009 ||
                  (settledAt != null &&
                      (creditedAt == null ||
                          creditedAt.millisecondsSinceEpoch <=
                              settledAt.millisecondsSinceEpoch));
          readyForReview = masterSettled;
        }

        final bool explicitUnreviewed = data['review_completed'] == false;
        final bool oldMissingFields =
            enriched.missingCategory || enriched.missingCost;
        final bool completedRecently = enriched.date != null &&
            now.difference(enriched.date!).inHours <= 24;

        if (readyForReview &&
            (explicitUnreviewed || oldMissingFields || completedRecently)) {
          totalUnreviewedCount++;
          if (isOwnerOrder) {
            ownerUnreviewed.add(enriched);
          } else {
            unreviewedByPhone
                .putIfAbsent(assignedPhone, () => <EnrichedAnalyticsOrder>[])
                .add(enriched);
          }
        }
      } else if (!isOwnerOrder && data['commission_transferred'] == false) {
        final String commOwnerPhone = normalizeCashMasterPhone(
          (data['commission_owner_phone'] ?? assignedPhone).toString(),
        );
        final String keyPhone =
            commOwnerPhone.isNotEmpty ? commOwnerPhone : assignedPhone;
        if (keyPhone.isNotEmpty) {
          final double commAmt = roundCashAmount(
            parseOrderAmount(data['master_commission_amount']),
          );
          final double defSalary = empDefaultSalaryByPhone[keyPhone] ?? 0.0;
          if (commAmt > 0.009 || defSalary > 0.009) {
            pendingTransferByPhone
                .putIfAbsent(keyPhone, () => <EnrichedAnalyticsOrder>[])
                .add(enriched);
          }
        }
      }
    }

    // Формируем группы сотрудников + группу Владельца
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
    groups.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );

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

    // Полностью скрываем блок, если все заказы разобраны и начислений к переводу нет
    if (groups.isEmpty) {
      return const SizedBox.shrink();
    }

    final List<String> serviceCatChoices = widget.dictionary.allCategoryNames;
    final List<String> storeCatChoices = [
      ...storeCategoriesList,
      if (!storeCategoriesList.contains(kDirectionStore)) kDirectionStore,
    ];
    final double safeAvailable = roundCashAmount(
      widget.wallets.safeCash - widget.safeConfig.totalEnvelopesReserved,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 26),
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
            ordersCommissionSum += roundCashAmount(
              parseOrderAmount(o.data['master_commission_amount']),
            );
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
              widget.wallets.dailyCash >= totalAccrual - 0.009;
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
                      final double autoCost = _computeAutoSuggestedCost(
                        order: order,
                        productPurchaseById: productPurchaseById,
                        linkedRefundCostByOrderId: linkedRefundCostByOrderId,
                      );
                      final costCtrl = _costControllerFor(order, autoCost);
                      final commCtrl = !group.isOwnerGroup
                          ? _commissionControllerFor(order)
                          : null;
                      final selectedCats = _selectedCatsFor(order);
                      final double liveCost = roundCashAmount(
                        math.max(0.0, parseOrderAmount(costCtrl.text)),
                      );
                      final double liveNetProfit =
                          roundCashAmount(order.revenue - liveCost);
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
                          color: c.surfaceSubtle,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: c.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Заголовок заказа: кликабельный MS-... + дата + оплачено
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
                                    color: c.success,
                                  ),
                                ),
                              ],
                            ),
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
                                    crossAxisAlignment: CrossAxisAlignment.end,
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
                                decoration: const InputDecoration(
                                  labelText: 'Начисление мастеру (TMT)',
                                  hintText: '0',
                                  isDense: true,
                                  prefixIcon: Icon(
                                    Icons.payments_outlined,
                                    size: 18,
                                  ),
                                ),
                              ),
                            ],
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
                                    : const Icon(Icons.check_rounded, size: 17),
                                label: const Text(
                                  'Готово / Сохранить',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],

                  // Сводная полоска перевода начислений в конверт сотрудника в Сейфе (1 строкой)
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
                                      : () => _dismissZeroAccrualOrders(group),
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
                              'В Общей кассе недостаточно наличных (${formatCashAmount(widget.wallets.dailyCash)} TMT).',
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
                              onPressed: (isTransferring || !canReserveFromSafe)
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
    );
  }
}
