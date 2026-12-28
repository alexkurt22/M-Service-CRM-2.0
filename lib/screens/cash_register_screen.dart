import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/debt_helper.dart';
import '../widgets/responsive_layout.dart';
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
  String _historyWalletFilter = 'all'; // 'all' | 'daily_cash' | 'safe_cash' | 'field_cash'
  String? _historySelectedMasterPhone;
  String _historyTypeFilter = 'all'; // 'all' | 'income' | 'expense' | 'transfers_closures'
  DateTimeRange? _historyDateRange;
  String _cashlessPeriod = 'За 30 дней';
  String _cashlessMethodFilter = 'Все'; // 'Все' | 'Карта' | 'Перечисление'
  bool _showZeroFieldMasters = false;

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

  // Все стримы Firestore строго в initState()
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _walletsStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _operationsStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _employeesStream;

  bool get _canViewFullCash =>
      canViewFullCashRegister(_myRole, _myPermissions);

  @override
  void initState() {
    super.initState();
    final db = FirebaseFirestore.instance;
    _walletsStream = cashWalletsDocRef(db).snapshots();
    _operationsStream = cashOperationsColRef(db).snapshots();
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
                                'Спишется из физического Сейфа и попадёт в «Ожидают возврата» внутри Сейфа.',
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
  Future<void> _pickHistoryDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _historyDateRange,
      helpText: 'Выберите период',
      cancelText: 'Отмена',
      confirmText: 'Применить',
      saveText: 'Применить',
    );
    if (picked != null && mounted) {
      setState(() {
        _historyDateRange = DateTimeRange(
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
    final String type = (op['type'] ?? '').toString();
    final double delta = roundCashAmount(parseOrderAmount(op['delta']));
    final String direction = (op['direction'] ?? '').toString();

    if (_historyTypeFilter == 'income') {
      if (type == CashOperationType.income ||
          type == CashOperationType.orderPayment ||
          type == CashOperationType.debtPayment) {
        return true;
      }
      if (type == CashOperationType.safeInit) {
        return delta >= 0;
      }
      if (type == CashOperationType.safeRefundReturn) {
        final src = (op['return_source'] ?? '').toString();
        return src == 'direct' ||
            (src.isEmpty && op['related_group_id'] == null);
      }
      return false;
    }

    if (_historyTypeFilter == 'expense') {
      if (type == CashOperationType.expense ||
          type == CashOperationType.safeRefundableExpense ||
          type == CashOperationType.safeEnvelopeSpend ||
          type == CashOperationType.safeBillPayment) {
        return true;
      }
      if (type == CashOperationType.safeInit) {
        return delta < 0;
      }
      return false;
    }

    if (_historyTypeFilter == 'transfers_closures') {
      if (type == CashOperationType.transfer ||
          type == CashOperationType.settleField ||
          type == CashOperationType.encashment) {
        return true;
      }
      if (type == CashOperationType.safeRefundReturn) {
        final src = (op['return_source'] ?? '').toString();
        return src == 'daily_cash' || op['related_group_id'] != null;
      }
      if (type.isEmpty && direction.isEmpty) return false;
      return false;
    }

    return true;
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
    String initialFromKey = CashWalletType.safeCash,
    String initialToKey = CashWalletType.dailyCash,
    double? initialAmount,
    String? initialComment,
  }) async {
    if (!_canViewFullCash) return;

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
                                    errorText = null;
                                  });
                                }
                              },
                      ),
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
                                'Доступно: ${formatCashAmount(availableFrom)} TMT',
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

  // ==================== ДИАЛОГ: ПРИНЯТЬ КАССУ У МАСТЕРА (УПРОЩЁННЫЙ) ====================
  Future<void> _showSettleMasterDialog({
    required _MasterOption master,
    required CashWalletsState wallets,
    required List<Map<String, dynamic>> sortedOps,
  }) async {
    if (!_canViewFullCash) return;
    if (master.balance <= 0.009) return;

    final summary = computeMasterShiftSummary(
      masterPhone: master.phone,
      wallets: wallets,
      sortedOps: sortedOps,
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
                width: 440,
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
                            // Приход (фирменным синим)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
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
                                  '${formatCashAmount(summary.income)} TMT',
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
                            Divider(height: 22, color: c.border),
                            // Итог (зелёным)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Итог',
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
                        'Итоговая сумма (${formatCashAmount(master.balance)} TMT) будет переведена в Общую кассу, а баланс мастера обнулится до 0 TMT.',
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
                              toSafe: 0.0,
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
                                    'Касса у ${master.name} принята! В Общую кассу зачислено ${formatCashAmount(master.balance)} TMT',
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

    if (currentDailyCash <= 0.009) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Общая касса пуста (0 TMT) — закрытие не требуется'),
        ),
      );
      return;
    }

    final toSafeCtrl = TextEditingController(text: '0');
    final withdrawnCtrl =
        TextEditingController(text: formatCashAmount(currentDailyCash));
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
            final double toSafe = parseOrderAmount(toSafeCtrl.text);
            final double withdrawn = parseOrderAmount(withdrawnCtrl.text);
            final double sum = roundCashAmount(toSafe + withdrawn);
            final double diff = roundCashAmount(currentDailyCash - sum);
            final bool isExact =
                toSafe >= 0 && withdrawn >= 0 && diff.abs() <= 0.01;

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.account_balance_outlined, color: c.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Закрытие общей кассы',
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
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: c.warning.withOpacity(0.11),
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: c.warning.withOpacity(0.5)),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                'Остаток общей кассы с вычетом расходов:',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: c.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${formatCashAmount(currentDailyCash)} TMT',
                              style: AppTheme.displayStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: c.warning,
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
                        onChanged: (raw) {
                          final v = parseOrderAmount(raw);
                          final rem = roundCashAmount(currentDailyCash - v);
                          setDlgState(() {
                            errorText = null;
                            if (rem >= 0) {
                              withdrawnCtrl.text = formatCashAmount(rem);
                            }
                          });
                        },
                        decoration: InputDecoration(
                          labelText: 'Перенести в Сейф (TMT)',
                          prefixIcon: const Icon(Icons.savings_outlined),
                          errorText: toSafe > currentDailyCash + 0.009
                              ? 'Недостаточно средств: доступно ${formatCashAmount(currentDailyCash)} TMT'
                              : null,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: withdrawnCtrl,
                        enabled: !isSaving,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (raw) {
                          final v = parseOrderAmount(raw);
                          final rem = roundCashAmount(currentDailyCash - v);
                          setDlgState(() {
                            errorText = null;
                            if (rem >= 0) {
                              toSafeCtrl.text = formatCashAmount(rem);
                            }
                          });
                        },
                        decoration: InputDecoration(
                          labelText: 'Изъятие (TMT)',
                          prefixIcon: const Icon(Icons.outbox_rounded),
                          errorText: withdrawn > currentDailyCash + 0.009
                              ? 'Недостаточно средств: доступно ${formatCashAmount(currentDailyCash)} TMT'
                              : null,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: isExact
                              ? c.success.withOpacity(0.10)
                              : c.danger.withOpacity(0.10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isExact
                                ? c.success.withOpacity(0.45)
                                : c.danger.withOpacity(0.5),
                          ),
                        ),
                        child: Text(
                          isExact
                              ? 'Общая касса обнулится: ${formatCashAmount(currentDailyCash)} → 0 TMT'
                              : (sum > currentDailyCash + 0.009
                                  ? 'Недостаточно средств: доступно ${formatCashAmount(currentDailyCash)} TMT'
                                  : 'Несовпадение на ${formatCashAmount(diff)} TMT (сумма в Сейф + изъятие должна равняться ${formatCashAmount(currentDailyCash)} TMT)'),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: isExact ? c.success : c.danger,
                          ),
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
                  child: Text('Отмена',
                      style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.warning,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving || !isExact)
                      ? null
                      : () async {
                          setDlgState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            await performDailyEncashment(
                              db: FirebaseFirestore.instance,
                              toSafe: toSafe,
                              withdrawn: withdrawn,
                              comment: commentCtrl.text.trim(),
                              staffPhone: _myPhone,
                              staffName: _myName,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Закрытие кассы проведено! В Сейф: ${formatCashAmount(toSafe)} TMT • Изъятие: ${formatCashAmount(withdrawn)} TMT',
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
                  label: const Text('Провести закрытие'),
                ),
              ],
            );
          },
        ),
      ),
    );

    toSafeCtrl.dispose();
    withdrawnCtrl.dispose();
    commentCtrl.dispose();
  }

  // ==================== UI КОМПОНЕНТЫ ====================
  Widget _buildWalletCard({
    required String title,
    required String subtitle,
    required double balance,
    required IconData icon,
    required Color tone,
    Widget? footerAction,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color tintedBg = Color.alphaBlend(
      tone.withOpacity(isDark ? 0.14 : 0.06),
      c.surface,
    );

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: tintedBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: tone.withOpacity(0.45), width: 1.2),
      ),
      child: Padding(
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
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                      Text(
                        subtitle,
                        style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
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
      ),
    );
  }

  Widget _buildOperationTile(
    Map<String, dynamic> op, {
    bool isCashlessView = false,
  }) {
    final c = context.appColors;
    final String type = (op['type'] ?? '').toString();
    final String wallet = (op['wallet'] ?? '').toString();
    final String walletLabel = (op['wallet_label'] ?? '').toString().trim();
    final String method =
        CashPaymentMethod.normalize(op['payment_method']?.toString());
    final String direction = (op['direction'] ?? 'in').toString();
    final double amount = roundCashAmount(parseOrderAmount(op['amount']));
    final double delta = roundCashAmount(parseOrderAmount(op['delta']));
    final double before =
        roundCashAmount(parseOrderAmount(op['balance_before']));
    final double after = roundCashAmount(parseOrderAmount(op['balance_after']));
    final String comment = (op['comment'] ?? '').toString().trim();
    final String byName = (op['created_by_name'] ?? 'Сотрудник').toString();
    final String masterName = (op['master_name'] ?? '').toString().trim();
    final String orderNum = (op['order_number_label'] ?? '').toString().trim();
    final ts = op['created_at'] as Timestamp?;
    final String dateStr = ts != null
        ? DateFormat('dd.MM.yyyy HH:mm').format(ts.toDate())
        : 'сейчас';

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
        opIcon = Icons.account_balance_outlined;
        break;
      case CashOperationType.safeInit:
        opIcon = Icons.savings_outlined;
        break;
      case CashOperationType.safeRefundableExpense:
        opIcon = Icons.assignment_return_outlined;
        break;
      case CashOperationType.safeRefundReturn:
        opIcon = Icons.assignment_returned_outlined;
        break;
      case CashOperationType.safeEnvelopeSpend:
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
    final String opDeltaStr =
        '$signPrefix${formatCashAmount(amount)} TMT';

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
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: c.accent.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                orderNum,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: c.accentText,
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
            // Строка: было → операция → стало (для наличных кошельков)
            if (!isCashlessView && wallet != CashWalletType.cashless)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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

  Widget _buildCashWalletsTab({
    required CashWalletsState wallets,
    required List<_MasterOption> masters,
    required List<Map<String, dynamic>> sortedOps,
  }) {
    final c = context.appColors;

    final List<_MasterOption> nonZeroMasters =
        masters.where((m) => m.balance.abs() > 0.009).toList();
    final List<_MasterOption> zeroMasters =
        masters.where((m) => m.balance.abs() <= 0.009).toList();
    final List<_MasterOption> visibleMasters = _showZeroFieldMasters
        ? masters
        : (nonZeroMasters.isNotEmpty ? nonZeroMasters : const []);

    // Подготовка списка мастеров для фильтра «Касса мастеров»
    final historyMasterChoices = _buildHistoryMasterChoices(masters, sortedOps);
    String? effectiveMasterPhone = _historySelectedMasterPhone;
    if (_historyWalletFilter == CashWalletType.fieldCash &&
        historyMasterChoices.isNotEmpty) {
      if (effectiveMasterPhone == null ||
          !historyMasterChoices.any((e) => e.key == effectiveMasterPhone)) {
        effectiveMasterPhone = historyMasterChoices.first.key;
      }
    }

    // Локальная фильтрация истории (кошелёк + конкретный мастер + тип + календарный период)
    final cashOps = sortedOps.where((op) {
      final w = (op['wallet'] ?? '').toString();
      if (w == CashWalletType.cashless) return false;

      if (_historyWalletFilter != 'all') {
        if (w != _historyWalletFilter) return false;
        if (_historyWalletFilter == CashWalletType.fieldCash) {
          if (effectiveMasterPhone == null || effectiveMasterPhone.isEmpty) {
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

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        14,
        16,
        MediaQuery.of(context).padding.bottom + 36,
      ),
      children: [
        // 1. Общая касса и Сейф (адаптивная сетка: 2 колонки на широком, стопка на узком)
        LayoutBuilder(
          builder: (context, constraints) {
            final bool twoCols = constraints.maxWidth >= 640;
            final dailyCard = _buildWalletCard(
              title: 'Общая касса',
              subtitle: 'Накопительно в офисе (до закрытия кассы)',
              balance: wallets.dailyCash,
              icon: Icons.point_of_sale_rounded,
              tone: c.success,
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
                  icon: const Icon(Icons.account_balance_outlined, size: 18),
                  label: const Text(
                    'Закрыть кассу',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            );

            final safeCard = _buildWalletCard(
              title: 'Сейф',
              subtitle: 'Умный сейф, конверты и платежи месяца',
              balance: wallets.safeCash,
              icon: Icons.savings_outlined,
              tone: c.accentText,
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
                          onPressed: () => _showSettleMasterDialog(
                            master: m,
                            wallets: wallets,
                            sortedOps: sortedOps,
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

        // 4. Новая «История операций» (по дням, мастеру, типу и календарю)
        Text(
          'ИСТОРИЯ ОПЕРАЦИЙ (${cashOps.length})',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(height: 10),

        // Выбор периода строго через календарь (С даты — По дату) + кнопка сброса
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  alignment: Alignment.centerLeft,
                  foregroundColor: _historyDateRange != null
                      ? c.accentText
                      : c.textPrimary,
                  backgroundColor: _historyDateRange != null
                      ? c.accent.withOpacity(0.08)
                      : c.surface,
                  side: BorderSide(
                    color: _historyDateRange != null ? c.accent : c.border,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 11,
                  ),
                ),
                onPressed: _pickHistoryDateRange,
                icon: Icon(
                  Icons.date_range_rounded,
                  size: 18,
                  color: _historyDateRange != null
                      ? c.accentText
                      : c.textSecondary,
                ),
                label: Text(
                  _historyDateRange != null
                      ? '${DateFormat('dd.MM.yyyy').format(_historyDateRange!.start)} — ${DateFormat('dd.MM.yyyy').format(_historyDateRange!.end)}'
                      : 'Период: С даты — По дату',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            if (_historyDateRange != null) ...[
              const SizedBox(width: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.danger,
                  side: BorderSide(color: c.danger.withOpacity(0.5)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 11,
                  ),
                ),
                onPressed: () => setState(() => _historyDateRange = null),
                icon: const Icon(Icons.close_rounded, size: 17),
                label: const Text(
                  'Сбросить',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),

        // Фильтр по кошельку
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _buildFilterChip('all', 'Все', historyMasterChoices),
              const SizedBox(width: 6),
              _buildFilterChip(
                CashWalletType.dailyCash,
                'Общая касса',
                historyMasterChoices,
              ),
              const SizedBox(width: 6),
              _buildFilterChip(
                CashWalletType.safeCash,
                'Сейф',
                historyMasterChoices,
              ),
              const SizedBox(width: 6),
              _buildFilterChip(
                CashWalletType.fieldCash,
                'Касса мастеров',
                historyMasterChoices,
              ),
            ],
          ),
        ),

        // Выбор конкретного мастера сразу при выборе «Касса мастеров»
        if (_historyWalletFilter == CashWalletType.fieldCash) ...[
          const SizedBox(height: 10),
          if (historyMasterChoices.isEmpty)
            Text(
              'Нет сотрудников для отображения истории Кассы мастеров.',
              style: TextStyle(fontSize: 12.5, color: c.textSecondary),
            )
          else
            DropdownButtonFormField<String>(
              value: effectiveMasterPhone,
              dropdownColor: c.surface,
              style: TextStyle(color: c.textPrimary),
              decoration: InputDecoration(
                labelText: 'Выберите мастера',
                prefixIcon: const Icon(Icons.engineering_outlined),
                filled: true,
                fillColor: c.surface,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
              items: historyMasterChoices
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
              onChanged: (val) {
                if (val != null) {
                  setState(() => _historySelectedMasterPhone = val);
                }
              },
            ),
        ],

        const SizedBox(height: 10),

        // Фильтр по типу операции
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _buildHistoryTypeChip('all', 'Все'),
              const SizedBox(width: 6),
              _buildHistoryTypeChip('income', 'Приходы'),
              const SizedBox(width: 6),
              _buildHistoryTypeChip('expense', 'Расходы'),
              const SizedBox(width: 6),
              _buildHistoryTypeChip(
                'transfers_closures',
                'Закрытия и переводы',
              ),
            ],
          ),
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
          ..._buildGroupedHistoryWidgets(cashOps),
      ],
    );
  }

  Widget _buildFilterChip(
    String key,
    String label,
    List<MapEntry<String, String>> masterChoices,
  ) {
    final c = context.appColors;
    final bool selected = _historyWalletFilter == key;
    return ChoiceChip(
      showCheckmark: false,
      selected: selected,
      selectedColor: c.accent,
      backgroundColor: c.surface,
      side: BorderSide(color: selected ? c.accent : c.border),
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: selected ? Colors.white : c.textPrimary,
        ),
      ),
      onSelected: (_) => setState(() {
        _historyWalletFilter = key;
        if (key == CashWalletType.fieldCash &&
            masterChoices.isNotEmpty &&
            (_historySelectedMasterPhone == null ||
                !masterChoices
                    .any((e) => e.key == _historySelectedMasterPhone))) {
          _historySelectedMasterPhone = masterChoices.first.key;
        }
      }),
    );
  }

  Widget _buildHistoryTypeChip(String key, String label) {
    final c = context.appColors;
    final bool selected = _historyTypeFilter == key;
    return ChoiceChip(
      showCheckmark: false,
      selected: selected,
      selectedColor: c.accent,
      backgroundColor: c.surface,
      side: BorderSide(color: selected ? c.accent : c.border),
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: selected ? Colors.white : c.textPrimary,
        ),
      ),
      onSelected: (_) => setState(() => _historyTypeFilter = key),
    );
  }

  Widget _buildDayDividerHeader(DateTime day) {
    final c = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 8),
      child: Row(
        children: [
          Expanded(child: Divider(height: 1, color: c.border)),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 10),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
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
    );
  }

  List<Widget> _buildGroupedHistoryWidgets(List<Map<String, dynamic>> ops) {
    final List<Widget> widgets = [];
    String? lastDayKey;

    for (final op in ops) {
      final ts = op['created_at'] as Timestamp?;
      final DateTime dt = ts != null ? ts.toDate() : DateTime.now();
      final DateTime day = DateTime(dt.year, dt.month, dt.day);
      final String dayKey = '${day.year}-${day.month}-${day.day}';
      if (dayKey != lastDayKey) {
        widgets.add(_buildDayDividerHeader(day));
        lastDayKey = dayKey;
      }
      widgets.add(_buildOperationTile(op));
    }

    return widgets;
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
        // Новая карточка сотрудника (строчками: Приход / Расход + кнопка «Добавить расход» / разделитель / Итог)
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

                // Строка 1: Приход — X TMT (фирменным синим AppColors.accent)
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
                      '${formatCashAmount(summary.income)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: c.accentText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // Строка 2: Расход — Y TMT (красным, по умолчанию 0 TMT)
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

                // Красная кнопка «Добавить расход» прямо под строкой расхода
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

                // Строка 3: Итог: Z TMT (зелёным — фактический остаток на руках)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Итог:',
                      style: AppTheme.displayStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: c.textPrimary,
                      ),
                    ),
                    Text(
                      '${formatCashAmount(myBalance)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: myBalance < 0 ? c.danger : c.success,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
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
                      stream: _operationsStream,
                      builder: (context, opsSnap) {
                        return StreamBuilder<
                            QuerySnapshot<Map<String, dynamic>>>(
                          stream: _employeesStream,
                          builder: (context, empSnap) {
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
                            final empDocs = empSnap.data?.docs ?? const [];
                            final masters =
                                _buildMasterOptions(wallets, empDocs);

                            // Локальная сортировка журнала по created_at убыванию (0 составных индексов)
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

                            if (!_canViewFullCash) {
                              return _buildMasterOnlyView(
                                wallets: wallets,
                                sortedOps: sortedOps,
                              );
                            }

                            return Column(
                              children: [
                                // Переключатель вкладок: Наличные кошельки / Безнал (справочно)
                                Container(
                                  padding: const EdgeInsets.fromLTRB(
                                      16, 10, 16, 10),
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
                                          sortedOps: sortedOps,
                                        )
                                      : _buildCashlessReferenceTab(sortedOps),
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
      onTap: () => setState(() => _activeTab = index),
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
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: active ? Colors.white : c.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
