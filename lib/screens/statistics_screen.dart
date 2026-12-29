import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../utils/analytics_helper.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/debt_helper.dart';
import '../widgets/responsive_layout.dart';
import 'cash_register_screen.dart';
import 'client_profile_screen.dart';

class StatisticsScreen extends StatefulWidget {
  const StatisticsScreen({super.key});

  @override
  State<StatisticsScreen> createState() => _StatisticsScreenState();
}

class _StatisticsScreenState extends State<StatisticsScreen> {
  // RBAC
  String _myRole = 'Сотрудник';
  String _myName = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _isLoadingRole = true;

  // Период по календарю (С даты — По дату), по умолчанию последние 3 месяца
  late DateTimeRange _dateRange;

  // Режим расчёта: true = Чистая прибыль (по умолчанию), false = Выручка
  bool _useNetProfit = true;

  // Единый фильтр (управляет всеми графиками и списками синхронно)
  StatsFilterConfig _filter = StatsFilterConfig.empty;

  // Режим графика: 0 = Динамика, 1 = Сезонность
  int _chartMode = 0;
  // Метрика графиков: false = Деньги (Прибыль/Выручка), true = Кол-во заказов
  bool _dynamicsShowOrders = false;
  bool _seasonalityShowOrders = false;
  // Скрытые годы в легенде сезонности
  final Set<int> _hiddenYears = {};
  // Топ-10 клиентов: false = За период, true = Всё время (с учётом Фильтра)
  bool _topClientsAllTime = false;

  // Все стримы строго в initState() — 0 новых составных индексов Firestore
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _completedOrdersStream;
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _dictionaryStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _shopCategoriesStream;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _productsStream;

  // Палитра линий и категорий (читаема на Light и Dark)
  static const List<Color> _seriesPalette = [
    Color(0xFF0066FF), // Синий MService
    Color(0xFF16A34A), // Зелёный
    Color(0xFFD97706), // Янтарный
    Color(0xFF9333EA), // Фиолетовый
    Color(0xFF0891B2), // Бирюзовый
    Color(0xFFDC2626), // Красный
    Color(0xFFEC4899), // Розовый
    Color(0xFF4F46E5), // Индиго
  ];

  bool get _hasFinanceAccess =>
      canViewFullCashRegister(_myRole, _myPermissions);

  @override
  void initState() {
    super.initState();
    _dateRange = defaultStatsDateRange();
    final db = FirebaseFirestore.instance;
    _completedOrdersStream = db
        .collection('orders')
        .where('status', isEqualTo: 'completed')
        .snapshots();
    _dictionaryStream = analyticsDictionaryDocRef(db).snapshots();
    _shopCategoriesStream = db.collection('shop_categories').snapshots();
    _productsStream = db.collection('products').snapshots();
    _loadStaffRole();
  }

