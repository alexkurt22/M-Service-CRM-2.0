import 'package:cloud_firestore/cloud_firestore.dart';
import 'debt_helper.dart';
import 'phone_helper.dart';

/// Единая нормализация ключа телефона мастера в `settings/cash_wallets`
/// (`field_cash`, `field_names`, `handover_requests`) для точного совпадения с `employees`.
String normalizeCashMasterPhone(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  return normalizeTmPhone(trimmed) ?? trimmed;
}

/// Доступные способы оплаты для заказов, долгов и кассы.
class CashPaymentMethod {
  static const String cash = 'Наличные';
  static const String card = 'Карта';
  static const String transfer = 'Перечисление';

  static const List<String> all = [cash, card, transfer];

  static String normalize(String? raw) {
    final lower = (raw ?? '').trim().toLowerCase();
    if (lower.contains('карт') || lower.contains('терминал')) {
      return card;
    }
    if (lower.contains('перечисл') || lower.contains('безнал')) {
      return transfer;
    }
    return cash;
  }

  static bool isCash(String? raw) => normalize(raw) == cash;
}

/// Типы кошельков и справочного безнала.
class CashWalletType {
  static const String dailyCash = 'daily_cash';
  static const String safeCash = 'safe_cash';
  static const String fieldCash = 'field_cash';
  static const String cashless = 'cashless';

  static String label(String wallet, {String? masterName, String? paymentMethod}) {
    switch (wallet) {
      case dailyCash:
        return 'Общая касса';
      case safeCash:
        return 'Сейф';
      case fieldCash:
        final clean = (masterName ?? '').trim();
        return clean.isNotEmpty ? 'Касса мастера ($clean)' : 'Касса мастеров';
      case cashless:
        final m = (paymentMethod ?? '').trim();
        return m.isNotEmpty ? 'Безнал ($m)' : 'Безнал (справочно)';
      default:
        return wallet;
    }
  }
}

/// Типы операций в журнале `cash_operations`.
class CashOperationType {
  static const String income = 'income';
  static const String expense = 'expense';
  static const String orderPayment = 'order_payment';
  static const String debtPayment = 'debt_payment';
  static const String transfer = 'transfer';
  static const String settleField = 'settle_field';
  static const String encashment = 'encashment';
  static const String safeInit = 'safe_init';

  static String label(String type) {
    switch (type) {
      case income:
        return 'Приход';
      case expense:
        return 'Расход';
      case orderPayment:
        return 'Оплата заказа';
      case debtPayment:
        return 'Погашение долга';
      case transfer:
        return 'Перевод';
      case settleField:
        return 'Принятие кассы';
      case encashment:
        return 'Закрытие кассы';
      case safeInit:
        return 'Начальный остаток Сейфа';
      default:
        return 'Операция';
    }
  }
}

class CashWalletException implements Exception {
  final String message;
  const CashWalletException(this.message);

  @override
  String toString() => message;
}

/// Округляет сумму до 2 знаков после запятой и убирает `-0.0`.
double roundCashAmount(double value) {
  final rounded = (value * 100).round() / 100.0;
  return rounded.abs() < 0.005 ? 0.0 : rounded;
}

/// Форматирует любую сумму кассы (включая 0 и отрицательные значения).
String formatCashAmount(double value) {
  final rounded = roundCashAmount(value);
  if (rounded == 0) return '0';
  final sign = rounded < 0 ? '-' : '';
  final absVal = rounded.abs();
  if (absVal == absVal.truncateToDouble()) {
    return '$sign${absVal.toInt()}';
  }
  final str = absVal.toStringAsFixed(
    absVal * 10 == (absVal * 10).truncateToDouble() ? 1 : 2,
  );
  return '$sign$str';
}

/// Проверка роли Владельца.
bool isOwnerRole(String role) => role.trim() == 'Владелец';

/// Полный доступ к экрану Кассы (`Владелец` или право `view_finance`).
bool canViewFullCashRegister(String role, List<dynamic> permissions) {
  return isOwnerRole(role) || permissions.contains('view_finance');
}

/// Офисная роль, для которой наличные по умолчанию падают в Дневную кассу
/// (Владелец, Администратор, Менеджер или право `view_finance`).
/// Для обычного мастера всегда `false` — наличные падают строго в его Выездную кассу.
bool isOfficeCashRole(String role, List<dynamic> permissions) {
  final r = role.trim();
  if (r == 'Владелец' || r == 'Администратор' || r == 'Менеджер') {
    return true;
  }
  return permissions.contains('view_finance');
}

DocumentReference<Map<String, dynamic>> cashWalletsDocRef(
  FirebaseFirestore db,
) =>
    db.collection('settings').doc('cash_wallets');

CollectionReference<Map<String, dynamic>> cashOperationsColRef(
  FirebaseFirestore db,
) =>
    db.collection('cash_operations');

/// Заявка мастера на сдачу своей Выездной кассы (хранится в `settings/cash_wallets.handover_requests`).
class FieldCashHandoverRequest {
  final String masterPhone;
  final String masterName;
  final double amount;
  final Timestamp? requestedAt;

  const FieldCashHandoverRequest({
    required this.masterPhone,
    required this.masterName,
    required this.amount,
    this.requestedAt,
  });

  Map<String, dynamic> toFirestoreMap() {
    return {
      'master_phone': masterPhone,
      'master_name': masterName,
      'amount': roundCashAmount(amount),
      if (requestedAt != null) 'requested_at': requestedAt,
    };
  }
}

/// Сводка текущей смены мастера (строго после `field_settled_at[phone]`).
class MasterShiftSummary {
  final double income;
  final double expense;
  final double net;
  final Timestamp? effectiveSettledAt;
  final List<Map<String, dynamic>> shiftOps;

  const MasterShiftSummary({
    required this.income,
    required this.expense,
    required this.net,
    required this.effectiveSettledAt,
    required this.shiftOps,
  });
}

