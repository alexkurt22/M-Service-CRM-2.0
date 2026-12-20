import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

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
  return rounded.toStringAsFixed(rounded * 10 == (rounded * 10).truncateToDouble() ? 1 : 2);
}

/// Возвращает актуальную сумму долга по заказу (учитывает и новый has_debt/debt_amount_num, и старый String).
double getOrderDebt(Map<String, dynamic> data) {
  if (data['has_debt'] == false) return 0.0;
  final double debt = parseOrderAmount(data['debt_amount_num'] ?? data['debt_amount']);
  return debt > 0.009 ? debt : 0.0;
}

/// Права на управление долгами, переназначение мастера и просмотр списка «Должники»
/// (только Владелец, Администратор, Менеджер или права view_finance / view_all_orders).
bool canManageOrdersAndDebts(String role, List<dynamic> permissions) {
  final r = role.trim();
  if (r == 'Владелец' || r == 'Администратор' || r == 'Менеджер' || r == 'admin') {
    return true;
  }
  return permissions.contains('view_finance') || permissions.contains('view_all_orders');
}

/// Диалог полного или частичного погашения долга с атомарной транзакцией Firestore.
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
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
                decoration: const InputDecoration(
                  labelText: 'Сумма оплаты (TMT)',
                  helperText: 'Оставьте полную сумму или введите частичную оплату',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.account_balance_wallet, color: Colors.green),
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
                      final payValue = parseOrderAmount(amountCtrl.text);
                      if (payValue <= 0) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Введите корректную сумму больше 0'),
                            backgroundColor: Colors.red,
                          ),
                        );
                        return;
                      }

                      setDialogState(() => isSaving = true);
                      try {
                        final orderRef = FirebaseFirestore.instance
                            .collection('orders')
                            .doc(orderId);

                        double remainingDebtAfter = 0;

                        await FirebaseFirestore.instance.runTransaction((tx) async {
                          final snap = await tx.get(orderRef);
                          if (!snap.exists || snap.data() == null) {
                            throw Exception('Заказ не найден');
                          }
                          final current = snap.data()!;
                          final currentDebt = getOrderDebt(current);
                          if (currentDebt <= 0) {
                            throw Exception('Долг по этому заказу уже погашен');
                          }

                          final double actualPayment =
                              payValue > currentDebt ? currentDebt : payValue;
                          final double currentPaid = parseOrderAmount(
                            current['paid_amount_num'] ?? current['paid_amount'],
                          );
                          final double newPaid =
                              ((currentPaid + actualPayment) * 100).round() / 100.0;
                          double newDebt =
                              ((currentDebt - actualPayment) * 100).round() / 100.0;
                          if (newDebt < 0.01) newDebt = 0.0;
                          remainingDebtAfter = newDebt;

                          final bool stillHasDebt = newDebt > 0.009;

                          tx.update(orderRef, {
                            'paid_amount': formatOrderAmount(newPaid),
                            'paid_amount_num': newPaid,
                            'debt_amount': formatOrderAmount(newDebt),
                            'debt_amount_num': newDebt,
                            'has_debt': stillHasDebt,
                            'debt_paid_by': staffPhone,
                            'debt_paid_by_name': staffName,
                            'debt_paid_at': FieldValue.serverTimestamp(),
                            'debt_payments_history': FieldValue.arrayUnion([
                              {
                                'amount': actualPayment,
                                'by_phone': staffPhone,
                                'by_name': staffName,
                                'paid_at': Timestamp.now(),
                              }
                            ]),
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
                        setDialogState(() => isSaving = false);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                e.toString().replaceFirst('Exception: ', ''),
                              ),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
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