  Future<void> _loadStaffRole() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = (prefs.getString('employee_phone') ?? '').trim();
      String role = 'Сотрудник';
      String name = 'Сотрудник';
      List<dynamic> perms = [];

      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && doc.data() != null) {
          role = (doc.data()!['role'] ?? 'Сотрудник').toString().trim();
          name = (doc.data()!['name'] ?? 'Сотрудник').toString().trim();
          perms = (doc.data()!['permissions'] as List<dynamic>?) ?? [];
        }
      }

      if (mounted) {
        setState(() {
          _myRole = role;
          _myName = name.isNotEmpty ? name : 'Сотрудник';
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

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: DateTimeRange(
        start: startOfDay(_dateRange.start),
        end: startOfDay(_dateRange.end),
      ),
      helpText: 'Выберите период (С даты — По дату)',
      cancelText: 'Отмена',
      confirmText: 'Применить',
      saveText: 'Применить',
      fieldStartLabelText: 'С даты',
      fieldEndLabelText: 'По дату',
      errorFormatText: 'Неверный формат даты',
      errorInvalidRangeText: 'Некорректный диапазон дат',
    );

    if (picked != null && mounted) {
      setState(() {
        _dateRange = DateTimeRange(
          start: startOfDay(picked.start),
          end: endOfDay(picked.end),
        );
      });
    }
  }

  String _formatDateRangeShort(DateTimeRange range) {
    final fmt = DateFormat('dd.MM.yy');
    final s = fmt.format(range.start);
    final e = fmt.format(range.end);
    if (s == e) return s;
    return '$s — $e';
  }

  // ===========================================================================
  // Шторка «Единый фильтр» (управляет всеми графиками и списками синхронно)
  // ===========================================================================

  Future<void> _showUnifiedFilterSheet({
    required AnalyticsDictionary dictionary,
    required List<String> allDirections,
    required List<String> allCategories,
    required List<MapEntry<String, String>> allMasters,
  }) async {
    Set<String> draftDirections = _filter.selectedDirections != null
        ? Set<String>.from(_filter.selectedDirections!)
        : Set<String>.from(allDirections);
    Set<String> draftCategories = _filter.selectedCategories != null
        ? Set<String>.from(_filter.selectedCategories!)
        : Set<String>.from(allCategories);
    String? draftMaster = _filter.selectedMasterKey;
    String? draftPayment = _filter.selectedPaymentMethod;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final c = sheetCtx.appColors;
          final bool allCatsChecked =
              allCategories.every((cat) => draftCategories.contains(cat));

          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 12,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.85,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 4,
                        decoration: BoxDecoration(
                          color: c.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(Icons.tune_rounded, color: c.accentText),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Фильтр статистики',
                            style: AppTheme.displayStyle(
                              fontSize: 17.5,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: Icon(Icons.close_rounded, color: c.textSecondary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 1. Направления
                            Text(
                              'НАПРАВЛЕНИЯ',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.8,
                                color: c.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            ...allDirections.map((dir) {
                              final checked = draftDirections.contains(dir);
                              return CheckboxListTile(
                                dense: true,
                                visualDensity: VisualDensity.compact,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                activeColor: c.accent,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                value: checked,
                                title: Text(
                                  dir,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: checked
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: c.textPrimary,
                                  ),
                                ),
                                onChanged: (val) => setSheetState(() {
                                  if (val == true) {
                                    draftDirections.add(dir);
                                  } else {
                                    draftDirections.remove(dir);
                                  }
                                }),
                              );
                            }),
                            const SizedBox(height: 12),

                            // 2. Услуги и категории
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'УСЛУГИ И КАТЕГОРИИ',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.8,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                  ),
                                  onPressed: () => setSheetState(() {
                                    if (allCatsChecked) {
                                      draftCategories.clear();
                                    } else {
                                      draftCategories =
                                          Set<String>.from(allCategories);
                                    }
                                  }),
                                  child: Text(
                                    allCatsChecked
                                        ? 'Снять все'
                                        : 'Выбрать все',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: c.accentText,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            ...allCategories.map((cat) {
                              final checked = draftCategories.contains(cat);
                              return CheckboxListTile(
                                dense: true,
                                visualDensity: VisualDensity.compact,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                activeColor: c.accent,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                value: checked,
                                title: Text(
                                  cat,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: checked
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: c.textPrimary,
                                  ),
                                ),
                                onChanged: (val) => setSheetState(() {
                                  if (val == true) {
                                    draftCategories.add(cat);
                                  } else {
                                    draftCategories.remove(cat);
                                  }
                                }),
                              );
                            }),

                            const SizedBox(height: 14),

                            // 3. Мастер
                            Text(
                              'МАСТЕР / СОТРУДНИК',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.8,
                                color: c.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            DropdownButtonFormField<String?>(
                              value: (draftMaster != null &&
                                      allMasters
                                          .any((m) => m.key == draftMaster))
                                  ? draftMaster
                                  : null,
                              dropdownColor: c.surface,
                              style: TextStyle(color: c.textPrimary),
                              decoration: const InputDecoration(
                                prefixIcon: Icon(Icons.engineering_outlined),
                                isDense: true,
                              ),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Все сотрудники'),
                                ),
                                ...allMasters.map(
                                  (m) => DropdownMenuItem<String?>(
                                    value: m.key,
                                    child: Text(
                                      m.value,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ],
                              onChanged: (val) =>
                                  setSheetState(() => draftMaster = val),
                            ),

                            const SizedBox(height: 14),

                            // 4. Способ оплаты
                            Text(
                              'СПОСОБ ОПЛАТЫ',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.8,
                                color: c.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                null,
                                CashPaymentMethod.cash,
                                CashPaymentMethod.card,
                                CashPaymentMethod.transfer,
                              ].map((method) {
                                final selected = draftPayment == method;
                                return ChoiceChip(
                                  showCheckmark: false,
                                  selected: selected,
                                  selectedColor: c.accent,
                                  backgroundColor: c.surfaceSubtle,
                                  side: BorderSide(
                                    color: selected ? c.accent : c.border,
                                  ),
                                  label: Text(
                                    method ?? 'Все',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: selected
                                          ? Colors.white
                                          : c.textPrimary,
                                    ),
                                  ),
                                  onSelected: (_) => setSheetState(
                                    () => draftPayment = method,
                                  ),
                                );
                              }).toList(),
                            ),
                            const SizedBox(height: 12),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.danger,
                              side: BorderSide(color: c.danger.withOpacity(0.5)),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                            ),
                            onPressed: () {
                              setState(() => _filter = StatsFilterConfig.empty);
                              Navigator.pop(ctx);
                            },
                            child: const FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'Сбросить',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: c.accent,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                            ),
                            onPressed: () {
                              final bool allDirsSelected = allDirections
                                  .every((d) => draftDirections.contains(d));
                              final bool allCatsSelected = allCategories
                                  .every((c) => draftCategories.contains(c));
                              setState(() {
                                _filter = StatsFilterConfig(
                                  selectedDirections: allDirsSelected
                                      ? null
                                      : Set<String>.from(draftDirections),
                                  selectedCategories: allCatsSelected
                                      ? null
                                      : Set<String>.from(draftCategories),
                                  selectedMasterKey: draftMaster,
                                  selectedPaymentMethod: draftPayment,
                                );
                              });
                              Navigator.pop(ctx);
                            },
                            icon: const Icon(Icons.check_rounded, size: 18),
                            label: const FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'Сформировать',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ===========================================================================
  // Очередь исключений «На разборе» (только для Владельца / view_finance)
  // ===========================================================================

  Future<void> _showReviewQueueSheet({
    required List<EnrichedAnalyticsOrder> reviewOrders,
    required AnalyticsDictionary dictionary,
    required List<String> storeCategories,
  }) async {
    if (!_hasFinanceAccess || reviewOrders.isEmpty) return;

    final List<String> serviceCatChoices = dictionary.allCategoryNames;
    final List<String> storeCatChoices = [
      ...storeCategories,
      if (!storeCategories.contains(kDirectionStore)) kDirectionStore,
    ];

    final Map<String, TextEditingController> costControllers = {};
    final Map<String, Set<String>> selectedCatsByOrder = {};
    final Set<String> savingOrderIds = {};
    final Set<String> resolvedOrderIds = {};

    for (final order in reviewOrders) {
      final existingCost = order.costPrice;
      final hasExplicitCost =
          order.data['cost_price'] != null ||
              order.data['cost_price_confirmed'] == true;
      costControllers[order.orderId] = TextEditingController(
        text: (existingCost > 0.009 || hasExplicitCost)
            ? formatCashAmount(existingCost)
            : '',
      );
      selectedCatsByOrder[order.orderId] = order.categories
          .where((c) => c != kUncategorizedLabel)
          .toSet();
    }

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final c = sheetCtx.appColors;
          final remaining = reviewOrders
              .where((o) => !resolvedOrderIds.contains(o.orderId))
              .toList();

          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 12,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.88,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 4,
                        decoration: BoxDecoration(
                          color: c.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(
                          Icons.playlist_add_check_circle_outlined,
                          color: c.warning,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'На разборе (${remaining.length})',
                            style: AppTheme.displayStyle(
                              fontSize: 17.5,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: Icon(Icons.close_rounded, color: c.textSecondary),
                        ),
                      ],
                    ),
                    Text(
                      'Укажите категории и/или себестоимость — после сохранения заказ сразу исчезнет из очереди и обновит статистику.',
                      style: TextStyle(fontSize: 12, color: c.textSecondary),
                    ),
                    const SizedBox(height: 12),
                    if (remaining.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Column(
                          children: [
                            Icon(
                              Icons.check_circle_outline_rounded,
                              size: 46,
                              color: c.success,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Все заказы разобраны!',
                              style: AppTheme.displayStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: remaining.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 10),
                          itemBuilder: (_, idx) {
                            final order = remaining[idx];
                            final bool isSaving =
                                savingOrderIds.contains(order.orderId);
                            final ctrl = costControllers[order.orderId]!;
                            final selectedCats =
                                selectedCatsByOrder[order.orderId]!;
                            final choices = order.isStore
                                ? <String>{
                                    ...storeCatChoices,
                                    ...serviceCatChoices,
                                  }.toList()
                                : serviceCatChoices;

                            final String docNum =
                                (order.data['doc_number'] ?? '')
                                    .toString()
                                    .trim();
                            final String orderLabel = docNum.isNotEmpty
                                ? docNum
                                : (order.orderId.length > 6
                                    ? '#${order.orderId.substring(0, 6).toUpperCase()}'
                                    : '#${order.orderId.toUpperCase()}');
                            final String clientName =
                                (order.data['client_name'] ?? 'Клиент')
                                    .toString()
                                    .trim();
                            final String jobText =
                                (order.data['job_details'] ??
                                        order.data['problem'] ??
                                        order.data['device_type'] ??
                                        '')
                                    .toString()
                                    .trim();
                            final String dateText = order.date != null
                                ? DateFormat('dd.MM.yyyy').format(order.date!)
                                : '';

                            return Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: c.surface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: c.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '$orderLabel • $clientName',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w800,
                                            color: c.textPrimary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '${formatCashAmount(order.revenue)} TMT',
                                        style: AppTheme.displayStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color: c.success,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (dateText.isNotEmpty ||
                                      jobText.isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      [
                                        if (dateText.isNotEmpty) dateText,
                                        if (jobText.isNotEmpty) jobText,
                                      ].join(' • '),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: [
                                      if (order.missingCategory)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: c.warning.withOpacity(0.16),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            'Без категории',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              color: c.warning,
                                            ),
                                          ),
                                        ),
                                      if (order.missingCost)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: c.danger.withOpacity(0.14),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            'Нет себестоимости',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              color: c.danger,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: choices.map((cat) {
                                      final active = selectedCats.contains(cat);
                                      return FilterChip(
                                        visualDensity: VisualDensity.compact,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        selected: active,
                                        selectedColor:
                                            c.accent.withOpacity(0.18),
                                        checkmarkColor: c.accentText,
                                        backgroundColor: c.surfaceSubtle,
                                        side: BorderSide(
                                          color: active ? c.accent : c.border,
                                        ),
                                        label: Text(
                                          cat,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: active
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: active
                                                ? c.accentText
                                                : c.textPrimary,
                                          ),
                                        ),
                                        onSelected: isSaving
                                            ? null
                                            : (val) => setSheetState(() {
                                                  if (val) {
                                                    selectedCats.add(cat);
                                                  } else {
                                                    selectedCats.remove(cat);
                                                  }
                                                }),
                                      );
                                    }).toList(),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: ctrl,
                                          enabled: !isSaving,
                                          keyboardType: const TextInputType
                                              .numberWithOptions(decimal: true),
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            color: c.textPrimary,
                                          ),
                                          decoration: const InputDecoration(
                                            labelText: 'Себестоимость (TMT)',
                                            hintText: '0',
                                            isDense: true,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: c.success,
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 12,
                                          ),
                                        ),
                                        onPressed: isSaving
                                            ? null
                                            : () async {
                                                if (order.missingCategory &&
                                                    selectedCats.isEmpty) {
                                                  ScaffoldMessenger.of(context)
                                                      .showSnackBar(
                                                    SnackBar(
                                                      content: const Text(
                                                        'Выберите хотя бы одну категорию',
                                                      ),
                                                      backgroundColor:
                                                          c.warning,
                                                    ),
                                                  );
                                                  return;
                                                }
                                                setSheetState(() =>
                                                    savingOrderIds
                                                        .add(order.orderId));
                                                try {
                                                  final rawCost =
                                                      ctrl.text.trim();
                                                  final double parsedCost =
                                                      rawCost.isEmpty
                                                          ? 0.0
                                                          : roundCashAmount(
                                                              math.max(
                                                                0.0,
                                                                parseOrderAmount(
                                                                  rawCost,
                                                                ),
                                                              ),
                                                            );
                                                  final catsToSave = selectedCats
                                                          .isNotEmpty
                                                      ? selectedCats.toList()
                                                      : order.categories
                                                          .where((e) =>
                                                              e !=
                                                              kUncategorizedLabel)
                                                          .toList();
                                                  await FirebaseFirestore
                                                      .instance
                                                      .collection('orders')
                                                      .doc(order.orderId)
                                                      .update({
                                                    'analytics_categories':
                                                        catsToSave,
                                                    'cost_price': parsedCost,
                                                    'cost_price_missing': false,
                                                    'cost_price_confirmed':
                                                        true,
                                                    'cost_updated_by': _myName,
                                                    'cost_updated_at':
                                                        FieldValue
                                                            .serverTimestamp(),
                                                  });
                                                  setSheetState(() {
                                                    savingOrderIds
                                                        .remove(order.orderId);
                                                    resolvedOrderIds
                                                        .add(order.orderId);
                                                  });
                                                } catch (e) {
                                                  setSheetState(() =>
                                                      savingOrderIds.remove(
                                                          order.orderId));
                                                  if (mounted) {
                                                    ScaffoldMessenger.of(
                                                            context)
                                                        .showSnackBar(
                                                      SnackBar(
                                                        content: Text(
                                                          'Ошибка сохранения: $e',
                                                        ),
                                                        backgroundColor:
                                                            c.danger,
                                                      ),
                                                    );
                                                  }
                                                }
                                              },
                                        child: isSaving
                                            ? const SizedBox(
                                                width: 16,
                                                height: 16,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: Colors.white,
                                                ),
                                              )
                                            : const Text(
                                                'Сохранить',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    for (final ctrl in costControllers.values) {
      ctrl.dispose();
    }
  }

  // ===========================================================================
  // Редактор словаря услуг, фраз автодополнения и направлений (иконка ⚙️)
  // ===========================================================================

  Future<void> _showDictionaryEditorSheet(
    AnalyticsDictionary currentDict,
  ) async {
    if (!_hasFinanceAccess) return;

    List<String> draftDirections = List<String>.from(currentDict.directions);
    List<AnalyticsCategoryEntry> draftCategories =
        currentDict.categories.map((e) => e.copyWith()).toList();
    bool isSaving = false;

    Future<void> persist(StateSetter setSheetState) async {
      setSheetState(() => isSaving = true);
      try {
        await saveAnalyticsDictionary(
          db: FirebaseFirestore.instance,
          dictionary: AnalyticsDictionary(
            directions: draftDirections,
            categories: draftCategories,
          ),
          updatedBy: _myName,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Словарь услуг и подсказок сохранён'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ошибка сохранения словаря: $e'),
              backgroundColor: Colors.red,
            ),
          );
        }
      } finally {
        setSheetState(() => isSaving = false);
      }
    }

    Future<void> openDirectionDialog(StateSetter setSheetState) async {
      final dirCtrl = TextEditingController();
      final added = await showDialog<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: AlertDialog(
            title: const Text('Новое направление'),
            content: TextField(
              controller: dirCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Название направления',
                hintText: 'Например: Автосервис или Сварочные работы',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
              ElevatedButton(
                onPressed: () {
                  final v = dirCtrl.text.trim();
                  if (v.isNotEmpty) Navigator.pop(ctx, v);
                },
                child: const Text('Добавить'),
              ),
            ],
          ),
        ),
      );
      dirCtrl.dispose();
      if (added != null && added.isNotEmpty) {
        if (!draftDirections.contains(added)) {
          setSheetState(() => draftDirections.add(added));
          await persist(setSheetState);
        }
      }
    }

    Future<void> openCategoryEditorDialog(
      StateSetter setSheetState, {
      int? editIndex,
    }) async {
      final existing =
          editIndex != null ? draftCategories[editIndex] : null;
      final nameCtrl = TextEditingController(text: existing?.name ?? '');
      final phrasesCtrl = TextEditingController(
        text: (existing?.phrases ?? const []).join('\n'),
      );
      final keywordsCtrl = TextEditingController(
        text: (existing?.keywords ?? const []).join(', '),
      );
      final List<String> serviceDirs =
          draftDirections.where((d) => d != kDirectionStore).toList();
      if (serviceDirs.isEmpty) {
        serviceDirs.add(kDirectionComputerService);
      }
      String selectedDir = existing?.direction ?? kDirectionComputerService;
      if (!serviceDirs.contains(selectedDir)) {
        selectedDir = serviceDirs.first;
      }
      String? err;

      final savedEntry = await showDialog<AnalyticsCategoryEntry>(
        context: context,
        builder: (ctx) => SafeArea(
          child: StatefulBuilder(
            builder: (dCtx, setDlgState) {
              final c = dCtx.appColors;
              return AlertDialog(
                title: Text(
                  existing == null
                      ? 'Новая категория услуг'
                      : 'Редактировать категорию',
                ),
                content: SizedBox(
                  width: 460,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: nameCtrl,
                          style: TextStyle(color: c.textPrimary),
                          onChanged: (_) {
                            if (err != null) setDlgState(() => err = null);
                          },
                          decoration: InputDecoration(
                            labelText: 'Название категории *',
                            errorText: err,
                          ),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          value: selectedDir,
                          dropdownColor: c.surface,
                          style: TextStyle(color: c.textPrimary),
                          decoration: const InputDecoration(
                            labelText: 'Направление',
                          ),
                          items: serviceDirs
                              .map(
                                (d) => DropdownMenuItem<String>(
                                  value: d,
                                  child: Text(d),
                                ),
                              )
                              .toList(),
                          onChanged: (v) {
                            if (v != null) {
                              setDlgState(() => selectedDir = v);
                            }
                          },
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: phrasesCtrl,
                          maxLines: 5,
                          minLines: 3,
                          style: TextStyle(color: c.textPrimary),
                          decoration: const InputDecoration(
                            labelText:
                                'Фразы автодополнения (каждая с новой строки)',
                            hintText:
                                'Переустановка Windows\nУстановка пакета Office',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: keywordsCtrl,
                          maxLines: 3,
                          minLines: 2,
                          style: TextStyle(color: c.textPrimary),
                          decoration: const InputDecoration(
                            labelText:
                                'Ключевые слова авторазметки (через запятую)',
                            hintText: 'windows, office, антивирус, драйвер',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Отмена'),
                  ),
                  ElevatedButton(
                    onPressed: () {
                      final name = nameCtrl.text.trim();
                      if (name.isEmpty) {
                        setDlgState(() => err = 'Введите название категории');
                        return;
                      }
                      final phrases = phrasesCtrl.text
                          .split('\n')
                          .map((e) => e.trim())
                          .where((e) => e.isNotEmpty)
                          .toSet()
                          .toList();
                      final keywords = keywordsCtrl.text
                          .split(',')
                          .map((e) => e.trim().toLowerCase())
                          .where((e) => e.isNotEmpty)
                          .toSet()
                          .toList();
                      Navigator.pop(
                        ctx,
                        AnalyticsCategoryEntry(
                          id: existing?.id ??
                              'cat_${DateTime.now().millisecondsSinceEpoch}',
                          name: name,
                          direction: selectedDir,
                          phrases: phrases,
                          keywords: keywords,
                        ),
                      );
                    },
                    child: const Text('Сохранить'),
                  ),
                ],
              );
            },
          ),
        ),
      );

      nameCtrl.dispose();
      phrasesCtrl.dispose();
      keywordsCtrl.dispose();

      if (savedEntry != null) {
        setSheetState(() {
          if (editIndex != null) {
            draftCategories[editIndex] = savedEntry;
          } else {
            draftCategories.add(savedEntry);
          }
        });
        await persist(setSheetState);
      }
    }

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final c = sheetCtx.appColors;
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 12,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.88,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 4,
                        decoration: BoxDecoration(
                          color: c.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(Icons.menu_book_rounded, color: c.accentText),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Словарь услуг и подсказок',
                            style: AppTheme.displayStyle(
                              fontSize: 17.5,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        if (isSaving)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          IconButton(
                            onPressed: () => Navigator.pop(ctx),
                            icon: Icon(
                              Icons.close_rounded,
                              color: c.textSecondary,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.accentText,
                              side: BorderSide(
                                color: c.accent.withOpacity(0.55),
                              ),
                              padding: const EdgeInsets.symmetric(
                                vertical: 10,
                                horizontal: 8,
                              ),
                            ),
                            onPressed: isSaving
                                ? null
                                : () => openDirectionDialog(setSheetState),
                            icon: const Icon(Icons.add_business_outlined,
                                size: 17),
                            label: const FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '+ Направление',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: c.accent,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                vertical: 10,
                                horizontal: 8,
                              ),
                            ),
                            onPressed: isSaving
                                ? null
                                : () => openCategoryEditorDialog(setSheetState),
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '+ Категория',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: draftDirections.map((d) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: c.surfaceSubtle,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: c.border),
                          ),
                          child: Text(
                            d,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: c.textSecondary,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: draftCategories.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) {
                          final cat = draftCategories[idx];
                          return Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: c.surface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: c.border),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        cat.name,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${cat.direction} • ${cat.phrases.length} фраз • ${cat.keywords.length} ключей',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                      if (cat.phrases.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          cat.phrases.take(3).join(' • '),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: c.accentText,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Редактировать',
                                  onPressed: isSaving
                                      ? null
                                      : () => openCategoryEditorDialog(
                                            setSheetState,
                                            editIndex: idx,
                                          ),
                                  icon: Icon(
                                    Icons.edit_outlined,
                                    size: 19,
                                    color: c.accentText,
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Удалить',
                                  onPressed: isSaving
                                      ? null
                                      : () async {
                                          final ok = await showDialog<bool>(
                                            context: context,
                                            builder: (c2) => AlertDialog(
                                              title: const Text(
                                                  'Удалить категорию?'),
                                              content: Text(
                                                'Категория «${cat.name}» будет удалена из словаря.',
                                              ),
                                              actions: [
                                                TextButton(
                                                  onPressed: () =>
                                                      Navigator.pop(c2, false),
                                                  child: const Text('Отмена'),
                                                ),
                                                ElevatedButton(
                                                  style:
                                                      ElevatedButton.styleFrom(
                                                    backgroundColor: c.danger,
                                                    foregroundColor:
                                                        Colors.white,
                                                  ),
                                                  onPressed: () =>
                                                      Navigator.pop(c2, true),
                                                  child: const Text('Удалить'),
                                                ),
                                              ],
                                            ),
                                          );
                                          if (ok == true) {
                                            setSheetState(() =>
                                                draftCategories.removeAt(idx));
                                            await persist(setSheetState);
                                          }
                                        },
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 19,
                                    color: c.danger,
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ===========================================================================
  // BUILD
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.appColors;

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _dictionaryStream,
      builder: (context, dictSnap) {
        final AnalyticsDictionary dictionary =
            AnalyticsDictionary.fromDoc(dictSnap.data?.data());

        return Scaffold(
          backgroundColor: c.background,
          appBar: AppBar(
            title: const Text('Статистика'),
            actions: [
              if (!_isLoadingRole && _hasFinanceAccess) ...[
                IconButton(
                  tooltip: 'Словарь услуг и подсказок',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: () => _showDictionaryEditorSheet(dictionary),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8.0),
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: c.success,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                    icon: const Icon(
                      Icons.account_balance_wallet_outlined,
                      size: 17,
                    ),
                    label: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        'КАССА',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const CashRegisterScreen(),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
          body: SafeArea(
            top: false,
            child: ResponsiveBody(
              preset: ResponsivePreset.wide,
              child: _isLoadingRole
                  ? const Center(child: CircularProgressIndicator())
                  : !_hasFinanceAccess
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24.0),
                            child: Text(
                              'Доступ к статистике есть только у Владельца и сотрудников с правом «Видеть финансы и статистику».',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: c.textSecondary,
                                fontSize: 15.5,
                              ),
                            ),
                          ),
                        )
                      : StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                          stream: _shopCategoriesStream,
                          builder: (context, shopCatsSnap) {
                            return StreamBuilder<
                                QuerySnapshot<Map<String, dynamic>>>(
                              stream: _productsStream,
                              builder: (context, productsSnap) {
                                return StreamBuilder<
                                    QuerySnapshot<Map<String, dynamic>>>(
                                  stream: _completedOrdersStream,
                                  builder: (context, ordersSnap) {
                                    if (ordersSnap.connectionState ==
                                        ConnectionState.waiting) {
                                      return const Center(
                                        child: CircularProgressIndicator(),
                                      );
                                    }
                                    if (ordersSnap.hasError) {
                                      return Center(
                                        child: Padding(
                                          padding: const EdgeInsets.all(24.0),
                                          child: Text(
                                            'Ошибка загрузки статистики: ${ordersSnap.error}',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(color: c.danger),
                                          ),
                                        ),
                                      );
                                    }

                                    // Справочники категорий Магазина (локально в памяти)
                                    final Map<String, String>
                                        shopCategoryNameById = {};
                                    final List<String> storeCategoriesList = [];
                                    for (final doc in (shopCatsSnap
                                            .data?.docs ??
                                        const [])) {
                                      final name = (doc.data()['name'] ?? '')
                                          .toString()
                                          .trim();
                                      if (name.isNotEmpty) {
                                        shopCategoryNameById[doc.id] = name;
                                        if (!storeCategoriesList
                                            .contains(name)) {
                                          storeCategoriesList.add(name);
                                        }
                                      }
                                    }

                                    final Map<String, String>
                                        productCategoryById = {};
                                    for (final doc in (productsSnap
                                            .data?.docs ??
                                        const [])) {
                                      final d = doc.data();
                                      String catName =
                                          (d['category_name'] ?? '')
                                              .toString()
                                              .trim();
                                      if (catName.isEmpty) {
                                        final cid = (d['category_id'] ?? '')
                                            .toString()
                                            .trim();
                                        if (cid.isNotEmpty) {
                                          catName =
                                              shopCategoryNameById[cid] ?? '';
                                        }
                                      }
                                      if (catName.isNotEmpty) {
                                        productCategoryById[doc.id] = catName;
                                        if (!storeCategoriesList
                                            .contains(catName)) {
                                          storeCategoriesList.add(catName);
                                        }
                                      }
                                    }
                                    final Set<String> knownStoreCatsSet =
                                        storeCategoriesList.toSet();

                                    // Единый локальный проход по завершённым заказам
                                    final List<EnrichedAnalyticsOrder>
                                        allEnriched = [];
                                    final List<EnrichedAnalyticsOrder>
                                        periodEnriched = [];
                                    int skippedDelayedInPeriod = 0;

                                    final Map<String, String> mastersMap = {};
                                    bool hasUncategorized = false;

                                    for (final doc
                                        in (ordersSnap.data?.docs ?? const [])) {
                                      final data = doc.data();
                                      final dt = getOrderAnalyticsDate(data);
                                      final bool inPeriod =
                                          isDateWithinRange(dt, _dateRange);

                                      if (isOrderJustDelayed(data)) {
                                        if (inPeriod) skippedDelayedInPeriod++;
                                        continue;
                                      }

                                      final enriched = enrichOrderForAnalytics(
                                        orderId: doc.id,
                                        data: data,
                                        dictionary: dictionary,
                                        productCategoryById:
                                            productCategoryById,
                                        shopCategoryNameById:
                                            shopCategoryNameById,
                                        knownStoreCategories: knownStoreCatsSet,
                                      );

                                      allEnriched.add(enriched);
                                      mastersMap[enriched.masterKey] =
                                          enriched.masterName;
                                      if (enriched.missingCategory) {
                                        hasUncategorized = true;
                                      }
                                      if (inPeriod) {
                                        periodEnriched.add(enriched);
                                      }
                                    }

                                    // Списки доступных опций для Единого фильтра
                                    final List<String> allDirections =
                                        List<String>.from(
                                            dictionary.directions);
                                    if (!allDirections
                                        .contains(kDirectionComputerService)) {
                                      allDirections.insert(
                                          0, kDirectionComputerService);
                                    }
                                    if (!allDirections
                                        .contains(kDirectionStore)) {
                                      allDirections.add(kDirectionStore);
                                    }

                                    final List<String> allCategories = [];
                                    for (final cat in dictionary.allCategoryNames) {
                                      if (!allCategories.contains(cat)) {
                                        allCategories.add(cat);
                                      }
                                    }
                                    for (final sc in storeCategoriesList) {
                                      if (!allCategories.contains(sc)) {
                                        allCategories.add(sc);
                                      }
                                    }
                                    for (final o in allEnriched) {
                                      for (final oc in o.categories) {
                                        if (oc != kUncategorizedLabel &&
                                            !allCategories.contains(oc)) {
                                          allCategories.add(oc);
                                        }
                                      }
                                    }
                                    if (hasUncategorized &&
                                        !allCategories
                                            .contains(kUncategorizedLabel)) {
                                      allCategories.add(kUncategorizedLabel);
                                    }

                                    final List<MapEntry<String, String>>
                                        allMasters = mastersMap.entries.toList()
                                          ..sort((a, b) => a.value
                                              .toLowerCase()
                                              .compareTo(
                                                  b.value.toLowerCase()));

                                    // Очередь исключений «На разборе» (в выбранном периоде)
                                    final List<EnrichedAnalyticsOrder>
                                        reviewQueue = periodEnriched
                                            .where((o) => o.needsReview)
                                            .toList()
                                          ..sort((a, b) {
                                            final aMs =
                                                a.date?.millisecondsSinceEpoch ??
                                                    0;
                                            final bMs =
                                                b.date?.millisecondsSinceEpoch ??
                                                    0;
                                            return bMs.compareTo(aMs);
                                          });

                                    // Применяем Единый фильтр ко ВСЕМ данным (и к периоду, и к многолетней сезонности)
                                    final allFilteredMatches = applyStatsFilter(
                                      orders: allEnriched,
                                      filter: _filter,
                                      dictionary: dictionary,
                                      knownStoreCategories: knownStoreCatsSet,
                                    );
                                    final periodMatches = applyStatsFilter(
                                      orders: periodEnriched,
                                      filter: _filter,
                                      dictionary: dictionary,
                                      knownStoreCategories: knownStoreCatsSet,
                                    );

                                    // Сводные суммы по отфильтрованным заказам за период
                                    double totalRevenue = 0.0;
                                    double totalCostPrice = 0.0;
                                    double totalNetProfit = 0.0;
                                    double totalDebt = 0.0;

                                    for (final m in periodMatches) {
                                      totalRevenue += m.revenue;
                                      totalCostPrice += m.costPrice;
                                      totalNetProfit += m.netProfit;
                                      totalDebt += m.debt;
                                    }
                                    totalRevenue =
                                        roundCashAmount(totalRevenue);
                                    totalCostPrice =
                                        roundCashAmount(totalCostPrice);
                                    totalNetProfit =
                                        roundCashAmount(totalNetProfit);
                                    totalDebt = roundCashAmount(totalDebt);

                                    final int ordersCount =
                                        periodMatches.length;
                                    final double avgNetProfit = ordersCount > 0
                                        ? roundCashAmount(
                                            totalNetProfit / ordersCount)
                                        : 0.0;
                                    final double avgRevenue = ordersCount > 0
                                        ? roundCashAmount(
                                            totalRevenue / ordersCount)
                                        : 0.0;

                                    final dynamicsSeries = buildDynamicsSeries(
                                      matches: periodMatches,
                                      effectiveRange: _dateRange,
                                    );
                                    final yoySeries =
                                        buildYoYSeasonality(allFilteredMatches);
                                    final categoryStats = buildCategoryStats(
                                      periodMatches,
                                      useNetProfit: _useNetProfit,
                                    );
                                    final masterKpis = buildMasterKpiStats(
                                      periodMatches,
                                      useNetProfit: _useNetProfit,
                                    );
                                    final topClients = buildTopClients(
                                      _topClientsAllTime
                                          ? allFilteredMatches
                                          : periodMatches,
                                      useNetProfit: _useNetProfit,
                                      limit: 10,
                                    );

                                    return Column(
                                      children: [
                                        _buildCleanTopPanel(
                                          context: context,
                                          isDark: isDark,
                                          dictionary: dictionary,
                                          allDirections: allDirections,
                                          allCategories: allCategories,
                                          allMasters: allMasters,
                                        ),
                                        Expanded(
                                          child: ListView(
                                            padding: EdgeInsets.only(
                                              left: 16.0,
                                              right: 16.0,
                                              top: 14.0,
                                              bottom: MediaQuery.of(context)
                                                      .padding
                                                      .bottom +
                                                  36,
                                            ),
                                            children: [
                                              // Очередь исключений «На разборе» (скрывается полностью при 0)
                                              if (reviewQueue.isNotEmpty) ...[
                                                _buildReviewQueueBanner(
                                                  context: context,
                                                  isDark: isDark,
                                                  reviewOrders: reviewQueue,
                                                  dictionary: dictionary,
                                                  storeCategories:
                                                      storeCategoriesList,
                                                ),
                                                const SizedBox(height: 14),
                                              ],

                                              // 1. СВОДНЫЕ КАРТОЧКИ
                                              _buildSectionLabel(
                                                context,
                                                'СВОДКА ЗА ПЕРИОД',
                                                trailing: _useNetProfit
                                                    ? 'Режим: Чистая прибыль'
                                                    : 'Режим: Выручка',
                                              ),
                                              const SizedBox(height: 8),
                                              _buildSummaryCards(
                                                context: context,
                                                isDark: isDark,
                                                totalNetProfit: totalNetProfit,
                                                totalRevenue: totalRevenue,
                                                totalCostPrice: totalCostPrice,
                                                totalDebt: totalDebt,
                                                ordersCount: ordersCount,
                                                avgNetProfit: avgNetProfit,
                                                avgRevenue: avgRevenue,
                                                skippedDelayedInPeriod:
                                                    skippedDelayedInPeriod,
                                              ),

                                              // 2. ГРАФИКИ: ДИНАМИКА И СЕЗОННОСТЬ
                                              const SizedBox(height: 22),
                                              _buildSectionLabel(
                                                context,
                                                'ГРАФИКИ',
                                              ),
                                              const SizedBox(height: 8),
                                              _buildChartsCard(
                                                context: context,
                                                isDark: isDark,
                                                dynamicsSeries: dynamicsSeries,
                                                yoySeries: yoySeries,
                                              ),

                                              // 3. УСЛУГИ И КАТЕГОРИИ
                                              const SizedBox(height: 22),
                                              _buildSectionLabel(
                                                context,
                                                'УСЛУГИ И КАТЕГОРИИ',
                                                trailing:
                                                    categoryStats.isNotEmpty
                                                        ? '${categoryStats.length} катег.'
                                                        : null,
                                              ),
                                              const SizedBox(height: 8),
                                              _buildCategoriesCard(
                                                context: context,
                                                isDark: isDark,
                                                categories: categoryStats,
                                              ),

                                              // 4. KPI МАСТЕРОВ
                                              const SizedBox(height: 22),
                                              _buildSectionLabel(
                                                context,
                                                'KPI МАСТЕРОВ',
                                              ),
                                              const SizedBox(height: 8),
                                              _buildMasterKpiCard(
                                                context: context,
                                                isDark: isDark,
                                                masters: masterKpis,
                                              ),

                                              // 5. ТОП-10 КЛИЕНТОВ (ЧЕСТНЫЙ LTV)
                                              const SizedBox(height: 22),
                                              _buildTopClientsSection(
                                                context: context,
                                                isDark: isDark,
                                                clients: topClients,
                                              ),
                                            ],
                                          ),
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
      },
    );
  }

  // ===========================================================================
  // Чистая верхняя панель: Календарь + Фильтр в 1 строку + Чистая прибыль/Выручка
  // ===========================================================================

  Widget _buildCleanTopPanel({
    required BuildContext context,
    required bool isDark,
    required AnalyticsDictionary dictionary,
    required List<String> allDirections,
    required List<String> allCategories,
    required List<MapEntry<String, String>> allMasters,
  }) {
    final c = context.appColors;
    final int activeFilters = _filter.activeCount;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border, width: 1)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.25 : 0.04),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Строка 1: Календарь (С даты — По дату) + кнопка «Фильтр» с бейджем
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    alignment: Alignment.centerLeft,
                    backgroundColor: c.surfaceSubtle,
                    foregroundColor: c.textPrimary,
                    side: BorderSide(color: c.border),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                  ),
                  onPressed: _pickDateRange,
                  icon: Icon(
                    Icons.date_range_rounded,
                    size: 18,
                    color: c.accentText,
                  ),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _formatDateRangeShort(_dateRange),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor:
                      activeFilters > 0 ? c.accent : c.surfaceSubtle,
                  foregroundColor:
                      activeFilters > 0 ? Colors.white : c.textPrimary,
                  side: BorderSide(
                    color: activeFilters > 0 ? c.accent : c.border,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                onPressed: () => _showUnifiedFilterSheet(
                  dictionary: dictionary,
                  allDirections: allDirections,
                  allCategories: allCategories,
                  allMasters: allMasters,
                ),
                icon: Icon(
                  Icons.tune_rounded,
                  size: 18,
                  color: activeFilters > 0 ? Colors.white : c.accentText,
                ),
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Фильтр',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (activeFilters > 0) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.24),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$activeFilters',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Строка 2: Переключатель режима расчёта «Чистая прибыль» / «Выручка»
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: c.surfaceSubtle,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _buildCenteredSegment(
                    context: context,
                    label: 'Чистая прибыль',
                    icon: Icons.trending_up_rounded,
                    selected: _useNetProfit,
                    activeColor: c.success,
                    onTap: () => setState(() => _useNetProfit = true),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _buildCenteredSegment(
                    context: context,
                    label: 'Выручка',
                    icon: Icons.payments_outlined,
                    selected: !_useNetProfit,
                    activeColor: c.accent,
                    onTap: () => setState(() => _useNetProfit = false),
                  ),
                ),
              ],
            ),
          ),
          if (activeFilters > 0) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.filter_alt_outlined,
                    size: 14, color: c.accentText),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    _buildActiveFilterCaption(allMasters),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.accentText,
                    ),
                  ),
                ),
                InkWell(
                  onTap: () =>
                      setState(() => _filter = StatsFilterConfig.empty),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    child: Text(
                      'Сбросить',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: c.danger,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _buildActiveFilterCaption(List<MapEntry<String, String>> allMasters) {
    final parts = <String>[];
    if (_filter.selectedDirections != null) {
      parts.add('Направления: ${_filter.selectedDirections!.length}');
    }
    if (_filter.selectedCategories != null) {
      final cats = _filter.selectedCategories!;
      if (cats.length == 1) {
        parts.add(cats.first);
      } else {
        parts.add('Категорий: ${cats.length}');
      }
    }
    if (_filter.selectedMasterKey != null) {
      final m = allMasters
          .where((e) => e.key == _filter.selectedMasterKey)
          .toList();
      parts.add(m.isNotEmpty ? m.first.value : 'Мастер');
    }
    if (_filter.selectedPaymentMethod != null) {
      parts.add(_filter.selectedPaymentMethod!);
    }
    return parts.join(' • ');
  }

  // ===========================================================================
  // Плашка очереди исключений «На разборе»
  // ===========================================================================

  Widget _buildReviewQueueBanner({
    required BuildContext context,
    required bool isDark,
    required List<EnrichedAnalyticsOrder> reviewOrders,
    required AnalyticsDictionary dictionary,
    required List<String> storeCategories,
  }) {
    final c = context.appColors;
    final int count = reviewOrders.length;
    final int noCat = reviewOrders.where((o) => o.missingCategory).length;
    final int noCost = reviewOrders.where((o) => o.missingCost).length;
    final List<String> reasons = [];
    if (noCat > 0) reasons.add('без категории: $noCat');
    if (noCost > 0) reasons.add('без себестоимости: $noCost');

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _showReviewQueueSheet(
        reviewOrders: reviewOrders,
        dictionary: dictionary,
        storeCategories: storeCategories,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            c.warning.withOpacity(isDark ? 0.18 : 0.10),
            c.surface,
          ),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.warning.withOpacity(0.6), width: 1.2),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: c.warning.withOpacity(isDark ? 0.25 : 0.16),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.playlist_add_check_circle_outlined,
                color: c.warning,
                size: 20,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'На разборе: $count ${_pluralOrders(count)}',
                    style: AppTheme.displayStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: c.textPrimary,
                    ),
                  ),
                  if (reasons.isNotEmpty)
                    Text(
                      reasons.join(' • '),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.warning,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: c.warning),
          ],
        ),
      ),
    );
  }

  String _pluralOrders(int n) {
    final mod100 = n % 100;
    if (mod100 >= 11 && mod100 <= 14) return 'заказов';
    switch (n % 10) {
      case 1:
        return 'заказ';
      case 2:
      case 3:
      case 4:
        return 'заказа';
      default:
        return 'заказов';
    }
  }

  // ===========================================================================
  // 1. Сводные карточки (Чистая прибыль, Выручка, Себестоимость, Заказы, Ср. прибыль)
  // ===========================================================================

  Widget _buildSummaryCards({
    required BuildContext context,
    required bool isDark,
    required double totalNetProfit,
    required double totalRevenue,
    required double totalCostPrice,
    required double totalDebt,
    required int ordersCount,
    required double avgNetProfit,
    required double avgRevenue,
    required int skippedDelayedInPeriod,
  }) {
    final c = context.appColors;
    final double marginPct =
        totalRevenue > 0.009 ? (totalNetProfit / totalRevenue) * 100.0 : 0.0;

    return Column(
      children: [
        _buildMetricCard(
          title: _useNetProfit ? 'ЧИСТАЯ ПРИБЫЛЬ' : 'ВЫРУЧКА (ОПЛАЧЕНО)',
          valueText:
              '${formatCashAmount(_useNetProfit ? totalNetProfit : totalRevenue)} TMT',
          subtitle: _useNetProfit
              ? 'Выручка: ${formatCashAmount(totalRevenue)} TMT • Себестоимость: ${formatCashAmount(totalCostPrice)} TMT${totalRevenue > 0.009 ? ' • Маржа: ${marginPct.toStringAsFixed(0)}%' : ''}'
              : 'Чистая прибыль: ${formatCashAmount(totalNetProfit)} TMT${totalDebt > 0.009 ? ' • Долги: ${formatCashAmount(totalDebt)} TMT' : ''}',
          icon: _useNetProfit
              ? Icons.trending_up_rounded
              : Icons.account_balance_wallet_outlined,
          color: _useNetProfit
              ? (totalNetProfit >= 0 ? c.success : c.danger)
              : c.accent,
          isDark: isDark,
          isLarge: true,
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _buildMetricCard(
                  title: _useNetProfit ? 'Выручка' : 'Чистая прибыль',
                  valueText:
                      '${formatCashAmount(_useNetProfit ? totalRevenue : totalNetProfit)} TMT',
                  subtitle: _useNetProfit
                      ? (totalDebt > 0.009
                          ? 'Долги: ${formatCashAmount(totalDebt)} TMT'
                          : 'Фактически оплачено')
                      : 'После вычета себестоимости',
                  icon: _useNetProfit
                      ? Icons.payments_outlined
                      : Icons.trending_up_rounded,
                  color: _useNetProfit
                      ? c.accentText
                      : (totalNetProfit >= 0 ? c.success : c.danger),
                  isDark: isDark,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildMetricCard(
                  title: 'Себестоимость',
                  valueText: '${formatCashAmount(totalCostPrice)} TMT',
                  subtitle: 'Закупка и запчасти',
                  icon: Icons.price_change_outlined,
                  color: c.warning,
                  isDark: isDark,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _buildMetricCard(
                  title: 'Закрытых заказов',
                  valueText: '$ordersCount шт',
                  subtitle: skippedDelayedInPeriod > 0
                      ? 'Без переносов: −$skippedDelayedInPeriod'
                      : null,
                  icon: Icons.check_circle_outline,
                  color: c.success,
                  isDark: isDark,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildMetricCard(
                  title: 'Средняя прибыль',
                  valueText: '${formatCashAmount(avgNetProfit)} TMT',
                  subtitle: 'Ср. выручка: ${formatCashAmount(avgRevenue)} TMT',
                  icon: Icons.receipt_long_outlined,
                  color: avgNetProfit >= 0 ? c.accentText : c.danger,
                  isDark: isDark,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // 2. Блок графиков: «Динамика» и «Сезонность» (защита от переполнения кнопок)
  // ===========================================================================

  Widget _buildChartsCard({
    required BuildContext context,
    required bool isDark,
    required DynamicsSeries dynamicsSeries,
    required List<YearSeasonalitySeries> yoySeries,
  }) {
    final c = context.appColors;
    final String moneyLabel = _useNetProfit ? 'Прибыль' : 'Выручка';

    return Card(
      elevation: 0,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Переключатель 2 режимов графика: строго «Динамика» и «Сезонность»
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: c.surfaceSubtle,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _buildCenteredSegment(
                      context: context,
                      label: 'Динамика',
                      icon: Icons.show_chart_rounded,
                      selected: _chartMode == 0,
                      activeColor: c.accent,
                      onTap: () => setState(() => _chartMode = 0),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: _buildCenteredSegment(
                      context: context,
                      label: 'Сезонность',
                      icon: Icons.calendar_view_month_rounded,
                      selected: _chartMode == 1,
                      activeColor: c.accent,
                      onTap: () => setState(() => _chartMode = 1),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            // Вторичный переключатель: Деньги (Прибыль/Выручка) / Заказы
            Row(
              children: [
                Expanded(
                  child: _buildMiniPill(
                    context: context,
                    label: moneyLabel,
                    selected: _chartMode == 0
                        ? !_dynamicsShowOrders
                        : !_seasonalityShowOrders,
                    onTap: () => setState(() {
                      if (_chartMode == 0) {
                        _dynamicsShowOrders = false;
                      } else {
                        _seasonalityShowOrders = false;
                      }
                    }),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildMiniPill(
                    context: context,
                    label: 'Заказы (шт)',
                    selected: _chartMode == 0
                        ? _dynamicsShowOrders
                        : _seasonalityShowOrders,
                    onTap: () => setState(() {
                      if (_chartMode == 0) {
                        _dynamicsShowOrders = true;
                      } else {
                        _seasonalityShowOrders = true;
                      }
                    }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_chartMode == 0)
              _buildDynamicsChartContent(
                context: context,
                isDark: isDark,
                series: dynamicsSeries,
              )
            else
              _buildYoYSeasonalityContent(
                context: context,
                isDark: isDark,
                yoySeries: yoySeries,
              ),
          ],
        ),
      ),
    );
  }

  /// Универсальный центрированный сегмент с защитой от переполнения на узких экранах.
  Widget _buildCenteredSegment({
    required BuildContext context,
    required String label,
    required IconData icon,
    required bool selected,
    required Color activeColor,
    required VoidCallback onTap,
  }) {
    final c = context.appColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? activeColor : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 16,
              color: selected ? Colors.white : c.textSecondary,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : c.textPrimary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMiniPill({
    required BuildContext context,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final c = context.appColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? c.accent.withOpacity(context.isDarkMode ? 0.25 : 0.12)
              : c.surfaceSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? c.accent : c.border,
          ),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: selected ? c.accentText : c.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDynamicsChartContent({
    required BuildContext context,
    required bool isDark,
    required DynamicsSeries series,
  }) {
    final c = context.appColors;
    final buckets = series.buckets;

    final bool hasAnyData = buckets.any(
      (b) => b.ordersCount > 0 || b.revenue > 0 || b.netProfit != 0,
    );

    if (buckets.isEmpty || !hasAnyData) {
      return _buildEmptyChartPlaceholder(
        context,
        'Нет выполненных заказов по выбранному фильтру и периоду',
      );
    }

    final String groupingLabel = series.isMonthly
        ? 'По месяцам (${buckets.length})'
        : 'По дням (${buckets.length})';
    final bool useBarChart = _dynamicsShowOrders || buckets.length == 1;
    final Color primaryColor = _useNetProfit ? c.success : c.accent;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              groupingLabel,
              style: TextStyle(
                fontSize: 12,
                color: c.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (!_dynamicsShowOrders)
              _buildLegendDot(
                context,
                primaryColor,
                _useNetProfit ? 'Чистая прибыль (TMT)' : 'Выручка (TMT)',
              )
            else
              _buildLegendDot(context, c.accent, 'Закрытых заказов (шт)'),
          ],
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 245,
          child: useBarChart
              ? _buildDynamicsBarChart(
                  context: context,
                  isDark: isDark,
                  buckets: buckets,
                  showOrders: _dynamicsShowOrders,
                )
              : _buildDynamicsLineChart(
                  context: context,
                  isDark: isDark,
                  buckets: buckets,
                ),
        ),
      ],
    );
  }

  Widget _buildDynamicsLineChart({
    required BuildContext context,
    required bool isDark,
    required List<DynamicsBucket> buckets,
  }) {
    final c = context.appColors;
    final Color lineColor = _useNetProfit ? c.success : c.accent;
    double maxVal = 0;
    double minVal = 0;
    final List<FlSpot> spots = [];

    for (int i = 0; i < buckets.length; i++) {
      final b = buckets[i];
      final double v = _useNetProfit ? b.netProfit : b.revenue;
      spots.add(FlSpot(i.toDouble(), v));
      if (v > maxVal) maxVal = v;
      if (v < minVal) minVal = v;
    }

    final double maxY = computeNiceMaxY(maxVal);
    final double minY = computeNiceMinY(minVal);
    final double yInterval = (maxY - minY) / 4.0;
    final int labelStep = math.max(1, (buckets.length / 6).ceil());
    final Color tooltipBg =
        isDark ? const Color(0xFF282D36) : const Color(0xFF1E2229);

    return LineChart(
      LineChartData(
        minX: 0,
        maxX: (buckets.length - 1).toDouble(),
        minY: minY,
        maxY: maxY,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: yInterval > 0 ? yInterval : 1,
          getDrawingHorizontalLine: (_) => FlLine(
            color: c.border.withOpacity(0.7),
            strokeWidth: 1,
            dashArray: [4, 4],
          ),
        ),
        borderData: FlBorderData(
          show: true,
          border: Border(
            bottom: BorderSide(color: c.border, width: 1),
            left: BorderSide(color: c.border, width: 1),
            top: BorderSide.none,
            right: BorderSide.none,
          ),
        ),
        titlesData: FlTitlesData(
          topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 48,
              interval: yInterval > 0 ? yInterval : 1,
              getTitlesWidget: (value, meta) {
                if (value < minY * 1.01 || value > maxY * 1.01) {
                  return const SizedBox.shrink();
                }
                return SideTitleWidget(
                  meta: meta,
                  space: 6,
                  child: Text(
                    formatCompactAxisValue(value),
                    style: TextStyle(
                      fontSize: 10.5,
                      color: c.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              },
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 28,
              interval: 1,
              getTitlesWidget: (value, meta) {
                final idx = value.round();
                if ((value - idx).abs() > 0.01 ||
                    idx < 0 ||
                    idx >= buckets.length) {
                  return const SizedBox.shrink();
                }
                final bool isLast = idx == buckets.length - 1;
                if (idx % labelStep != 0 && !isLast) {
                  return const SizedBox.shrink();
                }
                if (isLast &&
                    buckets.length > 2 &&
                    (buckets.length - 1) % labelStep == 1) {
                  return const SizedBox.shrink();
                }
                return SideTitleWidget(
                  meta: meta,
                  space: 6,
                  child: Text(
                    buckets[idx].shortLabel,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: c.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          enabled: true,
          handleBuiltInTouches: true,
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => tooltipBg,
            tooltipBorderRadius: BorderRadius.circular(10),
            tooltipPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
            fitInsideHorizontally: true,
            fitInsideVertically: true,
            maxContentWidth: 230,
            getTooltipItems: (touchedSpots) {
              return List<LineTooltipItem?>.generate(touchedSpots.length, (i) {
                final spot = touchedSpots[i];
                final idx = spot.x.round().clamp(0, buckets.length - 1);
                final b = buckets[idx];
                if (i == 0) {
                  return LineTooltipItem(
                    '${b.fullLabel}\n',
                    const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                    children: [
                      TextSpan(
                        text:
                            'Прибыль: ${formatCashAmount(b.netProfit)} TMT\n',
                        style: TextStyle(
                          color: AppColors.dark.success,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      TextSpan(
                        text: 'Выручка: ${formatCashAmount(b.revenue)} TMT\n',
                        style: TextStyle(
                          color: AppColors.dark.accentHover,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (b.costPrice > 0.009)
                        TextSpan(
                          text:
                              'Себест.: ${formatCashAmount(b.costPrice)} TMT\n',
                          style: const TextStyle(
                            color: Colors.orangeAccent,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      TextSpan(
                        text: 'Заказов: ${b.ordersCount} шт.',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  );
                }
                return null;
              });
            },
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: spots,
            isCurved: true,
            preventCurveOverShooting: true,
            color: lineColor,
            barWidth: 2.8,
            isStrokeCapRound: true,
            dotData: FlDotData(show: buckets.length <= 16),
            belowBarData: BarAreaData(
              show: true,
              color: lineColor.withOpacity(isDark ? 0.16 : 0.10),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDynamicsBarChart({
    required BuildContext context,
    required bool isDark,
    required List<DynamicsBucket> buckets,
    required bool showOrders,
  }) {
    final c = context.appColors;
    double maxVal = 0;
    double minVal = 0;
    for (final b in buckets) {
      final v = showOrders
          ? b.ordersCount.toDouble()
          : (_useNetProfit ? b.netProfit : b.revenue);
      if (v > maxVal) maxVal = v;
      if (v < minVal) minVal = v;
    }
    final double maxY = computeNiceMaxY(maxVal, isCount: showOrders);
    final double minY = showOrders ? 0.0 : computeNiceMinY(minVal);
    final double yInterval = (maxY - minY) / 4.0;
    final int labelStep = math.max(1, (buckets.length / 6).ceil());
    final double rodWidth = buckets.length <= 7
        ? 22
        : (buckets.length <= 15 ? 14 : (buckets.length <= 31 ? 8 : 6));
    final Color tooltipBg =
        isDark ? const Color(0xFF282D36) : const Color(0xFF1E2229);

    return BarChart(
      BarChartData(
        minY: minY,
        maxY: maxY,
        alignment: BarChartAlignment.spaceAround,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: yInterval > 0 ? yInterval : 1,
          getDrawingHorizontalLine: (_) => FlLine(
            color: c.border.withOpacity(0.7),
            strokeWidth: 1,
            dashArray: [4, 4],
          ),
        ),
        borderData: FlBorderData(
          show: true,
          border: Border(
            bottom: BorderSide(color: c.border, width: 1),
            left: BorderSide(color: c.border, width: 1),
            top: BorderSide.none,
            right: BorderSide.none,
          ),
        ),
        titlesData: FlTitlesData(
          topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 44,
              interval: yInterval > 0 ? yInterval : 1,
              getTitlesWidget: (value, meta) {
                if (value < minY * 1.01 || value > maxY * 1.01) {
                  return const SizedBox.shrink();
                }
                return SideTitleWidget(
                  meta: meta,
                  space: 6,
                  child: Text(
                    formatCompactAxisValue(value),
                    style: TextStyle(
                      fontSize: 10.5,
                      color: c.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              },
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 28,
              getTitlesWidget: (value, meta) {
                final idx = value.toInt();
                if (idx < 0 || idx >= buckets.length) {
                  return const SizedBox.shrink();
                }
                final bool isLast = idx == buckets.length - 1;
                if (idx % labelStep != 0 && !isLast) {
                  return const SizedBox.shrink();
                }
                return SideTitleWidget(
                  meta: meta,
                  space: 6,
                  child: Text(
                    buckets[idx].shortLabel,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: c.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        barTouchData: BarTouchData(
          enabled: true,
          handleBuiltInTouches: true,
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (_) => tooltipBg,
            tooltipBorderRadius: BorderRadius.circular(10),
            tooltipPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
            fitInsideHorizontally: true,
            fitInsideVertically: true,
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final idx = group.x.clamp(0, buckets.length - 1);
              final b = buckets[idx];
              return BarTooltipItem(
                '${b.fullLabel}\n',
                const TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
                children: [
                  TextSpan(
                    text: 'Заказов: ${b.ordersCount} шт.\n',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextSpan(
                    text:
                        'Прибыль: ${formatCashAmount(b.netProfit)} TMT • Выручка: ${formatCashAmount(b.revenue)} TMT',
                    style: TextStyle(
                      color: AppColors.dark.success,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        barGroups: List<BarChartGroupData>.generate(buckets.length, (i) {
          final b = buckets[i];
          final double v = showOrders
              ? b.ordersCount.toDouble()
              : (_useNetProfit ? b.netProfit : b.revenue);
          return BarChartGroupData(
            x: i,
            barRods: [
              BarChartRodData(
                toY: v,
                color: showOrders
                    ? c.accent
                    : (v < 0 ? c.danger : (_useNetProfit ? c.success : c.accent)),
                width: rodWidth,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(5),
                ),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildYoYSeasonalityContent({
    required BuildContext context,
    required bool isDark,
    required List<YearSeasonalitySeries> yoySeries,
  }) {
    final c = context.appColors;

    if (yoySeries.isEmpty) {
      return _buildEmptyChartPlaceholder(
        context,
        'Нет данных по выбранному фильтру для построения сезонности',
      );
    }

    final visibleSeries =
        yoySeries.where((s) => !_hiddenYears.contains(s.year)).toList();
    final effectiveSeries = visibleSeries.isNotEmpty ? visibleSeries : yoySeries;

    double maxVal = 0;
    double minVal = 0;
    for (final s in effectiveSeries) {
      for (int m = 0; m < 12; m++) {
        final double v = _seasonalityShowOrders
            ? s.monthlyOrdersCount[m].toDouble()
            : (_useNetProfit ? s.monthlyNetProfit[m] : s.monthlyRevenue[m]);
        if (v > maxVal) maxVal = v;
        if (v < minVal) minVal = v;
      }
    }

    final double maxY =
        computeNiceMaxY(maxVal, isCount: _seasonalityShowOrders);
    final double minY =
        _seasonalityShowOrders ? 0.0 : computeNiceMinY(minVal);
    final double yInterval = (maxY - minY) / 4.0;
    final Color tooltipBg =
        isDark ? const Color(0xFF282D36) : const Color(0xFF1E2229);

    final Map<int, Color> yearColors = {};
    for (int i = 0; i < yoySeries.length; i++) {
      yearColors[yoySeries[i].year] =
          _seriesPalette[i % _seriesPalette.length];
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Сравнение лет по месяцам (Янв – Дек) с учётом активного фильтра',
          style: TextStyle(fontSize: 11.5, color: c.textSecondary),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: yoySeries.map((s) {
            final color = yearColors[s.year] ?? c.accent;
            final hidden = _hiddenYears.contains(s.year);
            final double yearMoney =
                _useNetProfit ? s.yearNetProfit : s.yearRevenue;
            final summary = _seasonalityShowOrders
                ? '${s.yearOrdersCount} шт'
                : '${formatCashAmount(yearMoney)} TMT';
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () {
                setState(() {
                  if (hidden) {
                    _hiddenYears.remove(s.year);
                  } else if (yoySeries.length - _hiddenYears.length > 1) {
                    _hiddenYears.add(s.year);
                  }
                });
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: hidden
                      ? c.surfaceSubtle
                      : color.withOpacity(isDark ? 0.20 : 0.11),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: hidden ? c.border : color.withOpacity(0.65),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color:
                            hidden ? c.textSecondary.withOpacity(0.4) : color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${s.year}: $summary',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        decoration: hidden ? TextDecoration.lineThrough : null,
                        color: hidden ? c.textSecondary : c.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 255,
          child: LineChart(
            LineChartData(
              minX: 0,
              maxX: 11,
              minY: minY,
              maxY: maxY,
              gridData: FlGridData(
                show: true,
                drawVerticalLine: true,
                verticalInterval: 1,
                horizontalInterval: yInterval > 0 ? yInterval : 1,
                getDrawingHorizontalLine: (_) => FlLine(
                  color: c.border.withOpacity(0.7),
                  strokeWidth: 1,
                  dashArray: [4, 4],
                ),
                getDrawingVerticalLine: (_) => FlLine(
                  color: c.border.withOpacity(0.35),
                  strokeWidth: 1,
                ),
              ),
              borderData: FlBorderData(
                show: true,
                border: Border(
                  bottom: BorderSide(color: c.border, width: 1),
                  left: BorderSide(color: c.border, width: 1),
                  top: BorderSide.none,
                  right: BorderSide.none,
                ),
              ),
              titlesData: FlTitlesData(
                topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                rightTitles:
                    AxisTitles(sideTitles: SideTitles(showTitles: false)),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 48,
                    interval: yInterval > 0 ? yInterval : 1,
                    getTitlesWidget: (value, meta) {
                      if (value < minY * 1.01 || value > maxY * 1.01) {
                        return const SizedBox.shrink();
                      }
                      return SideTitleWidget(
                        meta: meta,
                        space: 6,
                        child: Text(
                          formatCompactAxisValue(value),
                          style: TextStyle(
                            fontSize: 10.5,
                            color: c.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 28,
                    interval: 1,
                    getTitlesWidget: (value, meta) {
                      final idx = value.round();
                      if ((value - idx).abs() > 0.01 ||
                          idx < 0 ||
                          idx >= 12) {
                        return const SizedBox.shrink();
                      }
                      return SideTitleWidget(
                        meta: meta,
                        space: 6,
                        child: Text(
                          kMonthShortRu[idx],
                          style: TextStyle(
                            fontSize: 10.5,
                            color: c.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              lineTouchData: LineTouchData(
                enabled: true,
                handleBuiltInTouches: true,
                touchTooltipData: LineTouchTooltipData(
                  getTooltipColor: (_) => tooltipBg,
                  tooltipBorderRadius: BorderRadius.circular(10),
                  tooltipPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  maxContentWidth: 235,
                  getTooltipItems: (touchedSpots) {
                    return List<LineTooltipItem?>.generate(
                      touchedSpots.length,
                      (i) {
                        final spot = touchedSpots[i];
                        final int mIdx = spot.x.round().clamp(0, 11);
                        final int barIdx = spot.barIndex
                            .clamp(0, effectiveSeries.length - 1);
                        final series = effectiveSeries[barIdx];
                        final color = yearColors[series.year] ?? Colors.white;
                        final double mVal = _useNetProfit
                            ? series.monthlyNetProfit[mIdx]
                            : series.monthlyRevenue[mIdx];

                        final String lineText = _seasonalityShowOrders
                            ? '${series.year}: ${series.monthlyOrdersCount[mIdx]} шт (${formatCashAmount(mVal)} TMT)'
                            : '${series.year}: ${formatCashAmount(mVal)} TMT (${series.monthlyOrdersCount[mIdx]} шт)';

                        if (i == 0) {
                          return LineTooltipItem(
                            '${kMonthFullRu[mIdx]}\n',
                            const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                            children: [
                              TextSpan(
                                text: lineText,
                                style: TextStyle(
                                  color: color == const Color(0xFF0066FF)
                                      ? AppColors.dark.accentHover
                                      : color,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          );
                        }
                        return LineTooltipItem(
                          lineText,
                          TextStyle(
                            color: color == const Color(0xFF0066FF)
                                ? AppColors.dark.accentHover
                                : color,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
              lineBarsData: List<LineChartBarData>.generate(
                effectiveSeries.length,
                (idx) {
                  final s = effectiveSeries[idx];
                  final color = yearColors[s.year] ?? c.accent;
                  final bool isLatestYear =
                      s.year == effectiveSeries.last.year;
                  return LineChartBarData(
                    spots: List<FlSpot>.generate(12, (m) {
                      final double y = _seasonalityShowOrders
                          ? s.monthlyOrdersCount[m].toDouble()
                          : (_useNetProfit
                              ? s.monthlyNetProfit[m]
                              : s.monthlyRevenue[m]);
                      return FlSpot(m.toDouble(), y);
                    }),
                    isCurved: true,
                    preventCurveOverShooting: true,
                    color: color,
                    barWidth: isLatestYear ? 3.0 : 2.1,
                    isStrokeCapRound: true,
                    dotData: FlDotData(show: true),
                    belowBarData: BarAreaData(
                      show: isLatestYear && effectiveSeries.length <= 2,
                      color: color.withOpacity(isDark ? 0.14 : 0.08),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // 3. Услуги и категории (чистый рейтинг по справочнику)
  // ===========================================================================

  Widget _buildCategoriesCard({
    required BuildContext context,
    required bool isDark,
    required List<CategoryStat> categories,
  }) {
    final c = context.appColors;

    if (categories.isEmpty) {
      return Card(
        elevation: 0,
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusCard),
          side: BorderSide(color: c.border),
        ),
        child: _buildEmptyChartPlaceholder(
          context,
          'Нет данных по категориям за выбранный период и фильтр',
        ),
      );
    }

    final double totalMetric = categories.fold(
      0.0,
      (sum, item) => sum + item.primaryValue(_useNetProfit),
    );
    final int totalTouches =
        categories.fold(0, (sum, item) => sum + item.ordersCount);

    Widget buildBarsList() {
      return Column(
        children: List<Widget>.generate(categories.length, (i) {
          final item = categories[i];
          final color = _seriesPalette[i % _seriesPalette.length];
          final double val = item.primaryValue(_useNetProfit);
          final double progress = (item.sharePercent / 100.0).clamp(0.0, 1.0);

          return Padding(
            padding:
                EdgeInsets.only(bottom: i == categories.length - 1 ? 0 : 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${formatCashAmount(val)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: val < 0 ? c.danger : c.textPrimary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 8,
                          backgroundColor: c.surfaceSubtle,
                          valueColor: AlwaysStoppedAnimation<Color>(color),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 104,
                      child: Text(
                        '${item.sharePercent.toStringAsFixed(1)}% • ${item.ordersCount} шт',
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: c.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }),
      );
    }

    Widget buildDonut() {
      final List<PieChartSectionData> sections = [];
      for (int i = 0; i < categories.length; i++) {
        final item = categories[i];
        final color = _seriesPalette[i % _seriesPalette.length];
        final double rawVal = item.primaryValue(_useNetProfit);
        final double chartVal =
            rawVal > 0 ? rawVal : (item.ordersCount > 0 ? 0.1 : 0.0);
        if (chartVal > 0) {
          sections.add(
            PieChartSectionData(
              value: chartVal,
              color: color,
              radius: 26,
              showTitle: false,
            ),
          );
        }
      }

      return SizedBox(
        width: 176,
        height: 176,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (sections.isNotEmpty)
              PieChart(
                PieChartData(
                  sectionsSpace: 2,
                  centerSpaceRadius: 48,
                  sections: sections,
                ),
              ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$totalTouches шт',
                  style: AppTheme.displayStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                  ),
                ),
                Text(
                  '${formatCompactAxisValue(totalMetric)} TMT',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: c.textSecondary,
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Card(
      elevation: 0,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final bool wide = constraints.maxWidth >= 620;
            if (wide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  buildDonut(),
                  const SizedBox(width: 24),
                  Expanded(child: buildBarsList()),
                ],
              );
            }
            return Column(
              children: [
                Center(child: buildDonut()),
                const SizedBox(height: 16),
                buildBarsList(),
              ],
            );
          },
        ),
      ),
    );
  }

  // ===========================================================================
  // 4. KPI мастеров (заказы, чистая прибыль, выручка, средний чек)
  // ===========================================================================

  Widget _buildMasterKpiCard({
    required BuildContext context,
    required bool isDark,
    required List<MasterKpiStat> masters,
  }) {
    final c = context.appColors;

    if (masters.isEmpty) {
      return Card(
        elevation: 0,
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusCard),
          side: BorderSide(color: c.border),
        ),
        child: _buildEmptyChartPlaceholder(
          context,
          'Нет выполненных заказов по сотрудникам за выбранный период',
        ),
      );
    }

    final double maxMetric = masters.fold(0.0, (prev, m) {
      final v = _useNetProfit ? m.netProfit : m.revenue;
      return v > prev ? v : prev;
    });

    return Card(
      elevation: 0,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: List<Widget>.generate(masters.length, (i) {
            final m = masters[i];
            final double primaryVal = _useNetProfit ? m.netProfit : m.revenue;
            final double ratio = maxMetric > 0
                ? (primaryVal / maxMetric).clamp(0.0, 1.0)
                : 0.0;
            final Color barColor = i == 0 ? c.success : c.accent;

            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 14,
                            backgroundColor:
                                barColor.withOpacity(isDark ? 0.24 : 0.14),
                            child: Text(
                              m.name.isNotEmpty
                                  ? m.name[0].toUpperCase()
                                  : '?',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: barColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              m.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: c.surfaceSubtle,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: c.border),
                            ),
                            child: Text(
                              '${m.ordersCount} зак.',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _buildKpiMetricCell(
                              context: context,
                              label: 'Прибыль',
                              value: '${formatCashAmount(m.netProfit)} TMT',
                              color: m.netProfit >= 0 ? c.success : c.danger,
                              bold: _useNetProfit,
                            ),
                          ),
                          Expanded(
                            child: _buildKpiMetricCell(
                              context: context,
                              label: 'Выручка',
                              value: '${formatCashAmount(m.revenue)} TMT',
                              color: c.accentText,
                              bold: !_useNetProfit,
                            ),
                          ),
                          Expanded(
                            child: _buildKpiMetricCell(
                              context: context,
                              label: 'Ср. чек',
                              value: '${formatCashAmount(m.averageCheck)} TMT',
                              color: c.textPrimary,
                              bold: false,
                              alignEnd: true,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 7),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: ratio,
                          minHeight: 4,
                          backgroundColor: c.surfaceSubtle,
                          valueColor: AlwaysStoppedAnimation<Color>(barColor),
                        ),
                      ),
                    ],
                  ),
                ),
                if (i < masters.length - 1)
                  Divider(height: 1, color: c.border.withOpacity(0.7)),
              ],
            );
          }),
        ),
      ),
    );
  }

  Widget _buildKpiMetricCell({
    required BuildContext context,
    required String label,
    required String value,
    required Color color,
    required bool bold,
    bool alignEnd = false,
  }) {
    final c = context.appColors;
    return Column(
      crossAxisAlignment:
          alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: c.textSecondary),
        ),
        const SizedBox(height: 1),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: alignEnd ? Alignment.centerRight : Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.displayStyle(
              fontSize: bold ? 13 : 12,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // 5. Топ-10 клиентов (честный LTV по чистой прибыли / выручке)
  // ===========================================================================

  Widget _buildTopClientsSection({
    required BuildContext context,
    required bool isDark,
    required List<TopClientStat> clients,
  }) {
    final c = context.appColors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                _useNetProfit
                    ? 'ТОП-10 КЛИЕНТОВ (LTV ПО ПРИБЫЛИ)'
                    : 'ТОП-10 КЛИЕНТОВ (LTV ПО ВЫРУЧКЕ)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: c.textSecondary,
                  letterSpacing: 1.0,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _buildMiniPill(
                context: context,
                label: 'За период',
                selected: !_topClientsAllTime,
                onTap: () => setState(() => _topClientsAllTime = false),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _buildMiniPill(
                context: context,
                label: 'Всё время',
                selected: _topClientsAllTime,
                onTap: () => setState(() => _topClientsAllTime = true),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Card(
          elevation: 0,
          color: c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusCard),
            side: BorderSide(color: c.border),
          ),
          child: clients.isEmpty
              ? _buildEmptyChartPlaceholder(
                  context,
                  'Нет клиентов с оплаченными заказами по выбранному фильтру',
                )
              : Column(
                  children: List<Widget>.generate(clients.length, (i) {
                    final client = clients[i];
                    final Color rankColor;
                    if (i == 0) {
                      rankColor = const Color(0xFFD97706);
                    } else if (i == 1) {
                      rankColor = const Color(0xFF64748B);
                    } else if (i == 2) {
                      rankColor = const Color(0xFFB45309);
                    } else {
                      rankColor = c.textSecondary;
                    }

                    final bool canOpenProfile = client.phone.isNotEmpty;
                    final double primaryVal =
                        _useNetProfit ? client.netProfit : client.revenue;
                    final double secondaryVal =
                        _useNetProfit ? client.revenue : client.netProfit;
                    final String secondaryPrefix =
                        _useNetProfit ? 'выручка' : 'прибыль';

                    return Column(
                      children: [
                        InkWell(
                          borderRadius: BorderRadius.vertical(
                            top: i == 0
                                ? const Radius.circular(AppTheme.radiusCard)
                                : Radius.zero,
                            bottom: i == clients.length - 1
                                ? const Radius.circular(AppTheme.radiusCard)
                                : Radius.zero,
                          ),
                          onTap: () {
                            if (!canOpenProfile) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'У этого заказа не указан телефон клиента',
                                  ),
                                ),
                              );
                              return;
                            }
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => ClientProfileScreen(
                                  clientId: client.clientId,
                                  clientData: {
                                    'name': client.name,
                                    'phone': client.phone,
                                  },
                                ),
                              ),
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 28,
                                  height: 28,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: i < 3
                                        ? rankColor.withOpacity(
                                            isDark ? 0.25 : 0.14,
                                          )
                                        : c.surfaceSubtle,
                                    shape: BoxShape.circle,
                                    border: i < 3
                                        ? Border.all(
                                            color: rankColor.withOpacity(0.5),
                                          )
                                        : null,
                                  ),
                                  child: Text(
                                    '${i + 1}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: rankColor,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        client.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${client.phone.isNotEmpty ? '${client.phone} • ' : ''}${client.ordersCount} зак.',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      '${formatCashAmount(primaryVal)} TMT',
                                      style: AppTheme.displayStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        color: _useNetProfit
                                            ? (primaryVal >= 0
                                                ? c.success
                                                : c.danger)
                                            : c.accentText,
                                      ),
                                    ),
                                    Text(
                                      '$secondaryPrefix ${formatCashAmount(secondaryVal)} TMT',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 20,
                                  color: canOpenProfile
                                      ? c.textSecondary
                                      : c.border,
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (i < clients.length - 1)
                          Divider(height: 1, color: c.border.withOpacity(0.7)),
                      ],
                    );
                  }),
                ),
        ),
      ],
    );
  }

  // ===========================================================================
  // Вспомогательные UI-элементы
  // ===========================================================================

  Widget _buildSectionLabel(
    BuildContext context,
    String title, {
    String? trailing,
  }) {
    final c = context.appColors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: c.textSecondary,
              letterSpacing: 1.0,
            ),
          ),
        ),
        if (trailing != null)
          Text(
            trailing,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: c.accentText,
            ),
          ),
      ],
    );
  }

  Widget _buildLegendDot(BuildContext context, Color color, String text) {
    final c = context.appColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          text,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: c.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyChartPlaceholder(BuildContext context, String message) {
    final c = context.appColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.insert_chart_outlined_rounded,
            size: 38,
            color: c.textSecondary.withOpacity(0.55),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: c.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricCard({
    required String title,
    required String valueText,
    String? subtitle,
    required IconData icon,
    required Color color,
    required bool isDark,
    bool isLarge = false,
  }) {
    final c = context.appColors;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(
          color: isLarge ? color.withOpacity(0.45) : c.border,
          width: isLarge ? 1.4 : 1,
        ),
      ),
      child: Padding(
        padding: EdgeInsets.all(isLarge ? 16 : 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: isLarge ? 22 : 18),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: isLarge ? 12.5 : 11.5,
                      fontWeight: FontWeight.w700,
                      color: c.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: isLarge ? 10 : 7),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                valueText,
                maxLines: 1,
                style: AppTheme.displayStyle(
                  fontSize: isLarge ? 26 : 18.5,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
            ),
            if (subtitle != null && subtitle.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: c.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
