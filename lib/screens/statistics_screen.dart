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
  List<dynamic> _myPermissions = [];
  bool _isLoadingRole = true;

  // Блок 1: Гибкий выбор периода
  StatsPeriodPreset _selectedPreset = StatsPeriodPreset.days30;
  DateTimeRange? _customRange;

  // Блок 2: Режим графика (0 = Динамика за период, 1 = Сезонность Год к году)
  int _chartMode = 0;
  // Метрика в «Динамика за период»: 0 = Выручка (Сумма + Оплачено), 1 = Кол-во заказов
  int _dynamicsMetric = 0;
  // Метрика в «Сезонность (Год к году)»: false = Выручка, true = Кол-во заказов
  bool _seasonalityShowOrders = false;
  // Скрытые годы в легенде сезонности (интерактивный фильтр)
  final Set<int> _hiddenYears = {};

  // Блок 3: Тумблеры фильтрации
  bool _excludeCartridgeRefills = false;
  bool _topClientsAllTime = false;

  // Стрим строго в initState() — 0 лишних чтений и 0 новых составных индексов Firestore
  late final Stream<QuerySnapshot> _completedOrdersStream;

  static const List<StatsPeriodPreset> _quickPresets = [
    StatsPeriodPreset.today,
    StatsPeriodPreset.days7,
    StatsPeriodPreset.days30,
    StatsPeriodPreset.months3,
    StatsPeriodPreset.year,
    StatsPeriodPreset.allTime,
  ];

  // Палитра линий для годов и категорий (читаема на Light и Dark)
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
    _completedOrdersStream = FirebaseFirestore.instance
        .collection('orders')
        .where('status', isEqualTo: 'completed')
        .snapshots();
    _loadStaffRole();
  }

  Future<void> _loadStaffRole() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = (prefs.getString('employee_phone') ?? '').trim();
      String role = 'Сотрудник';
      List<dynamic> perms = [];

      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && doc.data() != null) {
          role = (doc.data()!['role'] ?? 'Сотрудник').toString().trim();
          perms = (doc.data()!['permissions'] as List<dynamic>?) ?? [];
        }
      }

      if (mounted) {
        setState(() {
          _myRole = role;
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

  Future<void> _pickCustomDateRange() async {
    final now = DateTime.now();
    final initial = _customRange ??
        DateTimeRange(
          start: startOfDay(now.subtract(const Duration(days: 29))),
          end: startOfDay(now),
        );

    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: initial,
      helpText: 'Выберите период (От — До)',
      cancelText: 'Отмена',
      confirmText: 'Применить',
      saveText: 'Применить',
      fieldStartLabelText: 'Дата начала',
      fieldEndLabelText: 'Дата окончания',
      errorFormatText: 'Неверный формат даты',
      errorInvalidRangeText: 'Некорректный диапазон дат',
    );

    if (picked != null && mounted) {
      setState(() {
        _customRange = DateTimeRange(
          start: startOfDay(picked.start),
          end: startOfDay(picked.end),
        );
        _selectedPreset = StatsPeriodPreset.custom;
      });
    }
  }

  String _formatRangeBadge(DateTimeRange? range) {
    if (_selectedPreset == StatsPeriodPreset.allTime || range == null) {
      return 'За всю историю';
    }
    final fmt = DateFormat('dd.MM.yyyy');
    final s = fmt.format(range.start);
    final e = fmt.format(range.end);
    if (s == e) return s;
    return '$s — $e';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.appColors;
    final effectiveRange = resolveStatsDateRange(
      _selectedPreset,
      customRange: _customRange,
    );

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Бизнес Статистика'),
        actions: [
          if (!_isLoadingRole && _hasFinanceAccess)
            Padding(
              padding: const EdgeInsets.only(right: 8.0),
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: c.success,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
                icon: const Icon(
                  Icons.account_balance_wallet_outlined,
                  size: 18,
                ),
                label: const Text(
                  'КАССА',
                  style: TextStyle(fontWeight: FontWeight.bold),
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
                  : StreamBuilder<QuerySnapshot>(
                      stream: _completedOrdersStream,
                      builder: (context, ordersSnapshot) {
                        if (ordersSnapshot.connectionState ==
                            ConnectionState.waiting) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        if (ordersSnapshot.hasError) {
                          return Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24.0),
                              child: Text(
                                'Ошибка загрузки статистики: ${ordersSnapshot.error}',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: c.danger),
                              ),
                            ),
                          );
                        }

                        // Единый локальный проход по уже загруженным документам
                        final List<Map<String, dynamic>> allEligible = [];
                        final List<Map<String, dynamic>> periodOrders = [];

                        int skippedDelayedInPeriod = 0;
                        int excludedRefillsInPeriod = 0;

                        double totalOrderSum = 0;
                        double totalBonusesUsed = 0;
                        double totalCashDue = 0;
                        double totalPaidCash = 0;
                        double totalDebt = 0;

                        if (ordersSnapshot.hasData) {
                          for (final doc in ordersSnapshot.data!.docs) {
                            final data = doc.data() as Map<String, dynamic>;
                            final dt = getOrderAnalyticsDate(data);
                            final bool inPeriod =
                                isDateWithinRange(dt, effectiveRange);

                            if (isOrderJustDelayed(data)) {
                              if (inPeriod) skippedDelayedInPeriod++;
                              continue;
                            }

                            final bool isRefill = isCartridgeRefillOrder(data);
                            if (_excludeCartridgeRefills && isRefill) {
                              if (inPeriod) excludedRefillsInPeriod++;
                              continue;
                            }

                            allEligible.add(data);

                            if (inPeriod) {
                              periodOrders.add(data);
                              totalOrderSum += getOrderTotalPrice(data);
                              totalBonusesUsed += getOrderBonusesUsed(data);
                              totalCashDue += getOrderCashDue(data);
                              totalPaidCash += getOrderPaidCash(data);
                              totalDebt += getOrderDebt(data);
                            }
                          }
                        }

                        final int ordersCount = periodOrders.length;
                        final double averageCheck = ordersCount > 0
                            ? (totalOrderSum / ordersCount)
                            : 0.0;

                        final dynamicsSeries = buildDynamicsSeries(
                          filteredOrders: periodOrders,
                          effectiveRange: effectiveRange,
                        );
                        final yoySeries = buildYoYSeasonality(allEligible);
                        final categoryStats = buildCategoryStats(periodOrders);
                        final masterKpis = buildMasterKpiStats(periodOrders);
                        final topClients = buildTopClients(
                          _topClientsAllTime ? allEligible : periodOrders,
                          limit: 10,
                        );

                        return Column(
                          children: [
                            _buildFiltersHeader(
                              context: context,
                              effectiveRange: effectiveRange,
                              excludedRefillsInPeriod: excludedRefillsInPeriod,
                              isDark: isDark,
                            ),
                            Expanded(
                              child: ListView(
                                padding: EdgeInsets.only(
                                  left: 16.0,
                                  right: 16.0,
                                  top: 16.0,
                                  bottom:
                                      MediaQuery.of(context).padding.bottom +
                                          36,
                                ),
                                children: [
                                  // 1. ФИНАНСОВАЯ СВОДКА (честная математика debt_helper.dart)
                                  _buildSectionLabel(
                                    context,
                                    'ПРОДАЖИ И ФИНАНСЫ',
                                    trailing: _excludeCartridgeRefills
                                        ? 'Без заправок картриджей'
                                        : null,
                                  ),
                                  const SizedBox(height: 8),
                                  _buildMetricCard(
                                    title: 'ОБЩАЯ СУММА ЗАКАЗОВ',
                                    valueText:
                                        '${formatOrderAmount(totalOrderSum)} TMT',
                                    subtitle: totalBonusesUsed > 0
                                        ? 'К оплате деньгами: ${formatOrderAmount(totalCashDue)} TMT • Бонусами: ${formatOrderAmount(totalBonusesUsed)} Б'
                                        : 'К оплате деньгами: ${formatOrderAmount(totalCashDue)} TMT',
                                    icon: Icons.insights,
                                    color: c.accent,
                                    isDark: isDark,
                                    isLarge: true,
                                  ),
                                  const SizedBox(height: 12),
                                  IntrinsicHeight(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          child: _buildMetricCard(
                                            title: 'Выполнено заказов',
                                            valueText: '$ordersCount шт',
                                            subtitle: skippedDelayedInPeriod > 0
                                                ? 'Исключено переносов: $skippedDelayedInPeriod'
                                                : null,
                                            icon: Icons.check_circle_outline,
                                            color: c.success,
                                            isDark: isDark,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: _buildMetricCard(
                                            title: 'Средний чек',
                                            valueText:
                                                '${formatOrderAmount(averageCheck)} TMT',
                                            icon: Icons.receipt_long_outlined,
                                            color: c.accentText,
                                            isDark: isDark,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  IntrinsicHeight(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          child: _buildMetricCard(
                                            title: 'ФАКТ. ВНЕСЕНО',
                                            valueText:
                                                '${formatOrderAmount(totalPaidCash)} TMT',
                                            subtitle:
                                                'Фактическая оплата деньгами',
                                            icon: Icons
                                                .account_balance_wallet_outlined,
                                            color: c.success,
                                            isDark: isDark,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: _buildMetricCard(
                                            title: 'ДОЛГИ КЛИЕНТОВ',
                                            valueText:
                                                '${formatOrderAmount(totalDebt)} TMT',
                                            subtitle:
                                                'Денежный остаток к получению',
                                            icon: Icons.warning_amber_rounded,
                                            color: totalDebt > 0
                                                ? c.danger
                                                : c.warning,
                                            isDark: isDark,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  IntrinsicHeight(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          child: _buildMetricCard(
                                            title: 'К ОПЛАТЕ ДЕНЬГАМИ',
                                            valueText:
                                                '${formatOrderAmount(totalCashDue)} TMT',
                                            subtitle: 'После вычета бонусов',
                                            icon: Icons.payments_outlined,
                                            color: c.accentText,
                                            isDark: isDark,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: _buildMetricCard(
                                            title: 'ОПЛАЧЕНО БОНУСАМИ',
                                            valueText:
                                                '${formatOrderAmount(totalBonusesUsed)} Б',
                                            subtitle:
                                                'Списано с балансов клиентов',
                                            icon: Icons.card_giftcard_outlined,
                                            color: c.warning,
                                            isDark: isDark,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),

                                  // 2. БЛОК ГРАФИКОВ: ДИНАМИКА И СЕЗОННОСТЬ (ГОД К ГОДУ)
                                  const SizedBox(height: 24),
                                  _buildSectionLabel(
                                    context,
                                    'ГРАФИКИ И СЕЗОННОСТЬ',
                                  ),
                                  const SizedBox(height: 8),
                                  _buildChartsCard(
                                    context: context,
                                    isDark: isDark,
                                    dynamicsSeries: dynamicsSeries,
                                    yoySeries: yoySeries,
                                  ),

                                  // 3. УСЛУГИ / КАТЕГОРИИ («ЧТО НАС КОРМИТ»)
                                  const SizedBox(height: 24),
                                  _buildSectionLabel(
                                    context,
                                    'УСЛУГИ И КАТЕГОРИИ («ЧТО НАС КОРМИТ»)',
                                    trailing: categoryStats.isNotEmpty
                                        ? '${categoryStats.length} направл.'
                                        : null,
                                  ),
                                  const SizedBox(height: 8),
                                  _buildCategoriesCard(
                                    context: context,
                                    isDark: isDark,
                                    categories: categoryStats,
                                  ),

                                  // 4. KPI МАСТЕРОВ
                                  const SizedBox(height: 24),
                                  _buildSectionLabel(
                                    context,
                                    'KPI МАСТЕРОВ ЗА ПЕРИОД',
                                    trailing: _excludeCartridgeRefills
                                        ? 'Без заправок'
                                        : null,
                                  ),
                                  const SizedBox(height: 8),
                                  _buildMasterKpiCard(
                                    context: context,
                                    isDark: isDark,
                                    masters: masterKpis,
                                  ),

                                  // 5. ТОП-10 КЛИЕНТОВ (LTV)
                                  const SizedBox(height: 24),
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
                    ),
        ),
      ),
    );
  }

  // ===========================================================================
  // Блок 1: Шапка фильтров периода + тумблер «Исключить заправки картриджей»
  // ===========================================================================

  Widget _buildFiltersHeader({
    required BuildContext context,
    required DateTimeRange? effectiveRange,
    required int excludedRefillsInPeriod,
    required bool isDark,
  }) {
    final c = context.appColors;
    final bool isCustom = _selectedPreset == StatsPeriodPreset.custom;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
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
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Быстрые пресеты + кнопка «Выбрать период»
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                ..._quickPresets.map((preset) {
                  final selected = _selectedPreset == preset;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      showCheckmark: false,
                      selected: selected,
                      selectedColor: c.accent,
                      backgroundColor: c.surfaceSubtle,
                      side: BorderSide(
                        color: selected ? c.accent : c.border,
                      ),
                      label: Text(
                        statsPeriodLabel(preset),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: selected ? Colors.white : c.textPrimary,
                        ),
                      ),
                      onSelected: (_) {
                        setState(() => _selectedPreset = preset);
                      },
                    ),
                  );
                }),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: isCustom
                        ? c.accent.withOpacity(isDark ? 0.22 : 0.10)
                        : c.surfaceSubtle,
                    foregroundColor: isCustom ? c.accentText : c.textPrimary,
                    side: BorderSide(
                      color: isCustom ? c.accent : c.border,
                      width: isCustom ? 1.4 : 1,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: _pickCustomDateRange,
                  icon: Icon(
                    Icons.date_range_rounded,
                    size: 17,
                    color: isCustom ? c.accentText : c.textSecondary,
                  ),
                  label: Text(
                    isCustom ? 'Изменить период' : 'Выбрать период',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          // Строка выбранного диапазона дат + компактный тумблер «Исключить заправки картриджей»
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.calendar_today_rounded,
                    size: 14,
                    color: c.accentText,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _formatRangeBadge(effectiveRange),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ],
              ),
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(
                  () => _excludeCartridgeRefills = !_excludeCartridgeRefills,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _excludeCartridgeRefills
                        ? c.warning.withOpacity(isDark ? 0.22 : 0.12)
                        : c.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _excludeCartridgeRefills ? c.warning : c.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.print_disabled_outlined,
                        size: 16,
                        color: _excludeCartridgeRefills
                            ? c.warning
                            : c.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _excludeCartridgeRefills && excludedRefillsInPeriod > 0
                            ? 'Без заправок (−$excludedRefillsInPeriod)'
                            : 'Исключить заправки картриджей',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: _excludeCartridgeRefills
                              ? c.warning
                              : c.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      SizedBox(
                        height: 22,
                        child: Switch(
                          value: _excludeCartridgeRefills,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          onChanged: (v) =>
                              setState(() => _excludeCartridgeRefills = v),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // Блок 2: График динамики и «Сезонность (Год к году)»
  // ===========================================================================

  Widget _buildChartsCard({
    required BuildContext context,
    required bool isDark,
    required DynamicsSeries dynamicsSeries,
    required List<YearSeasonalitySeries> yoySeries,
  }) {
    final c = context.appColors;

    return Card(
      elevation: 0,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Переключатель 2 режимов графика
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: c.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildSegmentTab(
                        context: context,
                        label: 'Динамика за период',
                        icon: Icons.show_chart_rounded,
                        selected: _chartMode == 0,
                        onTap: () => setState(() => _chartMode = 0),
                      ),
                      const SizedBox(width: 4),
                      _buildSegmentTab(
                        context: context,
                        label: 'Сезонность (Год к году)',
                        icon: Icons.calendar_view_month_rounded,
                        selected: _chartMode == 1,
                        onTap: () => setState(() => _chartMode = 1),
                      ),
                    ],
                  ),
                ),
                // Тумблер метрики (Выручка / Кол-во заказов)
                if (_chartMode == 0)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildMiniPill(
                        context: context,
                        label: 'Выручка',
                        selected: _dynamicsMetric == 0,
                        onTap: () => setState(() => _dynamicsMetric = 0),
                      ),
                      const SizedBox(width: 6),
                      _buildMiniPill(
                        context: context,
                        label: 'Заказы',
                        selected: _dynamicsMetric == 1,
                        onTap: () => setState(() => _dynamicsMetric = 1),
                      ),
                    ],
                  )
                else
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildMiniPill(
                        context: context,
                        label: 'Выручка',
                        selected: !_seasonalityShowOrders,
                        onTap: () =>
                            setState(() => _seasonalityShowOrders = false),
                      ),
                      const SizedBox(width: 6),
                      _buildMiniPill(
                        context: context,
                        label: 'Кол-во заказов',
                        selected: _seasonalityShowOrders,
                        onTap: () =>
                            setState(() => _seasonalityShowOrders = true),
                      ),
                    ],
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

  Widget _buildSegmentTab({
    required BuildContext context,
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final c = context.appColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? c.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 16,
              color: selected ? Colors.white : c.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: selected ? Colors.white : c.textPrimary,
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
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? c.accent.withOpacity(context.isDarkMode ? 0.25 : 0.12)
              : c.surfaceSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? c.accent : c.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: selected ? c.accentText : c.textSecondary,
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
      (b) => b.ordersCount > 0 || b.totalPrice > 0 || b.paidCash > 0,
    );

    if (buckets.isEmpty || !hasAnyData) {
      return _buildEmptyChartPlaceholder(
        context,
        'Нет выполненных заказов за выбранный период',
      );
    }

    final String groupingLabel = series.isMonthly
        ? 'Группировка по месяцам (${buckets.length})'
        : 'Группировка по дням (${buckets.length})';

    // Если выбраны «Заказы» ИЛИ всего 1 точка («Сегодня») — рендерим BarChart
    final bool useBarChart = _dynamicsMetric == 1 || buckets.length == 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 14,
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
            if (_dynamicsMetric == 0)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildLegendDot(context, c.accent, 'Сумма заказов'),
                  const SizedBox(width: 12),
                  _buildLegendDot(context, c.success, 'Факт. оплачено'),
                ],
              )
            else
              _buildLegendDot(context, c.accent, 'Выполнено заказов (шт)'),
          ],
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 250,
          child: useBarChart
              ? _buildDynamicsBarChart(
                  context: context,
                  isDark: isDark,
                  buckets: buckets,
                  showOrders: _dynamicsMetric == 1,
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
    double maxVal = 0;
    final List<FlSpot> totalSpots = [];
    final List<FlSpot> paidSpots = [];

    for (int i = 0; i < buckets.length; i++) {
      final b = buckets[i];
      totalSpots.add(FlSpot(i.toDouble(), b.totalPrice));
      paidSpots.add(FlSpot(i.toDouble(), b.paidCash));
      if (b.totalPrice > maxVal) maxVal = b.totalPrice;
      if (b.paidCash > maxVal) maxVal = b.paidCash;
    }

    final double maxY = computeNiceMaxY(maxVal);
    final double yInterval = maxY / 4.0;
    final int labelStep = math.max(1, (buckets.length / 6).ceil());
    final Color tooltipBg =
        isDark ? const Color(0xFF282D36) : const Color(0xFF1E2229);

    return LineChart(
      LineChartData(
        minX: 0,
        maxX: (buckets.length - 1).toDouble(),
        minY: 0,
        maxY: maxY,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: yInterval,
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
              interval: yInterval,
              getTitlesWidget: (value, meta) {
                if (value < 0 || value > maxY * 1.01) {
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
                if ((value - idx).abs() > 0.01) {
                  return const SizedBox.shrink();
                }
                if (idx < 0 || idx >= buckets.length) {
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
            maxContentWidth: 220,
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
                            'Сумма: ${formatOrderAmount(b.totalPrice)} TMT\n',
                        style: TextStyle(
                          color: AppColors.dark.accentHover,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      TextSpan(
                        text:
                            'Оплачено: ${formatOrderAmount(b.paidCash)} TMT\n',
                        style: TextStyle(
                          color: AppColors.dark.success,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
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
            spots: totalSpots,
            isCurved: true,
            preventCurveOverShooting: true,
            color: c.accent,
            barWidth: 2.8,
            isStrokeCapRound: true,
            dotData: FlDotData(show: buckets.length <= 16),
            belowBarData: BarAreaData(
              show: true,
              color: c.accent.withOpacity(isDark ? 0.16 : 0.10),
            ),
          ),
          LineChartBarData(
            spots: paidSpots,
            isCurved: true,
            preventCurveOverShooting: true,
            color: c.success,
            barWidth: 2.2,
            isStrokeCapRound: true,
            dashArray: [6, 4],
            dotData: FlDotData(show: buckets.length <= 16),
            belowBarData: BarAreaData(show: false),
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
    for (final b in buckets) {
      final v = showOrders ? b.ordersCount.toDouble() : b.totalPrice;
      if (v > maxVal) maxVal = v;
    }
    final double maxY = computeNiceMaxY(maxVal, isCount: showOrders);
    final double yInterval = maxY / 4.0;
    final int labelStep = math.max(1, (buckets.length / 6).ceil());
    final double rodWidth = buckets.length <= 7
        ? 22
        : (buckets.length <= 15 ? 14 : (buckets.length <= 31 ? 8 : 6));
    final Color tooltipBg =
        isDark ? const Color(0xFF282D36) : const Color(0xFF1E2229);

    return BarChart(
      BarChartData(
        maxY: maxY,
        alignment: BarChartAlignment.spaceAround,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: yInterval,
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
              interval: yInterval,
              getTitlesWidget: (value, meta) {
                if (value < 0 || value > maxY * 1.01) {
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
                        'Сумма: ${formatOrderAmount(b.totalPrice)} TMT • Оплачено: ${formatOrderAmount(b.paidCash)} TMT',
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
          return BarChartGroupData(
            x: i,
            barRods: [
              BarChartRodData(
                toY: showOrders ? b.ordersCount.toDouble() : b.totalPrice,
                color: c.accent,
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
        'Пока нет завершённых заказов для построения сезонности',
      );
    }

    final visibleSeries = yoySeries
        .where((s) => !_hiddenYears.contains(s.year))
        .toList();
    final effectiveSeries = visibleSeries.isNotEmpty ? visibleSeries : yoySeries;

    double maxVal = 0;
    for (final s in effectiveSeries) {
      for (int m = 0; m < 12; m++) {
        final v = _seasonalityShowOrders
            ? s.monthlyOrdersCount[m].toDouble()
            : s.monthlyPaidCash[m];
        if (v > maxVal) maxVal = v;
      }
    }

    final double maxY =
        computeNiceMaxY(maxVal, isCount: _seasonalityShowOrders);
    final double yInterval = maxY / 4.0;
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
          'Сравнение всех лет по месяцам (Янв – Дек) • нажмите на год в легенде, чтобы скрыть/показать линию',
          style: TextStyle(
            fontSize: 11.5,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        // Интерактивная легенда годов
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: yoySeries.map((s) {
            final color = yearColors[s.year] ?? c.accent;
            final hidden = _hiddenYears.contains(s.year);
            final summary = _seasonalityShowOrders
                ? '${s.yearOrdersCount} шт'
                : '${formatOrderAmount(s.yearPaidCash)} TMT';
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
                        color: hidden ? c.textSecondary.withOpacity(0.4) : color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${s.year}: $summary',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        decoration:
                            hidden ? TextDecoration.lineThrough : null,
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
          height: 260,
          child: LineChart(
            LineChartData(
              minX: 0,
              maxX: 11,
              minY: 0,
              maxY: maxY,
              gridData: FlGridData(
                show: true,
                drawVerticalLine: true,
                verticalInterval: 1,
                horizontalInterval: yInterval,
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
                    interval: yInterval,
                    getTitlesWidget: (value, meta) {
                      if (value < 0 || value > maxY * 1.01) {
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
                  maxContentWidth: 230,
                  getTooltipItems: (touchedSpots) {
                    return List<LineTooltipItem?>.generate(
                      touchedSpots.length,
                      (i) {
                        final spot = touchedSpots[i];
                        final int mIdx = spot.x.round().clamp(0, 11);
                        final int barIdx = spot.barIndex
                            .clamp(0, effectiveSeries.length - 1);
                        final series = effectiveSeries[barIdx];
                        final color =
                            yearColors[series.year] ?? Colors.white;

                        final String lineText = _seasonalityShowOrders
                            ? '${series.year}: ${series.monthlyOrdersCount[mIdx]} шт (${formatOrderAmount(series.monthlyPaidCash[mIdx])} TMT)'
                            : '${series.year}: ${formatOrderAmount(series.monthlyPaidCash[mIdx])} TMT (${series.monthlyOrdersCount[mIdx]} шт)';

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
                          : s.monthlyPaidCash[m];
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
  // Блок 3.1: Услуги / Категории («Что нас кормит»)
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
          'Нет данных по категориям за выбранный период',
        ),
      );
    }

    final double totalRev =
        categories.fold(0.0, (sum, item) => sum + item.totalRevenue);
    final int totalOrders =
        categories.fold(0, (sum, item) => sum + item.ordersCount);

    Widget buildBarsList() {
      return Column(
        children: List<Widget>.generate(categories.length, (i) {
          final item = categories[i];
          final color = _seriesPalette[i % _seriesPalette.length];
          final double progress = (item.sharePercent / 100.0).clamp(0.0, 1.0);

          return Padding(
            padding: EdgeInsets.only(bottom: i == categories.length - 1 ? 0 : 12),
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
                      '${formatOrderAmount(item.totalRevenue)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: c.textPrimary,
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
                      width: 102,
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
      return SizedBox(
        width: 180,
        height: 180,
        child: Stack(
          alignment: Alignment.center,
          children: [
            PieChart(
              PieChartData(
                sectionsSpace: 2,
                centerSpaceRadius: 48,
                sections: List<PieChartSectionData>.generate(
                  categories.length,
                  (i) {
                    final item = categories[i];
                    final color = _seriesPalette[i % _seriesPalette.length];
                    final double val = totalRev > 0
                        ? item.totalRevenue
                        : item.ordersCount.toDouble();
                    return PieChartSectionData(
                      value: val > 0 ? val : 0.1,
                      color: color,
                      radius: 26,
                      showTitle: false,
                    );
                  },
                ),
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$totalOrders шт',
                  style: AppTheme.displayStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                  ),
                ),
                Text(
                  '${formatCompactAxisValue(totalRev)} TMT',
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
  // Блок 3.2: KPI мастеров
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

    final double maxRev = masters.fold(
      0.0,
      (prev, m) => m.totalRevenue > prev ? m.totalRevenue : prev,
    );

    return Card(
      elevation: 0,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            // Шапка таблицы
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: c.surfaceSubtle,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    flex: 4,
                    child: Text(
                      'Сотрудник',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: c.textSecondary,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 64,
                    child: Text(
                      'Заказов',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: c.textSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(
                      'Выручка',
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: c.textSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(
                      'Ср. чек',
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: c.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            ...List<Widget>.generate(masters.length, (i) {
              final m = masters[i];
              final double ratio =
                  maxRev > 0 ? (m.totalRevenue / maxRev).clamp(0.0, 1.0) : 0.0;
              final Color barColor = i == 0 ? c.success : c.accent;

              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              flex: 4,
                              child: Row(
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
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(
                              width: 64,
                              child: Text(
                                '${m.ordersCount} шт',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: c.textPrimary,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    '${formatOrderAmount(m.totalRevenue)} TMT',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.displayStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: c.success,
                                    ),
                                  ),
                                  if ((m.totalRevenue - m.paidCash).abs() > 0.5)
                                    Text(
                                      'оплач. ${formatOrderAmount(m.paidCash)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                '${formatOrderAmount(m.averageCheck)} TMT',
                                textAlign: TextAlign.end,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: c.accentText,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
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
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // Блок 3.3: Топ-10 клиентов (LTV) с переходом в ClientProfileScreen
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
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'ТОП-10 КЛИЕНТОВ (LTV ПО ФАКТ. ВЫРУЧКЕ)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: c.textSecondary,
                letterSpacing: 1.1,
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildMiniPill(
                  context: context,
                  label: 'За период',
                  selected: !_topClientsAllTime,
                  onTap: () => setState(() => _topClientsAllTime = false),
                ),
                const SizedBox(width: 6),
                _buildMiniPill(
                  context: context,
                  label: 'Всё время',
                  selected: _topClientsAllTime,
                  onTap: () => setState(() => _topClientsAllTime = true),
                ),
              ],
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
                  'Нет клиентов с оплаченными заказами за выбранный период',
                )
              : Column(
                  children: List<Widget>.generate(clients.length, (i) {
                    final client = clients[i];
                    final Color rankColor;
                    if (i == 0) {
                      rankColor = const Color(0xFFD97706); // Золото
                    } else if (i == 1) {
                      rankColor = const Color(0xFF64748B); // Серебро
                    } else if (i == 2) {
                      rankColor = const Color(0xFFB45309); // Бронза
                    } else {
                      rankColor = c.textSecondary;
                    }

                    final bool canOpenProfile = client.phone.isNotEmpty;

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
                                      '${formatOrderAmount(client.paidCash)} TMT',
                                      style: AppTheme.displayStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        color: c.success,
                                      ),
                                    ),
                                    if ((client.totalOrderSum - client.paidCash)
                                            .abs() >
                                        0.5)
                                      Text(
                                        'всего ${formatOrderAmount(client.totalOrderSum)} TMT',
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
              letterSpacing: 1.1,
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
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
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
            style: TextStyle(
              fontSize: 13,
              color: c.textSecondary,
            ),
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
    final Color cardBg = isLarge
        ? Color.alphaBlend(color.withOpacity(isDark ? 0.16 : 0.08), c.surface)
        : c.surface;
    return Card(
      elevation: 0,
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(
          color: isLarge ? color.withOpacity(0.45) : c.border,
          width: 1,
        ),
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
                    style: TextStyle(
                      color: c.textSecondary,
                      fontWeight: FontWeight.w700,
                      fontSize: isLarge ? 13.5 : 12,
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: isLarge ? 12 : 10),
            Text(
              valueText,
              style: AppTheme.displayStyle(
                fontSize: isLarge ? 30 : 22,
                fontWeight: FontWeight.w800,
                color:
                    isLarge ? (isDark ? c.textPrimary : color) : c.textPrimary,
              ),
            ),
            if (subtitle != null && subtitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                subtitle,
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
