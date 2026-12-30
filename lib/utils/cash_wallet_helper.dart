import 'package:cloud_firestore/cloud_firestore.dart';
import 'debt_helper.dart';
import 'loyalty_helper.dart';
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
  static const String safeRefundableExpense = 'safe_refundable_expense';
  static const String safeRefundReturn = 'safe_refund_return';
  static const String safeEnvelopeSpend = 'safe_envelope_spend';
  static const String safeEnvelopeTransfer = 'safe_envelope_transfer';
  static const String safeBillPayment = 'safe_bill_payment';

  static String label(String type, {String? masterName}) {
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
        final clean = (masterName ?? '').trim();
        return clean.isNotEmpty ? 'Закрытие кассы • $clean' : 'Закрытие кассы';
      case encashment:
        return 'Закрытие кассы';
      case safeInit:
        return 'Начальный остаток Сейфа';
      case safeRefundableExpense:
        return 'Возвратный расход';
      case safeRefundReturn:
        return 'Возврат в Сейф';
      case safeEnvelopeSpend:
        return 'Расход из конверта';
      case safeEnvelopeTransfer:
        return 'Перевод в конверт';
      case safeBillPayment:
        return 'Обязательный платёж';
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

CollectionReference<Map<String, dynamic>> cashClosingReportsColRef(
  FirebaseFirestore db,
) =>
    db.collection('cash_closing_reports');

/// Ключ даты формата `YYYY-MM-DD` (для группировки Z-отчётов в памяти Dart).
String formatCashDateKey(DateTime dt) =>
    '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

/// Корректное русское склонение слова «день» (`1 день`, `2 дня`, `5 дней`).
String formatRussianDaysWord(int n) {
  final int absN = n.abs();
  final int mod100 = absN % 100;
  final int mod10 = absN % 10;
  if (mod100 >= 11 && mod100 <= 14) return 'дней';
  if (mod10 == 1) return 'день';
  if (mod10 >= 2 && mod10 <= 4) return 'дня';
  return 'дней';
}

/// Уникальный маркер текущей смены Общей кассы (меняется сразу после закрытия кассы).
String computeGeneralCashShiftMarker(CashWalletsState wallets) {
  final ts = wallets.dailySettledAt;
  if (ts == null) return 'shift_initial';
  return 'shift_${ts.millisecondsSinceEpoch}';
}

/// Эффективное время начала текущей смены Общей кассы (`daily_settled_at` или последняя `encashment`).
Timestamp? resolveGeneralCashShiftStart({
  required CashWalletsState wallets,
  required List<Map<String, dynamic>> sortedOps,
}) {
  Timestamp? effectiveSettledAt = wallets.dailySettledAt;
  if (effectiveSettledAt == null) {
    for (final op in sortedOps) {
      if ((op['wallet'] ?? '').toString() != CashWalletType.dailyCash) continue;
      if ((op['type'] ?? '').toString() == CashOperationType.encashment) {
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
  return effectiveSettledAt;
}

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
/// Разделяет выручку собственных заказов (`orderIncome`), расходы (`expense`),
/// «Заработано» (`earned = orderIncome - expense`), выдачи с офиса/Сейфа (`issuedFromOffice`)
/// и погашения долгов (`debtPaymentsIncome`).
class MasterShiftSummary {
  /// Выручка от собственных заказов/продаж текущей смены (без выдач с офиса и долгов).
  final double orderIncome;
  final double expense;

  /// «Заработано» = `orderIncome - expense` (может быть отрицательным при утреннем расходе).
  final double earned;

  /// Выдано с офиса (переводы из Сейфа и/или Общей кассы).
  final double issuedFromOffice;
  final double issuedFromSafe;
  final double issuedFromDaily;

  /// Принято по погашению долгов за текущую смену.
  final double debtPaymentsIncome;

  /// Фактические наличные на руках («Сумма за день»).
  final double totalForDay;

  final Timestamp? effectiveSettledAt;
  final List<Map<String, dynamic>> shiftOps;

  const MasterShiftSummary({
    required this.orderIncome,
    required this.expense,
    required this.earned,
    required this.issuedFromOffice,
    required this.issuedFromSafe,
    required this.issuedFromDaily,
    required this.debtPaymentsIncome,
    required this.totalForDay,
    required this.effectiveSettledAt,
    required this.shiftOps,
  });

  double get income => orderIncome;
  double get net => totalForDay;
  bool get hasExtraBlock =>
      issuedFromOffice > 0.009 || debtPaymentsIncome > 0.009;
}

/// Вычисляет двухблочную сводку текущей смены мастера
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
      orderIncome: 0.0,
      expense: 0.0,
      earned: 0.0,
      issuedFromOffice: 0.0,
      issuedFromSafe: 0.0,
      issuedFromDaily: 0.0,
      debtPaymentsIncome: 0.0,
      totalForDay: liveBalance,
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
  double orderIncome = 0.0;
  double expense = 0.0;
  double issuedFromOffice = 0.0;
  double issuedFromSafe = 0.0;
  double issuedFromDaily = 0.0;
  double debtPaymentsIncome = 0.0;

  for (final op in sortedOps) {
    if ((op['wallet'] ?? '').toString() != CashWalletType.fieldCash) continue;
    if (normalizeCashMasterPhone((op['master_phone'] ?? '').toString()) !=
        normPhone) {
      continue;
    }
    final String opType = (op['type'] ?? '').toString();
    if (opType == CashOperationType.settleField) {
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
      final double val = delta > 0.009 ? delta : amt;
      if (opType == CashOperationType.transfer) {
        issuedFromOffice += val;
        final String srcWallet = (op['source_wallet'] ?? '').toString().trim();
        final String commentLow = (op['comment'] ?? '').toString().toLowerCase();
        if (srcWallet == CashWalletType.safeCash ||
            (srcWallet.isEmpty && commentLow.contains('сейф'))) {
          issuedFromSafe += val;
        } else {
          issuedFromDaily += val;
        }
      } else if (opType == CashOperationType.debtPayment) {
        debtPaymentsIncome += val;
      } else {
        orderIncome += val;
      }
    } else if (delta < -0.009 || (delta == 0 && dir == 'out')) {
      expense += delta < -0.009 ? delta.abs() : amt;
    }
  }

  orderIncome = roundCashAmount(orderIncome);
  expense = roundCashAmount(expense);
  issuedFromOffice = roundCashAmount(issuedFromOffice);
  issuedFromSafe = roundCashAmount(issuedFromSafe);
  issuedFromDaily = roundCashAmount(issuedFromDaily);
  debtPaymentsIncome = roundCashAmount(debtPaymentsIncome);

  // Если на руках > 0, но операций после сдачи нет (например, перенесённый остаток),
  // показываем liveBalance в приходе, чтобы карточка оставалась арифметически честной.
  if (shiftOps.isEmpty && liveBalance > 0.009) {
    orderIncome = liveBalance;
  }

  final double earned = roundCashAmount(orderIncome - expense);

  return MasterShiftSummary(
    orderIncome: orderIncome,
    expense: expense,
    earned: earned,
    issuedFromOffice: issuedFromOffice,
    issuedFromSafe: issuedFromSafe,
    issuedFromDaily: issuedFromDaily,
    debtPaymentsIncome: debtPaymentsIncome,
    totalForDay: liveBalance,
    effectiveSettledAt: effectiveSettledAt,
    shiftOps: shiftOps,
  );
}

/// Текущее состояние живых наличных кошельков из `settings/cash_wallets`.
class CashWalletsState {
  final double dailyCash;
  final double dailyShiftIncome;
  final double dailyShiftExpense;
  final double safeCash;
  final Map<String, double> fieldCash;
  final Map<String, String> fieldNames;
  final Map<String, Timestamp> fieldSettledAt;
  final Timestamp? dailySettledAt;
  final Map<String, FieldCashHandoverRequest> handoverRequests;
  final bool safeInitialized;

  const CashWalletsState({
    required this.dailyCash,
    this.dailyShiftIncome = 0.0,
    this.dailyShiftExpense = 0.0,
    required this.safeCash,
    required this.fieldCash,
    required this.fieldNames,
    required this.fieldSettledAt,
    this.dailySettledAt,
    required this.handoverRequests,
    required this.safeInitialized,
  });

  factory CashWalletsState.empty() => const CashWalletsState(
        dailyCash: 0.0,
        dailyShiftIncome: 0.0,
        dailyShiftExpense: 0.0,
        safeCash: 0.0,
        fieldCash: <String, double>{},
        fieldNames: <String, String>{},
        fieldSettledAt: <String, Timestamp>{},
        dailySettledAt: null,
        handoverRequests: <String, FieldCashHandoverRequest>{},
        safeInitialized: false,
      );

  factory CashWalletsState.fromDoc(Map<String, dynamic>? data) {
    if (data == null) return CashWalletsState.empty();

    final double daily = roundCashAmount(parseOrderAmount(data['daily_cash']));
    final double rawDailyIn =
        roundCashAmount(parseOrderAmount(data['daily_shift_income']));
    final double rawDailyOut =
        roundCashAmount(parseOrderAmount(data['daily_shift_expense']));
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

    final Timestamp? dailySettled = data['daily_settled_at'] is Timestamp
        ? data['daily_settled_at'] as Timestamp
        : null;

    return CashWalletsState(
      dailyCash: daily,
      dailyShiftIncome: rawDailyIn > 0 ? rawDailyIn : 0.0,
      dailyShiftExpense: rawDailyOut > 0 ? rawDailyOut : 0.0,
      safeCash: safe,
      fieldCash: field,
      fieldNames: names,
      fieldSettledAt: settledAtMap,
      dailySettledAt: dailySettled,
      handoverRequests: handovers,
      safeInitialized: data['safe_initialized'] == true,
    );
  }

  /// Эффективный приход текущей смены Общей кассы (с честным fallback для остатка,
  /// накопленного до появления счётчиков `daily_shift_income`/`daily_shift_expense`).
  double get effectiveDailyShiftIncome {
    if (dailyShiftIncome <= 0.009 &&
        dailyShiftExpense <= 0.009 &&
        dailyCash > 0.009) {
      return dailyCash;
    }
    return dailyShiftIncome;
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
    double? dailyShiftIncome,
    double? dailyShiftExpense,
    double? safeCash,
    Map<String, double>? fieldCash,
    Map<String, String>? fieldNames,
    Map<String, Timestamp>? fieldSettledAt,
    Timestamp? dailySettledAt,
    Map<String, FieldCashHandoverRequest>? handoverRequests,
    bool? safeInitialized,
  }) {
    return CashWalletsState(
      dailyCash: roundCashAmount(dailyCash ?? this.dailyCash),
      dailyShiftIncome:
          roundCashAmount(dailyShiftIncome ?? this.dailyShiftIncome),
      dailyShiftExpense:
          roundCashAmount(dailyShiftExpense ?? this.dailyShiftExpense),
      safeCash: roundCashAmount(safeCash ?? this.safeCash),
      fieldCash: fieldCash ?? Map<String, double>.from(this.fieldCash),
      fieldNames: fieldNames ?? Map<String, String>.from(this.fieldNames),
      fieldSettledAt:
          fieldSettledAt ?? Map<String, Timestamp>.from(this.fieldSettledAt),
      dailySettledAt: dailySettledAt ?? this.dailySettledAt,
      handoverRequests: handoverRequests ??
          Map<String, FieldCashHandoverRequest>.from(this.handoverRequests),
      safeInitialized: safeInitialized ?? this.safeInitialized,
    );
  }

  Map<String, dynamic> toFirestoreMap({
    required String updatedBy,
    Map<String, dynamic>? fieldSettledAtOverrides,
    Object? dailySettledAtOverride,
  }) {
    final Map<String, dynamic> settledPayload =
        fieldSettledAt.map((k, v) => MapEntry<String, dynamic>(k, v));
    if (fieldSettledAtOverrides != null) {
      settledPayload.addAll(fieldSettledAtOverrides);
    }
    return {
      'daily_cash': roundCashAmount(dailyCash),
      'daily_shift_income':
          roundCashAmount(dailyShiftIncome < 0 ? 0.0 : dailyShiftIncome),
      'daily_shift_expense':
          roundCashAmount(dailyShiftExpense < 0 ? 0.0 : dailyShiftExpense),
      'safe_cash': roundCashAmount(safeCash),
      'field_cash': fieldCash.map((k, v) => MapEntry(k, roundCashAmount(v))),
      'field_names': fieldNames,
      'field_settled_at': settledPayload,
      if (dailySettledAtOverride != null)
        'daily_settled_at': dailySettledAtOverride
      else if (dailySettledAt != null)
        'daily_settled_at': dailySettledAt,
      'handover_requests': handoverRequests
          .map((k, v) => MapEntry(k, v.toFirestoreMap())),
      'safe_initialized': safeInitialized,
      'updated_by': updatedBy,
      'updated_at': FieldValue.serverTimestamp(),
    };
  }
}

/// Возвращает операции текущей смены Общей кассы строго после `daily_settled_at`
/// (с fallback на последнюю операцию `encashment` по `daily_cash`).
List<Map<String, dynamic>> computeGeneralCashShiftOps({
  required CashWalletsState wallets,
  required List<Map<String, dynamic>> sortedOps,
}) {
  final Timestamp? effectiveSettledAt = resolveGeneralCashShiftStart(
    wallets: wallets,
    sortedOps: sortedOps,
  );

  final int settledMs = effectiveSettledAt?.millisecondsSinceEpoch ?? 0;
  final List<Map<String, dynamic>> shiftOps = [];

  for (final op in sortedOps) {
    if ((op['wallet'] ?? '').toString() != CashWalletType.dailyCash) continue;
    if ((op['type'] ?? '').toString() == CashOperationType.encashment) continue;
    final ts = op['created_at'] as Timestamp?;
    if (settledMs > 0 && ts != null && ts.millisecondsSinceEpoch <= settledMs) {
      continue;
    }
    shiftOps.add(op);
  }

  return shiftOps;
}

/// Подробная разбивка текущей смены Общей кассы (для `GeneralCashScreen` и Z-отчёта).
class GeneralCashShiftBreakdown {
  final Timestamp? shiftStartAt;
  final double officeOrdersTotal;
  final List<Map<String, dynamic>> officeOrdersItems;
  final double manualIncomeTotal;
  final List<Map<String, dynamic>> manualIncomeItems;
  final double acceptedFromMastersTotal;
  final List<Map<String, dynamic>> acceptedFromMastersItems;
  final double debtPaymentsTotal;
  final List<Map<String, dynamic>> debtPaymentsItems;
  final double takenFromSafeTotal;
  final List<Map<String, dynamic>> takenFromSafeItems;
  final double generalExpensesTotal;
  final List<Map<String, dynamic>> generalExpensesItems;
  final double issuedToMastersTotal;
  final List<Map<String, dynamic>> issuedToMastersItems;
  final double sentToSafeTotal;
  final List<Map<String, dynamic>> sentToSafeItems;
  final double currentBalance;
  final List<Map<String, dynamic>> shiftOps;

  const GeneralCashShiftBreakdown({
    this.shiftStartAt,
    required this.officeOrdersTotal,
    required this.officeOrdersItems,
    required this.manualIncomeTotal,
    required this.manualIncomeItems,
    required this.acceptedFromMastersTotal,
    required this.acceptedFromMastersItems,
    required this.debtPaymentsTotal,
    required this.debtPaymentsItems,
    required this.takenFromSafeTotal,
    required this.takenFromSafeItems,
    required this.generalExpensesTotal,
    required this.generalExpensesItems,
    required this.issuedToMastersTotal,
    required this.issuedToMastersItems,
    required this.sentToSafeTotal,
    required this.sentToSafeItems,
    required this.currentBalance,
    required this.shiftOps,
  });

  bool get hasAnyRow =>
      officeOrdersTotal > 0.009 ||
      manualIncomeTotal > 0.009 ||
      acceptedFromMastersTotal > 0.009 ||
      debtPaymentsTotal > 0.009 ||
      takenFromSafeTotal > 0.009 ||
      generalExpensesTotal > 0.009 ||
      issuedToMastersTotal > 0.009 ||
      sentToSafeTotal > 0.009;
}

Map<String, dynamic> _sanitizeOpTimestampMap(Map<String, dynamic> raw) {
  final out = <String, dynamic>{};
  raw.forEach((k, v) {
    if (v == null) return;
    if (v is String || v is num || v is bool || v is Timestamp) {
      out[k] = v;
    }
  });
  return out;
}

String _extractMasterNameFromTransferComment(String comment) {
  final match = RegExp(r'Касса мастера \(([^)]+)\)').firstMatch(comment);
  if (match != null) {
    return (match.group(1) ?? '').trim();
  }
  return '';
}

String _extractTransferNote(Map<String, dynamic> op) {
  final explicit = (op['user_comment'] ?? '').toString().trim();
  if (explicit.isNotEmpty) return explicit;
  final comment = (op['comment'] ?? '').toString().trim();
  final idx = comment.indexOf('•');
  if (idx >= 0 && idx + 1 < comment.length) {
    return comment.substring(idx + 1).trim();
  }
  return '';
}

/// Строит подробную разбивку всех операций текущей смены Общей кассы.
GeneralCashShiftBreakdown computeGeneralCashShiftBreakdown({
  required CashWalletsState wallets,
  required List<Map<String, dynamic>> sortedOps,
}) {
  final Timestamp? shiftStartAt = resolveGeneralCashShiftStart(
    wallets: wallets,
    sortedOps: sortedOps,
  );
  final shiftOps = computeGeneralCashShiftOps(
    wallets: wallets,
    sortedOps: sortedOps,
  );

  double officeOrdersTotal = 0.0;
  final List<Map<String, dynamic>> officeOrdersItems = [];
  double manualIncomeTotal = 0.0;
  final List<Map<String, dynamic>> manualIncomeItems = [];
  double acceptedFromMastersTotal = 0.0;
  final List<Map<String, dynamic>> acceptedFromMastersItems = [];
  double debtPaymentsTotal = 0.0;
  final List<Map<String, dynamic>> debtPaymentsItems = [];
  double takenFromSafeTotal = 0.0;
  final List<Map<String, dynamic>> takenFromSafeItems = [];
  double generalExpensesTotal = 0.0;
  final List<Map<String, dynamic>> generalExpensesItems = [];
  double issuedToMastersTotal = 0.0;
  final List<Map<String, dynamic>> issuedToMastersItems = [];
  double sentToSafeTotal = 0.0;
  final List<Map<String, dynamic>> sentToSafeItems = [];

  for (final op in shiftOps) {
    final String type = (op['type'] ?? '').toString();
    final double delta = roundCashAmount(parseOrderAmount(op['delta']));
    final double amt = roundCashAmount(parseOrderAmount(op['amount']));
    final String dir = (op['direction'] ?? '').toString();
    final String comment = (op['comment'] ?? '').toString().trim();
    final String byName = (op['created_by_name'] ?? 'Сотрудник').toString().trim();
    final Timestamp? createdAt = op['created_at'] is Timestamp
        ? op['created_at'] as Timestamp
        : null;

    final bool isIn = delta > 0.009 || (delta == 0 && dir == 'in');
    final bool isOut = delta < -0.009 || (delta == 0 && dir == 'out');
    final double val = delta.abs() > 0.009 ? delta.abs() : amt;
    if (val <= 0.009) continue;

    if (isIn) {
      if (type == CashOperationType.orderPayment) {
        officeOrdersTotal += val;
        officeOrdersItems.add(_sanitizeOpTimestampMap({
          'amount': val,
          'order_id': (op['order_id'] ?? '').toString().trim(),
          'order_number_label': (op['order_number_label'] ?? '').toString().trim(),
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      } else if (type == CashOperationType.settleField) {
        acceptedFromMastersTotal += val;
        acceptedFromMastersItems.add(_sanitizeOpTimestampMap({
          'amount': val,
          'master_phone': (op['master_phone'] ?? '').toString().trim(),
          'master_name': (op['master_name'] ?? 'Мастер').toString().trim(),
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      } else if (type == CashOperationType.debtPayment) {
        debtPaymentsTotal += val;
        final String debtOwnerName =
            (op['debt_owner_name'] ?? op['master_name'] ?? '').toString().trim();
        final String debtOwnerPhone =
            (op['debt_owner_phone'] ?? op['master_phone'] ?? '').toString().trim();
        debtPaymentsItems.add(_sanitizeOpTimestampMap({
          'amount': val,
          'order_id': (op['order_id'] ?? '').toString().trim(),
          'order_number_label': (op['order_number_label'] ?? '').toString().trim(),
          'accepted_by_name': byName,
          'debt_owner_name': debtOwnerName,
          'debt_owner_phone': debtOwnerPhone,
          'comment': comment,
          'created_at': createdAt,
        }));
      } else if (type == CashOperationType.transfer) {
        final String srcWallet = (op['source_wallet'] ?? '').toString().trim();
        final String commentLow = comment.toLowerCase();
        if (srcWallet == CashWalletType.safeCash ||
            (srcWallet.isEmpty && commentLow.contains('сейф'))) {
          takenFromSafeTotal += val;
          takenFromSafeItems.add(_sanitizeOpTimestampMap({
            'amount': val,
            'comment': _extractTransferNote(op).isNotEmpty
                ? _extractTransferNote(op)
                : comment,
            'created_by_name': byName,
            'created_at': createdAt,
          }));
        } else {
          acceptedFromMastersTotal += val;
          final String mName = (op['source_master_name'] ??
                  op['master_name'] ??
                  _extractMasterNameFromTransferComment(comment))
              .toString()
              .trim();
          acceptedFromMastersItems.add(_sanitizeOpTimestampMap({
            'amount': val,
            'master_phone':
                (op['source_master_phone'] ?? op['master_phone'] ?? '')
                    .toString()
                    .trim(),
            'master_name': mName.isNotEmpty ? mName : 'Мастер',
            'comment': comment,
            'created_by_name': byName,
            'created_at': createdAt,
          }));
        }
      } else {
        manualIncomeTotal += val;
        manualIncomeItems.add(_sanitizeOpTimestampMap({
          'amount': val,
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      }
    } else if (isOut) {
      if (type == CashOperationType.expense) {
        generalExpensesTotal += val;
        generalExpensesItems.add(_sanitizeOpTimestampMap({
          'amount': val,
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      } else if (type == CashOperationType.safeRefundReturn) {
        sentToSafeTotal += val;
        sentToSafeItems.add(_sanitizeOpTimestampMap({
          'amount': val,
          'subtype': 'refund_return',
          'label': 'Возврат в Сейф',
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      } else if (type == CashOperationType.safeEnvelopeTransfer) {
        sentToSafeTotal += val;
        final bool isSalary = op['is_salary_accrual'] == true;
        final String envTitle = (op['envelope_title'] ?? '').toString().trim();
        final String mName = (op['master_name'] ?? '').toString().trim();
        sentToSafeItems.add(_sanitizeOpTimestampMap({
          'amount': val,
          'subtype': isSalary ? 'salary_envelope' : 'envelope_transfer',
          'label': isSalary
              ? 'Зарплата / проценты${mName.isNotEmpty ? ' • $mName' : ''}'
              : 'Перевод в конверт${envTitle.isNotEmpty ? ' «$envTitle»' : ''}',
          'envelope_title': envTitle,
          'master_name': mName,
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      } else if (type == CashOperationType.transfer) {
        final String targetWallet =
            (op['target_wallet'] ?? '').toString().trim();
        final String commentLow = comment.toLowerCase();
        if (targetWallet == CashWalletType.fieldCash ||
            (targetWallet.isEmpty && commentLow.contains('касса мастера'))) {
          issuedToMastersTotal += val;
          final String mName = (op['target_master_name'] ??
                  _extractMasterNameFromTransferComment(comment))
              .toString()
              .trim();
          final String mPhone =
              (op['target_master_phone'] ?? '').toString().trim();
          final String note = _extractTransferNote(op);
          issuedToMastersItems.add(_sanitizeOpTimestampMap({
            'amount': val,
            'master_phone': mPhone,
            'master_name': mName.isNotEmpty ? mName : 'Мастер',
            'comment': note.isNotEmpty ? note : comment,
            'created_by_name': byName,
            'created_at': createdAt,
          }));
        } else if (targetWallet == CashWalletType.safeCash ||
            (targetWallet.isEmpty && commentLow.contains('сейф'))) {
          sentToSafeTotal += val;
          final String note = _extractTransferNote(op);
          sentToSafeItems.add(_sanitizeOpTimestampMap({
            'amount': val,
            'subtype': 'transfer',
            'label': 'Перевод в Сейф',
            'comment': note.isNotEmpty ? note : comment,
            'created_by_name': byName,
            'created_at': createdAt,
          }));
        } else {
          generalExpensesTotal += val;
          generalExpensesItems.add(_sanitizeOpTimestampMap({
            'amount': val,
            'comment': comment,
            'created_by_name': byName,
            'created_at': createdAt,
          }));
        }
      } else {
        generalExpensesTotal += val;
        generalExpensesItems.add(_sanitizeOpTimestampMap({
          'amount': val,
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      }
    }
  }

  return GeneralCashShiftBreakdown(
    shiftStartAt: shiftStartAt,
    officeOrdersTotal: roundCashAmount(officeOrdersTotal),
    officeOrdersItems: officeOrdersItems,
    manualIncomeTotal: roundCashAmount(manualIncomeTotal),
    manualIncomeItems: manualIncomeItems,
    acceptedFromMastersTotal: roundCashAmount(acceptedFromMastersTotal),
    acceptedFromMastersItems: acceptedFromMastersItems,
    debtPaymentsTotal: roundCashAmount(debtPaymentsTotal),
    debtPaymentsItems: debtPaymentsItems,
    takenFromSafeTotal: roundCashAmount(takenFromSafeTotal),
    takenFromSafeItems: takenFromSafeItems,
    generalExpensesTotal: roundCashAmount(generalExpensesTotal),
    generalExpensesItems: generalExpensesItems,
    issuedToMastersTotal: roundCashAmount(issuedToMastersTotal),
    issuedToMastersItems: issuedToMastersItems,
    sentToSafeTotal: roundCashAmount(sentToSafeTotal),
    sentToSafeItems: sentToSafeItems,
    currentBalance: wallets.dailyCash,
    shiftOps: shiftOps,
  );
}

/// Движения по Сейфу за ту же смену (для автосохранения единого Z-отчёта).
class SafeShiftBreakdown {
  final double incomesTotal;
  final List<Map<String, dynamic>> incomesItems;
  final double nonRefundableExpensesTotal;
  final List<Map<String, dynamic>> nonRefundableExpensesItems;
  final double refundableExpensesTotal;
  final List<Map<String, dynamic>> refundableExpensesItems;
  final double envelopeSpendsTotal;
  final List<Map<String, dynamic>> envelopeSpendsItems;
  final double billPaymentsTotal;
  final List<Map<String, dynamic>> billPaymentsItems;

  const SafeShiftBreakdown({
    required this.incomesTotal,
    required this.incomesItems,
    required this.nonRefundableExpensesTotal,
    required this.nonRefundableExpensesItems,
    required this.refundableExpensesTotal,
    required this.refundableExpensesItems,
    required this.envelopeSpendsTotal,
    required this.envelopeSpendsItems,
    required this.billPaymentsTotal,
    required this.billPaymentsItems,
  });
}

/// Собирает все движения по Сейфу за текущую смену (`created_at > shiftStartAt`),
/// плюс пополнение Сейфа при закрытии Общей кассы (`closingToSafeAmount`).
SafeShiftBreakdown computeSafeShiftBreakdown({
  required List<Map<String, dynamic>> sortedOps,
  required Timestamp? shiftStartAt,
  double closingToSafeAmount = 0.0,
  String closingByName = '',
  String closingComment = '',
}) {
  final int startMs = shiftStartAt?.millisecondsSinceEpoch ?? 0;

  double incomesTotal = 0.0;
  final List<Map<String, dynamic>> incomesItems = [];
  double nonRefundableTotal = 0.0;
  final List<Map<String, dynamic>> nonRefundableItems = [];
  double refundableTotal = 0.0;
  final List<Map<String, dynamic>> refundableItems = [];
  double envelopeSpendsTotal = 0.0;
  final List<Map<String, dynamic>> envelopeSpendsItems = [];
  double billPaymentsTotal = 0.0;
  final List<Map<String, dynamic>> billPaymentsItems = [];

  for (final op in sortedOps) {
    final String wallet = (op['wallet'] ?? '').toString();
    final String toWallet = (op['to_wallet'] ?? '').toString();
    final String type = (op['type'] ?? '').toString();

    final bool isDirectSafe = wallet == CashWalletType.safeCash;
    final bool isDailyToSafeEnvelope =
        wallet == CashWalletType.dailyCash &&
        toWallet == CashWalletType.safeCash &&
        type == CashOperationType.safeEnvelopeTransfer;
    if (!isDirectSafe && !isDailyToSafeEnvelope) continue;

    final Timestamp? createdAt = op['created_at'] is Timestamp
        ? op['created_at'] as Timestamp
        : null;
    if (startMs > 0 &&
        createdAt != null &&
        createdAt.millisecondsSinceEpoch <= startMs) {
      continue;
    }

    final double delta = roundCashAmount(parseOrderAmount(op['delta']));
    final double amt = roundCashAmount(parseOrderAmount(op['amount']));
    final String comment = (op['comment'] ?? '').toString().trim();
    final String byName =
        (op['created_by_name'] ?? 'Сотрудник').toString().trim();
    final String orderId = (op['order_id'] ?? '').toString().trim();
    final String orderNum =
        (op['order_number_label'] ?? '').toString().trim();

    if (isDailyToSafeEnvelope) {
      if (amt > 0.009) {
        incomesTotal += amt;
        incomesItems.add(_sanitizeOpTimestampMap({
          'amount': amt,
          'type': type,
          'envelope_title': (op['envelope_title'] ?? '').toString().trim(),
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      }
      continue;
    }

    // Прямые операции по safe_cash
    if (type == CashOperationType.safeEnvelopeTransfer &&
        op['reserve_only'] == true) {
      // Внутренняя бронь в конверт (без изменения физического остатка)
      if (amt > 0.009) {
        incomesItems.add(_sanitizeOpTimestampMap({
          'amount': amt,
          'type': 'reserve_only',
          'envelope_title': (op['envelope_title'] ?? '').toString().trim(),
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      }
      continue;
    }

    if (delta > 0.009) {
      incomesTotal += delta;
      incomesItems.add(_sanitizeOpTimestampMap({
        'amount': delta,
        'type': type,
        if (orderId.isNotEmpty) 'order_id': orderId,
        if (orderNum.isNotEmpty) 'order_number_label': orderNum,
        'comment': comment,
        'created_by_name': byName,
        'created_at': createdAt,
      }));
    } else if (delta < -0.009) {
      final double outAmt = delta.abs();
      if (type == CashOperationType.safeEnvelopeSpend) {
        envelopeSpendsTotal += outAmt;
        envelopeSpendsItems.add(_sanitizeOpTimestampMap({
          'amount': outAmt,
          'envelope_title': (op['envelope_title'] ?? '').toString().trim(),
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      } else if (type == CashOperationType.safeBillPayment) {
        billPaymentsTotal += outAmt;
        billPaymentsItems.add(_sanitizeOpTimestampMap({
          'amount': outAmt,
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      } else if (type == CashOperationType.safeRefundableExpense ||
          op['is_refundable'] == true) {
        refundableTotal += outAmt;
        refundableItems.add(_sanitizeOpTimestampMap({
          'amount': outAmt,
          'type': type,
          if (orderId.isNotEmpty) 'order_id': orderId,
          if (orderNum.isNotEmpty) 'order_number_label': orderNum,
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      } else {
        nonRefundableTotal += outAmt;
        nonRefundableItems.add(_sanitizeOpTimestampMap({
          'amount': outAmt,
          'type': type,
          'comment': comment,
          'created_by_name': byName,
          'created_at': createdAt,
        }));
      }
    }
  }

  if (closingToSafeAmount > 0.009) {
    final String noteSuffix =
        closingComment.trim().isNotEmpty ? ' — ${closingComment.trim()}' : '';
    incomesTotal += closingToSafeAmount;
    incomesItems.insert(
      0,
      _sanitizeOpTimestampMap({
        'amount': roundCashAmount(closingToSafeAmount),
        'type': CashOperationType.encashment,
        'comment': 'Пополнение при закрытии Общей кассы$noteSuffix',
        'created_by_name':
            closingByName.trim().isNotEmpty ? closingByName.trim() : 'Владелец',
        'created_at': Timestamp.now(),
      }),
    );
  }

  return SafeShiftBreakdown(
    incomesTotal: roundCashAmount(incomesTotal),
    incomesItems: incomesItems,
    nonRefundableExpensesTotal: roundCashAmount(nonRefundableTotal),
    nonRefundableExpensesItems: nonRefundableItems,
    refundableExpensesTotal: roundCashAmount(refundableTotal),
    refundableExpensesItems: refundableItems,
    envelopeSpendsTotal: roundCashAmount(envelopeSpendsTotal),
    envelopeSpendsItems: envelopeSpendsItems,
    billPaymentsTotal: roundCashAmount(billPaymentsTotal),
    billPaymentsItems: billPaymentsItems,
  );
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
  String? debtOwnerPhone,
  String? debtOwnerName,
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
  final String cleanDebtOwnerPhone = normalizeCashMasterPhone(
    (debtOwnerPhone ?? assignedMasterPhone ?? '').trim(),
  );
  final String cleanDebtOwnerName =
      (debtOwnerName ?? assignedMasterName ?? '').trim();
  final String defaultComment = operationType == CashOperationType.debtPayment
      ? 'Погашение долга${cleanOrderNum.isNotEmpty ? ' ($cleanOrderNum)' : ''}${cleanDebtOwnerName.isNotEmpty ? ' • Мастер: $cleanDebtOwnerName' : ''}'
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
      if (cleanDebtOwnerPhone.isNotEmpty)
        'debt_owner_phone': cleanDebtOwnerPhone,
      if (cleanDebtOwnerName.isNotEmpty) 'debt_owner_name': cleanDebtOwnerName,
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
      nextState = state.copyWith(
        dailyCash: after,
        dailyShiftIncome:
            roundCashAmount(state.effectiveDailyShiftIncome + safeAmount),
      );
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
    if (cleanDebtOwnerPhone.isNotEmpty)
      'debt_owner_phone': cleanDebtOwnerPhone,
    if (cleanDebtOwnerName.isNotEmpty) 'debt_owner_name': cleanDebtOwnerName,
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
      nextState = state.copyWith(
        dailyCash: after,
        dailyShiftIncome: isIncome
            ? roundCashAmount(state.effectiveDailyShiftIncome + safeAmount)
            : state.effectiveDailyShiftIncome,
        dailyShiftExpense: !isIncome
            ? roundCashAmount(state.dailyShiftExpense + safeAmount)
            : state.dailyShiftExpense,
      );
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
/// Если `fromWallet == safe_cash` и `requiresReturnToSafe == true`, в той же транзакции
/// создаётся открытая запись в `safe_refundable_expenses` (для Сейфа и блока «Возврат в Сейф»).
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
  bool requiresReturnToSafe = false,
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
  final bool createRefundable =
      fromWallet == CashWalletType.safeCash && requiresReturnToSafe;
  final DocumentReference<Map<String, dynamic>>? refundRef =
      createRefundable ? safeRefundableExpensesColRef(db).doc() : null;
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
    if (fromWallet == CashWalletType.dailyCash) {
      state = state.copyWith(
        dailyShiftIncome: state.effectiveDailyShiftIncome,
        dailyShiftExpense: roundCashAmount(state.dailyShiftExpense + safeAmount),
      );
    }

    final double toBefore = readWallet(state, toWallet, cleanToPhone);
    final double toAfter = roundCashAmount(toBefore + safeAmount);
    state = writeWallet(state, toWallet, cleanToPhone, cleanToName, toAfter);
    if (toWallet == CashWalletType.dailyCash) {
      state = state.copyWith(
        dailyShiftIncome:
            roundCashAmount(state.effectiveDailyShiftIncome + safeAmount),
      );
    }

    final String fromLabel =
        CashWalletType.label(fromWallet, masterName: cleanFromName);
    final String toLabel =
        CashWalletType.label(toWallet, masterName: cleanToName);
    final String cleanUserComment = comment.trim();
    final String noteSuffix =
        cleanUserComment.isNotEmpty ? ' • $cleanUserComment' : '';
    final String actorPhone = staffPhone.trim();
    final String actorName =
        staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';

    tx.set(
      walletsRef,
      state.toFirestoreMap(updatedBy: actorPhone),
    );

    tx.set(outOpRef, {
      'type': CashOperationType.transfer,
      'wallet': fromWallet,
      'wallet_label': fromLabel,
      'target_wallet': toWallet,
      if (cleanFromPhone != null) 'master_phone': cleanFromPhone,
      if (cleanFromName != null) 'master_name': cleanFromName,
      if (cleanToPhone != null) 'target_master_phone': cleanToPhone,
      if (cleanToName != null) 'target_master_name': cleanToName,
      if (cleanUserComment.isNotEmpty) 'user_comment': cleanUserComment,
      if (createRefundable) 'is_refundable': true,
      if (refundRef != null) 'refundable_expense_id': refundRef.id,
      'payment_method': CashPaymentMethod.cash,
      'direction': 'out',
      'amount': safeAmount,
      'delta': -safeAmount,
      'balance_before': fromBefore,
      'balance_after': fromAfter,
      'comment': 'Перевод → $toLabel$noteSuffix',
      'related_group_id': groupId,
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });

    tx.set(inOpRef, {
      'type': CashOperationType.transfer,
      'wallet': toWallet,
      'wallet_label': toLabel,
      'source_wallet': fromWallet,
      if (cleanFromPhone != null) 'source_master_phone': cleanFromPhone,
      if (cleanFromName != null) 'source_master_name': cleanFromName,
      if (cleanToPhone != null) 'master_phone': cleanToPhone,
      if (cleanToName != null) 'master_name': cleanToName,
      if (cleanUserComment.isNotEmpty) 'user_comment': cleanUserComment,
      if (createRefundable) 'is_refundable': true,
      if (refundRef != null) 'refundable_expense_id': refundRef.id,
      'payment_method': CashPaymentMethod.cash,
      'direction': 'in',
      'amount': safeAmount,
      'delta': safeAmount,
      'balance_before': toBefore,
      'balance_after': toAfter,
      'comment': 'Перевод ← $fromLabel$noteSuffix',
      'related_group_id': groupId,
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });

    if (createRefundable && refundRef != null) {
      final String recipientLabel = toWallet == CashWalletType.fieldCash
          ? 'Выдано мастеру ${cleanToName ?? cleanToPhone ?? ''}'.trim()
          : 'Перевод в Общую кассу';
      final String refundComment = cleanUserComment.isNotEmpty
          ? '$recipientLabel • $cleanUserComment'
          : recipientLabel;
      tx.set(refundRef, {
        'amount': safeAmount,
        'returned_amount': 0.0,
        'comment': refundComment,
        'recipient_label': recipientLabel,
        'status': SafeRefundableStatus.open,
        'source_operation_id': outOpRef.id,
        'transfer_group_id': groupId,
        'to_wallet': toWallet,
        if (cleanToPhone != null) 'master_phone': cleanToPhone,
        if (cleanToName != null) 'master_name': cleanToName,
        'returns_history': <Map<String, dynamic>>[],
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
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
      dailyShiftIncome: toDaily > 0.009
          ? roundCashAmount(state.effectiveDailyShiftIncome + toDaily)
          : state.dailyShiftIncome,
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

/// Закрытие Общей кассы (инкассация смены):
/// - распределяет остаток Общей кассы на «в Сейф» и «Личные расходы», обнуляя `daily_cash`
///   и обновляя `daily_settled_at = FieldValue.serverTimestamp()`;
/// - допускает закрытие при остатке `0 TMT` (`toSafe == 0 && withdrawn == 0`), чтобы можно было
///   осознанно закрыть смену в выходной или с нулевыми начислениями;
/// - в той же транзакции записывает полный самодостаточный Z-отчёт в `cash_closing_reports`
///   (все разделы Общей кассы и Сейфа за эту смену + итоговые показатели Сейфа).
Future<String> performDailyEncashment({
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

  // Однопольные запросы (0 новых составных индексов) для полного снимка смены в Z-отчёте
  final recentOpsSnap = await cashOperationsColRef(db)
      .orderBy('created_at', descending: true)
      .limit(400)
      .get();
  final List<Map<String, dynamic>> sortedOps = recentOpsSnap.docs
      .map((d) => d.data())
      .toList();

  final refundablesSnap = await safeRefundableExpensesColRef(db).get();
  double pendingReturnsTotal = 0.0;
  for (final d in refundablesSnap.docs) {
    final exp = SafeRefundableExpense.fromDoc(d.id, d.data());
    if (exp.isOpen) {
      pendingReturnsTotal += exp.remainingAmount;
    }
  }
  pendingReturnsTotal = roundCashAmount(pendingReturnsTotal);

  final walletsRef = cashWalletsDocRef(db);
  final configRef = safeConfigDocRef(db);
  final opsCol = cashOperationsColRef(db);
  final dailyOpRef = opsCol.doc();
  final reportRef = cashClosingReportsColRef(db).doc();
  final String groupId = dailyOpRef.id;
  final String dateKey = formatCashDateKey(DateTime.now());

  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    final configSnap = await tx.get(configRef);
    final state = CashWalletsState.fromDoc(snap.data());
    final safeConfig = SafeConfigState.fromDoc(configSnap.data());

    final double dailyBefore = state.dailyCash;
    if (dailyBefore < -0.009) {
      throw const CashWalletException(
        'Остаток Общей кассы отрицательный — сначала выровняйте баланс.',
      );
    }

    final double requestedTotal = roundCashAmount(safeToSafe + safeWithdrawn);
    if (dailyBefore <= 0.009) {
      if (requestedTotal > 0.009) {
        throw const CashWalletException(
          'Недостаточно средств: доступно 0 TMT',
        );
      }
    } else {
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
    }

    final double safeBefore = state.safeCash;
    final double safeAfter = roundCashAmount(safeBefore + safeToSafe);

    final nextState = state.copyWith(
      dailyCash: 0.0,
      dailyShiftIncome: 0.0,
      dailyShiftExpense: 0.0,
      safeCash: safeAfter,
    );

    final breakdown = <String, dynamic>{
      'total': dailyBefore,
      'to_safe': safeToSafe,
      'withdrawn': safeWithdrawn,
      'personal_expenses': safeWithdrawn,
    };

    final parts = <String>[];
    if (safeToSafe > 0) parts.add('в Сейф: ${formatCashAmount(safeToSafe)} TMT');
    if (safeWithdrawn > 0) {
      parts.add('Личные расходы: ${formatCashAmount(safeWithdrawn)} TMT');
    }
    if (parts.isEmpty) {
      parts.add('0 TMT');
    }
    final String userNote = comment.trim();
    final String fullComment =
        'Закрытие кассы (${parts.join(' • ')})${userNote.isNotEmpty ? ' — $userNote' : ''}';

    final String actorPhone = staffPhone.trim();
    final String actorName =
        staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';

    // Снимок смены Общей кассы и Сейфа для Z-отчёта
    final generalShift = computeGeneralCashShiftBreakdown(
      wallets: state,
      sortedOps: sortedOps,
    );
    final safeShift = computeSafeShiftBreakdown(
      sortedOps: sortedOps,
      shiftStartAt: generalShift.shiftStartAt,
      closingToSafeAmount: safeToSafe,
      closingByName: actorName,
      closingComment: userNote,
    );
    final double envelopesAfter = safeConfig.totalEnvelopesReserved;
    final double safeAvailableAfter =
        roundCashAmount(safeAfter - envelopesAfter);

    tx.set(
      walletsRef,
      nextState.toFirestoreMap(
        updatedBy: actorPhone,
        dailySettledAtOverride: FieldValue.serverTimestamp(),
      ),
    );

    // 1. Закрытие / обнуление Дневной кассы
    tx.set(dailyOpRef, {
      'type': CashOperationType.encashment,
      'wallet': CashWalletType.dailyCash,
      'wallet_label': CashWalletType.label(CashWalletType.dailyCash),
      'payment_method': CashPaymentMethod.cash,
      'direction': 'out',
      'amount': dailyBefore,
      'delta': dailyBefore > 0.009 ? -dailyBefore : 0.0,
      'balance_before': dailyBefore,
      'balance_after': 0.0,
      'comment': fullComment,
      'breakdown': breakdown,
      'related_group_id': groupId,
      'closing_report_id': reportRef.id,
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
        'closing_report_id': reportRef.id,
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
      });
    }

    // 3. Полный самодостаточный Z-отчёт в `cash_closing_reports`
    tx.set(reportRef, {
      'closed_at': FieldValue.serverTimestamp(),
      'date_key': dateKey,
      if (generalShift.shiftStartAt != null)
        'shift_start_at': generalShift.shiftStartAt,
      'closed_by_name': actorName,
      'closed_by_phone': actorPhone,
      if (userNote.isNotEmpty) 'comment': userNote,
      'related_group_id': groupId,
      // Блок Общей кассы
      'office_orders_total': generalShift.officeOrdersTotal,
      'office_orders_items': generalShift.officeOrdersItems,
      'manual_income_total': generalShift.manualIncomeTotal,
      'manual_income_items': generalShift.manualIncomeItems,
      'accepted_from_masters_total': generalShift.acceptedFromMastersTotal,
      'accepted_from_masters_items': generalShift.acceptedFromMastersItems,
      'debt_payments_total': generalShift.debtPaymentsTotal,
      'debt_payments_items': generalShift.debtPaymentsItems,
      'taken_from_safe_total': generalShift.takenFromSafeTotal,
      'taken_from_safe_items': generalShift.takenFromSafeItems,
      'expenses_total': generalShift.generalExpensesTotal,
      'expenses_items': generalShift.generalExpensesItems,
      'issued_to_masters_total': generalShift.issuedToMastersTotal,
      'issued_to_masters_items': generalShift.issuedToMastersItems,
      'sent_to_safe_total': generalShift.sentToSafeTotal,
      'sent_to_safe_items': generalShift.sentToSafeItems,
      'total_before_close': dailyBefore,
      'to_safe_on_close': safeToSafe,
      'to_personal_on_close': safeWithdrawn,
      'left_in_cash_after_close': 0.0,
      // Блок Сейфа за ту же смену
      'safe_incomes_total': safeShift.incomesTotal,
      'safe_incomes_items': safeShift.incomesItems,
      'safe_non_refundable_expenses_total':
          safeShift.nonRefundableExpensesTotal,
      'safe_non_refundable_expenses_items':
          safeShift.nonRefundableExpensesItems,
      'safe_refundable_expenses_total': safeShift.refundableExpensesTotal,
      'safe_refundable_expenses_items': safeShift.refundableExpensesItems,
      'safe_envelope_spends_total': safeShift.envelopeSpendsTotal,
      'safe_envelope_spends_items': safeShift.envelopeSpendsItems,
      'safe_bill_payments_total': safeShift.billPaymentsTotal,
      'safe_bill_payments_items': safeShift.billPaymentsItems,
      // Итог в Сейфе на момент закрытия
      'safe_balance_after': safeAfter,
      'safe_envelopes_after': envelopesAfter,
      'safe_available_after': safeAvailableAfter,
      'safe_pending_returns_after': pendingReturnsTotal,
    });
  });

  return reportRef.id;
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

// ============================================================================
// УМНЫЙ СЕЙФ (Этап 5.10): ВОЗВРАТНЫЕ РАСХОДЫ, КОНВЕРТЫ, ОБЯЗАТЕЛЬНЫЕ ПЛАТЕЖИ
// ============================================================================

const List<String> _ruMonthsNominative = [
  'Январь',
  'Февраль',
  'Март',
  'Апрель',
  'Май',
  'Июнь',
  'Июль',
  'Август',
  'Сентябрь',
  'Октябрь',
  'Ноябрь',
  'Декабрь',
];

const List<String> _ruMonthsGenitive = [
  'января',
  'февраля',
  'марта',
  'апреля',
  'мая',
  'июня',
  'июля',
  'августа',
  'сентября',
  'октября',
  'ноября',
  'декабря',
];

const List<String> _ruWeekdaysCapitalized = [
  'Понедельник',
  'Вторник',
  'Среда',
  'Четверг',
  'Пятница',
  'Суббота',
  'Воскресенье',
];

/// Возвращает ключ месяца формата `YYYY-MM` (например, `2026-12`).
String formatSafeMonthKey(DateTime dt) =>
    '${dt.year}-${dt.month.toString().padLeft(2, '0')}';

/// Превращает `YYYY-MM` в читаемую русскую подпись (`Декабрь 2026`).
String formatSafeMonthKeyLabel(String monthKey) {
  final parts = monthKey.trim().split('-');
  if (parts.length == 2) {
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    if (year != null && month != null && month >= 1 && month <= 12) {
      return '${_ruMonthsNominative[month - 1]} $year';
    }
  }
  return monthKey;
}

/// Заголовок дня для ленты операций (как в чате):
/// `Сегодня, 28 декабря — Понедельник` / `27 декабря — Воскресенье`.
String formatCashHistoryDayHeader(DateTime day, {DateTime? now}) {
  final ref = now ?? DateTime.now();
  final bool isToday =
      day.year == ref.year && day.month == ref.month && day.day == ref.day;
  final String monthName = _ruMonthsGenitive[day.month - 1];
  final String weekday = _ruWeekdaysCapitalized[day.weekday - 1];
  if (isToday) {
    return 'Сегодня, ${day.day} $monthName — $weekday';
  }
  if (day.year != ref.year) {
    return '${day.day} $monthName ${day.year} — $weekday';
  }
  return '${day.day} $monthName — $weekday';
}

bool isTimestampInCalendarMonth(Timestamp? ts, DateTime ref) {
  if (ts == null) return false;
  final dt = ts.toDate();
  return dt.year == ref.year && dt.month == ref.month;
}

DocumentReference<Map<String, dynamic>> safeConfigDocRef(
  FirebaseFirestore db,
) =>
    db.collection('settings').doc('safe_config');

CollectionReference<Map<String, dynamic>> safeRefundableExpensesColRef(
  FirebaseFirestore db,
) =>
    db.collection('safe_refundable_expenses');

CollectionReference<Map<String, dynamic>> safeMonthlyBillsColRef(
  FirebaseFirestore db,
) =>
    db.collection('safe_monthly_bills');

/// Статус возвратного расхода из Сейфа.
class SafeRefundableStatus {
  static const String open = 'open';
  static const String returned = 'returned';
}

/// Статус помесячной записи обязательного платежа.
class SafeMonthlyBillStatus {
  static const String unpaid = 'unpaid';
  static const String paidCash = 'paid_cash';
  static const String paidNonCash = 'paid_non_cash';
}

/// Возвратный расход из Сейфа (`safe_refundable_expenses/{id}`).
class SafeRefundableExpense {
  final String id;
  final double amount;
  final double returnedAmount;
  final String comment;
  final String status;
  final String? sourceOperationId;
  final String? linkedOrderId;
  final String? linkedOrderNumber;
  final String? recipientLabel;
  final String? postponedShiftMarker;
  final bool closedAsCashless;
  final bool closedAsIrrevocable;
  final String createdByPhone;
  final String createdByName;
  final Timestamp? createdAt;
  final Timestamp? returnedAt;

  const SafeRefundableExpense({
    required this.id,
    required this.amount,
    required this.returnedAmount,
    required this.comment,
    required this.status,
    this.sourceOperationId,
    this.linkedOrderId,
    this.linkedOrderNumber,
    this.recipientLabel,
    this.postponedShiftMarker,
    this.closedAsCashless = false,
    this.closedAsIrrevocable = false,
    required this.createdByPhone,
    required this.createdByName,
    this.createdAt,
    this.returnedAt,
  });

  double get remainingAmount {
    final rem = roundCashAmount(amount - returnedAmount);
    return rem > 0.009 ? rem : 0.0;
  }

  bool get isOpen =>
      status == SafeRefundableStatus.open && remainingAmount > 0.009;

  bool get hasLinkedOrder =>
      linkedOrderId != null && linkedOrderId!.trim().isNotEmpty;

  bool isPostponedForShift(String shiftMarker) =>
      postponedShiftMarker != null &&
      postponedShiftMarker!.isNotEmpty &&
      postponedShiftMarker == shiftMarker;

  factory SafeRefundableExpense.fromDoc(String id, Map<String, dynamic> data) {
    final amt = roundCashAmount(parseOrderAmount(data['amount']));
    final ret = roundCashAmount(parseOrderAmount(data['returned_amount']));
    final rawStatus = (data['status'] ?? SafeRefundableStatus.open).toString();
    final rawLinkedId = (data['linked_order_id'] ?? '').toString().trim();
    final rawLinkedNum = (data['linked_order_number'] ?? '').toString().trim();
    final rawRecipient = (data['recipient_label'] ?? '').toString().trim();
    final rawPostponed =
        (data['postponed_shift_marker'] ?? '').toString().trim();
    return SafeRefundableExpense(
      id: id,
      amount: amt > 0 ? amt : 0.0,
      returnedAmount: ret > 0 ? ret : 0.0,
      comment: (data['comment'] ?? '').toString().trim(),
      status: rawStatus,
      sourceOperationId: data['source_operation_id']?.toString(),
      linkedOrderId: rawLinkedId.isNotEmpty ? rawLinkedId : null,
      linkedOrderNumber: rawLinkedNum.isNotEmpty ? rawLinkedNum : null,
      recipientLabel: rawRecipient.isNotEmpty ? rawRecipient : null,
      postponedShiftMarker: rawPostponed.isNotEmpty ? rawPostponed : null,
      closedAsCashless: data['closed_as_cashless'] == true,
      closedAsIrrevocable: data['closed_as_irrevocable'] == true ||
          data['closed_as_cashless'] == true,
      createdByPhone: (data['created_by_phone'] ?? '').toString().trim(),
      createdByName: (data['created_by_name'] ?? 'Сотрудник').toString().trim(),
      createdAt: data['created_at'] is Timestamp
          ? data['created_at'] as Timestamp
          : null,
      returnedAt: data['returned_at'] is Timestamp
          ? data['returned_at'] as Timestamp
          : null,
    );
  }
}

/// Детерминированный ID персонального зарплатного конверта сотрудника.
String salaryEnvelopeIdForPhone(String phone) {
  final norm = normalizeCashMasterPhone(phone);
  return 'salary_$norm';
}

/// Извлекает нормализованный телефон сотрудника из зарплатного конверта.
String extractSalaryEnvelopeEmployeePhone(SafeEnvelope envelope) {
  final fromField = normalizeCashMasterPhone(envelope.employeePhone ?? '');
  if (fromField.isNotEmpty) return fromField;
  if (envelope.id.startsWith('salary_')) {
    return normalizeCashMasterPhone(envelope.id.substring('salary_'.length));
  }
  return '';
}

/// Извлекает отображаемое имя сотрудника из названия зарплатного конверта.
String extractSalaryEnvelopeEmployeeName(SafeEnvelope envelope) {
  final raw = envelope.title.trim();
  const prefix = 'Зарплата • ';
  if (raw.startsWith(prefix)) {
    final stripped = raw.substring(prefix.length).trim();
    if (stripped.isNotEmpty) return stripped;
  }
  final phone = extractSalaryEnvelopeEmployeePhone(envelope);
  return raw.isNotEmpty ? raw : (phone.isNotEmpty ? phone : 'Сотрудник');
}

/// Ручной или зарплатный накопительный конверт в Сейфе (`settings/safe_config.envelopes[id]`).
class SafeEnvelope {
  final String id;
  final String title;
  final double reservedAmount;
  final double? targetAmount;
  final bool isSalaryEnvelope;
  final String? employeePhone;
  final Timestamp? createdAt;
  final Timestamp? updatedAt;

  const SafeEnvelope({
    required this.id,
    required this.title,
    required this.reservedAmount,
    this.targetAmount,
    this.isSalaryEnvelope = false,
    this.employeePhone,
    this.createdAt,
    this.updatedAt,
  });

  factory SafeEnvelope.fromMap(String id, Map<String, dynamic> data) {
    final reserved = roundCashAmount(parseOrderAmount(data['reserved_amount']));
    final rawTarget = data['target_amount'];
    final double? parsedTarget = rawTarget != null
        ? roundCashAmount(parseOrderAmount(rawTarget))
        : null;
    final rawEmpPhone = (data['employee_phone'] ?? '').toString().trim();
    return SafeEnvelope(
      id: id,
      title: (data['title'] ?? 'Конверт').toString().trim(),
      reservedAmount: reserved > 0 ? reserved : 0.0,
      targetAmount:
          (parsedTarget != null && parsedTarget > 0.009) ? parsedTarget : null,
      isSalaryEnvelope:
          data['is_salary_envelope'] == true || id.startsWith('salary_'),
      employeePhone: rawEmpPhone.isNotEmpty
          ? normalizeCashMasterPhone(rawEmpPhone)
          : null,
      createdAt: data['created_at'] is Timestamp
          ? data['created_at'] as Timestamp
          : null,
      updatedAt: data['updated_at'] is Timestamp
          ? data['updated_at'] as Timestamp
          : null,
    );
  }

  SafeEnvelope copyWith({
    String? title,
    double? reservedAmount,
    double? targetAmount,
    bool clearTarget = false,
    bool? isSalaryEnvelope,
    String? employeePhone,
    Timestamp? updatedAt,
  }) {
    return SafeEnvelope(
      id: id,
      title: title ?? this.title,
      reservedAmount: roundCashAmount(reservedAmount ?? this.reservedAmount),
      targetAmount:
          clearTarget ? null : (targetAmount ?? this.targetAmount),
      isSalaryEnvelope: isSalaryEnvelope ?? this.isSalaryEnvelope,
      employeePhone: employeePhone ?? this.employeePhone,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toFirestoreMap() {
    return {
      'id': id,
      'title': title.trim(),
      'reserved_amount': roundCashAmount(reservedAmount < 0 ? 0.0 : reservedAmount),
      if (targetAmount != null && targetAmount! > 0.009)
        'target_amount': roundCashAmount(targetAmount!),
      if (isSalaryEnvelope) 'is_salary_envelope': true,
      if (employeePhone != null && employeePhone!.isNotEmpty)
        'employee_phone': employeePhone,
      if (createdAt != null) 'created_at': createdAt,
      'updated_at': updatedAt ?? Timestamp.now(),
    };
  }
}

/// Шаблон обязательного ежемесячного платежа (`settings/safe_config.bill_templates[id]`).
class SafeBillTemplate {
  final String id;
  final String title;
  final double amount;
  final bool isActive;
  final bool defaultNonCash;
  final Timestamp? createdAt;
  final Timestamp? updatedAt;

  const SafeBillTemplate({
    required this.id,
    required this.title,
    required this.amount,
    required this.isActive,
    this.defaultNonCash = false,
    this.createdAt,
    this.updatedAt,
  });

  factory SafeBillTemplate.fromMap(String id, Map<String, dynamic> data) {
    final amt = roundCashAmount(parseOrderAmount(data['amount']));
    return SafeBillTemplate(
      id: id,
      title: (data['title'] ?? 'Платёж').toString().trim(),
      amount: amt > 0 ? amt : 0.0,
      isActive: data['is_active'] != false,
      defaultNonCash: data['default_non_cash'] == true,
      createdAt: data['created_at'] is Timestamp
          ? data['created_at'] as Timestamp
          : null,
      updatedAt: data['updated_at'] is Timestamp
          ? data['updated_at'] as Timestamp
          : null,
    );
  }

  SafeBillTemplate copyWith({
    String? title,
    double? amount,
    bool? isActive,
    bool? defaultNonCash,
    Timestamp? updatedAt,
  }) {
    return SafeBillTemplate(
      id: id,
      title: title ?? this.title,
      amount: roundCashAmount(amount ?? this.amount),
      isActive: isActive ?? this.isActive,
      defaultNonCash: defaultNonCash ?? this.defaultNonCash,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toFirestoreMap() {
    return {
      'id': id,
      'title': title.trim(),
      'amount': roundCashAmount(amount < 0 ? 0.0 : amount),
      'is_active': isActive,
      'default_non_cash': defaultNonCash,
      if (createdAt != null) 'created_at': createdAt,
      'updated_at': updatedAt ?? Timestamp.now(),
    };
  }
}

/// Единая конфигурация Умного Сейфа (`settings/safe_config`).
class SafeConfigState {
  final Map<String, SafeEnvelope> envelopesById;
  final Map<String, SafeBillTemplate> billTemplatesById;

  const SafeConfigState({
    required this.envelopesById,
    required this.billTemplatesById,
  });

  factory SafeConfigState.empty() => const SafeConfigState(
        envelopesById: <String, SafeEnvelope>{},
        billTemplatesById: <String, SafeBillTemplate>{},
      );

  factory SafeConfigState.fromDoc(Map<String, dynamic>? data) {
    if (data == null) return SafeConfigState.empty();

    final Map<String, SafeEnvelope> envs = {};
    final rawEnvs = data['envelopes'];
    if (rawEnvs is Map) {
      rawEnvs.forEach((key, val) {
        final id = key.toString().trim();
        if (id.isNotEmpty && val is Map) {
          envs[id] = SafeEnvelope.fromMap(id, Map<String, dynamic>.from(val));
        }
      });
    }

    final Map<String, SafeBillTemplate> tmpls = {};
    final rawTmpls = data['bill_templates'];
    if (rawTmpls is Map) {
      rawTmpls.forEach((key, val) {
        final id = key.toString().trim();
        if (id.isNotEmpty && val is Map) {
          tmpls[id] =
              SafeBillTemplate.fromMap(id, Map<String, dynamic>.from(val));
        }
      });
    }

    return SafeConfigState(
      envelopesById: envs,
      billTemplatesById: tmpls,
    );
  }

  List<SafeEnvelope> get envelopes {
    final list = envelopesById.values.toList();
    list.sort((a, b) {
      final aMs = a.createdAt?.millisecondsSinceEpoch ?? 0;
      final bMs = b.createdAt?.millisecondsSinceEpoch ?? 0;
      if (aMs != bMs) return aMs.compareTo(bMs);
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    return list;
  }

  List<SafeBillTemplate> get billTemplates {
    final list = billTemplatesById.values.toList();
    list.sort((a, b) {
      if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
      final aMs = a.createdAt?.millisecondsSinceEpoch ?? 0;
      final bMs = b.createdAt?.millisecondsSinceEpoch ?? 0;
      if (aMs != bMs) return aMs.compareTo(bMs);
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    return list;
  }

  double get totalEnvelopesReserved {
    double sum = 0.0;
    for (final e in envelopesById.values) {
      sum += e.reservedAmount;
    }
    return roundCashAmount(sum);
  }

  Map<String, dynamic> toFirestoreMap({required String updatedBy}) {
    return {
      'envelopes': envelopesById.map((k, v) => MapEntry(k, v.toFirestoreMap())),
      'bill_templates':
          billTemplatesById.map((k, v) => MapEntry(k, v.toFirestoreMap())),
      'updated_by': updatedBy,
      'updated_at': FieldValue.serverTimestamp(),
    };
  }
}

/// Конкретная помесячная запись обязательного платежа (`safe_monthly_bills/{templateId}_{YYYY-MM}`).
class SafeMonthlyBill {
  final String id;
  final String templateId;
  final String title;
  final String monthKey;
  final double amount;
  final String status;
  final double plannedNonCashAmount;
  final Timestamp? paidAt;
  final double? paidAmount;
  final List<Map<String, dynamic>> payments;
  final String? paidByPhone;
  final String? paidByName;
  final String? cashOperationId;
  final Timestamp? createdAt;

  const SafeMonthlyBill({
    required this.id,
    required this.templateId,
    required this.title,
    required this.monthKey,
    required this.amount,
    required this.status,
    this.plannedNonCashAmount = 0.0,
    this.paidAt,
    this.paidAmount,
    this.payments = const [],
    this.paidByPhone,
    this.paidByName,
    this.cashOperationId,
    this.createdAt,
  });

  bool get isUnpaid => status == SafeMonthlyBillStatus.unpaid;
  bool get isPaidCash => status == SafeMonthlyBillStatus.paidCash;
  bool get isPaidNonCash => status == SafeMonthlyBillStatus.paidNonCash;

  /// Суммарно внесённая оплата по счёту (учитывает частичные взносы).
  double get paidTotal {
    if (paidAmount != null && paidAmount! > 0.009) {
      return roundCashAmount(paidAmount!);
    }
    if (!isUnpaid) return amount;
    return 0.0;
  }

  /// Остаток к оплате по счёту (0 для закрытых счетов).
  double get remainingAmount {
    if (!isUnpaid) return 0.0;
    final rem = roundCashAmount(amount - paidTotal);
    return rem > 0.009 ? rem : 0.0;
  }

  /// Запланированная сумма к оплате перечислением (безналом),
  /// всегда в пределах `0 .. remainingAmount`.
  double get effectivePlannedNonCash {
    if (!isUnpaid) return 0.0;
    final double rem = remainingAmount;
    if (rem <= 0.009) return 0.0;
    final double raw = roundCashAmount(plannedNonCashAmount);
    if (raw <= 0.009) return 0.0;
    return raw >= rem - 0.009 ? rem : raw;
  }

  /// Реальная нагрузка на наличный Сейф по этому счёту (`max(0, remaining - plannedNonCash)`).
  double get cashRemainingAmount {
    if (!isUnpaid) return 0.0;
    final double cashRem =
        roundCashAmount(remainingAmount - effectivePlannedNonCash);
    return cashRem > 0.009 ? cashRem : 0.0;
  }

  bool get hasPlannedNonCash => effectivePlannedNonCash > 0.009;

  /// Счёт частично оплачен, но ещё не закрыт полностью.
  bool get isPartiallyPaid =>
      isUnpaid && paidTotal > 0.009 && remainingAmount > 0.009;

  double get effectivePaidAmount => paidTotal > 0.009 ? paidTotal : amount;

  double get paidCashTotal {
    if (payments.isNotEmpty) {
      double sum = 0.0;
      for (final p in payments) {
        if ((p['method'] ?? '').toString() == 'cash') {
          sum += parseOrderAmount(p['amount']);
        }
      }
      return roundCashAmount(sum);
    }
    return isPaidCash ? effectivePaidAmount : 0.0;
  }

  double get paidNonCashTotal {
    if (payments.isNotEmpty) {
      double sum = 0.0;
      for (final p in payments) {
        if ((p['method'] ?? '').toString() != 'cash') {
          sum += parseOrderAmount(p['amount']);
        }
      }
      return roundCashAmount(sum);
    }
    return isPaidNonCash ? effectivePaidAmount : 0.0;
  }

  bool get isMixedPayment =>
      paidCashTotal > 0.009 && paidNonCashTotal > 0.009;

  factory SafeMonthlyBill.fromDoc(String id, Map<String, dynamic> data) {
    final amt = roundCashAmount(parseOrderAmount(data['amount']));
    final rawPlanned = roundCashAmount(
      parseOrderAmount(data['planned_non_cash_amount']),
    );
    final rawPaidAmt = data['paid_amount'];
    final double? pAmt = rawPaidAmt != null
        ? roundCashAmount(parseOrderAmount(rawPaidAmt))
        : null;
    final List<Map<String, dynamic>> parsedPayments = [];
    final rawPayments = data['payments'];
    if (rawPayments is List) {
      for (final item in rawPayments) {
        if (item is Map) {
          parsedPayments.add(Map<String, dynamic>.from(item));
        }
      }
    }
    return SafeMonthlyBill(
      id: id,
      templateId: (data['template_id'] ?? '').toString().trim(),
      title: (data['title'] ?? 'Обязательный платёж').toString().trim(),
      monthKey: (data['month_key'] ?? '').toString().trim(),
      amount: amt > 0 ? amt : 0.0,
      status: (data['status'] ?? SafeMonthlyBillStatus.unpaid).toString(),
      plannedNonCashAmount: rawPlanned > 0.009 ? rawPlanned : 0.0,
      paidAt:
          data['paid_at'] is Timestamp ? data['paid_at'] as Timestamp : null,
      paidAmount: pAmt,
      payments: parsedPayments,
      paidByPhone: data['paid_by_phone']?.toString(),
      paidByName: data['paid_by_name']?.toString(),
      cashOperationId: data['cash_operation_id']?.toString(),
      createdAt: data['created_at'] is Timestamp
          ? data['created_at'] as Timestamp
          : null,
    );
  }
}

/// Возвратный расход из Сейфа:
/// вычитается ТОЛЬКО из оборотных средств `safe_cash`,
/// создаёт открытый документ в `safe_refundable_expenses` (с необязательной привязкой к заказу)
/// и запись в `cash_operations`.
Future<void> recordSafeRefundableExpense({
  required FirebaseFirestore db,
  required double amount,
  required String comment,
  required String staffPhone,
  required String staffName,
  String? linkedOrderId,
  String? linkedOrderNumber,
}) async {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите корректную сумму больше 0 TMT.');
  }
  final String cleanComment = comment.trim();
  if (cleanComment.isEmpty) {
    throw const CashWalletException('Укажите комментарий к возвратному расходу.');
  }

  final String cleanOrderId = (linkedOrderId ?? '').trim();
  final String cleanOrderNum = (linkedOrderNumber ?? '').trim();

  final walletsRef = cashWalletsDocRef(db);
  final opRef = cashOperationsColRef(db).doc();
  final refundRef = safeRefundableExpensesColRef(db).doc();
  final String actorPhone = staffPhone.trim();
  final String actorName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';

  await db.runTransaction((tx) async {
    final snap = await tx.get(walletsRef);
    final state = CashWalletsState.fromDoc(snap.data());
    final double before = state.safeCash;
    final double available = before > 0 ? before : 0.0;
    if (safeAmount > available + 0.009) {
      throw CashWalletException(
        'Недостаточно средств в Сейфе: доступно ${formatCashAmount(available)} TMT',
      );
    }

    double after = roundCashAmount(before - safeAmount);
    if (after < 0) after = 0.0;
    final nextState = state.copyWith(safeCash: after);

    tx.set(walletsRef, nextState.toFirestoreMap(updatedBy: actorPhone));

    tx.set(opRef, {
      'type': CashOperationType.safeRefundableExpense,
      'wallet': CashWalletType.safeCash,
      'wallet_label': CashWalletType.label(CashWalletType.safeCash),
      'payment_method': CashPaymentMethod.cash,
      'direction': 'out',
      'amount': safeAmount,
      'delta': -safeAmount,
      'balance_before': before,
      'balance_after': after,
      'is_refundable': true,
      'refundable_expense_id': refundRef.id,
      if (cleanOrderId.isNotEmpty) 'order_id': cleanOrderId,
      if (cleanOrderNum.isNotEmpty) 'order_number_label': cleanOrderNum,
      'comment': 'Возвратный расход: $cleanComment',
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });

    tx.set(refundRef, {
      'amount': safeAmount,
      'returned_amount': 0.0,
      'comment': cleanComment,
      'status': SafeRefundableStatus.open,
      'source_operation_id': opRef.id,
      if (cleanOrderId.isNotEmpty) 'linked_order_id': cleanOrderId,
      if (cleanOrderNum.isNotEmpty) 'linked_order_number': cleanOrderNum,
      'returns_history': <Map<String, dynamic>>[],
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
      'updated_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Откладывает открытый возврат в Сейф для ТЕКУЩЕЙ смены (`postponed_shift_marker`):
/// снимает блокировку закрытия для этой смены, но запись остаётся открытой в Сейфе
/// и снова появится в следующей смене после закрытия Общей кассы.
Future<void> postponeSafeRefundableExpense({
  required FirebaseFirestore db,
  required String expenseId,
  required String shiftMarker,
  required String staffPhone,
}) async {
  final refundRef = safeRefundableExpensesColRef(db).doc(expenseId);
  await db.runTransaction((tx) async {
    final snap = await tx.get(refundRef);
    if (!snap.exists || snap.data() == null) {
      throw const CashWalletException('Запись возврата не найдена.');
    }
    final exp = SafeRefundableExpense.fromDoc(expenseId, snap.data()!);
    if (!exp.isOpen) {
      throw const CashWalletException('Эта запись возврата уже закрыта.');
    }
    tx.update(refundRef, {
      'postponed_shift_marker': shiftMarker,
      'postponed_by': staffPhone.trim(),
      'postponed_at': FieldValue.serverTimestamp(),
      'updated_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Закрывает открытый возвратный расход как безвозвратный / безнал
/// (без перевода наличных в Сейф и без изменения Общей кассы).
Future<void> closeSafeRefundableAsIrrevocable({
  required FirebaseFirestore db,
  required String expenseId,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final walletsRef = cashWalletsDocRef(db);
  final refundRef = safeRefundableExpensesColRef(db).doc(expenseId);
  final opRef = cashOperationsColRef(db).doc();
  final String actorPhone = staffPhone.trim();
  final String actorName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';
  final String userNote = comment.trim();

  await db.runTransaction((tx) async {
    final walletsSnap = await tx.get(walletsRef);
    final refundSnap = await tx.get(refundRef);

    if (!refundSnap.exists || refundSnap.data() == null) {
      throw const CashWalletException('Возвратный расход не найден.');
    }

    final expense = SafeRefundableExpense.fromDoc(expenseId, refundSnap.data()!);
    if (!expense.isOpen) {
      throw const CashWalletException('Этот возвратный расход уже закрыт.');
    }

    final double remaining = expense.remainingAmount;
    final state = CashWalletsState.fromDoc(walletsSnap.data());
    final rawHistory = refundSnap.data()!['returns_history'];
    final List<dynamic> history =
        rawHistory is List ? List<dynamic>.from(rawHistory) : <dynamic>[];
    history.add({
      'amount': remaining,
      'source': 'irrevocable_close',
      if (userNote.isNotEmpty) 'comment': userNote,
      'by_phone': actorPhone,
      'by_name': actorName,
      'returned_at': Timestamp.now(),
    });

    final String baseDesc = expense.comment.isNotEmpty
        ? expense.comment
        : 'возвратный расход';
    final String noteSuffix = userNote.isNotEmpty ? ' • $userNote' : '';

    tx.update(refundRef, {
      'returned_amount': expense.amount,
      'status': SafeRefundableStatus.returned,
      'closed_as_cashless': true,
      'closed_as_irrevocable': true,
      'returned_at': FieldValue.serverTimestamp(),
      'returns_history': history,
      'updated_at': FieldValue.serverTimestamp(),
    });

    tx.set(opRef, {
      'type': CashOperationType.safeRefundReturn,
      'wallet': CashWalletType.safeCash,
      'wallet_label': CashWalletType.label(CashWalletType.safeCash),
      'payment_method': CashPaymentMethod.transfer,
      'direction': 'in',
      'amount': remaining,
      'delta': 0.0,
      'balance_before': state.safeCash,
      'balance_after': state.safeCash,
      'return_source': 'irrevocable_close',
      'refundable_expense_id': expenseId,
      if (expense.linkedOrderId != null) 'order_id': expense.linkedOrderId,
      if (expense.linkedOrderNumber != null)
        'order_number_label': expense.linkedOrderNumber,
      'comment':
          'Закрыт как безвозвратный без перевода наличных ($baseDesc)$noteSuffix',
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Закрывает открытый возвратный расход как оплаченный безналом:
/// помечает его закрытым и убирает из «Ожидают возврата»,
/// НЕ добавляя физические наличные в Сейф и НЕ трогая Общую кассу.
Future<void> closeSafeRefundableAsCashless({
  required FirebaseFirestore db,
  required String expenseId,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final walletsRef = cashWalletsDocRef(db);
  final refundRef = safeRefundableExpensesColRef(db).doc(expenseId);
  final opRef = cashOperationsColRef(db).doc();
  final String actorPhone = staffPhone.trim();
  final String actorName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';
  final String userNote = comment.trim();

  await db.runTransaction((tx) async {
    final walletsSnap = await tx.get(walletsRef);
    final refundSnap = await tx.get(refundRef);

    if (!refundSnap.exists || refundSnap.data() == null) {
      throw const CashWalletException('Возвратный расход не найден.');
    }

    final expense = SafeRefundableExpense.fromDoc(expenseId, refundSnap.data()!);
    if (!expense.isOpen) {
      throw const CashWalletException('Этот возвратный расход уже закрыт.');
    }

    final double remaining = expense.remainingAmount;
    final state = CashWalletsState.fromDoc(walletsSnap.data());
    final rawHistory = refundSnap.data()!['returns_history'];
    final List<dynamic> history =
        rawHistory is List ? List<dynamic>.from(rawHistory) : <dynamic>[];
    history.add({
      'amount': remaining,
      'source': 'cashless_close',
      if (userNote.isNotEmpty) 'comment': userNote,
      'by_phone': actorPhone,
      'by_name': actorName,
      'returned_at': Timestamp.now(),
    });

    final String baseDesc = expense.comment.isNotEmpty
        ? expense.comment
        : 'возвратный расход';
    final String noteSuffix = userNote.isNotEmpty ? ' • $userNote' : '';

    tx.update(refundRef, {
      'returned_amount': expense.amount,
      'status': SafeRefundableStatus.returned,
      'closed_as_cashless': true,
      'returned_at': FieldValue.serverTimestamp(),
      'returns_history': history,
      'updated_at': FieldValue.serverTimestamp(),
    });

    tx.set(opRef, {
      'type': CashOperationType.safeRefundReturn,
      'wallet': CashWalletType.safeCash,
      'wallet_label': CashWalletType.label(CashWalletType.safeCash),
      'payment_method': CashPaymentMethod.transfer,
      'direction': 'in',
      'amount': remaining,
      'delta': 0.0,
      'balance_before': state.safeCash,
      'balance_after': state.safeCash,
      'return_source': 'cashless_close',
      'refundable_expense_id': expenseId,
      if (expense.linkedOrderId != null) 'order_id': expense.linkedOrderId,
      if (expense.linkedOrderNumber != null)
        'order_number_label': expense.linkedOrderNumber,
      'comment':
          'Закрыт как безнал без наличных ($baseDesc)$noteSuffix',
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Возврат средств по открытому возвратному расходу (полный или частичный).
/// - `fromDailyCash == true`: списывает из Общей кассы (с проверкой на минус) и прибавляет в Физический Сейф.
/// - `fromDailyCash == false`: напрямую прибавляет в Физический Сейф (Общую кассу не трогает).
Future<void> returnSafeRefundableExpense({
  required FirebaseFirestore db,
  required String expenseId,
  required double amount,
  required bool fromDailyCash,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите сумму возврата больше 0 TMT.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final refundRef = safeRefundableExpensesColRef(db).doc(expenseId);
  final opsCol = cashOperationsColRef(db);
  final safeOpRef = opsCol.doc();
  final dailyOpRef = fromDailyCash ? opsCol.doc() : null;
  final String? groupId = fromDailyCash ? safeOpRef.id : null;
  final String actorPhone = staffPhone.trim();
  final String actorName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';
  final String userNote = comment.trim();

  await db.runTransaction((tx) async {
    // 1. Все чтения строго ДО записей
    final walletsSnap = await tx.get(walletsRef);
    final refundSnap = await tx.get(refundRef);

    if (!refundSnap.exists || refundSnap.data() == null) {
      throw const CashWalletException('Возвратный расход не найден.');
    }

    final expense = SafeRefundableExpense.fromDoc(expenseId, refundSnap.data()!);
    if (!expense.isOpen) {
      throw const CashWalletException('Этот возвратный расход уже полностью возвращён.');
    }

    final double remaining = expense.remainingAmount;
    if (safeAmount > remaining + 0.009) {
      throw CashWalletException(
        'Сумма возврата не может превышать остаток (${formatCashAmount(remaining)} TMT).',
      );
    }

    final state = CashWalletsState.fromDoc(walletsSnap.data());
    final double safeBefore = state.safeCash;
    final double safeAfter = roundCashAmount(safeBefore + safeAmount);

    double dailyBefore = state.dailyCash;
    double dailyAfter = dailyBefore;

    if (fromDailyCash) {
      final double dailyAvailable = dailyBefore > 0 ? dailyBefore : 0.0;
      if (safeAmount > dailyAvailable + 0.009) {
        throw CashWalletException(
          'В Общей кассе недостаточно средств: доступно ${formatCashAmount(dailyAvailable)} TMT',
        );
      }
      dailyAfter = roundCashAmount(dailyBefore - safeAmount);
      if (dailyAfter < 0) dailyAfter = 0.0;
    }

    final nextState = state.copyWith(
      dailyCash: dailyAfter,
      dailyShiftIncome: fromDailyCash
          ? state.effectiveDailyShiftIncome
          : state.dailyShiftIncome,
      dailyShiftExpense: fromDailyCash
          ? roundCashAmount(state.dailyShiftExpense + safeAmount)
          : state.dailyShiftExpense,
      safeCash: safeAfter,
    );

    final double newReturned =
        roundCashAmount(expense.returnedAmount + safeAmount);
    final bool isFullyReturned = newReturned >= expense.amount - 0.009;
    final double clampedReturned =
        isFullyReturned ? expense.amount : newReturned;

    final rawHistory = refundSnap.data()!['returns_history'];
    final List<dynamic> history =
        rawHistory is List ? List<dynamic>.from(rawHistory) : <dynamic>[];
    history.add({
      'amount': safeAmount,
      'source': fromDailyCash ? 'daily_cash' : 'direct',
      if (userNote.isNotEmpty) 'comment': userNote,
      'by_phone': actorPhone,
      'by_name': actorName,
      'operation_id': safeOpRef.id,
      'returned_at': Timestamp.now(),
    });

    final String baseDesc = expense.comment.isNotEmpty
        ? expense.comment
        : 'возвратный расход';
    final String noteSuffix = userNote.isNotEmpty ? ' • $userNote' : '';

    // 2. Атомарные записи
    tx.set(walletsRef, nextState.toFirestoreMap(updatedBy: actorPhone));

    tx.update(refundRef, {
      'returned_amount': clampedReturned,
      'status': isFullyReturned
          ? SafeRefundableStatus.returned
          : SafeRefundableStatus.open,
      if (isFullyReturned) 'returned_at': FieldValue.serverTimestamp(),
      'returns_history': history,
      'updated_at': FieldValue.serverTimestamp(),
    });

    if (fromDailyCash && dailyOpRef != null) {
      tx.set(dailyOpRef, {
        'type': CashOperationType.safeRefundReturn,
        'wallet': CashWalletType.dailyCash,
        'wallet_label': CashWalletType.label(CashWalletType.dailyCash),
        'payment_method': CashPaymentMethod.cash,
        'direction': 'out',
        'amount': safeAmount,
        'delta': -safeAmount,
        'balance_before': dailyBefore,
        'balance_after': dailyAfter,
        'return_source': 'daily_cash',
        'refundable_expense_id': expenseId,
        'related_group_id': groupId,
        'comment': 'Возврат в Сейф ($baseDesc)$noteSuffix',
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
      });
    }

    tx.set(safeOpRef, {
      'type': CashOperationType.safeRefundReturn,
      'wallet': CashWalletType.safeCash,
      'wallet_label': CashWalletType.label(CashWalletType.safeCash),
      'payment_method': CashPaymentMethod.cash,
      'direction': 'in',
      'amount': safeAmount,
      'delta': safeAmount,
      'balance_before': safeBefore,
      'balance_after': safeAfter,
      'return_source': fromDailyCash ? 'daily_cash' : 'direct',
      'refundable_expense_id': expenseId,
      if (groupId != null) 'related_group_id': groupId,
      'comment': fromDailyCash
          ? 'Возврат из Общей кассы ($baseDesc)$noteSuffix'
          : 'Возврат напрямую в Сейф ($baseDesc)$noteSuffix',
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Создание или редактирование конверта в `settings/safe_config`.
Future<String> upsertSafeEnvelope({
  required FirebaseFirestore db,
  String? envelopeId,
  required String title,
  double? targetAmount,
  required String staffPhone,
}) async {
  final String cleanTitle = title.trim();
  if (cleanTitle.isEmpty) {
    throw const CashWalletException('Введите название конверта.');
  }
  final double? cleanTarget = (targetAmount != null && targetAmount > 0.009)
      ? roundCashAmount(targetAmount)
      : null;

  final configRef = safeConfigDocRef(db);
  final String id = (envelopeId != null && envelopeId.trim().isNotEmpty)
      ? envelopeId.trim()
      : 'env_${DateTime.now().microsecondsSinceEpoch}';

  await db.runTransaction((tx) async {
    final snap = await tx.get(configRef);
    final config = SafeConfigState.fromDoc(snap.data());
    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById);
    final existing = updatedEnvs[id];

    updatedEnvs[id] = SafeEnvelope(
      id: id,
      title: cleanTitle,
      reservedAmount: existing?.reservedAmount ?? 0.0,
      targetAmount: cleanTarget,
      isSalaryEnvelope: existing?.isSalaryEnvelope ?? false,
      employeePhone: existing?.employeePhone,
      createdAt: existing?.createdAt ?? Timestamp.now(),
      updatedAt: Timestamp.now(),
    );

    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: config.billTemplatesById,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));
  });

  return id;
}

/// Удаление конверта: бронь автоматически освобождается в общий пул, физический остаток не меняется.
Future<void> deleteSafeEnvelope({
  required FirebaseFirestore db,
  required String envelopeId,
  required String staffPhone,
}) async {
  final configRef = safeConfigDocRef(db);
  await db.runTransaction((tx) async {
    final snap = await tx.get(configRef);
    final config = SafeConfigState.fromDoc(snap.data());
    final existing = config.envelopesById[envelopeId];
    if (existing == null) return;

    DocumentSnapshot<Map<String, dynamic>>? salaryEmpSnap;
    if (existing.isSalaryEnvelope) {
      final empPhone = extractSalaryEnvelopeEmployeePhone(existing);
      if (empPhone.isNotEmpty) {
        salaryEmpSnap = await tx.get(db.collection('employees').doc(empPhone));
      }
    }

    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById)
      ..remove(envelopeId);
    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: config.billTemplatesById,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));
    if (salaryEmpSnap != null && salaryEmpSnap.exists) {
      tx.update(salaryEmpSnap.reference, {
        'salary_envelope_balance': 0.0,
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
  });
}

/// Отложить (забронировать) сумму в конверт строго из доступных средств Сейфа
/// (`available = safeBalance - envelopesTotal`). Физические купюры не списываются.
/// Запрещено, если `available <= 0` (есть заимствование из конвертов).
Future<void> reserveToSafeEnvelope({
  required FirebaseFirestore db,
  required String envelopeId,
  required double amount,
  List<String> openRefundableExpenseIds = const [],
  required String staffPhone,
}) async {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите сумму больше 0 TMT.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final configRef = safeConfigDocRef(db);

  await db.runTransaction((tx) async {
    final walletsSnap = await tx.get(walletsRef);
    final configSnap = await tx.get(configRef);

    final wallets = CashWalletsState.fromDoc(walletsSnap.data());
    final config = SafeConfigState.fromDoc(configSnap.data());
    final envelope = config.envelopesById[envelopeId];
    if (envelope == null) {
      throw const CashWalletException('Конверт не найден.');
    }

    DocumentSnapshot<Map<String, dynamic>>? salaryEmpSnap;
    if (envelope.isSalaryEnvelope) {
      final empPhone = extractSalaryEnvelopeEmployeePhone(envelope);
      if (empPhone.isNotEmpty) {
        salaryEmpSnap = await tx.get(db.collection('employees').doc(empPhone));
      }
    }

    final double available =
        roundCashAmount(wallets.safeCash - config.totalEnvelopesReserved);
    if (available <= 0.009) {
      throw const CashWalletException(
        'В доступных средствах Сейфа нет свободных средств (сначала перекройте заимствование из конвертов).',
      );
    }

    if (safeAmount > available + 0.009) {
      throw CashWalletException(
        'Недостаточно доступных средств в Сейфе: доступно ${formatCashAmount(available)} TMT',
      );
    }

    final double nextReserved =
        roundCashAmount(envelope.reservedAmount + safeAmount);
    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById);
    updatedEnvs[envelopeId] = envelope.copyWith(
      reservedAmount: nextReserved,
      updatedAt: Timestamp.now(),
    );

    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: config.billTemplatesById,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));
    if (salaryEmpSnap != null && salaryEmpSnap.exists) {
      tx.update(salaryEmpSnap.reference, {
        'salary_envelope_balance': nextReserved,
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
  });
}

/// Прямой перевод из Общей кассы в конкретный конверт Сейфа одной транзакцией:
/// - вычитает из Общей кассы (+ обновляет `daily_shift_expense`);
/// - прибавляет в «В наличии» Сейфа (`safe_cash`);
/// - сразу прибавляет в `reserved_amount` выбранного конверта (не уменьшая чужое заимствование);
/// - записывает ровно 1 операцию в `cash_operations`.
Future<void> transferDailyCashToSafeEnvelope({
  required FirebaseFirestore db,
  required String envelopeId,
  required double amount,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите сумму больше 0 TMT.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final configRef = safeConfigDocRef(db);
  final opRef = cashOperationsColRef(db).doc();
  final String actorPhone = staffPhone.trim();
  final String actorName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';
  final String noteSuffix =
      comment.trim().isNotEmpty ? ' • ${comment.trim()}' : '';

  await db.runTransaction((tx) async {
    final walletsSnap = await tx.get(walletsRef);
    final configSnap = await tx.get(configRef);

    final wallets = CashWalletsState.fromDoc(walletsSnap.data());
    final config = SafeConfigState.fromDoc(configSnap.data());
    final envelope = config.envelopesById[envelopeId];
    if (envelope == null) {
      throw const CashWalletException('Конверт не найден.');
    }

    DocumentSnapshot<Map<String, dynamic>>? salaryEmpSnap;
    if (envelope.isSalaryEnvelope) {
      final empPhone = extractSalaryEnvelopeEmployeePhone(envelope);
      if (empPhone.isNotEmpty) {
        salaryEmpSnap = await tx.get(db.collection('employees').doc(empPhone));
      }
    }

    final double dailyBefore = wallets.dailyCash;
    final double dailyAvail = dailyBefore > 0 ? dailyBefore : 0.0;
    if (safeAmount > dailyAvail + 0.009) {
      throw CashWalletException(
        'В Общей кассе недостаточно средств: доступно ${formatCashAmount(dailyAvail)} TMT',
      );
    }

    double dailyAfter = roundCashAmount(dailyBefore - safeAmount);
    if (dailyAfter < 0) dailyAfter = 0.0;
    final double safeBefore = wallets.safeCash;
    final double safeAfter = roundCashAmount(safeBefore + safeAmount);

    final nextWallets = wallets.copyWith(
      dailyCash: dailyAfter,
      dailyShiftIncome: wallets.effectiveDailyShiftIncome,
      dailyShiftExpense:
          roundCashAmount(wallets.dailyShiftExpense + safeAmount),
      safeCash: safeAfter,
    );

    final double nextReserved =
        roundCashAmount(envelope.reservedAmount + safeAmount);
    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById);
    updatedEnvs[envelopeId] = envelope.copyWith(
      reservedAmount: nextReserved,
      updatedAt: Timestamp.now(),
    );
    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: config.billTemplatesById,
    );

    tx.set(walletsRef, nextWallets.toFirestoreMap(updatedBy: actorPhone));
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: actorPhone));
    if (salaryEmpSnap != null && salaryEmpSnap.exists) {
      tx.update(salaryEmpSnap.reference, {
        'salary_envelope_balance': nextReserved,
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
    tx.set(opRef, {
      'type': CashOperationType.safeEnvelopeTransfer,
      'wallet': CashWalletType.dailyCash,
      'wallet_label': 'Общая касса → Сейф (${envelope.title})',
      'to_wallet': CashWalletType.safeCash,
      'envelope_id': envelope.id,
      'envelope_title': envelope.title,
      'payment_method': CashPaymentMethod.cash,
      'direction': 'out',
      'amount': safeAmount,
      'delta': -safeAmount,
      'balance_before': dailyBefore,
      'balance_after': dailyAfter,
      'safe_balance_before': safeBefore,
      'safe_balance_after': safeAfter,
      'comment': 'Перевод в конверт «${envelope.title}»$noteSuffix',
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Перевод начислений сотрудника (за заказы + дневная ставка) в его персональный
/// зарплатный конверт в Сейфе (`salary_{normalized_phone}`) одной транзакцией
/// с записью ровно 1 операции в `cash_operations`.
/// - `fromDailyCash == true`: вычитает из Общей кассы (+ `daily_shift_expense`),
///   прибавляет в «В наличии» Сейфа и в `reserved_amount` конверта «Зарплата • [Имя]».
/// - `fromDailyCash == false`: бронирует напрямую из доступных средств Сейфа
///   (`safeBalance - envelopesTotal >= total`) без изменения физического остатка Сейфа и Общей кассы.
Future<void> transferMasterAccrualToSafeEnvelope({
  required FirebaseFirestore db,
  required String masterPhone,
  required String masterName,
  String? employeeDocId,
  required double ordersCommissionTotal,
  required double dailySalary,
  required List<String> orderIds,
  required bool fromDailyCash,
  required String staffPhone,
  required String staffName,
}) async {
  final String normMasterPhone = normalizeCashMasterPhone(masterPhone);
  if (normMasterPhone.isEmpty) {
    throw const CashWalletException('Не удалось определить телефон сотрудника.');
  }
  final String cleanMasterName =
      masterName.trim().isNotEmpty ? masterName.trim() : normMasterPhone;
  final double safeOrdersTotal =
      roundCashAmount(ordersCommissionTotal > 0 ? ordersCommissionTotal : 0.0);
  final double safeDailySalary =
      roundCashAmount(dailySalary > 0 ? dailySalary : 0.0);
  final double totalAmount =
      roundCashAmount(safeOrdersTotal + safeDailySalary);
  if (totalAmount <= 0.009) {
    throw const CashWalletException('Сумма начисления должна быть больше 0 TMT.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final configRef = safeConfigDocRef(db);
  final opRef = cashOperationsColRef(db).doc();
  final String empDocKey = (employeeDocId != null && employeeDocId.trim().isNotEmpty)
      ? employeeDocId.trim()
      : normMasterPhone;
  final empRef = db.collection('employees').doc(empDocKey);
  final String actorPhone = staffPhone.trim();
  final String actorName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Владелец';
  final uniqueOrderIds = orderIds
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toSet()
      .toList();
  final String envId = salaryEnvelopeIdForPhone(normMasterPhone);
  final String defaultEnvTitle = 'Зарплата • $cleanMasterName';

  await db.runTransaction((tx) async {
    // 1. Все чтения строго ДО записей
    final walletsSnap = await tx.get(walletsRef);
    final configSnap = await tx.get(configRef);
    final empSnap = await tx.get(empRef);

    final List<DocumentReference<Map<String, dynamic>>> validOrderRefs = [];
    final List<String> validOrderIds = [];
    for (final oid in uniqueOrderIds) {
      final oRef = db.collection('orders').doc(oid);
      final oSnap = await tx.get(oRef);
      if (oSnap.exists && oSnap.data() != null) {
        if (oSnap.data()!['commission_transferred'] != true) {
          validOrderRefs.add(oRef);
          validOrderIds.add(oid);
        }
      }
    }

    final wallets = CashWalletsState.fromDoc(walletsSnap.data());
    final config = SafeConfigState.fromDoc(configSnap.data());

    final existingEnv = config.envelopesById[envId];
    final SafeEnvelope targetEnv = existingEnv != null
        ? existingEnv.copyWith(
            title: existingEnv.title.trim().isNotEmpty
                ? existingEnv.title
                : defaultEnvTitle,
            reservedAmount:
                roundCashAmount(existingEnv.reservedAmount + totalAmount),
            isSalaryEnvelope: true,
            employeePhone: normMasterPhone,
            updatedAt: Timestamp.now(),
          )
        : SafeEnvelope(
            id: envId,
            title: defaultEnvTitle,
            reservedAmount: totalAmount,
            isSalaryEnvelope: true,
            employeePhone: normMasterPhone,
            createdAt: Timestamp.now(),
            updatedAt: Timestamp.now(),
          );

    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById)
      ..[envId] = targetEnv;
    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: config.billTemplatesById,
    );

    final String breakdownText =
        'заказы: ${formatCashAmount(safeOrdersTotal)} TMT + ставка: ${formatCashAmount(safeDailySalary)} TMT';

    if (fromDailyCash) {
      final double dailyBefore = wallets.dailyCash;
      final double dailyAvail = dailyBefore > 0 ? dailyBefore : 0.0;
      if (totalAmount > dailyAvail + 0.009) {
        throw CashWalletException(
          'В Общей кассе недостаточно средств: доступно ${formatCashAmount(dailyAvail)} TMT',
        );
      }

      double dailyAfter = roundCashAmount(dailyBefore - totalAmount);
      if (dailyAfter < 0) dailyAfter = 0.0;
      final double safeBefore = wallets.safeCash;
      final double safeAfter = roundCashAmount(safeBefore + totalAmount);

      final nextWallets = wallets.copyWith(
        dailyCash: dailyAfter,
        dailyShiftIncome: wallets.effectiveDailyShiftIncome,
        dailyShiftExpense:
            roundCashAmount(wallets.dailyShiftExpense + totalAmount),
        safeCash: safeAfter,
      );

      tx.set(walletsRef, nextWallets.toFirestoreMap(updatedBy: actorPhone));
      tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: actorPhone));
      tx.set(opRef, {
        'type': CashOperationType.safeEnvelopeTransfer,
        'wallet': CashWalletType.dailyCash,
        'wallet_label': 'Общая касса → Сейф (${targetEnv.title})',
        'to_wallet': CashWalletType.safeCash,
        'envelope_id': envId,
        'envelope_title': targetEnv.title,
        'master_phone': normMasterPhone,
        'master_name': cleanMasterName,
        'is_salary_accrual': true,
        'daily_salary': safeDailySalary,
        'orders_commission_total': safeOrdersTotal,
        'order_ids': validOrderIds,
        'payment_method': CashPaymentMethod.cash,
        'direction': 'out',
        'amount': totalAmount,
        'delta': -totalAmount,
        'balance_before': dailyBefore,
        'balance_after': dailyAfter,
        'safe_balance_before': safeBefore,
        'safe_balance_after': safeAfter,
        'comment':
            'Начисление $cleanMasterName ($breakdownText) → конверт «${targetEnv.title}»',
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
      });
    } else {
      final double safeAvailable =
          roundCashAmount(wallets.safeCash - config.totalEnvelopesReserved);
      if (safeAvailable <= 0.009 || totalAmount > safeAvailable + 0.009) {
        throw CashWalletException(
          'В доступных средствах Сейфа недостаточно средств: доступно ${formatCashAmount(safeAvailable > 0 ? safeAvailable : 0.0)} TMT',
        );
      }

      tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: actorPhone));
      tx.set(opRef, {
        'type': CashOperationType.safeEnvelopeTransfer,
        'wallet': CashWalletType.safeCash,
        'wallet_label': 'Сейф → Конверт (${targetEnv.title})',
        'to_wallet': CashWalletType.safeCash,
        'reserve_only': true,
        'envelope_id': envId,
        'envelope_title': targetEnv.title,
        'master_phone': normMasterPhone,
        'master_name': cleanMasterName,
        'is_salary_accrual': true,
        'daily_salary': safeDailySalary,
        'orders_commission_total': safeOrdersTotal,
        'order_ids': validOrderIds,
        'payment_method': CashPaymentMethod.cash,
        'direction': 'in',
        'amount': totalAmount,
        'delta': 0.0,
        'balance_before': wallets.safeCash,
        'balance_after': wallets.safeCash,
        'comment':
            'Бронь из Сейфа для $cleanMasterName ($breakdownText) → конверт «${targetEnv.title}»',
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
      });
    }

    for (final oRef in validOrderRefs) {
      tx.update(oRef, {
        'commission_transferred': true,
        'commission_pending_transfer_amount': 0.0,
        'commission_transferred_at': FieldValue.serverTimestamp(),
        'commission_transfer_op_id': opRef.id,
        'commission_daily_salary': safeDailySalary,
        'commission_envelope_id': envId,
      });
    }

    if (empSnap.exists) {
      tx.update(empRef, {
        'default_daily_salary': safeDailySalary,
        'salary_envelope_balance': targetEnv.reservedAmount,
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
  });
}

/// Убрать бронь из конверта обратно в общий пул сейфа (физический сейф не меняется).
Future<void> releaseFromSafeEnvelope({
  required FirebaseFirestore db,
  required String envelopeId,
  required double amount,
  required String staffPhone,
}) async {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите сумму больше 0 TMT.');
  }

  final configRef = safeConfigDocRef(db);
  await db.runTransaction((tx) async {
    final configSnap = await tx.get(configRef);
    final config = SafeConfigState.fromDoc(configSnap.data());
    final envelope = config.envelopesById[envelopeId];
    if (envelope == null) {
      throw const CashWalletException('Конверт не найден.');
    }

    DocumentSnapshot<Map<String, dynamic>>? salaryEmpSnap;
    if (envelope.isSalaryEnvelope) {
      final empPhone = extractSalaryEnvelopeEmployeePhone(envelope);
      if (empPhone.isNotEmpty) {
        salaryEmpSnap = await tx.get(db.collection('employees').doc(empPhone));
      }
    }

    if (safeAmount > envelope.reservedAmount + 0.009) {
      throw CashWalletException(
        'В конверте доступно только ${formatCashAmount(envelope.reservedAmount)} TMT',
      );
    }

    double nextReserved = roundCashAmount(envelope.reservedAmount - safeAmount);
    if (nextReserved < 0.01) nextReserved = 0.0;

    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById);
    updatedEnvs[envelopeId] = envelope.copyWith(
      reservedAmount: nextReserved,
      updatedAt: Timestamp.now(),
    );
    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: config.billTemplatesById,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));
    if (salaryEmpSnap != null && salaryEmpSnap.exists) {
      tx.update(salaryEmpSnap.reference, {
        'salary_envelope_balance': nextReserved,
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
  });
}

/// «Выдать / Списать» из конверта: реальный невозвратный расход,
/// атомарно списывает сумму И из конверта, И из физического Сейфа.
Future<void> spendFromSafeEnvelope({
  required FirebaseFirestore db,
  required String envelopeId,
  required double amount,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите сумму больше 0 TMT.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final configRef = safeConfigDocRef(db);
  final opRef = cashOperationsColRef(db).doc();
  final String actorPhone = staffPhone.trim();
  final String actorName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';
  final String note = comment.trim();

  await db.runTransaction((tx) async {
    final walletsSnap = await tx.get(walletsRef);
    final configSnap = await tx.get(configRef);

    final wallets = CashWalletsState.fromDoc(walletsSnap.data());
    final config = SafeConfigState.fromDoc(configSnap.data());
    final envelope = config.envelopesById[envelopeId];
    if (envelope == null) {
      throw const CashWalletException('Конверт не найден.');
    }

    final String salaryEmpPhone = envelope.isSalaryEnvelope
        ? extractSalaryEnvelopeEmployeePhone(envelope)
        : '';
    DocumentSnapshot<Map<String, dynamic>>? salaryEmpSnap;
    if (salaryEmpPhone.isNotEmpty) {
      salaryEmpSnap =
          await tx.get(db.collection('employees').doc(salaryEmpPhone));
    }

    if (safeAmount > envelope.reservedAmount + 0.009) {
      throw CashWalletException(
        'В конверте отложено только ${formatCashAmount(envelope.reservedAmount)} TMT',
      );
    }
    final double physicalAvailable =
        wallets.safeCash > 0 ? wallets.safeCash : 0.0;
    if (safeAmount > physicalAvailable + 0.009) {
      throw CashWalletException(
        'Физически в Сейфе доступно только ${formatCashAmount(physicalAvailable)} TMT',
      );
    }

    double nextReserved = roundCashAmount(envelope.reservedAmount - safeAmount);
    if (nextReserved < 0.01) nextReserved = 0.0;

    final double safeBefore = wallets.safeCash;
    double safeAfter = roundCashAmount(safeBefore - safeAmount);
    if (safeAfter < 0) safeAfter = 0.0;

    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById);
    updatedEnvs[envelopeId] = envelope.copyWith(
      reservedAmount: nextReserved,
      updatedAt: Timestamp.now(),
    );

    final nextWallets = wallets.copyWith(safeCash: safeAfter);
    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: config.billTemplatesById,
    );

    tx.set(walletsRef, nextWallets.toFirestoreMap(updatedBy: actorPhone));
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: actorPhone));
    if (salaryEmpSnap != null && salaryEmpSnap.exists) {
      tx.update(salaryEmpSnap.reference, {
        'salary_envelope_balance': nextReserved,
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
    tx.set(opRef, {
      'type': CashOperationType.safeEnvelopeSpend,
      'wallet': CashWalletType.safeCash,
      'wallet_label': CashWalletType.label(CashWalletType.safeCash),
      'payment_method': CashPaymentMethod.cash,
      'direction': 'out',
      'amount': safeAmount,
      'delta': -safeAmount,
      'balance_before': safeBefore,
      'balance_after': safeAfter,
      'envelope_id': envelope.id,
      'envelope_title': envelope.title,
      if (envelope.isSalaryEnvelope) 'is_salary_payout': true,
      if (salaryEmpPhone.isNotEmpty) 'master_phone': salaryEmpPhone,
      if (note.isNotEmpty) 'user_comment': note,
      'comment':
          'Конверт «${envelope.title}»${note.isNotEmpty ? ': $note' : ''}',
      'created_by_phone': actorPhone,
      'created_by_name': actorName,
      'created_at': FieldValue.serverTimestamp(),
    });
  });
}

/// Создание или редактирование шаблона обязательного платежа месяца.
Future<String> upsertSafeBillTemplate({
  required FirebaseFirestore db,
  String? templateId,
  required String title,
  required double amount,
  bool isActive = true,
  bool defaultNonCash = false,
  required String staffPhone,
}) async {
  final String cleanTitle = title.trim();
  if (cleanTitle.isEmpty) {
    throw const CashWalletException('Введите название обязательного платежа.');
  }
  final double safeAmount = roundCashAmount(amount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите ежемесячную сумму больше 0 TMT.');
  }

  final configRef = safeConfigDocRef(db);
  final String id = (templateId != null && templateId.trim().isNotEmpty)
      ? templateId.trim()
      : 'bill_${DateTime.now().microsecondsSinceEpoch}';
  final String currentMonthKey = formatSafeMonthKey(DateTime.now());
  final currentBillRef =
      safeMonthlyBillsColRef(db).doc('${id}_$currentMonthKey');

  await db.runTransaction((tx) async {
    final configSnap = await tx.get(configRef);
    final currentBillSnap = await tx.get(currentBillRef);

    final config = SafeConfigState.fromDoc(configSnap.data());
    final updatedTmpls =
        Map<String, SafeBillTemplate>.from(config.billTemplatesById);
    final existing = updatedTmpls[id];

    updatedTmpls[id] = SafeBillTemplate(
      id: id,
      title: cleanTitle,
      amount: safeAmount,
      isActive: existing != null ? isActive : true,
      defaultNonCash: defaultNonCash,
      createdAt: existing?.createdAt ?? Timestamp.now(),
      updatedAt: Timestamp.now(),
    );

    final nextConfig = SafeConfigState(
      envelopesById: config.envelopesById,
      billTemplatesById: updatedTmpls,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));

    // Если на текущий месяц уже есть неоплаченный счёт по этому шаблону — обновим название/сумму
    if (currentBillSnap.exists && currentBillSnap.data() != null) {
      final billData = currentBillSnap.data()!;
      if ((billData['status'] ?? '') == SafeMonthlyBillStatus.unpaid) {
        final existingBill =
            SafeMonthlyBill.fromDoc(currentBillSnap.id, billData);
        final double rawNewRem =
            roundCashAmount(safeAmount - existingBill.paidTotal);
        final double clampedRem = rawNewRem > 0.009 ? rawNewRem : 0.0;
        final double currentPlanned = existingBill.plannedNonCashAmount;
        final bool needClampPlanned = currentPlanned > clampedRem + 0.009;
        tx.update(currentBillRef, {
          'title': cleanTitle,
          'amount': safeAmount,
          if (needClampPlanned) 'planned_non_cash_amount': clampedRem,
          'updated_at': FieldValue.serverTimestamp(),
        });
      }
    }
  });

  if (isActive) {
    await syncSafeMonthlyBills(db: db);
  }
  return id;
}

/// Включение/выключение шаблона обязательного платежа.
Future<void> toggleSafeBillTemplate({
  required FirebaseFirestore db,
  required String templateId,
  required bool isActive,
  required String staffPhone,
}) async {
  final configRef = safeConfigDocRef(db);
  await db.runTransaction((tx) async {
    final snap = await tx.get(configRef);
    final config = SafeConfigState.fromDoc(snap.data());
    final existing = config.billTemplatesById[templateId];
    if (existing == null) return;

    final updatedTmpls =
        Map<String, SafeBillTemplate>.from(config.billTemplatesById);
    updatedTmpls[templateId] = existing.copyWith(
      isActive: isActive,
      updatedAt: Timestamp.now(),
    );

    final nextConfig = SafeConfigState(
      envelopesById: config.envelopesById,
      billTemplatesById: updatedTmpls,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));
  });

  if (isActive) {
    await syncSafeMonthlyBills(db: db);
  }
}

/// Удаление шаблона обязательного платежа (и опционально его неоплаченных счетов).
Future<void> deleteSafeBillTemplate({
  required FirebaseFirestore db,
  required String templateId,
  bool removeUnpaidBills = true,
  required String staffPhone,
}) async {
  final configRef = safeConfigDocRef(db);
  await db.runTransaction((tx) async {
    final snap = await tx.get(configRef);
    final config = SafeConfigState.fromDoc(snap.data());
    if (!config.billTemplatesById.containsKey(templateId)) return;

    final updatedTmpls =
        Map<String, SafeBillTemplate>.from(config.billTemplatesById)
          ..remove(templateId);
    final nextConfig = SafeConfigState(
      envelopesById: config.envelopesById,
      billTemplatesById: updatedTmpls,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));
  });

  if (removeUnpaidBills) {
    final billsSnap = await safeMonthlyBillsColRef(db).get();
    final batch = db.batch();
    bool hasDeletes = false;
    for (final doc in billsSnap.docs) {
      final data = doc.data();
      if ((data['template_id'] ?? '').toString() == templateId &&
          (data['status'] ?? '') == SafeMonthlyBillStatus.unpaid) {
        batch.delete(doc.reference);
        hasDeletes = true;
      }
    }
    if (hasDeletes) {
      await batch.commit();
    }
  }
}

/// Перевести Конверт -> в Обязательные платежи месяца:
/// создаётся активный шаблон с указанной ежемесячной суммой, конверт удаляется,
/// его бронь возвращается в общий пул (физический сейф не меняется).
Future<void> convertEnvelopeToBillTemplate({
  required FirebaseFirestore db,
  required String envelopeId,
  required double monthlyAmount,
  required String staffPhone,
}) async {
  final double safeAmount = roundCashAmount(monthlyAmount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите ежемесячную сумму больше 0 TMT.');
  }

  final configRef = safeConfigDocRef(db);
  final String newTemplateId = 'bill_${DateTime.now().microsecondsSinceEpoch}';

  await db.runTransaction((tx) async {
    final snap = await tx.get(configRef);
    final config = SafeConfigState.fromDoc(snap.data());
    final env = config.envelopesById[envelopeId];
    if (env == null) {
      throw const CashWalletException('Конверт не найден.');
    }

    DocumentSnapshot<Map<String, dynamic>>? salaryEmpSnap;
    if (env.isSalaryEnvelope) {
      final empPhone = extractSalaryEnvelopeEmployeePhone(env);
      if (empPhone.isNotEmpty) {
        salaryEmpSnap = await tx.get(db.collection('employees').doc(empPhone));
      }
    }

    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById)
      ..remove(envelopeId);
    final updatedTmpls =
        Map<String, SafeBillTemplate>.from(config.billTemplatesById);
    updatedTmpls[newTemplateId] = SafeBillTemplate(
      id: newTemplateId,
      title: env.title,
      amount: safeAmount,
      isActive: true,
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    );

    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: updatedTmpls,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));
    if (salaryEmpSnap != null && salaryEmpSnap.exists) {
      tx.update(salaryEmpSnap.reference, {
        'salary_envelope_balance': 0.0,
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
  });

  await syncSafeMonthlyBills(db: db);
}

/// Перевести Обязательный платёж месяца -> в Конверт:
/// создаётся конверт с тем же названием, шаблон платежа отключается (`is_active: false`).
Future<void> convertBillTemplateToEnvelope({
  required FirebaseFirestore db,
  required String templateId,
  required String staffPhone,
}) async {
  final configRef = safeConfigDocRef(db);
  final String newEnvId = 'env_${DateTime.now().microsecondsSinceEpoch}';

  await db.runTransaction((tx) async {
    final snap = await tx.get(configRef);
    final config = SafeConfigState.fromDoc(snap.data());
    final tmpl = config.billTemplatesById[templateId];
    if (tmpl == null) {
      throw const CashWalletException('Шаблон платежа не найден.');
    }

    final updatedEnvs = Map<String, SafeEnvelope>.from(config.envelopesById);
    updatedEnvs[newEnvId] = SafeEnvelope(
      id: newEnvId,
      title: tmpl.title,
      reservedAmount: 0.0,
      targetAmount: null,
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    );

    final updatedTmpls =
        Map<String, SafeBillTemplate>.from(config.billTemplatesById);
    updatedTmpls[templateId] = tmpl.copyWith(
      isActive: false,
      updatedAt: Timestamp.now(),
    );

    final nextConfig = SafeConfigState(
      envelopesById: updatedEnvs,
      billTemplatesById: updatedTmpls,
    );
    tx.set(configRef, nextConfig.toFirestoreMap(updatedBy: staffPhone.trim()));
  });
}

/// Идемпотентная синхронизация обязательных платежей месяца (`safe_monthly_bills/{templateId}_{YYYY-MM}`)
/// с точным правилом 5-го числа (0 составных индексов Firestore):
/// - Неоплаченные прошлые месяцы никогда не удаляются.
/// - Если нет неоплаченных прошлых месяцев по шаблону -> с 1-го числа (`day >= 1`) создаётся строка на текущий месяц.
/// - Если есть неоплаченный прошлый месяц:
///   - `day <= 5` (1–5 число) — тихое окно, строка нового месяца ещё НЕ создаётся;
///   - `day >= 6` (после 5-го) — создаётся строка на текущий месяц (обе видны, обязательства растут на X2).
Future<void> syncSafeMonthlyBills({
  required FirebaseFirestore db,
  DateTime? now,
}) async {
  final DateTime refNow = now ?? DateTime.now();
  final String currentMonthKey = formatSafeMonthKey(refNow);

  final configSnap = await safeConfigDocRef(db).get();
  final config = SafeConfigState.fromDoc(configSnap.data());
  final activeTemplates =
      config.billTemplates.where((t) => t.isActive && t.amount > 0.009).toList();
  if (activeTemplates.isEmpty) return;

  final billsSnap = await safeMonthlyBillsColRef(db).get();
  final existingBills = billsSnap.docs
      .map((d) => SafeMonthlyBill.fromDoc(d.id, d.data()))
      .toList();
  final existingIds = existingBills.map((b) => b.id).toSet();

  final billsCol = safeMonthlyBillsColRef(db);

  for (final template in activeTemplates) {
    final String targetBillId = '${template.id}_$currentMonthKey';
    if (existingIds.contains(targetBillId)) continue;

    final bool hasUnpaidPastMonth = existingBills.any(
      (b) =>
          b.templateId == template.id &&
          b.isUnpaid &&
          b.monthKey.isNotEmpty &&
          b.monthKey.compareTo(currentMonthKey) < 0,
    );

    if (hasUnpaidPastMonth && refNow.day <= 5) {
      // Тихое окно с 1-го по 5-е число при наличии долга за прошлый месяц
      continue;
    }

    // Идемпотентное создание внутри транзакции (защита от дублей при параллельном открытии)
    final billRef = billsCol.doc(targetBillId);
    final double billAmount = roundCashAmount(template.amount);
    final double initialPlannedNonCash =
        template.defaultNonCash ? billAmount : 0.0;
    await db.runTransaction((tx) async {
      final snap = await tx.get(billRef);
      if (snap.exists) return;
      tx.set(billRef, {
        'template_id': template.id,
        'title': template.title,
        'month_key': currentMonthKey,
        'amount': billAmount,
        'status': SafeMonthlyBillStatus.unpaid,
        'planned_non_cash_amount': initialPlannedNonCash,
        'paid_at': null,
        'paid_amount': null,
        'created_at': FieldValue.serverTimestamp(),
        'updated_at': FieldValue.serverTimestamp(),
      });
    });
  }
}

/// Устанавливает (или сбрасывает при `plannedAmount == 0`) запланированную сумму
/// оплаты обязательного платежа перечислением/безналом (`planned_non_cash_amount`).
/// Не закрывает счёт и не трогает наличные кошельки; всегда ограничивает в `0 .. remainingAmount`.
Future<double> setSafeBillPlannedNonCash({
  required FirebaseFirestore db,
  required String billId,
  required double plannedAmount,
  required String staffPhone,
}) async {
  final double requested = roundCashAmount(plannedAmount);
  if (requested < -0.009) {
    throw const CashWalletException(
      'Сумма планирования не может быть отрицательной.',
    );
  }

  final billRef = safeMonthlyBillsColRef(db).doc(billId);
  final String actorPhone = staffPhone.trim();
  double savedAmount = 0.0;

  await db.runTransaction((tx) async {
    final billSnap = await tx.get(billRef);
    if (!billSnap.exists || billSnap.data() == null) {
      throw const CashWalletException('Запись платежа не найдена.');
    }

    final bill = SafeMonthlyBill.fromDoc(billId, billSnap.data()!);
    if (!bill.isUnpaid) {
      throw const CashWalletException('Этот платёж уже полностью оплачен.');
    }

    final double rem = bill.remainingAmount;
    double clamped;
    if (requested < 0.01 || rem <= 0.009) {
      clamped = 0.0;
    } else if (requested >= rem - 0.009) {
      clamped = rem;
    } else {
      clamped = roundCashAmount(requested);
    }

    savedAmount = clamped;
    tx.update(billRef, {
      'planned_non_cash_amount': clamped,
      'planned_non_cash_updated_by': actorPhone,
      'updated_at': FieldValue.serverTimestamp(),
    });
  });

  return savedAmount;
}

/// Оплата обязательного платежа месяца (поддерживает честную частичную и смешанную оплату):
/// - Если `alreadyPaid + safeAmount < bill.amount` -> увеличивает `paid_amount`, сохраняет
///   взнос в `payments`, оставляет счёт в статусе `unpaid`.
/// - В «Оплаченные в этом месяце» счёт переходит только когда `newPaid >= bill.amount`.
/// - `payWithSafeCash == true`: атомарно списывает ровно `safeAmount` из Оборотных средств Сейфа.
/// - `payWithSafeCash == false`: наличные в Сейфе НЕ трогает.
Future<bool> paySafeMonthlyBill({
  required FirebaseFirestore db,
  required String billId,
  required double actualAmount,
  required bool payWithSafeCash,
  required String comment,
  required String staffPhone,
  required String staffName,
}) async {
  final double safeAmount = roundCashAmount(actualAmount);
  if (safeAmount <= 0.009) {
    throw const CashWalletException('Введите сумму оплаты больше 0 TMT.');
  }

  final walletsRef = cashWalletsDocRef(db);
  final billRef = safeMonthlyBillsColRef(db).doc(billId);
  final opRef = payWithSafeCash ? cashOperationsColRef(db).doc() : null;
  final String actorPhone = staffPhone.trim();
  final String actorName =
      staffName.trim().isNotEmpty ? staffName.trim() : 'Сотрудник';
  final String userNote = comment.trim();
  bool becameFullyPaid = false;

  await db.runTransaction((tx) async {
    final billSnap = await tx.get(billRef);
    final walletsSnap = payWithSafeCash ? await tx.get(walletsRef) : null;

    if (!billSnap.exists || billSnap.data() == null) {
      throw const CashWalletException('Запись платежа не найдена.');
    }

    final billData = billSnap.data()!;
    final bill = SafeMonthlyBill.fromDoc(billId, billData);
    if (!bill.isUnpaid) {
      throw const CashWalletException('Этот платёж уже полностью оплачен.');
    }

    final double newPaid = roundCashAmount(bill.paidTotal + safeAmount);
    final bool isFullyPaid = newPaid >= bill.amount - 0.009;
    becameFullyPaid = isFullyPaid;

    final double rawNewRemaining = roundCashAmount(bill.amount - newPaid);
    final double newRemaining =
        (isFullyPaid || rawNewRemaining <= 0.009) ? 0.0 : rawNewRemaining;
    final double currentPlanned = bill.effectivePlannedNonCash;
    double newPlannedNonCash;
    if (isFullyPaid) {
      newPlannedNonCash = 0.0;
    } else if (!payWithSafeCash) {
      double diff = roundCashAmount(currentPlanned - safeAmount);
      if (diff < 0.01) diff = 0.0;
      newPlannedNonCash = diff > newRemaining ? newRemaining : diff;
    } else {
      newPlannedNonCash =
          currentPlanned > newRemaining ? newRemaining : currentPlanned;
      if (newPlannedNonCash < 0.01) newPlannedNonCash = 0.0;
    }

    final rawPayments = billData['payments'];
    final List<dynamic> updatedPayments =
        rawPayments is List ? List<dynamic>.from(rawPayments) : <dynamic>[];
    updatedPayments.add({
      'amount': safeAmount,
      'method': payWithSafeCash ? 'cash' : 'non_cash',
      if (userNote.isNotEmpty) 'comment': userNote,
      'by_phone': actorPhone,
      'by_name': actorName,
      if (opRef != null) 'cash_operation_id': opRef.id,
      'paid_at': Timestamp.now(),
    });

    if (payWithSafeCash && walletsSnap != null && opRef != null) {
      final wallets = CashWalletsState.fromDoc(walletsSnap.data());
      final double safeBefore = wallets.safeCash;
      final double available = safeBefore > 0 ? safeBefore : 0.0;
      if (safeAmount > available + 0.009) {
        throw CashWalletException(
          'В оборотных средствах Сейфа недостаточно средств: доступно ${formatCashAmount(available)} TMT',
        );
      }

      double safeAfter = roundCashAmount(safeBefore - safeAmount);
      if (safeAfter < 0) safeAfter = 0.0;
      final nextWallets = wallets.copyWith(safeCash: safeAfter);

      final monthLabel = formatSafeMonthKeyLabel(bill.monthKey);
      final noteSuffix = userNote.isNotEmpty ? ' • $userNote' : '';
      final partTag = isFullyPaid ? '' : ' (частично)';

      tx.set(walletsRef, nextWallets.toFirestoreMap(updatedBy: actorPhone));
      tx.set(opRef, {
        'type': CashOperationType.safeBillPayment,
        'wallet': CashWalletType.safeCash,
        'wallet_label': CashWalletType.label(CashWalletType.safeCash),
        'payment_method': CashPaymentMethod.cash,
        'direction': 'out',
        'amount': safeAmount,
        'delta': -safeAmount,
        'balance_before': safeBefore,
        'balance_after': safeAfter,
        'bill_id': bill.id,
        'bill_month_key': bill.monthKey,
        'comment':
            'Обязательный платёж$partTag: ${bill.title} ($monthLabel)$noteSuffix',
        'created_by_phone': actorPhone,
        'created_by_name': actorName,
        'created_at': FieldValue.serverTimestamp(),
      });
    }

    String nextStatus = SafeMonthlyBillStatus.unpaid;
    if (isFullyPaid) {
      bool anyCash = false;
      bool anyNonCash = false;
      for (final item in updatedPayments) {
        if (item is Map) {
          if ((item['method'] ?? '').toString() == 'cash') {
            anyCash = true;
          } else {
            anyNonCash = true;
          }
        }
      }
      if (anyCash && !anyNonCash) {
        nextStatus = SafeMonthlyBillStatus.paidCash;
      } else if (anyNonCash && !anyCash) {
        nextStatus = SafeMonthlyBillStatus.paidNonCash;
      } else {
        nextStatus = payWithSafeCash
            ? SafeMonthlyBillStatus.paidCash
            : SafeMonthlyBillStatus.paidNonCash;
      }
    }

    tx.update(billRef, {
      'status': nextStatus,
      'paid_amount': newPaid,
      'planned_non_cash_amount': newPlannedNonCash,
      'payments': updatedPayments,
      if (isFullyPaid) 'paid_at': FieldValue.serverTimestamp(),
      'last_payment_at': FieldValue.serverTimestamp(),
      'paid_by_phone': actorPhone,
      'paid_by_name': actorName,
      if (opRef != null) 'cash_operation_id': opRef.id,
      'updated_at': FieldValue.serverTimestamp(),
    });
  });

  // После полного закрытия прошлого месяца в дни 1..5 может потребоваться создать текущий месяц
  if (becameFullyPaid) {
    await syncSafeMonthlyBills(db: db);
  }
  return becameFullyPaid;
}

/// Транзакционно сохраняет разбор заказа (`orders/{orderId}`) и при `clientBonusToAward > 0`
/// начисляет бонусы на баланс клиента (`clients/{phone}.bonus_points` + `bonus_history`),
/// фиксируя суммарно начисленные бонусы в `client_bonus_awarded` на документе заказа.
/// 0 новых составных индексов Firestore.
Future<int> saveOrderReviewWithClientBonus({
  required FirebaseFirestore db,
  required String orderId,
  required Map<String, dynamic> orderUpdatePayload,
  required String orderLabel,
  String rawClientPhone = '',
  String clientName = '',
  int clientBonusToAward = 0,
  String awardedBy = '',
}) async {
  final orderRef = db.collection('orders').doc(orderId);
  final int safeBonus = clientBonusToAward > 0 ? clientBonusToAward : 0;

  DocumentReference<Map<String, dynamic>>? clientRef;
  String resolvedPhone = '';

  if (safeBonus > 0 && rawClientPhone.trim().isNotEmpty) {
    final cleanRaw = rawClientPhone.trim();
    resolvedPhone = normalizeTmPhone(cleanRaw) ?? cleanRaw;

    final directRef = db.collection('clients').doc(resolvedPhone);
    final directSnap = await directRef.get();
    if (directSnap.exists) {
      clientRef = directRef;
    } else if (cleanRaw != resolvedPhone) {
      final rawRef = db.collection('clients').doc(cleanRaw);
      final rawSnap = await rawRef.get();
      if (rawSnap.exists) {
        clientRef = rawRef;
      }
    }

    if (clientRef == null) {
      final q = await db
          .collection('clients')
          .where('phone', isEqualTo: resolvedPhone)
          .limit(1)
          .get();
      if (q.docs.isNotEmpty) {
        clientRef = q.docs.first.reference;
      } else {
        clientRef = directRef;
      }
    }
  }

  int actuallyAwarded = 0;

  await db.runTransaction((tx) async {
    // 1. Все чтения строго ДО записей
    final orderSnap = await tx.get(orderRef);
    DocumentSnapshot<Map<String, dynamic>>? clientSnap;
    if (safeBonus > 0 && clientRef != null) {
      clientSnap = await tx.get(clientRef);
    }

    final Map<String, dynamic> payload =
        Map<String, dynamic>.from(orderUpdatePayload);

    if (safeBonus > 0 && clientRef != null) {
      final int prevOrderBonus =
          ((orderSnap.data()?['client_bonus_awarded'] ?? 0) as num?)?.toInt() ??
              0;
      final int currentClientBonuses = getClientBonuses(clientSnap?.data());

      payload['client_bonus_awarded'] = prevOrderBonus + safeBonus;
      payload['client_bonus_awarded_at'] = FieldValue.serverTimestamp();
      if (awardedBy.trim().isNotEmpty) {
        payload['client_bonus_awarded_by'] = awardedBy.trim();
      }

      final bool clientExists = clientSnap != null && clientSnap.exists;
      final Map<String, dynamic> clientPayload = {
        'bonus_points': currentClientBonuses + safeBonus,
        'updated_at': FieldValue.serverTimestamp(),
        if (!clientExists && resolvedPhone.isNotEmpty) 'phone': resolvedPhone,
        if (!clientExists && clientName.trim().isNotEmpty)
          'name': clientName.trim(),
        if (!clientExists) 'is_offline': true,
      };
      tx.set(clientRef, clientPayload, SetOptions(merge: true));

      final histRef = clientRef.collection('bonus_history').doc();
      tx.set(histRef, {
        'amount': safeBonus,
        'type': 'order_bonus',
        'order_id': orderId,
        'description': 'Бонус за заказ $orderLabel',
        'created_at': FieldValue.serverTimestamp(),
      });

      actuallyAwarded = safeBonus;
    }

    tx.update(orderRef, payload);
  });

  return actuallyAwarded;
}