/// Вычисляет Приход, Расход, Итог и список операций текущей смены мастера
/// строго после метки `field_settled_at[phone]` (с fallback на последнюю `settle_field` операцию).
MasterShiftSummary computeMasterShiftSummary({
  required String masterPhone,
  required CashWalletsState wallets,
  required List<Map<String, dynamic>> sortedOps,
}) {
  final normPhone = normalizeCashMasterPhone(masterPhone);
  final double liveBalance = wallets.fieldBalanceOf(normPhone);
  if (normPhone.isEmpty) {
    return MasterShiftSummary(
      income: 0.0,
      expense: 0.0,
      net: liveBalance,
      effectiveSettledAt: null,
      shiftOps: const [],
    );
  }

  Timestamp? effectiveSettledAt = wallets.fieldSettledAtOf(normPhone);

  // Fallback для мастеров, у которых касса сдавалась до появления поля field_settled_at
  if (effectiveSettledAt == null) {
    for (final op in sortedOps) {
      if ((op['wallet'] ?? '').toString() != CashWalletType.fieldCash) continue;
      if (normalizeCashMasterPhone((op['master_phone'] ?? '').toString()) !=
          normPhone) {
        continue;
      }
      if ((op['type'] ?? '').toString() == CashOperationType.settleField) {
        final ts = op['created_at'] as Timestamp?;
        if (ts != null &&
            (effectiveSettledAt == null ||
                ts.millisecondsSinceEpoch >
                    effectiveSettledAt.millisecondsSinceEpoch)) {
          effectiveSettledAt = ts;
        }
      }
    }
  }

  final int settledMs = effectiveSettledAt?.millisecondsSinceEpoch ?? 0;
  final List<Map<String, dynamic>> shiftOps = [];
  double income = 0.0;
  double expense = 0.0;

  for (final op in sortedOps) {
    if ((op['wallet'] ?? '').toString() != CashWalletType.fieldCash) continue;
    if (normalizeCashMasterPhone((op['master_phone'] ?? '').toString()) !=
        normPhone) {
      continue;
    }
    if ((op['type'] ?? '').toString() == CashOperationType.settleField) {
      continue;
    }

    final ts = op['created_at'] as Timestamp?;
    // Оптимистичная локальная операция без серверного timestamp считается текущей
    if (settledMs > 0 && ts != null && ts.millisecondsSinceEpoch <= settledMs) {
      continue;
    }

    shiftOps.add(op);
    final double delta = roundCashAmount(parseOrderAmount(op['delta']));
    final double amt = roundCashAmount(parseOrderAmount(op['amount']));
    final String dir = (op['direction'] ?? '').toString();
    if (delta > 0.009 || (delta == 0 && dir == 'in')) {
      income += delta > 0.009 ? delta : amt;
    } else if (delta < -0.009 || (delta == 0 && dir == 'out')) {
      expense += delta < -0.009 ? delta.abs() : amt;
    }
  }

  income = roundCashAmount(income);
  expense = roundCashAmount(expense);

  // Если на руках > 0, но операций после сдачи нет (например, перенесённый остаток),
  // показываем liveBalance в приходе, чтобы карточка оставалась арифметически честной.
  if (shiftOps.isEmpty && liveBalance > 0.009) {
    income = liveBalance;
  }

  return MasterShiftSummary(
    income: income,
    expense: expense,
    net: liveBalance,
    effectiveSettledAt: effectiveSettledAt,
    shiftOps: shiftOps,
  );
}

/// Текущее состояние живых наличных кошельков из `settings/cash_wallets`.
class CashWalletsState {
  final double dailyCash;
  final double safeCash;
  final Map<String, double> fieldCash;
  final Map<String, String> fieldNames;
  final Map<String, Timestamp> fieldSettledAt;
  final Map<String, FieldCashHandoverRequest> handoverRequests;
  final bool safeInitialized;

  const CashWalletsState({
    required this.dailyCash,
    required this.safeCash,
    required this.fieldCash,
    required this.fieldNames,
    required this.fieldSettledAt,
    required this.handoverRequests,
    required this.safeInitialized,
  });

  factory CashWalletsState.empty() => const CashWalletsState(
        dailyCash: 0.0,
        safeCash: 0.0,
        fieldCash: <String, double>{},
        fieldNames: <String, String>{},
        fieldSettledAt: <String, Timestamp>{},
        handoverRequests: <String, FieldCashHandoverRequest>{},
        safeInitialized: false,
      );

  factory CashWalletsState.fromDoc(Map<String, dynamic>? data) {
    if (data == null) return CashWalletsState.empty();

    final double daily = roundCashAmount(parseOrderAmount(data['daily_cash']));
    final double safe = roundCashAmount(parseOrderAmount(data['safe_cash']));

    final Map<String, double> field = {};
    final rawField = data['field_cash'];
    if (rawField is Map) {
      rawField.forEach((key, val) {
        final phone = normalizeCashMasterPhone(key.toString());
        if (phone.isNotEmpty) {
          final parsed = roundCashAmount(parseOrderAmount(val));
          field[phone] = roundCashAmount((field[phone] ?? 0.0) + parsed);
        }
      });
    }

    final Map<String, String> names = {};
    final rawNames = data['field_names'];
    if (rawNames is Map) {
      rawNames.forEach((key, val) {
        final phone = normalizeCashMasterPhone(key.toString());
        final name = val?.toString().trim() ?? '';
        if (phone.isNotEmpty && name.isNotEmpty) {
          names[phone] = name;
        }
      });
    }

    final Map<String, Timestamp> settledAtMap = {};
    final rawSettled = data['field_settled_at'];
    if (rawSettled is Map) {
      rawSettled.forEach((key, val) {
        final phone = normalizeCashMasterPhone(key.toString());
        if (phone.isNotEmpty && val is Timestamp) {
          settledAtMap[phone] = val;
        }
      });
    }

    final Map<String, FieldCashHandoverRequest> handovers = {};
    final rawHandovers = data['handover_requests'];
    if (rawHandovers is Map) {
      rawHandovers.forEach((key, val) {
        final phone = normalizeCashMasterPhone(key.toString());
        if (phone.isEmpty || val is! Map) return;
        final map = Map<String, dynamic>.from(val);
        final amt = roundCashAmount(parseOrderAmount(map['amount']));
        final mName = (map['master_name'] ?? names[phone] ?? phone)
            .toString()
            .trim();
        final reqAt = map['requested_at'] is Timestamp
            ? map['requested_at'] as Timestamp
            : null;
        handovers[phone] = FieldCashHandoverRequest(
          masterPhone: phone,
          masterName: mName.isNotEmpty ? mName : phone,
          amount: amt,
          requestedAt: reqAt,
        );
      });
    }

    return CashWalletsState(
      dailyCash: daily,
      safeCash: safe,
      fieldCash: field,
      fieldNames: names,
      fieldSettledAt: settledAtMap,
      handoverRequests: handovers,
      safeInitialized: data['safe_initialized'] == true,
    );
  }

