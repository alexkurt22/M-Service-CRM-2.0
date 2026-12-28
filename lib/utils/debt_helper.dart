import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../theme/app_theme.dart';
import 'cash_wallet_helper.dart';

class _DebtValidationException implements Exception {
  final String message;
  const _DebtValidationException(this.message);
}

/// Безопасно парсит денежные суммы из num или String (включая запятую).
double parseOrderAmount(dynamic raw) {
  if (raw == null) return 0.0;
  if (raw is num) return raw.toDouble();
  final cleaned = raw.toString().trim().replaceAll(',', '.').replaceAll(' ', '');
  return double.tryParse(cleaned) ?? 0.0;
}

/// Красиво форматирует сумму (например: 150 или 150.5).
String formatOrderAmount(double value) {
  if (value <= 0) return '0';
  final rounded = (value * 100).round() / 100.0;
  if (rounded == rounded.truncateToDouble()) {
    return rounded.toInt().toString();
  }
  return rounded.toStringAsFixed(
    rounded * 10 == (rounded * 10).truncateToDouble() ? 1 : 2,
  );
}

/// Возвращает true, если заказ является чистым переносом-родителем
/// (не должен дважды учитываться в выручке, долгах и счётчиках выполненных).
bool isOrderJustDelayed(Map<String, dynamic> data) {
  return data['is_just_delayed'] == true;
}

/// Возвращает фактически учтённые бонусы по заказу.
/// Для перенесённых (is_just_delayed / bonuses_transferred) и возвращённых (bonuses_refunded) — 0.
double getOrderBonusesUsed(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return 0.0;
  if (data['bonuses_transferred'] == true || data['bonuses_refunded'] == true) {
    return 0.0;
  }
  final double val = parseOrderAmount(data['bonuses_used']);
  return val > 0.009 ? val : 0.0;
}

/// Общая сумма заказа (total_price) с аккуратным fallback на subtotal / price_num / price
/// для старых заказов без новых полей. Для is_just_delayed == true всегда 0.
double getOrderTotalPrice(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return 0.0;
  if (data['total_price'] != null) {
    final double v = parseOrderAmount(data['total_price']);
    return v > 0 ? v : 0.0;
  }
  if (data['subtotal'] != null) {
    final double v = parseOrderAmount(data['subtotal']);
    return v > 0 ? v : 0.0;
  }
  final double bonuses = getOrderBonusesUsed(data);
  if (data['cash_due'] != null) {
    final double cash = parseOrderAmount(data['cash_due']);
    final double sum = (cash > 0 ? cash : 0.0) + bonuses;
    return sum > 0 ? sum : 0.0;
  }
  final double legacy = parseOrderAmount(data['price_num'] ?? data['price']);
  return legacy > 0 ? legacy : 0.0;
}

/// Сумма к оплате деньгами (cash_due = max(0, total_price - bonuses_used))
/// с fallback для старых заказов. Для is_just_delayed == true всегда 0.
double getOrderCashDue(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return 0.0;
  if (data['cash_due'] != null) {
    final double v = parseOrderAmount(data['cash_due']);
    return v > 0 ? v : 0.0;
  }
  final double total = getOrderTotalPrice(data);
  final double bonuses = getOrderBonusesUsed(data);
  final double due = ((total - bonuses) * 100).round() / 100.0;
  return due > 0.009 ? due : 0.0;
}

/// Фактически внесённая денежная оплата (paid_cash) с аккуратным fallback на paid_amount.
/// Для is_just_delayed == true и заказов, оплаченных бонусами на 100% (cash_due == 0), всегда 0.
double getOrderPaidCash(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return 0.0;
  final double cashDue = getOrderCashDue(data);
  if (cashDue <= 0.009) return 0.0;

  if (data['paid_cash'] != null) {
    final double v = parseOrderAmount(data['paid_cash']);
    return v > 0 ? v : 0.0;
  }
  if (data['paid_amount_num'] != null || data['paid_amount'] != null) {
    final double v =
        parseOrderAmount(data['paid_amount_num'] ?? data['paid_amount']);
    return v > 0 ? v : 0.0;
  }
  if (data['status'] == 'completed') {
    if (data['has_debt'] == true) {
      final double storedDebt =
          parseOrderAmount(data['debt_amount_num'] ?? data['debt_amount']);
      final double fallbackPaid =
          ((cashDue - storedDebt) * 100).round() / 100.0;
      return fallbackPaid > 0.009 ? fallbackPaid : 0.0;
    }
    return cashDue;
  }
  return 0.0;
}

