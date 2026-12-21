import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import '../utils/debt_helper.dart';
import 'order_details_screen.dart';

class DebtorsScreen extends StatefulWidget {
  const DebtorsScreen({super.key});

  @override
  State<DebtorsScreen> createState() => _DebtorsScreenState();
}

class _DebtorsScreenState extends State<DebtorsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _myPhone = 'admin';
  String _myName = 'Администратор';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _loadingUser = true;

  @override
  void initState() {
    super.initState();
    _loadUser();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadUser() async {
    final prefs = await SharedPreferences.getInstance();
    final phone = prefs.getString('employee_phone') ?? 'admin';
    String name = 'Администратор';
    String role = 'Сотрудник';
    List<dynamic> perms = [];

    if (phone != 'admin') {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists) {
          name = (doc.data()?['name'] ?? 'Сотрудник').toString();
          role = (doc.data()?['role'] ?? 'Сотрудник').toString();
          perms = (doc.data()?['permissions'] as List<dynamic>?) ?? [];
        }
      } catch (_) {}
    } else {
      role = 'admin';
    }

    if (mounted) {
      setState(() {
        _myPhone = phone;
        _myName = name;
        _myRole = role;
        _myPermissions = perms;
        _loadingUser = false;
      });
    }
  }

  String _formatClientLine(Map<String, dynamic> data) {
    final phone = (data['phone'] ?? '').toString().trim();
    final name = (data['client_name'] ?? '').toString().trim();
    final hasName = name.isNotEmpty &&
        name.toLowerCase() != 'без имени' &&
        name.toLowerCase() != 'неизвестный клиент' &&
        name.toLowerCase() != 'неизвестный пользователь';
    if (phone.isNotEmpty && hasName) return '$phone • $name';
    if (phone.isNotEmpty) return phone;
    return hasName ? name : 'Клиент не указан';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool hasAccess = canManageOrdersAndDebts(_myRole, _myPermissions);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: isDark ? Colors.grey[900] : Colors.red[800],
        foregroundColor: Colors.white,
        title: const Text('Должники'),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.list,
        child: _loadingUser
          ? const Center(child: CircularProgressIndicator())
          : !hasAccess
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24.0),
                    child: Text(
                      'Доступ к списку должников есть только у Владельца, Администратора и Менеджера.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey, fontSize: 16),
                    ),
                  ),
                )
              : StreamBuilder<QuerySnapshot>(
                  stream: FirebaseFirestore.instance
                      .collection('orders')
                      .where('status', isEqualTo: 'completed')
                      .snapshots(),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snapshot.hasError) {
                      return Center(
                        child: Text(
                          'Ошибка загрузки: ${snapshot.error}',
                          style: const TextStyle(color: Colors.red),
                        ),
                      );
                    }

                    final allDocs = snapshot.data?.docs ?? [];
                    var debtDocs = allDocs.where((doc) {
                      final data = doc.data() as Map<String, dynamic>;
                      return getOrderDebt(data) > 0;
                    }).toList();

                    double totalDebt = 0;
                    final Set<String> uniqueDebtors = {};
                    for (final doc in debtDocs) {
                      final data = doc.data() as Map<String, dynamic>;
                      totalDebt += getOrderDebt(data);
                      final p = (data['phone'] ?? '').toString().trim();
                      if (p.isNotEmpty) uniqueDebtors.add(p);
                    }

                    if (_searchQuery.isNotEmpty) {
                      final q = _searchQuery.toLowerCase();
                      debtDocs = debtDocs.where((doc) {
                        final d = doc.data() as Map<String, dynamic>;
                        return (d['client_name'] ?? '').toString().toLowerCase().contains(q) ||
                            (d['phone'] ?? '').toString().toLowerCase().contains(q) ||
                            (d['problem'] ?? '').toString().toLowerCase().contains(q) ||
                            (d['device_type'] ?? '').toString().toLowerCase().contains(q);
                      }).toList();
                    }

                    debtDocs.sort((a, b) {
                      final aTs = (a.data() as Map<String, dynamic>)['completed_at'] as Timestamp? ??
                          (a.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
                      final bTs = (b.data() as Map<String, dynamic>)['completed_at'] as Timestamp? ??
                          (b.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
                      if (aTs == null && bTs == null) return 0;
                      if (aTs == null) return 1;
                      if (bTs == null) return -1;
                      return bTs.compareTo(aTs);
                    });

                    return Column(
                      children: [
                        Container(
                          margin: const EdgeInsets.all(12),
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [Colors.red[800]!, Colors.red[600]!],
                            ),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'ОБЩАЯ СУММА ДОЛГОВ',
                                    style: TextStyle(
                                      color: Colors.white70,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 1.0,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${formatOrderAmount(totalDebt)} TMT',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 26,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ],
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    'Заказов: ${debtDocs.length}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    'Клиентов: ${uniqueDebtors.length}',
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                          child: TextField(
                            controller: _searchController,
                            style: TextStyle(color: isDark ? Colors.white : Colors.black87),
                            onChanged: (v) => setState(() => _searchQuery = v.trim()),
                            decoration: InputDecoration(
                              hintText: 'Поиск по номеру, имени или описанию...',
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: _searchQuery.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.clear, color: Colors.red),
                                      onPressed: () {
                                        _searchController.clear();
                                        setState(() => _searchQuery = '');
                                      },
                                    )
                                  : null,
                              filled: true,
                              fillColor: isDark ? Colors.grey[850] : Colors.grey[100],
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: debtDocs.isEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.verified_outlined,
                                        size: 64,
                                        color: Colors.green[400],
                                      ),
                                      const SizedBox(height: 12),
                                      const Text(
                                        'Незакрытых долгов нет!',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.grey,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : ListView.builder(
                                  padding: EdgeInsets.only(
                                    left: 12,
                                    right: 12,
                                    bottom: MediaQuery.of(context).padding.bottom + 24,
                                  ),
                                  itemCount: debtDocs.length,
                                  itemBuilder: (context, index) {
                                    final doc = debtDocs[index];
                                    final data = doc.data() as Map<String, dynamic>;
                                    final double debt = getOrderDebt(data);
                                    final double price = parseOrderAmount(
                                      data['price_num'] ?? data['price'],
                                    );
                                    final double paid = parseOrderAmount(
                                      data['paid_amount_num'] ?? data['paid_amount'],
                                    );
                                    final problem = (data['problem'] ?? '').toString().trim();
                                    final titleText = problem.isNotEmpty
                                        ? problem
                                        : (data['device_type'] ?? 'Заказ').toString();
                                    final ts = (data['completed_at'] ?? data['created_at'])
                                        as Timestamp?;
                                    final dateStr = ts != null
                                        ? DateFormat('dd.MM.yy HH:mm').format(ts.toDate())
                                        : '—';

                                    return Card(
                                      margin: const EdgeInsets.only(bottom: 10),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                        side: BorderSide(
                                          color: Colors.red.withOpacity(0.4),
                                          width: 1.5,
                                        ),
                                      ),
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: () => Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => OrderDetailsScreen(
                                              orderId: doc.id,
                                              orderData: data,
                                            ),
                                          ),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.all(14),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      titleText,
                                                      maxLines: 2,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontWeight: FontWeight.bold,
                                                        fontSize: 15,
                                                        color: isDark
                                                            ? Colors.white
                                                            : Colors.black87,
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: Colors.red[700],
                                                      borderRadius: BorderRadius.circular(8),
                                                    ),
                                                    child: Text(
                                                      'Долг: ${formatOrderAmount(debt)} TMT',
                                                      style: const TextStyle(
                                                        color: Colors.white,
                                                        fontWeight: FontWeight.bold,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 6),
                                              Text(
                                                _formatClientLine(data),
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600,
                                                  color: isDark
                                                      ? Colors.blue[200]
                                                      : Colors.blueGrey[800],
                                                ),
                                              ),
                                              const SizedBox(height: 6),
                                              Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.spaceBetween,
                                                children: [
                                                  Text(
                                                    'Оплачено ${formatOrderAmount(paid)} из ${formatOrderAmount(price)} TMT • $dateStr',
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      color: isDark
                                                          ? Colors.white54
                                                          : Colors.grey[600],
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 10),
                                              Align(
                                                alignment: Alignment.centerRight,
                                                child: ElevatedButton.icon(
                                                  style: ElevatedButton.styleFrom(
                                                    backgroundColor: Colors.green[600],
                                                    foregroundColor: Colors.white,
                                                    padding: const EdgeInsets.symmetric(
                                                      horizontal: 14,
                                                      vertical: 8,
                                                    ),
                                                  ),
                                                  onPressed: () => showPayDebtDialog(
                                                    context: context,
                                                    orderId: doc.id,
                                                    orderData: data,
                                                    staffPhone: _myPhone,
                                                    staffName: _myName,
                                                  ),
                                                  icon: const Icon(Icons.check, size: 18),
                                                  label: const Text(
                                                    'ОПЛАТИЛ ДОЛГ',
                                                    style: TextStyle(
                                                      fontWeight: FontWeight.bold,
                                                      fontSize: 12,
                                                    ),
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
                        ),
                      ],
                    );
                  },
                ),
      ),
    );
  }
}