  double fieldBalanceOf(String phone) {
    final key = normalizeCashMasterPhone(phone);
    if (key.isEmpty) return 0.0;
    return fieldCash[key] ?? 0.0;
  }

  Timestamp? fieldSettledAtOf(String phone) {
    final key = normalizeCashMasterPhone(phone);
    if (key.isEmpty) return null;
    return fieldSettledAt[key];
  }

  FieldCashHandoverRequest? handoverRequestOf(String phone) {
    final key = normalizeCashMasterPhone(phone);
    if (key.isEmpty) return null;
    return handoverRequests[key];
  }

  double get totalFieldCash {
    double sum = 0.0;
    for (final v in fieldCash.values) {
      sum += v;
    }
    return roundCashAmount(sum);
  }

  double get totalPhysicalCash =>
      roundCashAmount(dailyCash + safeCash + totalFieldCash);

  CashWalletsState copyWith({
    double? dailyCash,
    double? safeCash,
    Map<String, double>? fieldCash,
    Map<String, String>? fieldNames,
    Map<String, Timestamp>? fieldSettledAt,
    Map<String, FieldCashHandoverRequest>? handoverRequests,
    bool? safeInitialized,
  }) {
    return CashWalletsState(
      dailyCash: roundCashAmount(dailyCash ?? this.dailyCash),
      safeCash: roundCashAmount(safeCash ?? this.safeCash),
      fieldCash: fieldCash ?? Map<String, double>.from(this.fieldCash),
      fieldNames: fieldNames ?? Map<String, String>.from(this.fieldNames),
      fieldSettledAt:
          fieldSettledAt ?? Map<String, Timestamp>.from(this.fieldSettledAt),
      handoverRequests: handoverRequests ??
          Map<String, FieldCashHandoverRequest>.from(this.handoverRequests),
      safeInitialized: safeInitialized ?? this.safeInitialized,
    );
  }

  Map<String, dynamic> toFirestoreMap({
    required String updatedBy,
    Map<String, dynamic>? fieldSettledAtOverrides,
  }) {
    final Map<String, dynamic> settledPayload =
        fieldSettledAt.map((k, v) => MapEntry<String, dynamic>(k, v));
    if (fieldSettledAtOverrides != null) {
      settledPayload.addAll(fieldSettledAtOverrides);
    }
    return {
      'daily_cash': roundCashAmount(dailyCash),
      'safe_cash': roundCashAmount(safeCash),
      'field_cash': fieldCash.map((k, v) => MapEntry(k, roundCashAmount(v))),
      'field_names': fieldNames,
      'field_settled_at': settledPayload,
      'handover_requests': handoverRequests
          .map((k, v) => MapEntry(k, v.toFirestoreMap())),
      'safe_initialized': safeInitialized,
      'updated_by': updatedBy,
      'updated_at': FieldValue.serverTimestamp(),
    };
  }
}

/// Результат автозачисления оплаты заказа или долга внутри транзакции.
class CashCreditResult {
  final bool credited;
  final String wallet;
  final String walletLabel;
  final String? operationId;
  final double amount;
  final double balanceBefore;
  final double balanceAfter;
  final String? masterPhone;
  final String? masterName;

  const CashCreditResult({
    required this.credited,
    required this.wallet,
    required this.walletLabel,
    this.operationId,
    required this.amount,
    required this.balanceBefore,
    required this.balanceAfter,
    this.masterPhone,
    this.masterName,
  });

  factory CashCreditResult.skipped() => const CashCreditResult(
        credited: false,
        wallet: '',
        walletLabel: '',
        amount: 0,
        balanceBefore: 0,
        balanceAfter: 0,
      );
}

