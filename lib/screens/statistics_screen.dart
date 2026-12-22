import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'cash_register_screen.dart'; // Импорт нового экрана кассы

class StatisticsScreen extends StatefulWidget {
  const StatisticsScreen({super.key});

  @override
  State<StatisticsScreen> createState() => _StatisticsScreenState();
}

class _StatisticsScreenState extends State<StatisticsScreen> {
  String _selectedPeriod = 'За 30 дней';
  final List<String> _periods = ['Сегодня', 'За 7 дней', 'За 30 дней', 'За всё время'];

  bool _isWithinPeriod(Timestamp? timestamp) {
    if (timestamp == null) return false;
    if (_selectedPeriod == 'За всё время') return true;

    final date = timestamp.toDate();
    final now = DateTime.now();

    if (_selectedPeriod == 'Сегодня') {
      return date.year == now.year && date.month == now.month && date.day == now.day;
    } else if (_selectedPeriod == 'За 7 дней') {
      final weekAgo = now.subtract(const Duration(days: 7));
      return date.isAfter(weekAgo);
    } else if (_selectedPeriod == 'За 30 дней') {
      final monthAgo = now.subtract(const Duration(days: 30));
      return date.isAfter(monthAgo);
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Бизнес Статистика'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8.0),
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.success,
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
              icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
              label: const Text('КАССА', style: TextStyle(fontWeight: FontWeight.bold)),
              onPressed: () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => const CashRegisterScreen()));
              },
            ),
          )
        ],
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.wide,
        child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              boxShadow: [BoxShadow(color: Colors.black.withOpacity(isDark ? 0.3 : 0.05), blurRadius: 5, offset: const Offset(0, 2))],
            ),
            child: Row(
              children: [
                Icon(Icons.calendar_month, color: isDark ? Colors.white54 : Colors.blueGrey),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedPeriod,
                      dropdownColor: Theme.of(context).cardColor,
                      isExpanded: true,
                      icon: Icon(Icons.keyboard_arrow_down, color: isDark ? Colors.white : Colors.black87),
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: isDark ? Colors.white : Colors.black87),
                      items: _periods.map((String p) => DropdownMenuItem<String>(value: p, child: Text(p))).toList(),
                      onChanged: (val) {
                        if (val != null) setState(() => _selectedPeriod = val);
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance.collection('orders').where('status', isEqualTo: 'completed').snapshots(),
              builder: (context, ordersSnapshot) {
                if (ordersSnapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                double totalRevenue = 0;
                double totalPaid = 0; 
                double totalDebt = 0;
                int ordersCount = 0;

                if (ordersSnapshot.hasData) {
                  for (var doc in ordersSnapshot.data!.docs) {
                    final data = doc.data() as Map<String, dynamic>;
                    final completedAt = data['completed_at'] as Timestamp?;
                    
                    if (_isWithinPeriod(completedAt)) {
                      ordersCount++;
                      double price = double.tryParse(data['price']?.toString() ?? '0') ?? 0;
                      double paid = double.tryParse(data['paid_amount']?.toString() ?? price.toString()) ?? 0;
                      double debt = double.tryParse(data['debt_amount']?.toString() ?? '0') ?? 0;

                      totalRevenue += price;
                      totalPaid += paid;
                      totalDebt += debt;
                    }
                  }
                }

                double averageCheck = ordersCount > 0 ? (totalRevenue / ordersCount) : 0;

                return ListView(
                  padding: EdgeInsets.only(left: 16.0, right: 16.0, top: 16.0, bottom: MediaQuery.of(context).padding.bottom + 80),
                  children: [
                    Text('ПРОДАЖИ И ЗАКАЗЫ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textSecondary, letterSpacing: 1.2)),
                    const SizedBox(height: 8),
                    _buildMetricCard(title: 'ОБЩАЯ ВЫРУЧКА', amount: totalRevenue, icon: Icons.insights, color: c.accent, isDark: isDark, isLarge: true),
                    const SizedBox(height: 12),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _buildMetricCard(title: 'Выполнено заказов', amount: ordersCount.toDouble(), icon: Icons.check_circle_outline, color: c.success, isDark: isDark, isCurrency: false)),
                          const SizedBox(width: 12),
                          Expanded(child: _buildMetricCard(title: 'Средний чек', amount: averageCheck, icon: Icons.receipt_long_outlined, color: c.accentText, isDark: isDark)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),

                    Text('ДВИЖЕНИЕ СРЕДСТВ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textSecondary, letterSpacing: 1.2)),
                    const SizedBox(height: 8),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _buildMetricCard(title: 'ФАКТ. ОПЛАЧЕНО', amount: totalPaid, icon: Icons.account_balance_wallet_outlined, color: c.success, isDark: isDark)),
                          const SizedBox(width: 12),
                          Expanded(child: _buildMetricCard(title: 'ДОЛГИ КЛИЕНТОВ', amount: totalDebt, icon: Icons.warning_amber_rounded, color: c.warning, isDark: isDark)),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildMetricCard({required String title, required double amount, required IconData icon, required Color color, required bool isDark, bool isLarge = false, bool isCurrency = true}) {
    final c = context.appColors;
    final Color cardBg = isLarge
        ? Color.alphaBlend(color.withOpacity(isDark ? 0.16 : 0.08), c.surface)
        : c.surface;
    return Card(
      elevation: 0,
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: isLarge ? color.withOpacity(0.45) : c.border, width: 1),
      ),
      child: Padding(
        padding: EdgeInsets.all(isLarge ? 20.0 : 16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: isLarge ? 26 : 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(color: c.textSecondary, fontWeight: FontWeight.w700, fontSize: isLarge ? 13.5 : 12),
                  ),
                ),
              ],
            ),
            SizedBox(height: isLarge ? 12 : 10),
            Text(
              '${amount.toStringAsFixed(0)} ${isCurrency ? 'TMT' : 'шт'}',
              style: AppTheme.displayStyle(
                fontSize: isLarge ? 30 : 22,
                fontWeight: FontWeight.w800,
                color: isLarge ? (isDark ? c.textPrimary : color) : c.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
