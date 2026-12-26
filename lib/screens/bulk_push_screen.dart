import '../theme/app_theme.dart';
import '../utils/debt_helper.dart';
import '../utils/loyalty_helper.dart';
import '../utils/phone_helper.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

class BulkPushScreen extends StatefulWidget {
  const BulkPushScreen({super.key});

  @override
  State<BulkPushScreen> createState() => _BulkPushScreenState();
}

class _BulkPushScreenState extends State<BulkPushScreen> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _bodyController = TextEditingController();

  // RBAC (строго send_push / Владелец)
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _isCheckingAccess = true;

  // Сегменты и фильтры
  bool _onlyDebtors = false;
  bool _onlyWithBonuses = false;
  bool _onlyInactive90 = false;
  bool _onlyWithRefills = false;
  String _selectedGender = 'Все';
  String _sortOrder = 'Сначала новые';

  Set<String> _selectedClientIds = {};
  bool _selectAll = false;
  bool _isSending = false;

  late final Stream<QuerySnapshot> _clientsStream;
  late final Stream<QuerySnapshot> _ordersStream;

  bool get _canSendPush =>
      _myRole == 'Владелец' || _myPermissions.contains('send_push');

  bool get _hasAnySegmentFilter =>
      _onlyDebtors ||
      _onlyWithBonuses ||
      _onlyInactive90 ||
      _onlyWithRefills ||
      _selectedGender != 'Все';

  @override
  void initState() {
    super.initState();
    _clientsStream = FirebaseFirestore.instance
        .collection('clients')
        .where('is_approved', isEqualTo: true)
        .snapshots();
    _ordersStream = FirebaseFirestore.instance.collection('orders').snapshots();
    _loadStaffAccess();
  }

  Future<void> _loadStaffAccess() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = (prefs.getString('employee_phone') ?? '').trim();
      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && mounted) {
          setState(() {
            _myRole = (doc.data()?['role'] ?? 'Сотрудник').toString();
            _myPermissions =
                (doc.data()?['permissions'] as List<dynamic>?) ?? [];
            _isCheckingAccess = false;
          });
          return;
        }
      }
    } catch (_) {}
    if (mounted) setState(() => _isCheckingAccess = false);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  String _phoneKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return normalizeTmPhone(trimmed) ?? trimmed;
  }

  int _readClientBonusBalance(Map<String, dynamic> data) {
    final rawBalance = data['bonus_balance'];
    if (rawBalance != null) {
      if (rawBalance is num) return rawBalance.toInt();
      final parsed = int.tryParse(rawBalance.toString());
      if (parsed != null) return parsed;
    }
    return getClientBonuses(data);
  }

  double _getClientDebt(
    String docId,
    Map<String, dynamic> data,
    Map<String, double> debtByPhone,
  ) {
    final idKey = _phoneKey(docId);
    final phoneKey = _phoneKey((data['phone'] ?? '').toString());
    final byId = idKey.isNotEmpty ? (debtByPhone[idKey] ?? 0.0) : 0.0;
    final byPhone = (phoneKey.isNotEmpty && phoneKey != idKey)
        ? (debtByPhone[phoneKey] ?? 0.0)
        : 0.0;
    return byId > byPhone ? byId : byPhone;
  }

  DateTime? _getClientLastVisit(
    String docId,
    Map<String, dynamic> data,
    Map<String, DateTime> lastOrderDateByPhone,
  ) {
    DateTime? best;
    void consider(DateTime? candidate) {
      if (candidate == null) return;
      if (best == null || candidate.isAfter(best!)) {
        best = candidate;
      }
    }

    consider((data['last_seen'] as Timestamp?)?.toDate());
    consider((data['last_active'] as Timestamp?)?.toDate());

    final idKey = _phoneKey(docId);
    final phoneKey = _phoneKey((data['phone'] ?? '').toString());
    if (idKey.isNotEmpty) consider(lastOrderDateByPhone[idKey]);
    if (phoneKey.isNotEmpty) consider(lastOrderDateByPhone[phoneKey]);

    if (best == null) {
      consider((data['created_at'] as Timestamp?)?.toDate());
    }
    return best;
  }

  bool _isInactiveOver90Days(DateTime? lastVisit, DateTime now) {
    if (lastVisit == null) return false;
    return now.difference(lastVisit).inDays > 90;
  }

  void _resetFilters() {
    setState(() {
      _onlyDebtors = false;
      _onlyWithBonuses = false;
      _onlyInactive90 = false;
      _onlyWithRefills = false;
      _selectedGender = 'Все';
      _selectAll = false;
      _selectedClientIds.clear();
    });
  }

  void _applyDebtorTemplate({required bool endOfMonth}) {
    setState(() {
      _titleController.text = 'Напоминание об оплате — MService';
      _bodyController.text = endOfMonth
          ? 'Здравствуйте! Напоминаем, что по вашим заказам в MService остался незакрытый баланс. Просим закрыть долг до конца месяца. По вопросам пишите нам в чат.'
          : 'Здравствуйте! Напоминаем, что по вашим заказам в MService есть незакрытый остаток. Будем благодарны за оплату до конца этой недели. Спасибо!';
    });
  }

  void _toggleSelectAll(bool? val, List<DocumentSnapshot> filteredDocs) {
    setState(() {
      _selectAll = val ?? false;
      if (_selectAll) {
        _selectedClientIds = filteredDocs.map((d) => d.id).toSet();
      } else {
        _selectedClientIds.clear();
      }
    });
  }

  void _toggleClient(String clientId, int totalFilteredCount) {
    setState(() {
      if (_selectedClientIds.contains(clientId)) {
        _selectedClientIds.remove(clientId);
        _selectAll = false;
      } else {
        _selectedClientIds.add(clientId);
        if (_selectedClientIds.length >= totalFilteredCount &&
            totalFilteredCount > 0) {
          _selectAll = true;
        }
      }
    });
  }

  Future<void> _sendPushNotifications(List<String> targetIds) async {
    if (!_canSendPush) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Недостаточно прав для отправки рассылок'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final title = _titleController.text.trim();
    final body = _bodyController.text.trim();

    if (title.isEmpty || body.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Заполните заголовок и текст рассылки!'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (targetIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Выберите хотя бы одного клиента!'),
          backgroundColor: context.appColors.warning,
        ),
      );
      return;
    }

    setState(() => _isSending = true);

    try {
      final prefs = await SharedPreferences.getInstance();
      final createdBy = (prefs.getString('employee_phone') ?? '').trim();
      final count = targetIds.length;

      // Отправляем задание на сервер (Render-воркер / Cloud Function onPushCampaignCreated)
      await FirebaseFirestore.instance.collection('push_campaigns').add({
        'title': title,
        'body': body,
        'target_client_ids': targetIds,
        'created_by': createdBy,
        'status': 'pending',
        'created_at': FieldValue.serverTimestamp(),
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Рассылка поставлена в очередь для $count клиентов!'),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка отправки: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Widget _buildSegmentChip({
    required String label,
    required int count,
    required IconData icon,
    required bool selected,
    required Color activeColor,
    required VoidCallback onTap,
  }) {
    final c = context.appColors;
    return FilterChip(
      selected: selected,
      showCheckmark: false,
      avatar: Icon(
        icon,
        size: 16,
        color: selected ? Colors.white : activeColor,
      ),
      label: Text(
        '$label ($count)',
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: selected ? Colors.white : c.textPrimary,
        ),
      ),
      backgroundColor: c.surface,
      selectedColor: activeColor,
      side: BorderSide(
        color: selected ? activeColor : c.border,
        width: 1,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      onSelected: (_) => onTap(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.appColors;

    if (_isCheckingAccess) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Маркетинговая рассылка')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (!_canSendPush) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Маркетинговая рассылка')),
        body: ResponsiveBody(
          preset: ResponsivePreset.form,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lock_outline_rounded, size: 56, color: c.danger),
                  const SizedBox(height: 12),
                  Text(
                    'Нет доступа к массовым рассылкам',
                    textAlign: TextAlign.center,
                    style: AppTheme.displayStyle(
                      fontSize: 18,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Обратитесь к владельцу для выдачи права «Отправлять Push-рассылки».',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Маркетинговая рассылка'),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.form,
        child: StreamBuilder<QuerySnapshot>(
          stream: _ordersStream,
          builder: (context, ordersSnapshot) {
            final Map<String, double> debtByPhone = {};
            final Map<String, DateTime> lastOrderDateByPhone = {};

            if (ordersSnapshot.hasData) {
              for (final oDoc in ordersSnapshot.data!.docs) {
                final oData = oDoc.data() as Map<String, dynamic>;
                final pKey = _phoneKey((oData['phone'] ?? '').toString());
                if (pKey.isEmpty) continue;

                final status = (oData['status'] ?? '').toString();
                if (status != 'canceled') {
                  final ts = (oData['completed_at'] ?? oData['created_at'])
                      as Timestamp?;
                  if (ts != null) {
                    final dt = ts.toDate();
                    final prev = lastOrderDateByPhone[pKey];
                    if (prev == null || dt.isAfter(prev)) {
                      lastOrderDateByPhone[pKey] = dt;
                    }
                  }
                }

                if (status == 'completed' && !isOrderJustDelayed(oData)) {
                  final d = getOrderDebt(oData);
                  if (d > 0) {
                    debtByPhone[pKey] = (debtByPhone[pKey] ?? 0.0) + d;
                  }
                }
              }
            }

            return StreamBuilder<QuerySnapshot>(
              stream: _clientsStream,
              builder: (context, clientsSnapshot) {
                final bool isLoading =
                    clientsSnapshot.connectionState == ConnectionState.waiting;
                final now = DateTime.now();

                // База доступных к пушу клиентов (одобренные + есть FCM-токен)
                final List<QueryDocumentSnapshot> reachableClients =
                    (clientsSnapshot.data?.docs ?? []).where((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final token = (data['fcm_token'] ?? '').toString().trim();
                  return token.isNotEmpty;
                }).toList();

                // Счётчики по сегментам для чипов
                int debtorsTotal = 0;
                int bonusTotal = 0;
                int inactive90Total = 0;
                int refillsTotal = 0;

                for (final doc in reachableClients) {
                  final data = doc.data() as Map<String, dynamic>;
                  if (_getClientDebt(doc.id, data, debtByPhone) > 0) {
                    debtorsTotal++;
                  }
                  if (_readClientBonusBalance(data) > 0) {
                    bonusTotal++;
                  }
                  final lastVisit =
                      _getClientLastVisit(doc.id, data, lastOrderDateByPhone);
                  if (_isInactiveOver90Days(lastVisit, now)) {
                    inactive90Total++;
                  }
                  if (getClientRefills(data) > 0) {
                    refillsTotal++;
                  }
                }

                // Применяем активные фильтры-сегменты локально (0 составных индексов)
                final List<QueryDocumentSnapshot> filteredDocs =
                    reachableClients.where((doc) {
                  final data = doc.data() as Map<String, dynamic>;

                  if (_selectedGender != 'Все') {
                    final gender = (data['gender'] ?? 'Не указан').toString();
                    if (gender != _selectedGender) return false;
                  }
                  if (_onlyDebtors &&
                      _getClientDebt(doc.id, data, debtByPhone) <= 0) {
                    return false;
                  }
                  if (_onlyWithBonuses && _readClientBonusBalance(data) <= 0) {
                    return false;
                  }
                  if (_onlyInactive90) {
                    final lastVisit =
                        _getClientLastVisit(doc.id, data, lastOrderDateByPhone);
                    if (!_isInactiveOver90Days(lastVisit, now)) return false;
                  }
                  if (_onlyWithRefills && getClientRefills(data) <= 0) {
                    return false;
                  }
                  return true;
                }).toList();

                // Локальная сортировка
                filteredDocs.sort((a, b) {
                  final aData = a.data() as Map<String, dynamic>;
                  final bData = b.data() as Map<String, dynamic>;
                  if (_sortOrder == 'По сумме долга') {
                    final aDebt = _getClientDebt(a.id, aData, debtByPhone);
                    final bDebt = _getClientDebt(b.id, bData, debtByPhone);
                    final cmp = bDebt.compareTo(aDebt);
                    if (cmp != 0) return cmp;
                  }
                  final aTime = aData['created_at'] as Timestamp?;
                  final bTime = bData['created_at'] as Timestamp?;
                  if (aTime == null && bTime == null) return 0;
                  if (aTime == null) return 1;
                  if (bTime == null) return -1;
                  return _sortOrder == 'Сначала старые'
                      ? aTime.compareTo(bTime)
                      : bTime.compareTo(aTime);
                });

                final Set<String> visibleIds =
                    filteredDocs.map((d) => d.id).toSet();
                final List<String> activeSelectedIds = _selectedClientIds
                    .where((id) => visibleIds.contains(id))
                    .toList();
                final bool effectiveSelectAll = filteredDocs.isNotEmpty &&
                    activeSelectedIds.length == filteredDocs.length;

                return Column(
                  children: [
                    Expanded(
                      child: CustomScrollView(
                        slivers: [
                          // --- БЛОК 1: ФОРМА СООБЩЕНИЯ + ШАБЛОН ДЛЯ ДОЛЖНИКОВ ---
                          SliverToBoxAdapter(
                            child: Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: c.surface,
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black
                                        .withOpacity(isDark ? 0.3 : 0.05),
                                    blurRadius: 4,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  TextField(
                                    controller: _titleController,
                                    style: TextStyle(
                                      color: c.textPrimary,
                                      fontWeight: FontWeight.bold,
                                    ),
                                    decoration: InputDecoration(
                                      labelText:
                                          'Заголовок (Напр: Скидка 20% на чистку!)',
                                      prefixIcon: Icon(
                                        Icons.campaign,
                                        color: c.warning,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: _bodyController,
                                    maxLines: 3,
                                    style: TextStyle(color: c.textPrimary),
                                    decoration: const InputDecoration(
                                      labelText: 'Текст уведомления',
                                      alignLabelWithHint: true,
                                    ),
                                  ),
                                  if (_onlyDebtors) ...[
                                    const SizedBox(height: 12),
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: c.danger.withOpacity(0.08),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: c.danger.withOpacity(0.32),
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Icon(
                                                Icons.auto_fix_high_rounded,
                                                size: 16,
                                                color: c.danger,
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: Text(
                                                  'Быстрый шаблон напоминания должникам',
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: c.danger,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Wrap(
                                            spacing: 8,
                                            runSpacing: 8,
                                            children: [
                                              OutlinedButton.icon(
                                                style: OutlinedButton.styleFrom(
                                                  foregroundColor: c.danger,
                                                  side: BorderSide(
                                                    color: c.danger
                                                        .withOpacity(0.45),
                                                  ),
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                ),
                                                icon: const Icon(
                                                  Icons.event_note_rounded,
                                                  size: 16,
                                                ),
                                                label: const Text(
                                                    'До конца недели'),
                                                onPressed: () =>
                                                    _applyDebtorTemplate(
                                                  endOfMonth: false,
                                                ),
                                              ),
                                              OutlinedButton.icon(
                                                style: OutlinedButton.styleFrom(
                                                  foregroundColor: c.danger,
                                                  side: BorderSide(
                                                    color: c.danger
                                                        .withOpacity(0.45),
                                                  ),
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                ),
                                                icon: const Icon(
                                                  Icons.calendar_month_rounded,
                                                  size: 16,
                                                ),
                                                label: const Text(
                                                    'До конца месяца'),
                                                onPressed: () =>
                                                    _applyDebtorTemplate(
                                                  endOfMonth: true,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),

                          // --- БЛОК 2: СЕГМЕНТЫ (ЧИПЫ), ПОЛ И СОРТИРОВКА ---
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        'Сегменты аудитории',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      const Spacer(),
                                      if (_hasAnySegmentFilter)
                                        TextButton.icon(
                                          style: TextButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 0,
                                            ),
                                          ),
                                          icon: const Icon(Icons.refresh,
                                              size: 15),
                                          label: const Text('Сбросить'),
                                          onPressed: _resetFilters,
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      _buildSegmentChip(
                                        label: 'Должники',
                                        count: debtorsTotal,
                                        icon: Icons
                                            .account_balance_wallet_outlined,
                                        selected: _onlyDebtors,
                                        activeColor: c.danger,
                                        onTap: () => setState(() {
                                          _onlyDebtors = !_onlyDebtors;
                                          _selectAll = false;
                                          _selectedClientIds.clear();
                                        }),
                                      ),
                                      _buildSegmentChip(
                                        label: 'С бонусами',
                                        count: bonusTotal,
                                        icon: Icons.stars_rounded,
                                        selected: _onlyWithBonuses,
                                        activeColor: c.warning,
                                        onTap: () => setState(() {
                                          _onlyWithBonuses = !_onlyWithBonuses;
                                          _selectAll = false;
                                          _selectedClientIds.clear();
                                        }),
                                      ),
                                      _buildSegmentChip(
                                        label: 'Давно не заходили (>90д)',
                                        count: inactive90Total,
                                        icon: Icons.schedule_rounded,
                                        selected: _onlyInactive90,
                                        activeColor: c.accent,
                                        onTap: () => setState(() {
                                          _onlyInactive90 = !_onlyInactive90;
                                          _selectAll = false;
                                          _selectedClientIds.clear();
                                        }),
                                      ),
                                      _buildSegmentChip(
                                        label: 'С картой заправок',
                                        count: refillsTotal,
                                        icon: Icons.print_rounded,
                                        selected: _onlyWithRefills,
                                        activeColor: c.success,
                                        onTap: () => setState(() {
                                          _onlyWithRefills = !_onlyWithRefills;
                                          _selectAll = false;
                                          _selectedClientIds.clear();
                                        }),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        'Пол:',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                      for (final g in const [
                                        'Все',
                                        'Мужской',
                                        'Женский'
                                      ])
                                        ChoiceChip(
                                          label: Text(
                                            g,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: _selectedGender == g
                                                  ? Colors.white
                                                  : c.textPrimary,
                                            ),
                                          ),
                                          selected: _selectedGender == g,
                                          showCheckmark: false,
                                          selectedColor: c.accent,
                                          backgroundColor: c.surface,
                                          side: BorderSide(
                                            color: _selectedGender == g
                                                ? c.accent
                                                : c.border,
                                          ),
                                          visualDensity: VisualDensity.compact,
                                          onSelected: (_) => setState(() {
                                            _selectedGender = g;
                                            _selectAll = false;
                                            _selectedClientIds.clear();
                                          }),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  DropdownButtonFormField<String>(
                                    value: _sortOrder,
                                    dropdownColor: c.surface,
                                    style: TextStyle(
                                      color: c.textPrimary,
                                      fontSize: 13,
                                    ),
                                    decoration: InputDecoration(
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      labelText: 'Сортировка',
                                      labelStyle:
                                          TextStyle(color: c.textSecondary),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                    ),
                                    items: const [
                                      'Сначала новые',
                                      'Сначала старые',
                                      'По сумме долга',
                                    ]
                                        .map((s) => DropdownMenuItem(
                                              value: s,
                                              child: Text(s),
                                            ))
                                        .toList(),
                                    onChanged: (v) {
                                      if (v != null) {
                                        setState(() => _sortOrder = v);
                                      }
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),

                          // --- БЛОК 3: ЖИВОЙ СЧЁТЧИК И "ВЫБРАТЬ ВСЕХ" ---
                          if (isLoading)
                            const SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(child: CircularProgressIndicator()),
                            )
                          else if (filteredDocs.isEmpty)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.filter_alt_off_outlined,
                                        size: 48,
                                        color: c.textSecondary,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        'Ни один клиент с Push-токеном не подходит под выбранные фильтры',
                                        textAlign: TextAlign.center,
                                        style:
                                            TextStyle(color: c.textSecondary),
                                      ),
                                      if (_hasAnySegmentFilter) ...[
                                        const SizedBox(height: 10),
                                        TextButton(
                                          onPressed: _resetFilters,
                                          child:
                                              const Text('Сбросить фильтры'),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            )
                          else ...[
                            SliverToBoxAdapter(
                              child: Column(
                                children: [
                                  Container(
                                    color: c.surfaceSubtle,
                                    child: CheckboxListTile(
                                      value: effectiveSelectAll,
                                      activeColor: c.accent,
                                      title: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              'Выбрать всех (${filteredDocs.length} чел.)',
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                color: c.textPrimary,
                                              ),
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 9,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: activeSelectedIds.isNotEmpty
                                                  ? c.accent.withOpacity(0.14)
                                                  : c.border.withOpacity(0.35),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                            child: Text(
                                              'Выбрано: ${activeSelectedIds.length}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                                color:
                                                    activeSelectedIds.isNotEmpty
                                                        ? c.accentText
                                                        : c.textSecondary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      onChanged: (val) =>
                                          _toggleSelectAll(val, filteredDocs),
                                    ),
                                  ),
                                  Divider(height: 1, color: c.border),
                                ],
                              ),
                            ),
                            SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final doc = filteredDocs[index];
                                  final docId = doc.id;
                                  final data =
                                      doc.data() as Map<String, dynamic>;
                                  final name =
                                      (data['name'] ?? 'Без имени').toString();
                                  final phone =
                                      (data['phone'] ?? docId).toString();
                                  final gender =
                                      (data['gender'] ?? 'Не указан').toString();
                                  final debt = _getClientDebt(
                                      docId, data, debtByPhone);
                                  final bonuses =
                                      _readClientBonusBalance(data);
                                  final refills = getClientRefills(data);
                                  final lastVisit = _getClientLastVisit(
                                      docId, data, lastOrderDateByPhone);

                                  final String visitStr = lastVisit != null
                                      ? DateFormat('dd.MM.yy').format(lastVisit)
                                      : '—';

                                  final bool isChecked =
                                      _selectedClientIds.contains(docId);

                                  return Column(
                                    children: [
                                      CheckboxListTile(
                                        value: isChecked,
                                        activeColor: c.warning,
                                        selectedTileColor:
                                            c.warning.withOpacity(0.12),
                                        selected: isChecked,
                                        title: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  color: c.textPrimary,
                                                ),
                                              ),
                                            ),
                                            if (debt > 0)
                                              Container(
                                                margin: const EdgeInsets.only(
                                                    left: 6),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: c.danger
                                                      .withOpacity(0.12),
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                  border: Border.all(
                                                    color: c.danger
                                                        .withOpacity(0.35),
                                                  ),
                                                ),
                                                child: Text(
                                                  'Долг ${formatOrderAmount(debt)} TMT',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w700,
                                                    color: c.danger,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                        subtitle: Padding(
                                          padding:
                                              const EdgeInsets.only(top: 2),
                                          child: Wrap(
                                            spacing: 8,
                                            runSpacing: 2,
                                            children: [
                                              Text(
                                                '$phone • $gender',
                                                style: TextStyle(
                                                  color: c.textSecondary,
                                                  fontSize: 12,
                                                ),
                                              ),
                                              if (bonuses > 0)
                                                Text(
                                                  'Бонусы: $bonuses',
                                                  style: TextStyle(
                                                    color: c.warning,
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              if (refills > 0)
                                                Text(
                                                  'Заправок: $refills',
                                                  style: TextStyle(
                                                    color: c.success,
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              Text(
                                                'Визит: $visitStr',
                                                style: TextStyle(
                                                  color: c.textSecondary,
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        onChanged: (_) => _toggleClient(
                                          docId,
                                          filteredDocs.length,
                                        ),
                                      ),
                                      Divider(height: 1, color: c.border),
                                    ],
                                  );
                                },
                                childCount: filteredDocs.length,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),

                    // --- КНОПКА ОТПРАВКИ С SAFEAREA ---
                    Container(
                      decoration: BoxDecoration(
                        color: c.surface,
                        boxShadow: [
                          BoxShadow(
                            color:
                                Colors.black.withOpacity(isDark ? 0.3 : 0.05),
                            blurRadius: 4,
                            offset: const Offset(0, -2),
                          ),
                        ],
                      ),
                      child: SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: SizedBox(
                            width: double.infinity,
                            height: 50,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: c.accent,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onPressed: (_isSending ||
                                      activeSelectedIds.isEmpty)
                                  ? null
                                  : () =>
                                      _sendPushNotifications(activeSelectedIds),
                              icon: _isSending
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.send),
                              label: Text(
                                _isSending
                                    ? 'ОТПРАВКА...'
                                    : 'ОТПРАВИТЬ (${activeSelectedIds.length} КЛИЕНТАМ)',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15.5,
                                  letterSpacing: 0.8,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}