/// Зачисляет оплату заказа или погашение долга строго ВНУТРИ уже открытой транзакции `tx`.
/// ВАЖНО: снимок `settings/cash_wallets` (`walletsRawData`) должен быть прочитан через `tx.get`
/// ДО вызова этой функции и ДО любых записей в транзакции.
CashCreditResult applyPaymentInTransaction({
  required Transaction tx,
  required FirebaseFirestore db,
  required Map<String, dynamic>? walletsRawData,
  required double amount,
  required String paymentMethod,
  required String operationType,
  required String staffPhone,
  required String staffName,
  required String staffRole,
  required List<dynamic> staffPermissions,
  bool creditToAssignedMaster = false,
  String? assignedMasterPhone,
  String? assignedMasterName,
  String? orderId,
  String? orderNumberLabel,
  String? clientName,
  String? clientPhone,
  String? comment,
  String? deterministicOpId,
}) {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    return CashCreditResult.skipped();
  }

  final String method = CashPaymentMethod.normalize(paymentMethod);
  final opsCol = cashOperationsColRef(db);
  final DocumentReference<Map<String, dynamic>> opRef =
      (deterministicOpId != null && deterministicOpId.trim().isNotEmpty)
          ? opsCol.doc(deterministicOpId.trim())
          : opsCol.doc();

  final String cleanStaffPhone = staffPhone.trim();
  final String cleanStaffName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';
  final String cleanOrderNum = (orderNumberLabel ?? '').trim();
  final String cleanClientName = (clientName ?? '').trim();
  final String cleanClientPhone = (clientPhone ?? '').trim();
  final String defaultComment = operationType == CashOperationType.debtPayment
      ? 'Погашение долга${cleanOrderNum.isNotEmpty ? ' ($cleanOrderNum)' : ''}${cleanClientName.isNotEmpty ? ' • $cleanClientName' : ''}'
      : 'Оплата заказа${cleanOrderNum.isNotEmpty ? ' ($cleanOrderNum)' : ''}${cleanClientName.isNotEmpty ? ' • $cleanClientName' : ''}';
  final String finalComment =
      (comment != null && comment.trim().isNotEmpty)
          ? comment.trim()
          : defaultComment;

  // 1. Безнал (Карта / Перечисление) — ТОЛЬКО справочная запись, наличные кошельки НЕ меняются.
  if (!CashPaymentMethod.isCash(method)) {
    final String label =
        CashWalletType.label(CashWalletType.cashless, paymentMethod: method);
    tx.set(opRef, {
      'type': operationType,
      'wallet': CashWalletType.cashless,
      'wallet_label': label,
      'payment_method': method,
      'direction': 'in',
      'amount': safeAmount,
      'delta': 0.0,
      'balance_before': 0.0,
      'balance_after': 0.0,
      'comment': finalComment,
      if (orderId != null && orderId.isNotEmpty) 'order_id': orderId,
      if (cleanOrderNum.isNotEmpty) 'order_number_label': cleanOrderNum,
      if (cleanClientName.isNotEmpty) 'client_name': cleanClientName,
      if (cleanClientPhone.isNotEmpty) 'client_phone': cleanClientPhone,
      'created_by_phone': cleanStaffPhone,
      'created_by_name': cleanStaffName,
      'created_at': FieldValue.serverTimestamp(),
    });
    return CashCreditResult(
      credited: true,
      wallet: CashWalletType.cashless,
      walletLabel: label,
      operationId: opRef.id,
      amount: safeAmount,
      balanceBefore: 0.0,
      balanceAfter: 0.0,
    );
  }

  // 2. Наличные — определяем целевой кошелёк по правилу ролей.
  final CashWalletsState state = CashWalletsState.fromDoc(walletsRawData);
  final bool isOffice = isOfficeCashRole(staffRole, staffPermissions);
  final String cleanAssignedPhone =
      normalizeCashMasterPhone(assignedMasterPhone ?? '');
  final String cleanAssignedName = (assignedMasterName ?? '').trim();

  late final String targetWallet;
  String? targetMasterPhone;
  String? targetMasterName;
  late final double before;
  late final double after;
  late final CashWalletsState nextState;

  if (isOffice) {
    final String resolvedTargetMasterPhone = cleanAssignedPhone.isNotEmpty
        ? cleanAssignedPhone
        : normalizeCashMasterPhone(cleanStaffPhone);
    if (creditToAssignedMaster && resolvedTargetMasterPhone.isNotEmpty) {
      targetWallet = CashWalletType.fieldCash;
      targetMasterPhone = resolvedTargetMasterPhone;
      targetMasterName = cleanAssignedPhone.isNotEmpty
          ? (cleanAssignedName.isNotEmpty
              ? cleanAssignedName
              : (state.fieldNames[resolvedTargetMasterPhone] ??
                  resolvedTargetMasterPhone))
          : cleanStaffName;
      before = state.fieldBalanceOf(resolvedTargetMasterPhone);
      after = roundCashAmount(before + safeAmount);
      final updatedField = Map<String, double>.from(state.fieldCash)
        ..[resolvedTargetMasterPhone] = after;
      final updatedNames = Map<String, String>.from(state.fieldNames)
        ..[resolvedTargetMasterPhone] = targetMasterName;
      nextState = state.copyWith(
        fieldCash: updatedField,
        fieldNames: updatedNames,
      );
    } else {
      targetWallet = CashWalletType.dailyCash;
      before = state.dailyCash;
      after = roundCashAmount(before + safeAmount);
      nextState = state.copyWith(dailyCash: after);
    }
  } else {
    // Обычный мастер — всегда строго в его Выездную кассу.
    final String mPhone = normalizeCashMasterPhone(
      cleanStaffPhone.isNotEmpty ? cleanStaffPhone : cleanAssignedPhone,
    );
    final String mName = cleanStaffName;
    if (mPhone.isEmpty) {
      throw const CashWalletException(
        'Не удалось определить телефон сотрудника для зачисления в Выездную кассу.',
      );
    }
    targetWallet = CashWalletType.fieldCash;
    targetMasterPhone = mPhone;
    targetMasterName = mName;
    before = state.fieldBalanceOf(mPhone);
    after = roundCashAmount(before + safeAmount);
    final updatedField = Map<String, double>.from(state.fieldCash)
      ..[mPhone] = after;
    final updatedNames = Map<String, String>.from(state.fieldNames)
      ..[mPhone] = mName;
    nextState = state.copyWith(
      fieldCash: updatedField,
      fieldNames: updatedNames,
    );
  }

  final String walletLabel = CashWalletType.label(
    targetWallet,
    masterName: targetMasterName,
  );

  tx.set(
    cashWalletsDocRef(db),
    nextState.toFirestoreMap(updatedBy: cleanStaffPhone),
  );

  tx.set(opRef, {
    'type': operationType,
    'wallet': targetWallet,
    'wallet_label': walletLabel,
    if (targetMasterPhone != null) 'master_phone': targetMasterPhone,
    if (targetMasterName != null) 'master_name': targetMasterName,
    'payment_method': CashPaymentMethod.cash,
    'direction': 'in',
    'amount': safeAmount,
    'delta': safeAmount,
    'balance_before': before,
    'balance_after': after,
    'comment': finalComment,
    if (orderId != null && orderId.isNotEmpty) 'order_id': orderId,
    if (cleanOrderNum.isNotEmpty) 'order_number_label': cleanOrderNum,
    if (cleanClientName.isNotEmpty) 'client_name': cleanClientName,
    if (cleanClientPhone.isNotEmpty) 'client_phone': cleanClientPhone,
    'created_by_phone': cleanStaffPhone,
    'created_by_name': cleanStaffName,
    'created_at': FieldValue.serverTimestamp(),
  });

  return CashCreditResult(
    credited: true,
    wallet: targetWallet,
    walletLabel: walletLabel,
    operationId: opRef.id,
    amount: safeAmount,
    balanceBefore: before,
    balanceAfter: after,
    masterPhone: targetMasterPhone,
    masterName: targetMasterName,
  );
}