/// Возвращает актуальную сумму долга по заказу строго от денежного остатка (cash_due - paid_cash).
/// - Долг может существовать ТОЛЬКО у завершённого заказа (status == 'completed').
/// - Активные (new, awaiting_approval, in_progress), отменённые и перенесённые заказы всегда возвращают 0.
/// - Заказы, оплаченные бонусами на 100% (cash_due == 0), никогда не попадают в должники.
/// - При явном закрытии долга (has_debt == false) возвращает 0.
double getOrderDebt(Map<String, dynamic> data) {
  if (data['status'] != 'completed') return 0.0;
  if (isOrderJustDelayed(data)) return 0.0;
  if (data['has_debt'] == false) return 0.0;

  final double cashDue = getOrderCashDue(data);
  if (cashDue <= 0.009) return 0.0;

  final double paidCash = getOrderPaidCash(data);
  final double debt = ((cashDue - paidCash) * 100).round() / 100.0;
  return debt > 0.009 ? debt : 0.0;
}

/// Права на управление долгами, переназначение мастера и просмотр списка «Должники»
/// (только Владелец, Администратор, Менеджер или права view_finance / view_all_orders).
bool canManageOrdersAndDebts(String role, List<dynamic> permissions) {
  final r = role.trim();
  if (r == 'Владелец' ||
      r == 'Администратор' ||
      r == 'Менеджер' ||
      r == 'admin') {
    return true;
  }
  return permissions.contains('view_finance') ||
      permissions.contains('view_all_orders');
}

/// Права на просмотр «Истории» (завершённых и отменённых заказов):
/// строго Владелец или сотрудник с правом `manage_orders` / `view_all_orders`.
/// Обычный мастер без этих прав не должен иметь доступа к базе старых клиентов.
bool canViewOrderHistory(String role, List<dynamic> permissions) {
  if (role.trim() == 'Владелец') return true;
  return permissions.contains('manage_orders') ||
      permissions.contains('view_all_orders');
}

String _friendlyFirebaseError(Object error) {
  if (error is _DebtValidationException) {
    return error.message;
  }
  if (error is CashWalletException) {
    return error.message;
  }
  if (error is FirebaseException) {
    switch (error.code) {
      case 'unavailable':
        return 'Нет связи с сервером. Проверьте интернет и попробуйте снова.';
      case 'permission-denied':
        return 'Недостаточно прав для проведения оплаты.';
      case 'not-found':
        return 'Заказ не найден в базе данных.';
      case 'aborted':
        return 'Заказ был одновременно изменён другим сотрудником. Попробуйте ещё раз.';
      case 'deadline-exceeded':
        return 'Превышено время ожидания ответа сервера. Попробуйте ещё раз.';
      default:
        return 'Не удалось сохранить оплату. Попробуйте ещё раз.';
    }
  }
  return 'Не удалось сохранить оплату. Проверьте данные и попробуйте снова.';
}

