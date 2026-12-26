import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../theme/app_theme.dart';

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
/// - Перенесённые заказы (is_just_delayed == true) и отменённые не дают долг.
/// - Заказы, оплаченные бонусами на 100% (cash_due == 0), никогда не попадают в должники.
/// - При явном закрытии долга (has_debt == false) возвращает 0.
double getOrderDebt(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return 0.0;
  if (data['status'] == 'canceled') return 0.0;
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

String _friendlyFirebaseError(Object error) {
  if (error is _DebtValidationException) {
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

/// Диалог полного или частичного погашения долга с проверкой суммы ДО обращения к Firestore
/// и атомарной транзакцией.
Future<bool> showPayDebtDialog({
  required BuildContext context,
  required String orderId,
  required Map<String, dynamic> orderData,
  required String staffPhone,
  required String staffName,
}) async {
  final double initialDebt = getOrderDebt(orderData);
  if (initialDebt <= 0) return false;

  final amountCtrl = TextEditingController(text: formatOrderAmount(initialDebt));
  bool isSaving = false;
  bool paidSuccess = false;
  String? validationError;

  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (dialogCtx, setDialogState) {
        final c = dialogCtx.appColors;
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
          content: Column(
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
            ],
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

                      setDialogState(() {
                        validationError = null;
                        isSaving = true;
                      });

                      try {
                        final orderRef = FirebaseFirestore.instance
                            .collection('orders')
                            .doc(orderId);

                        double remainingDebtAfter = 0;

                        await FirebaseFirestore.instance
                            .runTransaction((tx) async {
                          final snap = await tx.get(orderRef);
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

                          final double currentPaid = getOrderPaidCash(current);
                          final double newPaid =
                              ((currentPaid + payValue) * 100).round() / 100.0;
                          double newDebt =
                              ((currentDebt - payValue) * 100).round() / 100.0;
                          if (newDebt < 0.01) newDebt = 0.0;
                          remainingDebtAfter = newDebt;

                          final bool stillHasDebt = newDebt > 0.009;

                          final List<dynamic> existingHistory =
                              current['debt_payments_history'] is List
                                  ? List<dynamic>.from(
                                      current['debt_payments_history'] as List,
                                    )
                                  : <dynamic>[];
                          existingHistory.add({
                            'amount': payValue,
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
                                    ? 'Частичная оплата принята! Остаток долга: ${formatOrderAmount(remainingDebtAfter)} TMT'
                                    : 'Долг полностью погашен!',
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
  );

  amountCtrl.dispose();
  return paidSuccess;
}