/// Ручной «Приход» или «Расход» по выбранному наличному кошельку.
Future<void> recordManualCashOperation({
  required FirebaseFirestore db,
  required bool isIncome,
  required String wallet,
  required double amount,
  required String comment,
  required String staffPhone,
  required String staffName,
  String? masterPhone,
  String? masterName,
}) async {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите корректную сумму больше 0 TMT.');
  }
  final String cleanComment = comment.trim();
  if (cleanComment.isEmpty) {
    throw const CashWalletException('Укажите комментарий к операции.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final opRef = cashOperationsColRef(db).doc();

  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    final state = CashWalletsState.fromDoc(snap.data());
    final double delta = isIncome ? safeAmount : -safeAmount;

    late final double before;
    late final double after;
    late final CashWalletsState nextState;
    String? resolvedMasterPhone;
    String? resolvedMasterName;

    if (wallet == CashWalletType.dailyCash) {
      before = state.dailyCash;
      if (!isIncome) {
        final double available = before > 0 ? before : 0.0;
        if (safeAmount > available + 0.009) {
          throw CashWalletException(
            'Недостаточно средств: доступно ${formatCashAmount(available)} TMT',
          );
        }
      }
      final double calcAfter = roundCashAmount(before + delta);
      after = (!isIncome && calcAfter < 0) ? 0.0 : calcAfter;
      nextState = state.copyWith(dailyCash: after);
    } else if (wallet == CashWalletType.safeCash) {
      before = state.safeCash;
      if (!isIncome) {
        final double available = before > 0 ? before : 0.0;
        if (safeAmount > available + 0.009) {
          throw CashWalletException(
            'Недостаточно средств: доступно ${formatCashAmount(available)} TMT',
          );
        }
      }
      final double calcAfter = roundCashAmount(before + delta);
      after = (!isIncome && calcAfter < 0) ? 0.0 : calcAfter;
      nextState = state.copyWith(safeCash: after);
    } else if (wallet == CashWalletType.fieldCash) {
      final mPhone = normalizeCashMasterPhone(masterPhone ?? '');
      if (mPhone.isEmpty) {
        throw const CashWalletException('Выберите мастера для Выездной кассы.');
      }
      resolvedMasterPhone = mPhone;
      resolvedMasterName = (masterName ?? '').trim().isNotEmpty
          ? masterName!.trim()
          : (state.fieldNames[mPhone] ?? mPhone);
      before = state.fieldBalanceOf(mPhone);
      if (!isIncome) {
        final double available = before > 0 ? before : 0.0;
        if (safeAmount > available + 0.009) {
          throw CashWalletException(
            'Недостаточно средств: доступно ${formatCashAmount(available)} TMT',
          );
        }
      }
      final double calcAfter = roundCashAmount(before + delta);
      after = (!isIncome && calcAfter < 0) ? 0.0 : calcAfter;
      final updatedField = Map<String, double>.from(state.fieldCash)
        ..[mPhone] = after;
      final updatedNames = Map<String, String>.from(state.fieldNames)
        ..[mPhone] = resolvedMasterName;
      final updatedHandovers =
          Map<String, FieldCashHandoverRequest>.from(state.handoverRequests);
      if (after <= 0.009) {
        updatedHandovers.remove(mPhone);
      }
      nextState = state.copyWith(
        fieldCash: updatedField,
        fieldNames: updatedNames,
        handoverRequests: updatedHandovers,
      );
    } else {
      throw const CashWalletException('Неизвестный кошелёк.');
    }

    final walletLabel = CashWalletType.label(
      wallet,
      masterName: resolvedMasterName,
    );

    tx.set(
      walletsRef,
      nextState.toFirestoreMap(updatedBy: staffPhone.trim()),
    );
    tx.set(opRef, {
      'type': isIncome ? CashOperationType.income : CashOperationType.expense,
      'wallet': wallet,
      'wallet_label': walletLabel,
      if (resolvedMasterPhone != null) 'master_phone': resolvedMasterPhone,
      if (resolvedMasterName != null) 'master_name': resolvedMasterName,
      'payment_method': CashPaymentMethod.cash,
      'direction': isIncome ? 'in' : 'out',
      'amount': safeAmount,
      'delta': delta,
      'balance_before': before,
      'balance_after': after,
      'comment': cleanComment,
      'created_by_phone': staffPhone.trim(),
      'created_by_name': staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник',
      'created_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Установка начального остатка Сейфа (только для Владельца).
Future<void> setSafeStartingBalance({
  required FirebaseFirestore db,
  required double newBalance,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final double safeTarget = roundCashAmount(newBalance);
  if (safeTarget < 0) {
    throw const CashWalletException('Остаток Сейфа не может быть отрицательным.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final opRef = cashOperationsColRef(db).doc();

  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    final state = CashWalletsState.fromDoc(snap.data());
    final double before = state.safeCash;
    final double delta = roundCashAmount(safeTarget - before);
    final nextState = state.copyWith(
      safeCash: safeTarget,
      safeInitialized: true,
    );

    tx.set(
      walletsRef,
      nextState.toFirestoreMap(updatedBy: staffPhone.trim()),
    );
    tx.set(opRef, {
      'type': CashOperationType.safeInit,
      'wallet': CashWalletType.safeCash,
      'wallet_label': CashWalletType.label(CashWalletType.safeCash),
      'payment_method': CashPaymentMethod.cash,
      'direction': delta >= 0 ? 'in' : 'out',
      'amount': delta.abs(),
      'delta': delta,
      'balance_before': before,
      'balance_after': safeTarget,
      'comment': comment.trim().isNotEmpty
          ? comment.trim()
          : 'Начальный остаток Сейфа',
      'created_by_phone': staffPhone.trim(),
      'created_by_name': staffName.trim().isNotEmpty ? staffName.trim() : 'Владелец',
      'created_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Перевод наличных между кошельками (`Дневная касса`, `Сейф`, `Выездная касса`).
Future<void> transferBetweenWallets({
  required FirebaseFirestore db,
  required String fromWallet,
  String? fromMasterPhone,
  String? fromMasterName,
  required String toWallet,
  String? toMasterPhone,
  String? toMasterName,
  required double amount,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите сумму перевода больше 0 TMT.');
  }
  final String fromKey =
      '$fromWallet:${normalizeCashMasterPhone(fromMasterPhone ?? '')}';
  final String toKey =
      '$toWallet:${normalizeCashMasterPhone(toMasterPhone ?? '')}';
  if (fromKey == toKey) {
    throw const CashWalletException(
      'Кошелёк списания и кошелёк зачисления должны отличаться.',
    );
  }

  final walletsRef = cashWalletsDocRef(db);
  final opsCol = cashOperationsColRef(db);
  final outOpRef = opsCol.doc();
  final inOpRef = opsCol.doc();
  final String groupId = outOpRef.id;

  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    var state = CashWalletsState.fromDoc(snap.data());

    // 1. Списание с исходного кошелька
    double readWallet(CashWalletsState s, String w, String? mPhone) {
      if (w == CashWalletType.dailyCash) return s.dailyCash;
      if (w == CashWalletType.safeCash) return s.safeCash;
      if (w == CashWalletType.fieldCash) {
        final p = normalizeCashMasterPhone(mPhone ?? '');
        if (p.isEmpty) {
          throw const CashWalletException('Не выбран мастер для Выездной кассы.');
        }
        return s.fieldBalanceOf(p);
      }
      throw const CashWalletException('Неизвестный кошелёк.');
    }

    CashWalletsState writeWallet(
      CashWalletsState s,
      String w,
      String? mPhone,
      String? mName,
      double nextVal,
    ) {
      if (w == CashWalletType.dailyCash) {
        return s.copyWith(dailyCash: nextVal);
      }
      if (w == CashWalletType.safeCash) {
        return s.copyWith(safeCash: nextVal);
      }
      final p = normalizeCashMasterPhone(mPhone ?? '');
      final name = (mName ?? '').trim().isNotEmpty
          ? mName!.trim()
          : (s.fieldNames[p] ?? p);
      final updatedField = Map<String, double>.from(s.fieldCash)..[p] = nextVal;
      final updatedNames = Map<String, String>.from(s.fieldNames)..[p] = name;
      final updatedHandovers =
          Map<String, FieldCashHandoverRequest>.from(s.handoverRequests);
      if (nextVal <= 0.009) {
        updatedHandovers.remove(p);
      }
      return s.copyWith(
        fieldCash: updatedField,
        fieldNames: updatedNames,
        handoverRequests: updatedHandovers,
      );
    }

    final String? cleanFromPhone = fromWallet == CashWalletType.fieldCash
        ? normalizeCashMasterPhone(fromMasterPhone ?? '')
        : null;
    final String? cleanFromName = cleanFromPhone != null
        ? ((fromMasterName ?? '').trim().isNotEmpty
            ? fromMasterName!.trim()
            : (state.fieldNames[cleanFromPhone] ?? cleanFromPhone))
        : null;
    final String? cleanToPhone = toWallet == CashWalletType.fieldCash
        ? normalizeCashMasterPhone(toMasterPhone ?? '')
        : null;
    final String? cleanToName = cleanToPhone != null
        ? ((toMasterName ?? '').trim().isNotEmpty
            ? toMasterName!.trim()
            : (state.fieldNames[cleanToPhone] ?? cleanToPhone))
        : null;

    final double fromBefore = readWallet(state, fromWallet, cleanFromPhone);
    final double available = fromBefore > 0 ? fromBefore : 0.0;
    if (safeAmount > available + 0.009) {
      throw CashWalletException(
        'Недостаточно средств: доступно ${formatCashAmount(available)} TMT',
      );
    }
    double fromAfter = roundCashAmount(fromBefore - safeAmount);
    if (fromAfter < 0) fromAfter = 0.0;
    state = writeWallet(state, fromWallet, cleanFromPhone, cleanFromName, fromAfter);

    final double toBefore = readWallet(state, toWallet, cleanToPhone);
    final double toAfter = roundCashAmount(toBefore + safeAmount);
    state = writeWallet(state, toWallet, cleanToPhone, cleanToName, toAfter);

    final String fromLabel =
        CashWalletType.label(fromWallet, masterName: cleanFromName);
    final String toLabel =
        CashWalletType.label(toWallet, masterName: cleanToName);
    final String noteSuffix =
        comment.trim().isNotEmpty ? ' • ${comment.trim()}' : '';

    tx.set(
      walletsRef,
      state.toFirestoreMap(updatedBy: staffPhone.trim()),
    );

    tx.set(outOpRef, {
      'type': CashOperationType.transfer,
      'wallet': fromWallet,
      'wallet_label': fromLabel,
      if (cleanFromPhone != null) 'master_phone': cleanFromPhone,
      if (cleanFromName != null) 'master_name': cleanFromName,
      'payment_method': CashPaymentMethod.cash,
      'direction': 'out',
      'amount': safeAmount,
      'delta': -safeAmount,
      'balance_before': fromBefore,
      'balance_after': fromAfter,
      'comment': 'Перевод → $toLabel$noteSuffix',
      'related_group_id': groupId,
      'created_by_phone': staffPhone.trim(),
      'created_by_name': staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник',
      'created_at': FieldValue.serverTimestamp(),
    });

    tx.set(inOpRef, {
      'type': CashOperationType.transfer,
      'wallet': toWallet,
      'wallet_label': toLabel,
      if (cleanToPhone != null) 'master_phone': cleanToPhone,
      if (cleanToName != null) 'master_name': cleanToName,
      'payment_method': CashPaymentMethod.cash,
      'direction': 'in',
      'amount': safeAmount,
      'delta': safeAmount,
      'balance_before': toBefore,
      'balance_after': toAfter,
      'comment': 'Перевод ← $fromLabel$noteSuffix',
      'related_group_id': groupId,
      'created_by_phone': staffPhone.trim(),
      'created_by_name': staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник',
      'created_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Принятие кассы у мастера:
/// - итоговая сумма на руках переводится в Общую кассу (`daily_cash`);
/// - баланс мастера (`field_cash[phone]`) обнуляется до `0`;
/// - для мастера сохраняется метка времени `field_settled_at[phone] = FieldValue.serverTimestamp()`.
Future<void> settleMasterFieldCash({
  required FirebaseFirestore db,
  required String masterPhone,
  required String masterName,
  double toSafe = 0.0,
  double salary = 0.0,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final String cleanMasterPhone = normalizeCashMasterPhone(masterPhone);
  if (cleanMasterPhone.isEmpty) {
    throw const CashWalletException('Не выбран мастер.');
  }
  final double safeToSafe = roundCashAmount(toSafe);
  final double safeSalary = roundCashAmount(salary);
  if (safeToSafe < 0 || safeSalary < 0) {
    throw const CashWalletException('Суммы не могут быть отрицательными.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final opsCol = cashOperationsColRef(db);
  final fieldOpRef = opsCol.doc();
  final String groupId = fieldOpRef.id;

  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    final state = CashWalletsState.fromDoc(snap.data());

    final double fieldBefore = state.fieldBalanceOf(cleanMasterPhone);
    if (fieldBefore <= 0.009) {
      throw const CashWalletException(
        'Недостаточно средств: доступно 0 TMT',
      );
    }
    if (safeToSafe + safeSalary > fieldBefore + 0.009) {
      throw CashWalletException(
        'Недостаточно средств: доступно ${formatCashAmount(fieldBefore)} TMT',
      );
    }

    double toDaily = roundCashAmount(fieldBefore - safeToSafe - safeSalary);
    if (toDaily < 0.01) toDaily = 0.0;

    final String cleanMasterName = masterName.trim().isNotEmpty
        ? masterName.trim()
        : (state.fieldNames[cleanMasterPhone] ?? cleanMasterPhone);

    final double safeBefore = state.safeCash;
    final double safeAfter = roundCashAmount(safeBefore + safeToSafe);
    final double dailyBefore = state.dailyCash;
    final double dailyAfter = roundCashAmount(dailyBefore + toDaily);

    final updatedField = Map<String, double>.from(state.fieldCash)
      ..[cleanMasterPhone] = 0.0;
    final updatedNames = Map<String, String>.from(state.fieldNames)
      ..[cleanMasterPhone] = cleanMasterName;
    final updatedHandovers =
        Map<String, FieldCashHandoverRequest>.from(state.handoverRequests)
          ..remove(cleanMasterPhone);

    final nextState = state.copyWith(
      dailyCash: dailyAfter,
      safeCash: safeAfter,
      fieldCash: updatedField,
      fieldNames: updatedNames,
      handoverRequests: updatedHandovers,
    );

    final breakdown = <String, dynamic>{
      'total': fieldBefore,
      'to_safe': safeToSafe,
      'salary': safeSalary,
      'to_daily': toDaily,
    };

    final parts = <String>[];
    if (safeToSafe > 0) parts.add('в Сейф: ${formatCashAmount(safeToSafe)} TMT');
    if (safeSalary > 0) parts.add('ЗП/%: ${formatCashAmount(safeSalary)} TMT');
    if (toDaily > 0) {
      parts.add('в Общую кассу: ${formatCashAmount(toDaily)} TMT');
    }
    final String summaryParts = parts.join(' • ');
    final String userNote = comment.trim();
    final String fullComment =
        'Принята касса у $cleanMasterName${summaryParts.isNotEmpty ? ' ($summaryParts)' : ''}${userNote.isNotEmpty ? ' — $userNote' : ''}';

    final String actorPhone = staffPhone.trim();
    final String actorName =
        staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';

    tx.set(
      walletsRef,
      nextState.toFirestoreMap(
        updatedBy: actorPhone,
        fieldSettledAtOverrides: {
          cleanMasterPhone: FieldValue.serverTimestamp(),
        },
      ),
    );

    // 1. Обнуление Выездной кассы мастера
    tx.set(fieldOpRef, {
      'type': CashOperationType.settleField,
      'wallet': CashWalletType.fieldCash,
      'wallet_label': CashWalletType.label(
        CashWalletType.fieldCash,
        masterName: cleanMasterName,
      ),
      'master_phone': cleanMasterPhone,
      'master_name': cleanMasterName,
      'payment_method': CashPaymentMethod.cash,
      'direction': 'out',
      'amount': fieldBefore,
      'delta': -fieldBefore,
      'balance_before': fieldBefore,
      'balance_after': 0.0,
      'comment': fullComment,
      'breakdown': breakdown,
      'related_group_id': groupId,
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });

    // 2. Пополнение Сейфа (если указана сумма в Сейф)
    if (safeToSafe > 0.009) {
      tx.set(opsCol.doc(), {
        'type': CashOperationType.settleField,
        'wallet': CashWalletType.safeCash,
        'wallet_label': CashWalletType.label(CashWalletType.safeCash),
        'master_phone': cleanMasterPhone,
        'master_name': cleanMasterName,
        'payment_method': CashPaymentMethod.cash,
        'direction': 'in',
        'amount': safeToSafe,
        'delta': safeToSafe,
        'balance_before': safeBefore,
        'balance_after': safeAfter,
        'comment':
            'Возврат в Сейф от $cleanMasterName${userNote.isNotEmpty ? ' — $userNote' : ''}',
        'breakdown': breakdown,
        'related_group_id': groupId,
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
      });
    }

    // 3. Зачисление остатка в Общую кассу
    if (toDaily > 0.009) {
      tx.set(opsCol.doc(), {
        'type': CashOperationType.settleField,
        'wallet': CashWalletType.dailyCash,
        'wallet_label': CashWalletType.label(CashWalletType.dailyCash),
        'master_phone': cleanMasterPhone,
        'master_name': cleanMasterName,
        'payment_method': CashPaymentMethod.cash,
        'direction': 'in',
        'amount': toDaily,
        'delta': toDaily,
        'balance_before': dailyBefore,
        'balance_after': dailyAfter,
        'comment':
            'Принята касса от $cleanMasterName${userNote.isNotEmpty ? ' — $userNote' : ''}',
        'breakdown': breakdown,
        'related_group_id': groupId,
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
      });
    }
  });
}

/// Инкассация Дневной кассы:
/// распределяет чистый остаток Дневной кассы на «в Сейф» и «изъятие (инкассация)»,
/// обнуляя Дневную кассу с полной записью в журнал `cash_operations`.
Future<void> performDailyEncashment({
  required FirebaseFirestore db,
  required double toSafe,
  required double withdrawn,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final double safeToSafe = roundCashAmount(toSafe);
  final double safeWithdrawn = roundCashAmount(withdrawn);
  if (safeToSafe < 0 || safeWithdrawn < 0) {
    throw const CashWalletException('Суммы не могут быть отрицательными.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final opsCol = cashOperationsColRef(db);
  final dailyOpRef = opsCol.doc();
  final String groupId = dailyOpRef.id;

  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    final state = CashWalletsState.fromDoc(snap.data());

    final double dailyBefore = state.dailyCash;
    if (dailyBefore <= 0.009) {
      throw const CashWalletException(
        'Недостаточно средств: доступно 0 TMT',
      );
    }

    final double requestedTotal = roundCashAmount(safeToSafe + safeWithdrawn);
    if (requestedTotal > dailyBefore + 0.009) {
      throw CashWalletException(
        'Недостаточно средств: доступно ${formatCashAmount(dailyBefore)} TMT',
      );
    }
    if ((requestedTotal - dailyBefore).abs() > 0.01) {
      throw CashWalletException(
        'Сумма в Сейф и изъятия (${formatCashAmount(requestedTotal)} TMT) должна совпадать с остатком Общей кассы (${formatCashAmount(dailyBefore)} TMT).',
      );
    }

    final double safeBefore = state.safeCash;
    final double safeAfter = roundCashAmount(safeBefore + safeToSafe);

    final nextState = state.copyWith(
      dailyCash: 0.0,
      safeCash: safeAfter,
    );

    final breakdown = <String, dynamic>{
      'total': dailyBefore,
      'to_safe': safeToSafe,
      'withdrawn': safeWithdrawn,
    };

    final parts = <String>[];
    if (safeToSafe > 0) parts.add('в Сейф: ${formatCashAmount(safeToSafe)} TMT');
    if (safeWithdrawn > 0) {
      parts.add('изъятие: ${formatCashAmount(safeWithdrawn)} TMT');
    }
    final String userNote = comment.trim();
    final String fullComment =
        'Закрытие общей кассы (${parts.join(' • ')})${userNote.isNotEmpty ? ' — $userNote' : ''}';

    final String actorPhone = staffPhone.trim();
    final String actorName =
        staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';

    tx.set(
      walletsRef,
      nextState.toFirestoreMap(updatedBy: actorPhone),
    );

    // 1. Обнуление Дневной кассы
    tx.set(dailyOpRef, {
      'type': CashOperationType.encashment,
      'wallet': CashWalletType.dailyCash,
      'wallet_label': CashWalletType.label(CashWalletType.dailyCash),
      'payment_method': CashPaymentMethod.cash,
      'direction': 'out',
      'amount': dailyBefore,
      'delta': -dailyBefore,
      'balance_before': dailyBefore,
      'balance_after': 0.0,
      'comment': fullComment,
      'breakdown': breakdown,
      'related_group_id': groupId,
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });

    // 2. Пополнение Сейфа (если перенесена часть в Сейф)
    if (safeToSafe > 0.009) {
      tx.set(opsCol.doc(), {
        'type': CashOperationType.encashment,
        'wallet': CashWalletType.safeCash,
        'wallet_label': CashWalletType.label(CashWalletType.safeCash),
        'payment_method': CashPaymentMethod.cash,
        'direction': 'in',
        'amount': safeToSafe,
        'delta': safeToSafe,
        'balance_before': safeBefore,
        'balance_after': safeAfter,
        'comment':
            'Пополнение Сейфа при закрытии кассы${userNote.isNotEmpty ? ' — $userNote' : ''}',
        'breakdown': breakdown,
        'related_group_id': groupId,
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
      });
    }
  });
}


/// Помечает в `settings/cash_wallets.handover_requests`, что мастер готов сдать свою Выездную кассу.
/// Сам баланс НЕ обнуляется — его обнуляет только Владелец кнопкой «Принять кассу».
Future<double> requestFieldCashHandover({
  required FirebaseFirestore db,
  required String masterPhone,
  required String masterName,
}) async {
  final String normPhone = normalizeCashMasterPhone(masterPhone);
  if (normPhone.isEmpty) {
    throw const CashWalletException('Не удалось определить телефон мастера.');
  }

  final walletsRef = cashWalletsDocRef(db);
  double requestedAmount = 0.0;

  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    final state = CashWalletsState.fromDoc(snap.data());
    final double balance = state.fieldBalanceOf(normPhone);

    if (balance <= 0.009) {
      throw const CashWalletException(
        'В вашей Выездной кассе 0 TMT — сдавать нечего.',
      );
    }

    final String cleanName = masterName.trim().isNotEmpty
        ? masterName.trim()
        : (state.fieldNames[normPhone] ?? normPhone);

    requestedAmount = balance;

    final updatedNames = Map<String, String>.from(state.fieldNames)
      ..[normPhone] = cleanName;
    final updatedHandovers =
        Map<String, FieldCashHandoverRequest>.from(state.handoverRequests)
          ..[normPhone] = FieldCashHandoverRequest(
            masterPhone: normPhone,
            masterName: cleanName,
            amount: balance,
            requestedAt: Timestamp.now(),
          );

    final nextState = state.copyWith(
      fieldNames: updatedNames,
      handoverRequests: updatedHandovers,
    );

    tx.set(
      walletsRef,
      nextState.toFirestoreMap(updatedBy: normPhone),
    );
  });

  return requestedAmount;
}

/// Отменяет активную заявку мастера на сдачу кассы.
Future<void> cancelFieldCashHandover({
  required FirebaseFirestore db,
  required String masterPhone,
}) async {
  final String normPhone = normalizeCashMasterPhone(masterPhone);
  if (normPhone.isEmpty) return;

  final walletsRef = cashWalletsDocRef(db);
  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    final state = CashWalletsState.fromDoc(snap.data());
    if (!state.handoverRequests.containsKey(normPhone)) return;

    final updatedHandovers =
        Map<String, FieldCashHandoverRequest>.from(state.handoverRequests)
          ..remove(normPhone);
    final nextState = state.copyWith(handoverRequests: updatedHandovers);
    tx.set(
      walletsRef,
      nextState.toFirestoreMap(updatedBy: normPhone),
    );
  });
}