/// Диалог полного или частичного погашения долга с выбором способа оплаты,
/// проверкой суммы ДО обращения к Firestore и атомарным зачислением в живую Кассу.
Future<bool> showPayDebtDialog({
  required BuildContext context,
  required String orderId,
  required Map<String, dynamic> orderData,
  required String staffPhone,
  required String staffName,
  String staffRole = 'Сотрудник',
  List<dynamic> staffPermissions = const [],
}) async {
  final double initialDebt = getOrderDebt(orderData);
  if (initialDebt <= 0) return false;

  final amountCtrl = TextEditingController(text: formatOrderAmount(initialDebt));
  bool isSaving = false;
  bool paidSuccess = false;
  String? validationError;
  String selectedPaymentMethod = CashPaymentMethod.cash;
  bool creditToAssignedMaster = false;

  final bool isOffice = isOfficeCashRole(staffRole, staffPermissions);
  final String rawAssignedPhone =
      (orderData['assigned_to'] ?? orderData['master_phone'] ?? '')
          .toString()
          .trim();
  final String assignedPhone = normalizeCashMasterPhone(rawAssignedPhone);
  final String rawAssignedName =
      (orderData['assigned_name'] ?? '').toString().trim();
  final String assignedName = rawAssignedName.isNotEmpty
      ? rawAssignedName
      : (assignedPhone.isNotEmpty ? assignedPhone : 'Мастер');
  final bool hasAssignedMaster = assignedPhone.isNotEmpty;

  // Если на заказ мастер НЕ назначен, загружаем активных сотрудников (включая Владельца)
  // один раз для ручного выбора при оплате наличными в «Кассу мастера».
  final Future<QuerySnapshot<Map<String, dynamic>>>? activeEmployeesFuture =
      (isOffice && !hasAssignedMaster)
          ? FirebaseFirestore.instance.collection('employees').get()
          : null;

  String? selectedManualMasterPhone;
  String? selectedManualMasterName;

  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => SafeArea(
      child: StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final c = dialogCtx.appColors;
          final bool isCash = CashPaymentMethod.isCash(selectedPaymentMethod);
          final bool canChooseCashBox = isOffice && isCash;

          final String effectiveMasterName = hasAssignedMaster
              ? assignedName
              : (selectedManualMasterName ?? '');

          String destinationHint;
          if (!isCash) {
            destinationHint =
                'Запишется справочно в «Безнал ($selectedPaymentMethod)» — наличные кошельки не изменятся.';
          } else if (isOffice) {
            if (creditToAssignedMaster) {
              if (hasAssignedMaster) {
                destinationHint =
                    'Наличные поступят строго в Кассу мастера ($assignedName).';
              } else if (selectedManualMasterPhone != null &&
                  selectedManualMasterPhone!.isNotEmpty) {
                destinationHint =
                    'Наличные поступят в Кассу мастера ($effectiveMasterName).';
              } else {
                destinationHint =
                    'Выберите сотрудника ниже для зачисления в Кассу мастера.';
              }
            } else {
              destinationHint = 'Наличные поступят в Общую кассу.';
            }
          } else {
            destinationHint = 'Наличные поступят в вашу Кассу мастера.';
          }

          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.payments_outlined, color: c.success),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Принять оплату долга',
                    style: AppTheme.displayStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 18,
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
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Текущий остаток долга: ${formatOrderAmount(initialDebt)} TMT',
                      style: AppTheme.displayStyle(
                        fontWeight: FontWeight.w700,
                        color: c.danger,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: amountCtrl,
                      enabled: !isSaving,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      style: TextStyle(color: c.textPrimary),
                      onChanged: (_) {
                        if (validationError != null) {
                          setDialogState(() => validationError = null);
                        }
                      },
                      decoration: InputDecoration(
                        labelText: 'Сумма оплаты (TMT)',
                        helperText:
                            'Введите сумму до ${formatOrderAmount(initialDebt)} TMT (полная или частичная)',
                        helperMaxLines: 2,
                        errorText: validationError,
                        errorMaxLines: 3,
                        prefixIcon: Icon(
                          Icons.account_balance_wallet_outlined,
                          color: c.success,
                        ),
                      ),
                    ),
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
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: CashPaymentMethod.all.map((method) {
                        final selected = selectedPaymentMethod == method;
                        return ChoiceChip(
                          showCheckmark: false,
                          selected: selected,
                          selectedColor: c.accent,
                          backgroundColor: c.surfaceSubtle,
                          side: BorderSide(
                            color: selected ? c.accent : c.border,
                          ),
                          label: Text(
                            method,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: selected ? Colors.white : c.textPrimary,
                            ),
                          ),
                          onSelected: isSaving
                              ? null
                              : (_) => setDialogState(() {
                                    selectedPaymentMethod = method;
                                    validationError = null;
                                    if (!CashPaymentMethod.isCash(method)) {
                                      creditToAssignedMaster = false;
                                    }
                                  }),
                        );
                      }).toList(),
                    ),
                    if (canChooseCashBox) ...[
                      const SizedBox(height: 12),
                      Text(
                        'В кассу:',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          ChoiceChip(
                            showCheckmark: false,
                            selected: !creditToAssignedMaster,
                            selectedColor: c.success,
                            backgroundColor: c.surfaceSubtle,
                            side: BorderSide(
                              color: !creditToAssignedMaster
                                  ? c.success
                                  : c.border,
                            ),
                            label: Text(
                              'Общая касса',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: !creditToAssignedMaster
                                    ? Colors.white
                                    : c.textPrimary,
                              ),
                            ),
                            onSelected: isSaving
                                ? null
                                : (_) => setDialogState(() {
                                      creditToAssignedMaster = false;
                                      validationError = null;
                                    }),
                          ),
                          ChoiceChip(
                            showCheckmark: false,
                            selected: creditToAssignedMaster,
                            selectedColor: c.warning,
                            backgroundColor: c.surfaceSubtle,
                            side: BorderSide(
                              color:
                                  creditToAssignedMaster ? c.warning : c.border,
                            ),
                            label: Text(
                              hasAssignedMaster
                                  ? 'Касса мастера ($assignedName)'
                                  : 'Касса мастера',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: creditToAssignedMaster
                                    ? Colors.white
                                    : c.textPrimary,
                              ),
                            ),
                            onSelected: isSaving
                                ? null
                                : (_) => setDialogState(() {
                                      creditToAssignedMaster = true;
                                      validationError = null;
                                    }),
                          ),
                        ],
                      ),
                      if (creditToAssignedMaster &&
                          !hasAssignedMaster &&
                          activeEmployeesFuture != null) ...[
                        const SizedBox(height: 10),
                        FutureBuilder<QuerySnapshot<Map<String, dynamic>>>(
                          future: activeEmployeesFuture,
                          builder: (context, empSnap) {
                            if (empSnap.connectionState ==
                                ConnectionState.waiting) {
                              return const Padding(
                                padding: EdgeInsets.symmetric(vertical: 8),
                                child: LinearProgressIndicator(minHeight: 3),
                              );
                            }
                            final Map<String, String> activeByPhone = {};
                            for (final doc in (empSnap.data?.docs ?? const [])) {
                              final d = doc.data();
                              if (d['is_approved'] == false) continue;
                              final rawPhone =
                                  (d['phone'] ?? doc.id).toString().trim();
                              final norm = normalizeCashMasterPhone(
                                rawPhone.isNotEmpty ? rawPhone : doc.id,
                              );
                              if (norm.isEmpty) continue;
                              final name =
                                  (d['name'] ?? '').toString().trim();
                              final role =
                                  (d['role'] ?? '').toString().trim();
                              final label = name.isNotEmpty
                                  ? (role.isNotEmpty ? '$name ($role)' : name)
                                  : norm;
                              activeByPhone[norm] = label;
                            }
                            // Гарантируем, что текущий сотрудник (включая Владельца) есть в списке
                            final myNorm = normalizeCashMasterPhone(staffPhone);
                            if (myNorm.isNotEmpty &&
                                !activeByPhone.containsKey(myNorm)) {
                              activeByPhone[myNorm] =
                                  staffName.trim().isNotEmpty
                                      ? staffName.trim()
                                      : myNorm;
                            }

                            final entries = activeByPhone.entries.toList()
                              ..sort((a, b) => a.value
                                  .toLowerCase()
                                  .compareTo(b.value.toLowerCase()));

                            if (entries.isEmpty) {
                              return Text(
                                'Нет активных сотрудников для выбора.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.danger,
                                ),
                              );
                            }

                            final String? validSelection =
                                (selectedManualMasterPhone != null &&
                                        entries.any((e) =>
                                            e.key == selectedManualMasterPhone))
                                    ? selectedManualMasterPhone
                                    : null;

                            return DropdownButtonFormField<String>(
                              value: validSelection,
                              dropdownColor: c.surface,
                              style: TextStyle(color: c.textPrimary),
                              decoration: const InputDecoration(
                                labelText: 'Выберите сотрудника *',
                                prefixIcon: Icon(Icons.engineering_outlined),
                              ),
                              items: entries
                                  .map(
                                    (e) => DropdownMenuItem<String>(
                                      value: e.key,
                                      child: Text(
                                        e.value,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  )
                                  .toList(),
                              onChanged: isSaving
                                  ? null
                                  : (val) {
                                      if (val == null) return;
                                      String cleanName = val;
                                      for (final doc
                                          in (empSnap.data?.docs ?? const [])) {
                                        final d = doc.data();
                                        final rawP = (d['phone'] ?? doc.id)
                                            .toString()
                                            .trim();
                                        final norm = normalizeCashMasterPhone(
                                          rawP.isNotEmpty ? rawP : doc.id,
                                        );
                                        if (norm == val) {
                                          final n = (d['name'] ?? '')
                                              .toString()
                                              .trim();
                                          if (n.isNotEmpty) cleanName = n;
                                          break;
                                        }
                                      }
                                      if (cleanName == val && val == myNorm) {
                                        cleanName = staffName.trim().isNotEmpty
                                            ? staffName.trim()
                                            : val;
                                      }
                                      setDialogState(() {
                                        selectedManualMasterPhone = val;
                                        selectedManualMasterName = cleanName;
                                        validationError = null;
                                      });
                                    },
                            );
                          },
                        ),
                      ],
                    ],
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: c.surfaceSubtle,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            isCash
                                ? Icons.account_balance_wallet_outlined
                                : Icons.credit_card_outlined,
                            size: 16,
                            color: isCash ? c.success : c.accentText,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              destinationHint,
                              style: TextStyle(
                                fontSize: 12,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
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
                  backgroundColor: c.success,
                  foregroundColor: Colors.white,
                ),
                onPressed: isSaving
                    ? null
                    : () async {
                        final rawText = amountCtrl.text.trim();
                        final payValue = parseOrderAmount(rawText);

                        // Жёсткая проверка суммы ДО любого обращения к Firestore
                        if (rawText.isEmpty || payValue <= 0) {
                          setDialogState(() {
                            validationError =
                                'Введите корректную сумму больше 0 TMT';
                          });
                          return;
                        }
                        if (payValue > initialDebt + 0.009) {
                          setDialogState(() {
                            validationError =
                                'Сумма не может превышать остаток долга (${formatOrderAmount(initialDebt)} TMT)';
                          });
                          return;
                        }
                        if (canChooseCashBox &&
                            creditToAssignedMaster &&
                            !hasAssignedMaster &&
                            (selectedManualMasterPhone == null ||
                                selectedManualMasterPhone!.isEmpty)) {
                          setDialogState(() {
                            validationError =
                                'Выберите сотрудника для зачисления в Кассу мастера';
                          });
                          return;
                        }

                        setDialogState(() {
                          validationError = null;
                          isSaving = true;
                        });

                        try {
                          final db = FirebaseFirestore.instance;
                          final orderRef = db.collection('orders').doc(orderId);
                          final walletsRef = cashWalletsDocRef(db);

                          double remainingDebtAfter = 0;

                          await db.runTransaction((tx) async {
                            // 1. Все чтения строго ДО любых записей
                            final snap = await tx.get(orderRef);
                            final walletsSnap = await tx.get(walletsRef);

                            if (!snap.exists || snap.data() == null) {
                              throw const _DebtValidationException(
                                'Заказ не найден в базе данных.',
                              );
                            }
                            final current = snap.data()!;
                            final currentDebt = getOrderDebt(current);
                            if (currentDebt <= 0) {
                              throw const _DebtValidationException(
                                'Долг по этому заказу уже погашен.',
                              );
                            }
                            if (payValue > currentDebt + 0.009) {
                              throw _DebtValidationException(
                                'Сумма не может превышать остаток долга (${formatOrderAmount(currentDebt)} TMT)',
                              );
                            }

                            final double currentPaid =
                                getOrderPaidCash(current);
                            final double newPaid =
                                ((currentPaid + payValue) * 100).round() /
                                    100.0;
                            double newDebt =
                                ((currentDebt - payValue) * 100).round() /
                                    100.0;
                            if (newDebt < 0.01) newDebt = 0.0;
                            remainingDebtAfter = newDebt;

                            final bool stillHasDebt = newDebt > 0.009;
                            final String rawDocNum =
                                (current['doc_number'] ?? '').toString().trim();
                            final String shortId = orderId.trim().length > 6
                                ? '#${orderId.trim().substring(0, 6).toUpperCase()}'
                                : '#${orderId.trim().toUpperCase()}';
                            final String orderNumLabel =
                                rawDocNum.isNotEmpty ? rawDocNum : shortId;

                            final String freshAssignedRaw =
                                (current['assigned_to'] ??
                                        current['master_phone'] ??
                                        '')
                                    .toString()
                                    .trim();
                            final String freshAssignedPhone =
                                normalizeCashMasterPhone(freshAssignedRaw);
                            final String freshAssignedName =
                                (current['assigned_name'] ?? '')
                                    .toString()
                                    .trim();

                            final String? targetMasterPhone =
                                freshAssignedPhone.isNotEmpty
                                    ? freshAssignedPhone
                                    : selectedManualMasterPhone;
                            final String? targetMasterName =
                                freshAssignedPhone.isNotEmpty
                                    ? (freshAssignedName.isNotEmpty
                                        ? freshAssignedName
                                        : assignedName)
                                    : selectedManualMasterName;

                            // 2. Атомарное зачисление в живую Кассу / справочный Безнал
                            final creditRes = applyPaymentInTransaction(
                              tx: tx,
                              db: db,
                              walletsRawData: walletsSnap.data(),
                              amount: payValue,
                              paymentMethod: selectedPaymentMethod,
                              operationType: CashOperationType.debtPayment,
                              staffPhone: staffPhone,
                              staffName: staffName,
                              staffRole: staffRole,
                              staffPermissions: staffPermissions,
                              creditToAssignedMaster: creditToAssignedMaster,
                              assignedMasterPhone: targetMasterPhone,
                              assignedMasterName: targetMasterName,
                              orderId: orderId,
                              orderNumberLabel: orderNumLabel,
                              clientName: (current['client_name'] ?? '')
                                  .toString()
                                  .trim(),
                              clientPhone:
                                  (current['phone'] ?? '').toString().trim(),
                            );

                            final List<dynamic> existingHistory =
                                current['debt_payments_history'] is List
                                    ? List<dynamic>.from(
                                        current['debt_payments_history']
                                            as List,
                                      )
                                    : <dynamic>[];
                            existingHistory.add({
                              'amount': payValue,
                              'payment_method': selectedPaymentMethod,
                              'wallet': creditRes.wallet,
                              if (creditRes.masterPhone != null)
                                'master_phone': creditRes.masterPhone,
                              if (creditRes.masterName != null)
                                'master_name': creditRes.masterName,
                              if (creditRes.operationId != null)
                                'cash_operation_id': creditRes.operationId,
                              'by_phone': staffPhone,
                              'by_name': staffName,
                              'paid_at': Timestamp.now(),
                            });

                            tx.update(orderRef, {
                              'paid_cash': newPaid,
                              'paid_amount': formatOrderAmount(newPaid),
                              'paid_amount_num': newPaid,
                              'debt_amount': formatOrderAmount(newDebt),
                              'debt_amount_num': newDebt,
                              'has_debt': stillHasDebt,
                              'debt_paid_by': staffPhone,
                              'debt_paid_by_name': staffName,
                              'debt_payment_method': selectedPaymentMethod,
                              'debt_paid_at': FieldValue.serverTimestamp(),
                              'debt_payments_history': existingHistory,
                            });
                          });

                          paidSuccess = true;
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  remainingDebtAfter > 0
                                      ? 'Частичная оплата ($selectedPaymentMethod) принята! Остаток долга: ${formatOrderAmount(remainingDebtAfter)} TMT'
                                      : 'Долг полностью погашен ($selectedPaymentMethod)!',
                                ),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        } catch (e) {
                          debugPrint('Ошибка погашения долга ($orderId): $e');
                          final friendly = _friendlyFirebaseError(e);
                          setDialogState(() {
                            isSaving = false;
                            validationError = friendly;
                          });
                        }
                      },
                icon: isSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(Icons.check_circle_outline),
                label: const Text('ОПЛАТИЛ ДОЛГ'),
              ),
            ],
          );
        },
      ),
    ),
  );

  amountCtrl.dispose();
  return paidSuccess;
}
