import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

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

/// Возвращает актуальную сумму долга по заказу (учитывает и новый has_debt/debt_amount_num, и старый String).
double getOrderDebt(Map<String, dynamic> data) {
  if (data['has_debt'] == false) return 0.0;
  final double debt =
      parseOrderAmount(data['debt_amount_num'] ?? data['debt_amount']);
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
        final isDark = Theme.of(dialogCtx).brightness == Brightness.dark;
        return AlertDialog(
          backgroundColor: Theme.of(dialogCtx).cardColor,
          title: const Row(
            children: [
              Icon(Icons.payments_outlined, color: Colors.green),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Принять оплату долга',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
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
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Colors.red[600],
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: amountCtrl,
                enabled: !isSaving,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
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
                  border: const OutlineInputBorder(),
                  prefixIcon: const Icon(
                    Icons.account_balance_wallet,
                    color: Colors.green,
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.pop(ctx),
              child: const Text('Отмена', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green[600],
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

                          final double currentPaid = parseOrderAmount(
                            current['paid_cash'] ??
                                current['paid_amount_num'] ??
                                current['paid_amount'],
                          );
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
