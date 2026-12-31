import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'client_profile_screen.dart';
import 'map_picker_screen.dart';
import 'private_chat_screen.dart';
import 'store_management_screen.dart';
import '../services/pdf_document_service.dart';
import '../utils/analytics_helper.dart';
import '../utils/cash_wallet_helper.dart';
import '../utils/chat_helper.dart';
import '../utils/client_address_helper.dart';
import '../utils/debt_helper.dart';
import '../utils/loyalty_helper.dart';
import '../utils/map_url_helper.dart';
import '../utils/order_number_helper.dart';
import '../utils/phone_helper.dart';
import '../utils/store_helper.dart';
import '../utils/warranty_helper.dart';
import '../widgets/drive_media_widgets.dart';
import '../widgets/warranty_picker_widget.dart';

class OrderDetailsScreen extends StatefulWidget {
  final String orderId;
  final Map<String, dynamic> orderData;
  final bool fromProfile;

  const OrderDetailsScreen({
    super.key,
    required this.orderId,
    required this.orderData,
    this.fromProfile = false,
  });

  @override
  State<OrderDetailsScreen> createState() => _OrderDetailsScreenState();
}

class _OrderDetailsScreenState extends State<OrderDetailsScreen> {
  final List<Map<String, TextEditingController>> _options = [
    {
      'description': TextEditingController(),
      'price': TextEditingController(),
    }
  ];

  late TextEditingController _internalNotesCtrl;
  late Map<String, dynamic> _orderData;
  StreamSubscription<DocumentSnapshot>? _orderSub;
  bool _isLoading = false;

  String? _myPhone;
  String _myName = 'Сотрудник';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];

  // Подтянутые сохранённые адреса и данные лояльности клиента (НЕ подставляются автоматически в заказ!)
  List<ClientAddress> _clientSavedAddresses = [];
  int _clientRefills = 0;
  int _clientBonuses = 0;
  int _punchCycle = 5;
  int _maxDiscountPercent = 100;
  bool _isClientOffline = true;
  int _refillsAdded = 0;

  // Списание бонусов при закрытии обычного заказа в CRM
  bool _useClientBonuses = false;
  int _crmBonusesToUse = 0;
  bool _bonusSliderTouched = false;
  bool _didAutoEnableRequestedBonuses = false;
  bool _didPrefillStoreClosing = false;

  // Гибкая электронная гарантия (0 = «Стартовая» по умолчанию)
  int _warrantyDays = 0;
  final Map<int, int> _storeItemWarranties = {};
  bool _didInitWarrantyState = false;

  // Опция «Созвониться позже» (сохраняется прямо в документе заказа: remind_at + reminder_at)
  bool _reminderEnabled = false;
  DateTime? _reminderDateTime;
  bool _didInitReminderState = false;
  bool _isSavingReminder = false;
  final TextEditingController _reminderNoteCtrl = TextEditingController();
  Timer? _reminderNowTimer;
  DateTime _nowTick = DateTime.now();

  // Контроллеры и состояния для встроенных чекбоксов закрытия
  bool _isTimely = false;
  bool _isDelayed = false;
  bool _isCanceled = false;

  // Способ оплаты и целевой кошелёк при закрытии заказа
  String _closingPaymentMethod = CashPaymentMethod.cash;
  bool _closingCreditToMaster = false;

  // Стрим других заказов клиента для проверки старых долгов (строго в initState, 0 составных индексов)
  Stream<QuerySnapshot>? _clientOtherOrdersStream;

  final TextEditingController _jobDetailsCtrl = TextEditingController();
  final TextEditingController _serviceTotalCtrl = TextEditingController();
  final TextEditingController _paidCtrl = TextEditingController();
  final TextEditingController _debtCtrl = TextEditingController();
  final TextEditingController _costPriceCtrl = TextEditingController();
  final TextEditingController _crmBonusesCtrl = TextEditingController();
  final TextEditingController _delayNextTaskCtrl = TextEditingController();
  final TextEditingController _delayReasonCtrl = TextEditingController();
  final TextEditingController _cancelReasonCtrl = TextEditingController();
  final TextEditingController _cancelSumCtrl = TextEditingController();

  // Аналитика 2.0: словарь категорий и себестоимость (себестоимость строго только для view_finance)
  AnalyticsDictionary _analyticsDict = AnalyticsDictionary.defaults();
  bool _costPriceManuallyEdited = false;
  AutoOrderCostResult? _autoCostResult;
  bool _didLoadAutoCost = false;

  bool get _hasFinanceAccess =>
      canViewFullCashRegister(_myRole, _myPermissions);

  bool get _canManageOrders =>
      canManageOrdersAndDebts(_myRole, _myPermissions);

  bool get _canManageClients =>
      _myRole == 'Владелец' || _myPermissions.contains('manage_clients');

  bool get _canOpenOrderClientChat {
    if (_myRole == 'Владелец') return true;
    final status = (_orderData['status'] ?? '').toString().trim();
    final assigned = (_orderData['assigned_to'] ?? '').toString().trim();
    if (kActiveChatOrderStatuses.contains(status) && assigned.isNotEmpty) {
      return _isAssignedMaster;
    }
    return _canManageClients;
  }

  bool get _canOpenStoreManagement =>
      _myRole == 'Владелец' || _myPermissions.contains('manage_settings');

  bool get _isAssignedMaster {
    if (_myPhone == null || _myPhone!.isEmpty) return false;
    final myNorm = normalizeTmPhone(_myPhone!) ?? _myPhone!.trim();
    final assignedRaw = (_orderData['assigned_to'] ?? '').toString().trim();
    if (assignedRaw.isEmpty) return false;
    final assignedNorm = normalizeTmPhone(assignedRaw) ?? assignedRaw;
    return myNorm == assignedNorm;
  }

  bool get _canActOnOrder => _canManageOrders || _isAssignedMaster;

  bool get _isOfficeCash => isOfficeCashRole(_myRole, _myPermissions);

  bool get _isStoreOrder =>
      _orderData['is_from_store'] == true ||
      _orderData['is_store_order'] == true ||
      (_orderData['order_type'] ?? '').toString().trim() == 'store' ||
      (_orderData['source'] ?? '').toString().trim() == 'store';

  int get _orderPrepaidBonuses =>
      ((_orderData['bonuses_used'] ?? 0) as num?)?.toInt() ?? 0;

  bool get _hasPrepaidBonuses =>
      _orderPrepaidBonuses > 0 &&
      _orderData['bonuses_refunded'] != true &&
      _orderData['bonuses_transferred'] != true;

  bool get _isBonusRequestedByClient =>
      !_isStoreOrder && _orderData['use_bonuses_requested'] == true;

  bool get _canUseServiceBonuses =>
      !_isStoreOrder &&
      !_hasPrepaidBonuses &&
      (!_isClientOffline || _isBonusRequestedByClient) &&
      _clientBonuses > 0 &&
      _maxDiscountPercent > 0;

  double get _orderTotalPrice => parseOrderAmount(_orderData['total_price'] ??
      _orderData['subtotal'] ??
      _orderData['price_num'] ??
      _orderData['price']);

  double get _orderCashDue {
    if (_orderData['cash_due'] != null) {
      return parseOrderAmount(_orderData['cash_due']);
    }
    return math.max(0.0, _orderTotalPrice - _orderPrepaidBonuses);
  }

  bool get _isOrderNoAddress {
    if (_orderData['no_address'] == true) return true;
    return _effectiveAddress.isEmpty && _effectiveMapUrl.isEmpty;
  }

  /// Текстовый адрес заказа (строго из документа заказа — БЕЗ автоподстановки
  /// 1-го адреса клиента из профиля, чтобы не ломать «Точка на карте» и «Без адреса»).
  String get _effectiveAddress {
    if (_orderData['no_address'] == true) return '';
    return (_orderData['address'] ?? '').toString().trim();
  }

  /// Ссылка/точка на карте заказа (строго из документа заказа: `address_map_url` или `lat`/`lng`).
  String get _effectiveMapUrl {
    if (_orderData['no_address'] == true) return '';
    final orderUrl = (_orderData['address_map_url'] ?? '').toString().trim();
    if (orderUrl.isNotEmpty) return orderUrl;
    final rawLat = _orderData['lat'];
    final rawLng = _orderData['lng'];
    final double? lat = rawLat is num
        ? rawLat.toDouble()
        : double.tryParse((rawLat ?? '').toString().replaceAll(',', '.'));
    final double? lng = rawLng is num
        ? rawLng.toDouble()
        : double.tryParse((rawLng ?? '').toString().replaceAll(',', '.'));
    if (lat != null && lng != null) {
      return buildGoogleMapsPointUrl(lat, lng);
    }
    return '';
  }

  bool _isInProgressStatus(String status) {
    return status == 'in_progress' ||
        status == 'В доставке' ||
        status == 'Выполняется';
  }

  Timestamp? _extractReminderTimestamp(Map<String, dynamic> data) {
    final raw = data['remind_at'] ?? data['reminder_at'];
    return raw is Timestamp ? raw : null;
  }

  @override
  void initState() {
    super.initState();
    _orderData = Map<String, dynamic>.from(widget.orderData);
    _syncWarrantyStateFromOrder(_orderData, force: true);
    _syncReminderStateFromOrder(_orderData, force: true);
    _internalNotesCtrl =
        TextEditingController(text: _orderData['internal_notes'] ?? '');
    _loadUserData();
    _loadClientAddressFallback();
    _loadLoyaltySettings();
    _loadAnalyticsDictionary();
    if (_isInProgressStatus((_orderData['status'] ?? '').toString())) {
      _loadAutoCostPreview();
    }
    _reminderNowTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _nowTick = DateTime.now());
    });
    final initialPhone = (_orderData['phone'] ?? '').toString().trim();
    if (initialPhone.isNotEmpty) {
      _clientOtherOrdersStream = FirebaseFirestore.instance
          .collection('orders')
          .where('phone', isEqualTo: initialPhone)
          .snapshots();
    }
    _orderSub = FirebaseFirestore.instance
        .collection('orders')
        .doc(widget.orderId)
        .snapshots()
        .listen((doc) {
      if (!mounted || !doc.exists || doc.data() == null) return;
      final fresh = Map<String, dynamic>.from(doc.data()!);
      setState(() {
        _orderData = fresh;
        if (!_didInitWarrantyState) {
          _syncWarrantyStateFromOrder(fresh);
        }
        if (!_didInitReminderState) {
          _syncReminderStateFromOrder(fresh);
        }
      });
    });
  }

  void _syncReminderStateFromOrder(
    Map<String, dynamic> data, {
    bool force = false,
  }) {
    if (!force && _didInitReminderState) return;
    final ts = _extractReminderTimestamp(data);
    final bool isDone = data['reminder_done'] == true;
    if (ts != null && !isDone) {
      _reminderEnabled = true;
      _reminderDateTime = ts.toDate();
      _reminderNoteCtrl.text = (data['reminder_note'] ?? '').toString().trim();
    } else if (force) {
      _reminderEnabled = false;
      _reminderDateTime = null;
      _reminderNoteCtrl.text = '';
    }
    _didInitReminderState = true;
  }

  Future<void> _pickReminderDate() async {
    final now = DateTime.now();
    final initial = _reminderDateTime ??
        DateTime(now.year, now.month, now.day + 1, 10, 0);
    final first = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(first) ? first : initial,
      firstDate: first,
      lastDate: DateTime(now.year + 2, 12, 31),
    );
    if (picked == null || !mounted) return;
    final hour = _reminderDateTime?.hour ?? 10;
    final minute = _reminderDateTime?.minute ?? 0;
    setState(() {
      _reminderEnabled = true;
      _reminderDateTime =
          DateTime(picked.year, picked.month, picked.day, hour, minute);
    });
  }

  Future<void> _pickReminderTime() async {
    final now = DateTime.now();
    final base = _reminderDateTime ??
        DateTime(now.year, now.month, now.day + 1, 10, 0);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: base.hour, minute: base.minute),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _reminderEnabled = true;
      _reminderDateTime = DateTime(
        base.year,
        base.month,
        base.day,
        picked.hour,
        picked.minute,
      );
    });
  }

  Future<void> _saveReminder() async {
    if (!_canActOnOrder) return;
    final c = context.appColors;
    if (_reminderDateTime == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Выберите дату и время напоминания'),
          backgroundColor: c.warning,
        ),
      );
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _isSavingReminder = true);
    try {
      final note = _reminderNoteCtrl.text.trim();
      final ts = Timestamp.fromDate(_reminderDateTime!);
      final String myNorm =
          normalizeTmPhone(_myPhone ?? '') ?? (_myPhone ?? '').trim();
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(widget.orderId)
          .update({
        'remind_at': ts,
        'reminder_at': ts,
        'reminder_note': note,
        'reminder_done': false,
        'push_sent': false,
        'last_reminded_at': FieldValue.delete(),
        'reminder_updated_by': _myName,
        if (myNorm.isNotEmpty) 'reminder_updated_by_phone': myNorm,
      });
      if (mounted) {
        setState(() {
          _orderData['remind_at'] = ts;
          _orderData['reminder_at'] = ts;
          _orderData['reminder_note'] = note;
          _orderData['reminder_done'] = false;
          _orderData['push_sent'] = false;
          _orderData.remove('last_reminded_at');
          _reminderEnabled = true;
          _nowTick = DateTime.now();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Напоминание установлено на ${DateFormat('dd.MM.yyyy в HH:mm').format(_reminderDateTime!)}',
            ),
            backgroundColor: c.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось сохранить напоминание: $e'),
            backgroundColor: c.danger,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingReminder = false);
    }
  }

  Future<void> _completeReminder() async {
    if (!_canActOnOrder) return;
    final c = context.appColors;
    setState(() => _isSavingReminder = true);
    try {
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(widget.orderId)
          .update({
        'reminder_done': true,
        'push_sent': true,
        'reminder_completed_at': FieldValue.serverTimestamp(),
        'reminder_completed_by': _myName,
      });
      if (mounted) {
        setState(() {
          _orderData['reminder_done'] = true;
          _orderData['push_sent'] = true;
          _reminderEnabled = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Напоминание отмечено выполненным'),
            backgroundColor: c.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка: $e'),
            backgroundColor: c.danger,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingReminder = false);
    }
  }

  Future<void> _removeReminder() async {
    if (!_canActOnOrder) return;
    final c = context.appColors;
    setState(() => _isSavingReminder = true);
    try {
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(widget.orderId)
          .update({
        'remind_at': FieldValue.delete(),
        'reminder_at': FieldValue.delete(),
        'reminder_note': FieldValue.delete(),
        'reminder_done': FieldValue.delete(),
        'push_sent': FieldValue.delete(),
        'last_reminded_at': FieldValue.delete(),
        'reminder_updated_by': FieldValue.delete(),
        'reminder_updated_by_phone': FieldValue.delete(),
      });
      if (mounted) {
        setState(() {
          _orderData.remove('remind_at');
          _orderData.remove('reminder_at');
          _orderData.remove('reminder_note');
          _orderData.remove('reminder_done');
          _orderData.remove('push_sent');
          _orderData.remove('last_reminded_at');
          _reminderEnabled = false;
          _reminderDateTime = null;
          _reminderNoteCtrl.clear();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Напоминание убрано')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка: $e'),
            backgroundColor: c.danger,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingReminder = false);
    }
  }

  Future<void> _snoozeReminder() async {
    if (!_canActOnOrder || _isSavingReminder) return;
    final ctrl = TextEditingController();
    String? errorText;

    final int? minutes = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDlgState) {
          final c = dialogCtx.appColors;
          void submit() {
            final parsed = int.tryParse(ctrl.text.trim()) ?? 0;
            if (parsed <= 0) {
              setDlgState(
                () => errorText = 'Введите количество минут больше 0',
              );
              return;
            }
            Navigator.pop(ctx, parsed);
          }

          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.snooze_rounded, color: c.accentText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Отложить напоминание',
                    style: AppTheme.displayStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            content: TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: TextStyle(color: c.textPrimary),
              onChanged: (_) {
                if (errorText != null) setDlgState(() => errorText = null);
              },
              onSubmitted: (_) => submit(),
              decoration: InputDecoration(
                labelText: 'На сколько минут отложить?',
                hintText: '10, 15, 20...',
                suffixText: 'мин',
                errorText: errorText,
                prefixIcon: const Icon(Icons.schedule_rounded),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
              ),
              ElevatedButton(
                onPressed: submit,
                child: const Text('Отложить'),
              ),
            ],
          );
        },
      ),
    );

    Future.delayed(const Duration(milliseconds: 250), ctrl.dispose);
    if (minutes == null || minutes <= 0 || !mounted) return;

    final c = context.appColors;
    setState(() => _isSavingReminder = true);
    try {
      final nextDt = DateTime.now().add(Duration(minutes: minutes));
      final ts = Timestamp.fromDate(nextDt);
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(widget.orderId)
          .update({
        'remind_at': ts,
        'reminder_at': ts,
        'reminder_done': false,
        'push_sent': false,
        'last_reminded_at': FieldValue.delete(),
      });
      if (mounted) {
        setState(() {
          _orderData['remind_at'] = ts;
          _orderData['reminder_at'] = ts;
          _orderData['reminder_done'] = false;
          _orderData['push_sent'] = false;
          _orderData.remove('last_reminded_at');
          _reminderDateTime = nextDt;
          _reminderEnabled = true;
          _nowTick = DateTime.now();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Напоминание отложено на $minutes мин (до ${DateFormat('HH:mm').format(nextDt)})',
            ),
            backgroundColor: c.accent,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось отложить напоминание: $e'),
            backgroundColor: c.danger,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingReminder = false);
    }
  }

  Widget _buildActiveReminderBanner() {
    final ts = _extractReminderTimestamp(_orderData);
    if (ts == null || _orderData['reminder_done'] == true) {
      return const SizedBox.shrink();
    }
    final c = context.appColors;
    final DateTime dt = ts.toDate();
    final bool isDue = !dt.isAfter(_nowTick);
    final String note = (_orderData['reminder_note'] ?? '').toString().trim();

    // Если время напоминания ЕЩЁ НЕ НАСТУПИЛО — не показываем назойливых кнопок «Выполнено / Убрать»,
    // а выводим спокойную плашку о запланированном созвоне (редактирование/удаление в блоке «Созвониться позже»).
    if (!isDue) {
      return Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: c.surfaceSubtle,
          borderRadius: BorderRadius.circular(AppTheme.radiusCard),
          border: Border.all(color: c.border, width: 1),
        ),
        child: Row(
          children: [
            Icon(Icons.schedule_rounded, color: c.accentText, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Запланирован созвон: ${DateFormat('dd.MM.yyyy в HH:mm').format(dt)}',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                  if (note.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      note,
                      style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.danger.withOpacity(0.11),
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        border: Border.all(color: c.danger.withOpacity(0.65), width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.alarm_on_rounded, color: c.danger, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ПОРА СОЗВОНИТЬСЯ',
                      style: AppTheme.displayStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                        color: c.danger,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      DateFormat('dd.MM.yyyy в HH:mm').format(dt),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (note.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              note,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: c.textPrimary,
              ),
            ),
          ],
          if (_canActOnOrder) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.success,
                    foregroundColor: Colors.white,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                  ),
                  onPressed: _isSavingReminder ? null : _completeReminder,
                  icon: const Icon(Icons.check_circle_outline, size: 18),
                  label: const Text(
                    'Выполнено',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.accentText,
                    side: BorderSide(color: c.accent.withOpacity(0.6)),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                  ),
                  onPressed: _isSavingReminder ? null : _snoozeReminder,
                  icon: const Icon(Icons.snooze_rounded, size: 17),
                  label: const Text(
                    'Отложить',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReminderCard() {
    if (!_canActOnOrder) return const SizedBox.shrink();
    final c = context.appColors;
    final bool hasSavedReminder =
        _extractReminderTimestamp(_orderData) != null &&
            _orderData['reminder_done'] != true;
    final now = DateTime.now();

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(top: 16),
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(
          color: _reminderEnabled ? c.accent.withOpacity(0.55) : c.border,
          width: 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CheckboxListTile(
              value: _reminderEnabled,
              activeColor: c.accent,
              secondary: Icon(
                Icons.phone_callback_outlined,
                color: _reminderEnabled ? c.accentText : c.textSecondary,
              ),
              title: Text(
                'Созвониться позже',
                style: AppTheme.displayStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              subtitle: Text(
                _reminderDateTime != null
                    ? 'На ${DateFormat('dd.MM.yyyy в HH:mm').format(_reminderDateTime!)}'
                    : 'Выберите дату, время и тему напоминания',
                style: TextStyle(fontSize: 12, color: c.textSecondary),
              ),
              onChanged: (val) async {
                final checked = val ?? false;
                if (checked) {
                  setState(() {
                    _reminderEnabled = true;
                    _reminderDateTime ??= DateTime(
                      now.year,
                      now.month,
                      now.day + 1,
                      10,
                      0,
                    );
                  });
                } else {
                  if (hasSavedReminder) {
                    await _removeReminder();
                  } else {
                    setState(() => _reminderEnabled = false);
                  }
                }
              },
            ),
            if (_reminderEnabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1-я строчка: 2 поля рядом — Выбор даты и Выбор времени
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _pickReminderDate,
                            icon: const Icon(Icons.calendar_today_outlined,
                                size: 17),
                            label: Text(
                              _reminderDateTime != null
                                  ? DateFormat('dd.MM.yyyy')
                                      .format(_reminderDateTime!)
                                  : 'Выбрать дату',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _pickReminderTime,
                            icon: const Icon(Icons.schedule_outlined, size: 17),
                            label: Text(
                              _reminderDateTime != null
                                  ? DateFormat('HH:mm')
                                      .format(_reminderDateTime!)
                                  : 'Выбрать время',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    // 2-я строчка: поле «Тема напоминания»
                    TextField(
                      controller: _reminderNoteCtrl,
                      maxLength: 140,
                      maxLines: 2,
                      minLines: 1,
                      style: TextStyle(color: c.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'Тема напоминания',
                        prefixIcon: Icon(Icons.edit_note_rounded),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed:
                                _isSavingReminder ? null : _saveReminder,
                            icon: _isSavingReminder
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.alarm_on_rounded, size: 18),
                            label: Text(
                              hasSavedReminder
                                  ? 'Обновить напоминание'
                                  : 'Сохранить напоминание',
                            ),
                          ),
                        ),
                        if (hasSavedReminder) ...[
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed:
                                _isSavingReminder ? null : _removeReminder,
                            child: Text(
                              'Отменить',
                              style: TextStyle(color: c.danger),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> _extractStoreItemsList(Map<String, dynamic> data) {
    final raw = data['store_items'];
    final List<Map<String, dynamic>> items = [];
    if (raw is List) {
      for (final entry in raw) {
        if (entry is Map) {
          items.add(Map<String, dynamic>.from(entry));
        }
      }
    }
    return items;
  }

  void _syncWarrantyStateFromOrder(
    Map<String, dynamic> data, {
    bool force = false,
  }) {
    if (!force && _didInitWarrantyState) return;
    _warrantyDays = parseWarrantyDays(data['warranty_days']);
    _storeItemWarranties.clear();
    final items = _extractStoreItemsList(data);
    for (int i = 0; i < items.length; i++) {
      _storeItemWarranties[i] = parseWarrantyDays(items[i]['warranty_days']);
    }
    _didInitWarrantyState = true;
  }

  List<Map<String, dynamic>> _mergeStoreItemWarranties(
    List<Map<String, dynamic>> items,
    Map<int, int> overrides,
  ) {
    final updated = <Map<String, dynamic>>[];
    for (int i = 0; i < items.length; i++) {
      final copy = Map<String, dynamic>.from(items[i]);
      final days = overrides.containsKey(i)
          ? overrides[i]!.clamp(0, kMaxWarrantyDays)
          : parseWarrantyDays(copy['warranty_days']);
      copy['warranty_days'] = days;
      updated.add(copy);
    }
    return updated;
  }

  Future<Map<String, dynamic>> _saveOrderWarranty({
    required int warrantyDays,
    Map<int, int>? storeItemWarranties,
  }) async {
    if (!_canActOnOrder) {
      throw Exception('Недостаточно прав для изменения гарантии.');
    }
    final orderRef =
        FirebaseFirestore.instance.collection('orders').doc(widget.orderId);
    final Map<String, dynamic> updates = {};
    final Map<String, dynamic> nextOrderData =
        Map<String, dynamic>.from(_orderData);

    if (_isStoreOrder) {
      final items = _extractStoreItemsList(_orderData);
      if (items.isNotEmpty && storeItemWarranties != null) {
        final merged = _mergeStoreItemWarranties(items, storeItemWarranties);
        int maxDays = 0;
        for (final it in merged) {
          final d = parseWarrantyDays(it['warranty_days']);
          if (d > maxDays) maxDays = d;
        }
        updates['store_items'] = merged;
        updates['warranty_days'] = maxDays;
        nextOrderData['store_items'] = merged;
        nextOrderData['warranty_days'] = maxDays;
      } else {
        final safe = warrantyDays.clamp(0, kMaxWarrantyDays);
        updates['warranty_days'] = safe;
        nextOrderData['warranty_days'] = safe;
      }
    } else {
      final safe = warrantyDays.clamp(0, kMaxWarrantyDays);
      updates['warranty_days'] = safe;
      nextOrderData['warranty_days'] = safe;
    }

    await orderRef.update(updates);
    if (mounted) {
      setState(() {
        _orderData = nextOrderData;
        _syncWarrantyStateFromOrder(nextOrderData, force: true);
      });
    }
    return nextOrderData;
  }

  Future<void> _showEditWarrantyDialog() async {
    if (!_canActOnOrder) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Недостаточно прав для изменения гарантии'),
          backgroundColor: context.appColors.danger,
        ),
      );
      return;
    }
    final c = context.appColors;
    final bool isStore = _isStoreOrder;
    final List<Map<String, dynamic>> storeItems =
        isStore ? _extractStoreItemsList(_orderData) : const [];
    final DateTime? refDate = resolveWarrantyStartDate(_orderData);

    int tempDays = parseWarrantyDays(_orderData['warranty_days']);
    final Map<int, int> tempItemDays = {
      for (int i = 0; i < storeItems.length; i++)
        i: parseWarrantyDays(storeItems[i]['warranty_days']),
    };

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) => AlertDialog(
            title: Text(
              isStore && storeItems.isNotEmpty
                  ? 'Гарантия по товарам'
                  : 'Изменить гарантию',
              style: AppTheme.displayStyle(fontSize: 17, color: c.textPrimary),
            ),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (isStore && storeItems.isNotEmpty)
                      ...storeItems.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final item = entry.value;
                        final itemName = (item['name'] ?? 'Товар').toString();
                        final qty = ((item['quantity'] ?? 1) as num).toInt();
                        return Padding(
                          padding: EdgeInsets.only(
                            bottom: idx < storeItems.length - 1 ? 12 : 0,
                          ),
                          child: WarrantyPickerWidget(
                            value: tempItemDays[idx] ?? 0,
                            title: qty > 1 ? '$itemName × $qty' : itemName,
                            referenceDate: refDate,
                            compact: true,
                            onChanged: (d) =>
                                setDlgState(() => tempItemDays[idx] = d),
                          ),
                        );
                      })
                    else
                      WarrantyPickerWidget(
                        value: tempDays,
                        title: 'Срок гарантии (дней)',
                        referenceDate: refDate,
                        onChanged: (d) => setDlgState(() => tempDays = d),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Сохранить'),
              ),
            ],
          ),
        ),
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isLoading = true);
    try {
      await _saveOrderWarranty(
        warrantyDays: tempDays,
        storeItemWarranties:
            isStore && storeItems.isNotEmpty ? tempItemDays : null,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Гарантия обновлена'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка обновления гарантии: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _openPdfDocumentFlow() async {
    final c = context.appColors;
    final bool isStore = _isStoreOrder;
    final List<Map<String, dynamic>> storeItems =
        isStore ? _extractStoreItemsList(_orderData) : const [];
    final DateTime today = normalizeCalendarDay(DateTime.now());
    final bool isOrderCompleted =
        (_orderData['status'] ?? '').toString() == 'completed';
    final DateTime? completedDate =
        isOrderCompleted ? resolveWarrantyStartDate(_orderData) : null;
    final bool hasDistinctCompletedDate = completedDate != null &&
        normalizeCalendarDay(completedDate) != today;

    final TextEditingController orgCtrl = TextEditingController();
    bool useCompletedDate = completedDate != null;

    final int initialDays = parseWarrantyDays(_orderData['warranty_days']);
    int tempDays = initialDays;
    final Map<int, int> initialItemDays = {
      for (int i = 0; i < storeItems.length; i++)
        i: parseWarrantyDays(storeItems[i]['warranty_days']),
    };
    final Map<int, int> tempItemDays = Map<int, int>.from(initialItemDays);
    bool showWarrantyEditor = false;

    final bool? proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final DateTime selectedDocDate =
                (useCompletedDate && completedDate != null)
                    ? normalizeCalendarDay(completedDate)
                    : today;

            String warrantySummary;
            if (isStore && storeItems.isNotEmpty) {
              final nonZero =
                  tempItemDays.values.where((d) => d > 0).toList();
              warrantySummary = nonZero.isEmpty
                  ? 'Стартовая по всем позициям (${storeItems.length} шт.)'
                  : 'Указана по позициям (макс. ${nonZero.reduce(math.max)} дн.)';
            } else {
              warrantySummary = computeWarrantyInfo(
                days: tempDays,
                startDate: selectedDocDate,
              ).pdfShortLabel;
            }

            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.picture_as_pdf_outlined, color: c.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isStore ? 'Товарный чек (PDF)' : 'Акт / Гарантийник (PDF)',
                      style: AppTheme.displayStyle(
                        fontSize: 17,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: orgCtrl,
                        style: TextStyle(color: c.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Оформить на организацию (необязательно)',
                          hintText: 'Например: ИП «Название» или ХО «...»',
                          prefixIcon: Icon(Icons.business_outlined),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Дата документа',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (completedDate != null)
                            ChoiceChip(
                              showCheckmark: false,
                              selected: useCompletedDate,
                              selectedColor: c.accent,
                              label: Text(
                                'Дата выдачи (${formatWarrantyDate(completedDate)})',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: useCompletedDate
                                      ? Colors.white
                                      : c.textPrimary,
                                ),
                              ),
                              onSelected: (_) =>
                                  setDlgState(() => useCompletedDate = true),
                            ),
                          if (completedDate == null || hasDistinctCompletedDate)
                            ChoiceChip(
                              showCheckmark: false,
                              selected: !useCompletedDate,
                              selectedColor: c.accent,
                              label: Text(
                                'Сегодня (${formatWarrantyDate(today)})',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: !useCompletedDate
                                      ? Colors.white
                                      : c.textPrimary,
                                ),
                              ),
                              onSelected: (_) =>
                                  setDlgState(() => useCompletedDate = false),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: c.surfaceSubtle,
                          borderRadius:
                              BorderRadius.circular(AppTheme.radiusControl),
                          border: Border.all(color: c.border),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.verified_user_outlined,
                              size: 18,
                              color: c.accentText,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Гарантия в документе',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  Text(
                                    warrantySummary,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_canActOnOrder)
                              TextButton(
                                onPressed: () => setDlgState(
                                  () => showWarrantyEditor = !showWarrantyEditor,
                                ),
                                child: Text(
                                  showWarrantyEditor ? 'Скрыть' : 'Изменить',
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (_canActOnOrder && showWarrantyEditor) ...[
                        const SizedBox(height: 10),
                        if (isStore && storeItems.isNotEmpty)
                          ...storeItems.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final item = entry.value;
                            final itemName =
                                (item['name'] ?? 'Товар').toString();
                            final qty =
                                ((item['quantity'] ?? 1) as num).toInt();
                            return Padding(
                              padding: EdgeInsets.only(
                                bottom: idx < storeItems.length - 1 ? 10 : 0,
                              ),
                              child: WarrantyPickerWidget(
                                value: tempItemDays[idx] ?? 0,
                                title: qty > 1 ? '$itemName × $qty' : itemName,
                                referenceDate: selectedDocDate,
                                compact: true,
                                onChanged: (d) =>
                                    setDlgState(() => tempItemDays[idx] = d),
                              ),
                            );
                          })
                        else
                          WarrantyPickerWidget(
                            value: tempDays,
                            title: 'Гарантия (дней)',
                            referenceDate: selectedDocDate,
                            compact: true,
                            onChanged: (d) => setDlgState(() => tempDays = d),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Отмена'),
                ),
                ElevatedButton.icon(
                  onPressed: () => Navigator.pop(ctx, true),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('Открыть PDF'),
                ),
              ],
            );
          },
        ),
      ),
    );

    final String orgName = orgCtrl.text.trim();
    orgCtrl.dispose();

    if (proceed != true || !mounted) return;

    setState(() => _isLoading = true);
    try {
      Map<String, dynamic> orderForPdf =
          Map<String, dynamic>.from(_orderData);

      bool warrantyChanged = false;
      if (isStore && storeItems.isNotEmpty) {
        for (int i = 0; i < storeItems.length; i++) {
          if (tempItemDays[i] != initialItemDays[i]) {
            warrantyChanged = true;
            break;
          }
        }
      } else if (tempDays != initialDays) {
        warrantyChanged = true;
      }

      if (_canActOnOrder && warrantyChanged) {
        orderForPdf = await _saveOrderWarranty(
          warrantyDays: tempDays,
          storeItemWarranties:
              isStore && storeItems.isNotEmpty ? tempItemDays : null,
        );
      }

      final String docNumber = await PdfDocumentService.ensureOrderDocNumber(
        orderId: widget.orderId,
        orderData: orderForPdf,
      );
      orderForPdf['doc_number'] = docNumber;
      if (mounted) {
        setState(() {
          _orderData['doc_number'] = docNumber;
        });
      }

      final CompanyPdfRequisites requisites =
          await CompanyPdfRequisites.load();

      final DateTime finalDocDate =
          (useCompletedDate && completedDate != null)
              ? normalizeCalendarDay(completedDate)
              : today;

      if (!mounted) return;
      setState(() => _isLoading = false);

      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PdfDocumentPreviewScreen(
            docNumber: docNumber,
            isStoreOrder: isStore,
            orderData: orderForPdf,
            requisites: requisites,
            options: PdfDocumentOptions(
              organizationName: orgName,
              documentDate: finalDocDate,
            ),
            effectiveAddress: _effectiveAddress,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Widget _buildWarrantyStatusCard() {
    final c = context.appColors;
    final bool isStore = _isStoreOrder;
    final List<Map<String, dynamic>> storeItems =
        isStore ? _extractStoreItemsList(_orderData) : const [];
    final DateTime? startDate = resolveWarrantyStartDate(_orderData);

    final WarrantyInfo summaryInfo = isStore
        ? computeStoreOrderSummaryWarranty(_orderData)
        : computeOrderWarranty(_orderData);

    final Color accentColor = summaryInfo.isActive
        ? c.success
        : (summaryInfo.isExpired ? c.danger : c.textSecondary);

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        border: Border.all(
          color: summaryInfo.isStarter ? c.border : accentColor.withOpacity(0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                summaryInfo.isActive
                    ? Icons.verified_user_rounded
                    : (summaryInfo.isExpired
                        ? Icons.gpp_bad_outlined
                        : Icons.verified_user_outlined),
                color: accentColor,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isStore && storeItems.isNotEmpty
                      ? 'Электронная гарантия по товарам'
                      : 'Электронная гарантия',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: c.textPrimary,
                  ),
                ),
              ),
              if (_canActOnOrder)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: _showEditWarrantyDialog,
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Изменить'),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (isStore && storeItems.isNotEmpty)
            ...storeItems.map((item) {
              final name = (item['name'] ?? 'Товар').toString();
              final qty = ((item['quantity'] ?? 1) as num).toInt();
              final info = computeWarrantyInfo(
                days: parseWarrantyDays(item['warranty_days']),
                startDate: startDate,
              );
              final rowColor = info.isActive
                  ? c.success
                  : (info.isExpired ? c.danger : c.textSecondary);
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        qty > 1 ? '$name × $qty' : name,
                        style: TextStyle(fontSize: 12.5, color: c.textPrimary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      info.pdfShortLabel,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: rowColor,
                      ),
                    ),
                  ],
                ),
              );
            })
          else ...[
            Text(
              summaryInfo.crmLabel,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: accentColor,
              ),
            ),
            if (!summaryInfo.isStarter) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: summaryInfo.progress,
                  minHeight: 5,
                  backgroundColor: c.border,
                  valueColor: AlwaysStoppedAnimation<Color>(accentColor),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildPdfDocumentActionButton() {
    final c = context.appColors;
    final String existingNum =
        (_orderData['doc_number'] ?? '').toString().trim();
    final String label = _isStoreOrder
        ? (existingNum.isNotEmpty
            ? 'Товарный чек / PDF ($existingNum)'
            : 'Товарный чек / PDF')
        : (existingNum.isNotEmpty
            ? 'Акт / Гарантийник ($existingNum)'
            : 'Акт / Гарантийник (PDF)');

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: c.accentText,
            side: BorderSide(color: c.accent.withOpacity(0.65), width: 1.2),
            padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusControl),
            ),
          ),
          onPressed: _openPdfDocumentFlow,
          icon: const Icon(Icons.picture_as_pdf_outlined, size: 20),
          label: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          ),
        ),
      ),
    );
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
    final phone = rawPhone.isNotEmpty
        ? (normalizeTmPhone(rawPhone) ?? rawPhone)
        : '';
    String name = 'Сотрудник';
    String role = 'Сотрудник';
    List<dynamic> perms = [];

    if (phone.isNotEmpty) {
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
    }

    if (mounted) {
      setState(() {
        _myPhone = phone;
        _myName = name;
        _myRole = role;
        _myPermissions = perms;
      });
    }
  }

  Future<void> _loadLoyaltySettings() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc('loyalty')
          .get();
      if (doc.exists && doc.data() != null) {
        final data = doc.data()!;
        final rawCycle = ((data['punch_cycle'] ?? 5) as num).toInt();
        final rawDiscount =
            ((data['max_discount_percent'] ?? 100) as num).toInt().clamp(0, 100);
        if (mounted) {
          setState(() {
            if (rawCycle >= 2) _punchCycle = rawCycle;
            _maxDiscountPercent = rawDiscount;
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _loadAnalyticsDictionary() async {
    try {
      final doc =
          await analyticsDictionaryDocRef(FirebaseFirestore.instance).get();
      final dict = AnalyticsDictionary.fromDoc(doc.data());
      if (mounted) {
        setState(() => _analyticsDict = dict);
      }
    } catch (_) {}
  }

  Future<void> _loadAutoCostPreview() async {
    if (_didLoadAutoCost) return;
    _didLoadAutoCost = true;
    try {
      final res = await computeAutoOrderCost(
        db: FirebaseFirestore.instance,
        orderId: widget.orderId,
        orderData: _orderData,
      );
      if (!mounted) return;
      setState(() {
        _autoCostResult = res;
        if (!_costPriceManuallyEdited &&
            _costPriceCtrl.text.trim().isEmpty &&
            res.totalCost > 0.009) {
          _costPriceCtrl.text = formatCashAmount(res.totalCost);
        }
      });
    } catch (_) {}
  }

  Future<void> _showEditCostAndCategoriesDialog() async {
    if (!_hasFinanceAccess) return;
    final db = FirebaseFirestore.instance;
    final List<String> allAvailableCats = List<String>.from(
      _analyticsDict.allCategoryNames,
    );

    if (_isStoreOrder) {
      try {
        final shopCatsSnap = await db.collection('shop_categories').get();
        for (final doc in shopCatsSnap.docs) {
          final name = (doc.data()['name'] ?? '').toString().trim();
          if (name.isNotEmpty && !allAvailableCats.contains(name)) {
            allAvailableCats.add(name);
          }
        }
      } catch (_) {}
      if (!allAvailableCats.contains(kDirectionStore)) {
        allAvailableCats.add(kDirectionStore);
      }
    }

    final currentCats = resolveOrderAnalyticsCategories(
      data: _orderData,
      dictionary: _analyticsDict,
    ).where((e) => e != kUncategorizedLabel).toSet();
    for (final cName in currentCats) {
      if (!allAvailableCats.contains(cName)) allAvailableCats.add(cName);
    }

    final double currentCost = getOrderCostPrice(_orderData);
    final bool hadExplicitCost =
        _orderData['cost_price'] != null ||
            _orderData['cost_price_confirmed'] == true;
    final costCtrl = TextEditingController(
      text: (currentCost > 0.009 || hadExplicitCost)
          ? formatCashAmount(currentCost)
          : '',
    );
    final Set<String> selectedCats = Set<String>.from(currentCats);
    bool isSaving = false;
    String? errorText;

    if (!mounted) {
      costCtrl.dispose();
      return;
    }

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dCtx, setDlgState) {
            final c = dCtx.appColors;
            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.analytics_outlined, color: c.accentText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Себестоимость и категории',
                      style: AppTheme.displayStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: costCtrl,
                        enabled: !isSaving,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (_) {
                          if (errorText != null) {
                            setDlgState(() => errorText = null);
                          }
                        },
                        decoration: InputDecoration(
                          labelText: 'Себестоимость (TMT)',
                          hintText: '0',
                          helperText:
                              'Можно указать 0 — снимет флаг «без себестоимости»',
                          prefixIcon: Icon(
                            Icons.price_change_outlined,
                            color: c.warning,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Категории услуг / товаров',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: allAvailableCats.map((cat) {
                          final active = selectedCats.contains(cat);
                          return FilterChip(
                            selected: active,
                            selectedColor: c.accent.withOpacity(0.18),
                            checkmarkColor: c.accentText,
                            backgroundColor: c.surfaceSubtle,
                            side: BorderSide(
                              color: active ? c.accent : c.border,
                            ),
                            label: Text(
                              cat,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: active
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: active ? c.accentText : c.textPrimary,
                              ),
                            ),
                            onSelected: isSaving
                                ? null
                                : (val) => setDlgState(() {
                                      if (val) {
                                        selectedCats.add(cat);
                                      } else {
                                        selectedCats.remove(cat);
                                      }
                                    }),
                          );
                        }).toList(),
                      ),
                      if (errorText != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          errorText!,
                          style: TextStyle(
                            color: c.danger,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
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
                    backgroundColor: c.accent,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: isSaving
                      ? null
                      : () async {
                          final rawCost = costCtrl.text.trim();
                          final double parsedCost = rawCost.isEmpty
                              ? 0.0
                              : roundCashAmount(
                                  math.max(0.0, parseOrderAmount(rawCost)),
                                );
                          setDlgState(() {
                            isSaving = true;
                            errorText = null;
                          });
                          try {
                            final catsList = selectedCats.toList();
                            await db
                                .collection('orders')
                                .doc(widget.orderId)
                                .update({
                              'cost_price': parsedCost,
                              'cost_price_missing': false,
                              'cost_price_confirmed': true,
                              'analytics_categories': catsList,
                              'cost_updated_by': _myName,
                              'cost_updated_at': FieldValue.serverTimestamp(),
                            });
                            if (mounted) {
                              setState(() {
                                _orderData['cost_price'] = parsedCost;
                                _orderData['cost_price_missing'] = false;
                                _orderData['cost_price_confirmed'] = true;
                                _orderData['analytics_categories'] = catsList;
                              });
                            }
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Себестоимость и категории сохранены',
                                  ),
                                  backgroundColor: Colors.green,
                                ),
                              );
                            }
                          } catch (e) {
                            setDlgState(() {
                              isSaving = false;
                              errorText = 'Не удалось сохранить: $e';
                            });
                          }
                        },
                  icon: isSaving
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.save_outlined, size: 17),
                  label: const Text('Сохранить'),
                ),
              ],
            );
          },
        ),
      ),
    );

    costCtrl.dispose();
  }

  Widget _buildCompletedFinanceAnalyticsCard(bool isDark) {
    if (!_hasFinanceAccess) return const SizedBox.shrink();
    final c = context.appColors;
    final double revenue = getOrderRevenue(_orderData);
    final double cost = getOrderCostPrice(_orderData);
    final double profit = getOrderNetProfit(_orderData);
    final bool costMissing = isOrderCostMissing(_orderData);
    final List<String> cats = resolveOrderAnalyticsCategories(
      data: _orderData,
      dictionary: _analyticsDict,
    );

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        border: Border.all(
          color: costMissing ? c.warning.withOpacity(0.75) : c.border,
          width: costMissing ? 1.4 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.lock_outline_rounded, size: 17, color: c.warning),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Аналитика и себестоимость',
                  style: AppTheme.displayStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: c.accentText,
                ),
                onPressed: _showEditCostAndCategoriesDialog,
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text(
                  'Изменить',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Себестоимость',
                        style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        costMissing
                            ? 'Не указана'
                            : '${formatCashAmount(cost)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: costMissing ? c.warning : c.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (profit >= 0 ? c.success : c.danger)
                        .withOpacity(isDark ? 0.16 : 0.09),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Чистая прибыль',
                        style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${formatCashAmount(profit)} TMT',
                        style: AppTheme.displayStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: profit >= 0 ? c.success : c.danger,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (revenue > 0.009) ...[
            const SizedBox(height: 6),
            Text(
              'Факт. выручка: ${formatCashAmount(revenue)} TMT',
              style: TextStyle(fontSize: 11.5, color: c.textSecondary),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: cats.map((cat) {
              final bool uncat = cat == kUncategorizedLabel;
              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: uncat
                      ? c.warning.withOpacity(0.14)
                      : c.accent.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  cat,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: uncat ? c.warning : c.accentText,
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Future<List<ClientAddress>> _fetchFreshClientSavedAddresses() async {
    final rawPhone = (_orderData['phone'] ?? '').toString().trim();
    if (rawPhone.isEmpty) return _clientSavedAddresses;
    final normPhone = normalizeTmPhone(rawPhone) ?? rawPhone;

    try {
      final db = FirebaseFirestore.instance;
      Map<String, dynamic>? clientData;

      final directNorm = await db.collection('clients').doc(normPhone).get();
      if (directNorm.exists && directNorm.data() != null) {
        clientData = directNorm.data();
      } else if (rawPhone != normPhone) {
        final directRaw = await db.collection('clients').doc(rawPhone).get();
        if (directRaw.exists && directRaw.data() != null) {
          clientData = directRaw.data();
        }
      }

      if (clientData == null) {
        final q = await db
            .collection('clients')
            .where('phone', isEqualTo: normPhone)
            .limit(1)
            .get();
        if (q.docs.isNotEmpty) {
          clientData = q.docs.first.data();
        } else if (rawPhone != normPhone) {
          final qRaw = await db
              .collection('clients')
              .where('phone', isEqualTo: rawPhone)
              .limit(1)
              .get();
          if (qRaw.docs.isNotEmpty) {
            clientData = qRaw.docs.first.data();
          }
        }
      }

      if (clientData != null) {
        final savedAddrs = parseClientAddresses(clientData);
        if (mounted) {
          setState(() {
            _clientSavedAddresses = savedAddrs;
            _clientRefills = getClientRefills(clientData);
            _clientBonuses = getClientBonuses(clientData);
            _isClientOffline = isClientWithoutApp(clientData);
          });
        }
        return savedAddrs;
      }
    } catch (_) {}
    return _clientSavedAddresses;
  }

  Future<void> _loadClientAddressFallback() async {
    await _fetchFreshClientSavedAddresses();
  }

  void _changeRefillsAdded(int delta) {
    final nextVal = (_refillsAdded + delta).clamp(0, 99);
    if (nextVal == _refillsAdded) return;
    final updatedDetails =
        updateJobDetailsWithRefills(_jobDetailsCtrl.text, nextVal);
    setState(() {
      _refillsAdded = nextVal;
      _jobDetailsCtrl.text = updatedDetails;
      _jobDetailsCtrl.selection = TextSelection.fromPosition(
        TextPosition(offset: _jobDetailsCtrl.text.length),
      );
    });
  }

  @override
  void dispose() {
    _orderSub?.cancel();
    _reminderNowTimer?.cancel();
    for (var opt in _options) {
      opt['description']?.dispose();
      opt['price']?.dispose();
    }
    _internalNotesCtrl.dispose();
    _reminderNoteCtrl.dispose();
    _jobDetailsCtrl.dispose();
    _serviceTotalCtrl.dispose();
    _paidCtrl.dispose();
    _debtCtrl.dispose();
    _costPriceCtrl.dispose();
    _crmBonusesCtrl.dispose();
    _delayNextTaskCtrl.dispose();
    _delayReasonCtrl.dispose();
    _cancelReasonCtrl.dispose();
    _cancelSumCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveInternalNotes() async {
    FocusScope.of(context).unfocus();
    setState(() => _isLoading = true);
    try {
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(widget.orderId)
          .update({
        'internal_notes': _internalNotesCtrl.text.trim(),
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Пометки сохранены'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _openClientProfile() async {
    final String? phone = _orderData['phone']?.toString();
    if (phone == null || phone.isEmpty) return;

    setState(() => _isLoading = true);
    try {
      final directDoc = await FirebaseFirestore.instance
          .collection('clients')
          .doc(phone)
          .get();
      if (directDoc.exists && directDoc.data() != null) {
        if (mounted) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ClientProfileScreen(
                clientId: directDoc.id,
                clientData: directDoc.data()!,
              ),
            ),
          );
        }
        return;
      }
      final querySnapshot = await FirebaseFirestore.instance
          .collection('clients')
          .where('phone', isEqualTo: phone)
          .get();
      if (querySnapshot.docs.isNotEmpty) {
        final clientDoc = querySnapshot.docs.first;
        if (mounted) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ClientProfileScreen(
                clientId: clientDoc.id,
                clientData: clientDoc.data(),
              ),
            ),
          );
        }
      } else {
        if (mounted) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ClientProfileScreen(
                clientId: phone,
                clientData: {
                  'name': _orderData['client_name'] ?? 'Без имени',
                  'phone': phone,
                  'address': _effectiveAddress,
                  'is_offline': true,
                },
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Ошибка: $e')));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _showEditAddressDialog() async {
    final addrCtrl = TextEditingController(text: _effectiveAddress);
    final mapUrlCtrl = TextEditingController(text: _effectiveMapUrl);
    List<ClientAddress> dialogAddresses =
        List<ClientAddress>.from(_clientSavedAddresses);
    bool isLoadingAddresses = true;
    bool didTriggerFetch = false;

    await showDialog(
      context: context,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dialogCtx, setDlgState) {
            if (!didTriggerFetch) {
              didTriggerFetch = true;
              _fetchFreshClientSavedAddresses().then((fresh) {
                if (dialogCtx.mounted) {
                  setDlgState(() {
                    dialogAddresses = fresh;
                    isLoadingAddresses = false;
                  });
                }
              });
            }

            final c = dialogCtx.appColors;
            return AlertDialog(
              title: Text(
                (_effectiveAddress.isEmpty && _effectiveMapUrl.isEmpty)
                    ? 'Добавить адрес и карту'
                    : 'Изменить адрес и карту',
                style: TextStyle(
                  color: c.textPrimary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (isLoadingAddresses && dialogAddresses.isEmpty) ...[
                        Row(
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.accent,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Загрузка адресов клиента...',
                              style: TextStyle(
                                fontSize: 12,
                                color: c.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                      ],
                      if (dialogAddresses.isNotEmpty) ...[
                        Text(
                          'Сохранённые адреса клиента (${dialogAddresses.length}):',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: c.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ...dialogAddresses.map((saved) {
                          final bool isPicked =
                              normalizeClientAddressText(addrCtrl.text) ==
                                      normalizeClientAddressText(
                                          saved.address) &&
                                  mapUrlCtrl.text.trim() ==
                                      saved.effectiveMapUrl;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: ClientAddressRow(
                              item: saved,
                              selected: isPicked,
                              leading: Icon(
                                isPicked
                                    ? Icons.check_circle_rounded
                                    : Icons.location_on_outlined,
                                size: 17,
                                color: isPicked ? c.accent : c.textSecondary,
                              ),
                              onTap: () {
                                setDlgState(() {
                                  addrCtrl.text = saved.address;
                                  mapUrlCtrl.text = saved.effectiveMapUrl;
                                });
                              },
                            ),
                          );
                        }),
                        const SizedBox(height: 10),
                      ],
                      TextField(
                        controller: addrCtrl,
                        maxLines: 3,
                        autofocus: dialogAddresses.isEmpty,
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (_) => setDlgState(() {}),
                        decoration: const InputDecoration(
                          labelText: 'Письменный адрес клиента',
                          hintText: 'Например: 11 мкр, дом 15, кв 42',
                          prefixIcon: Icon(Icons.location_on_outlined),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: mapUrlCtrl,
                        keyboardType: TextInputType.url,
                        style: TextStyle(color: c.textPrimary),
                        onChanged: (_) => setDlgState(() {}),
                        decoration: const InputDecoration(
                          labelText: 'Ссылка Google Карт / координаты',
                          hintText:
                              'https://maps.app.goo.gl/... или 37.95, 58.38',
                          prefixIcon: Icon(Icons.map_outlined),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.accentText,
                              side: BorderSide(
                                color: c.accent.withOpacity(0.6),
                              ),
                            ),
                            onPressed: () async {
                              final pickedUrl = await Navigator.push<String>(
                                ctx,
                                MaterialPageRoute(
                                  builder: (_) => MapPickerScreen(
                                    initialMapUrl: mapUrlCtrl.text.trim(),
                                  ),
                                ),
                              );
                              if (pickedUrl != null &&
                                  pickedUrl.trim().isNotEmpty) {
                                setDlgState(() {
                                  mapUrlCtrl.text = pickedUrl.trim();
                                });
                              }
                            },
                            icon: const Icon(Icons.add_location_alt_outlined,
                                size: 18),
                            label: const Text(
                              'Выбрать на карте',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (addrCtrl.text.trim().isNotEmpty ||
                              mapUrlCtrl.text.trim().isNotEmpty)
                            TextButton.icon(
                              onPressed: () {
                                setDlgState(() {
                                  addrCtrl.clear();
                                  mapUrlCtrl.clear();
                                });
                              },
                              icon: Icon(
                                Icons.location_off_outlined,
                                size: 17,
                                color: c.danger,
                              ),
                              label: Text(
                                'Очистить (без адреса)',
                                style: TextStyle(color: c.danger),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child:
                      Text('Отмена', style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: () async {
                    final newAddr = addrCtrl.text.trim();
                    final newMapUrl = mapUrlCtrl.text.trim();
                    final parsedCoords = newMapUrl.isNotEmpty
                        ? parseMapCoordinates(newMapUrl)
                        : null;
                    final bool isNoAddress =
                        newAddr.isEmpty && newMapUrl.isEmpty;
                    Navigator.pop(ctx);
                    setState(() => _isLoading = true);
                    try {
                      await FirebaseFirestore.instance
                          .collection('orders')
                          .doc(widget.orderId)
                          .update({
                        'address': newAddr,
                        'address_map_url': newMapUrl,
                        'lat': isNoAddress ? null : parsedCoords?.lat,
                        'lng': isNoAddress ? null : parsedCoords?.lng,
                        'no_address': isNoAddress,
                      });

                      // Автосохранение уточнённого/нового адреса в clients/{phone}.addresses
                      // с защитой от дублей и обновлением координат у существующего без точки.
                      final phone = (_orderData['phone'] ?? '').toString().trim();
                      if (!isNoAddress && phone.isNotEmpty) {
                        await upsertAddressInClientProfile(
                          db: FirebaseFirestore.instance,
                          rawPhone: phone,
                          address: newAddr,
                          mapUrl: newMapUrl,
                        );
                      }

                      if (mounted) {
                        setState(() {
                          _orderData['address'] = newAddr;
                          _orderData['address_map_url'] = newMapUrl;
                          _orderData['lat'] =
                              isNoAddress ? null : parsedCoords?.lat;
                          _orderData['lng'] =
                              isNoAddress ? null : parsedCoords?.lng;
                          _orderData['no_address'] = isNoAddress;
                          if (!isNoAddress) {
                            _clientSavedAddresses = mergeClientAddressIntoList(
                              _clientSavedAddresses,
                              address: newAddr,
                              mapUrl: newMapUrl,
                            );
                          }
                        });
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              isNoAddress
                                  ? 'Адрес в заказе очищен («Без адреса»)'
                                  : 'Адрес сохранён в заказе и добавлен в профиль клиента!',
                            ),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    } catch (e) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Ошибка сохранения адреса: $e'),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    } finally {
                      if (mounted) setState(() => _isLoading = false);
                    }
                  },
                  child: const Text('Сохранить'),
                ),
              ],
            );
          },
        ),
      ),
    ).then((_) {
      Future.delayed(const Duration(milliseconds: 300), () {
        addrCtrl.dispose();
        mapUrlCtrl.dispose();
      });
    });
  }

  void _showEditOrderDialog() {
    final deviceCtrl =
        TextEditingController(text: _orderData['device_type'] ?? '');
    final problemCtrl =
        TextEditingController(text: _orderData['problem'] ?? '');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Редактировать заказ',
          style: TextStyle(
            color: context.appColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: deviceCtrl,
              decoration: const InputDecoration(
                labelText: 'Категория',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: problemCtrl,
              decoration: const InputDecoration(
                labelText: 'Суть работы / Проблема',
              ),
              maxLines: 3,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Отмена', style: TextStyle(color: context.appColors.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              setState(() => _isLoading = true);
              try {
                await FirebaseFirestore.instance
                    .collection('orders')
                    .doc(widget.orderId)
                    .update({
                  'device_type': deviceCtrl.text.trim(),
                  'problem': problemCtrl.text.trim(),
                });
                if (mounted) {
                  setState(() {
                    _orderData['device_type'] = deviceCtrl.text.trim();
                    _orderData['problem'] = problemCtrl.text.trim();
                  });
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Заказ обновлен!'),
                      backgroundColor: Colors.green,
                    ),
                  );
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Ошибка: $e'),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              } finally {
                if (mounted) setState(() => _isLoading = false);
              }
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
  }

  void _showAssignMasterSheet({bool isReassign = false}) {
    if (!_canManageOrders) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Недостаточно прав для назначения мастера'),
          backgroundColor: context.appColors.danger,
        ),
      );
      return;
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final addrPart =
        _effectiveAddress.isNotEmpty ? '\n📍 Адрес: $_effectiveAddress' : '';
    final mapPart =
        _effectiveMapUrl.isNotEmpty ? '\n🗺️ Карта: $_effectiveMapUrl' : '';
    final String orderText = '''
🛒 ЗАКАЗ #${widget.orderId.substring(0, 5).toUpperCase()}
📁 Категория: ${_orderData['device_type'] ?? 'Не указано'}
⚠️ Задача: ${_orderData['problem'] ?? 'Не указана'}
👤 Клиент: ${_orderData['client_name'] ?? 'Без имени'}
📞 Телефон: ${_orderData['phone'] ?? 'Не указан'}$addrPart$mapPart
💳 Оплата: ${_orderData['payment_method'] ?? 'Наличные'}
    '''
        .trim();

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewPadding.bottom,
          ),
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 8, bottom: 16),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: context.appColors.textSecondary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Text(
              _isStoreOrder
                  ? (isReassign
                      ? 'Переназначить мастера (доставка / установка)'
                      : 'Назначить мастера (доставка / установка)')
                  : (isReassign ? 'Переназначить мастера' : 'Назначить мастера'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: context.appColors.textPrimary,
              ),
            ),
            const SizedBox(height: 16),
            ListTile(
              leading: CircleAvatar(
                backgroundColor: context.appColors.warning,
                child: const Icon(Icons.engineering, color: Colors.white),
              ),
              title: Text(
                'Выбрать мастера из базы',
                style: TextStyle(
                  color: context.appColors.textPrimary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              subtitle: Text(
                _isStoreOrder
                    ? 'Только назначение (доставка / установка) — статус не меняется, клиент не получает пуш'
                    : 'Заказ сразу перейдёт в работу + мастер получит push',
              ),
              onTap: () {
                Navigator.pop(ctx);
                _showMasterListDialog();
              },
            ),
            Divider(color: context.appColors.border),
            ListTile(
              leading: const CircleAvatar(
                backgroundColor: Colors.green,
                child: Icon(Icons.share, color: Colors.white),
              ),
              title: Text(
                'Отправить во внешний мессенджер',
                style: TextStyle(
                  color: context.appColors.textPrimary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              onTap: () {
                Navigator.pop(ctx);
                Share.share(orderText);
              },
            ),
            ListTile(
              leading: CircleAvatar(
                backgroundColor: context.appColors.accent,
                child: const Icon(Icons.copy, color: Colors.white),
              ),
              title: Text(
                'Скопировать текст заказа',
                style: TextStyle(
                  color: context.appColors.textPrimary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: orderText));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Текст скопирован!'),
                    backgroundColor: context.appColors.accentText,
                  ),
                );
              },
            ),
            const SizedBox(height: 16),
          ],
        ),
        ),
      ),
    );
  }

  void _showMasterListDialog() {
    final rawCurrentAssigned = (_orderData['assigned_to'] ?? '').toString().trim();
    final currentAssigned = rawCurrentAssigned.isNotEmpty
        ? (normalizeTmPhone(rawCurrentAssigned) ?? rawCurrentAssigned)
        : '';
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Выберите мастера',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: StreamBuilder<QuerySnapshot>(
            stream:
                FirebaseFirestore.instance.collection('employees').snapshots(),
            builder: (context, snapshot) {
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final docs = snapshot.data!.docs
                  .where((d) =>
                      (d.data() as Map<String, dynamic>)['is_approved'] !=
                      false)
                  .toList();
              return ListView.builder(
                shrinkWrap: true,
                itemCount: docs.length,
                itemBuilder: (context, i) {
                  final emp = docs[i].data() as Map<String, dynamic>;
                  final empPhone = normalizeTmPhone(docs[i].id) ?? docs[i].id.trim();
                  final empName = (emp['name'] ?? 'Мастер').toString();
                  final isCurrent =
                      currentAssigned.isNotEmpty && empPhone == currentAssigned;
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundColor: isCurrent ? Colors.green : null,
                      child: Icon(
                        isCurrent ? Icons.check : Icons.person,
                        color: isCurrent ? Colors.white : null,
                      ),
                    ),
                    title: Text(
                      empName,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      '${emp['role'] ?? 'Сотрудник'}${isCurrent ? ' (текущий)' : ''}',
                    ),
                    onTap: () async {
                      Navigator.pop(ctx);
                      if (isCurrent) return;
                      await _assignMasterToOrder(empPhone, empName);
                    },
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  /// Назначение (или переназначение) мастера:
  /// - Для заказов из магазина (`_isStoreOrder`) записывает ТОЛЬКО `assigned_to` / `assigned_name`
  ///   (НЕ меняет статус и НЕ шлёт пуш клиенту; мастер получает персональный пуш о назначении).
  /// - Для обычных заявок на услуги сразу переводит заказ в `in_progress`.
  Future<void> _assignMasterToOrder(String empPhone, String empName) async {
    if (!_canManageOrders) return;
    final normalizedEmpPhone = normalizeTmPhone(empPhone) ?? empPhone.trim();
    setState(() => _isLoading = true);
    try {
      if (_isStoreOrder) {
        await FirebaseFirestore.instance
            .collection('orders')
            .doc(widget.orderId)
            .update({
          'assigned_to': normalizedEmpPhone,
          'assigned_name': empName,
        });

        if (mounted) {
          setState(() {
            _orderData['assigned_to'] = normalizedEmpPhone;
            _orderData['assigned_name'] = empName;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Мастер $empName назначен (доставка / установка). Клиенту уведомление не отправлялось.',
              ),
              backgroundColor: Colors.green,
            ),
          );
        }
      } else {
        await FirebaseFirestore.instance
            .collection('orders')
            .doc(widget.orderId)
            .update({
          'assigned_to': normalizedEmpPhone,
          'assigned_name': empName,
          'master_accepted': true,
          'status': 'in_progress',
          'accepted_at': FieldValue.serverTimestamp(),
          'has_unread_update': true,
        });

        if (mounted) {
          setState(() {
            _orderData['assigned_to'] = normalizedEmpPhone;
            _orderData['assigned_name'] = empName;
            _orderData['master_accepted'] = true;
            _orderData['status'] = 'in_progress';
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Мастер $empName назначен — заказ в работе!'),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Отмена заказа из любого активного статуса (new / awaiting_approval / in_progress).
  void _showQuickCancelDialog() {
    if (!_canActOnOrder) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Недостаточно прав для отмены заказа'),
          backgroundColor: context.appColors.danger,
        ),
      );
      return;
    }
    final reasonCtrl = TextEditingController();
    final sumCtrl = TextEditingController();
    final bool isStore = _isStoreOrder;
    final bool willRefundBonuses = _hasPrepaidBonuses;
    final int prepaidBonuses = _orderPrepaidBonuses;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.cancel_outlined, color: Colors.red),
            SizedBox(width: 8),
            Text('Отмена заказа', style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: reasonCtrl,
              maxLines: 2,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Причина отмены *',
              ),
            ),
            if (!isStore) ...[
              const SizedBox(height: 12),
              TextField(
                controller: sumCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Сумма за вызов (необязательно)',
                ),
              ),
            ],
            if (willRefundBonuses) ...[
              const SizedBox(height: 10),
              Text(
                'Списанные бонусы ($prepaidBonuses) автоматически вернутся клиенту.',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: context.appColors.warning,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Назад', style: TextStyle(color: context.appColors.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red[600],
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final reason = reasonCtrl.text.trim();
              if (reason.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Укажите причину отмены'),
                    backgroundColor: Colors.red,
                  ),
                );
                return;
              }
              Navigator.pop(ctx);
              await _processAdvancedCompletion(
                isTimely: false,
                isDelayed: false,
                isCanceled: true,
                cancelReason: reason,
                cancelSum: isStore ? null : sumCtrl.text.trim(),
              );
            },
            child: const Text('ПОДТВЕРДИТЬ ОТМЕНУ'),
          ),
        ],
      ),
    );
  }

  Future<void> _startStoreOrderDelivery() async {
    if (!_canManageOrders) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Недостаточно прав для подтверждения заказа магазина'),
          backgroundColor: context.appColors.danger,
        ),
      );
      return;
    }
    setState(() => _isLoading = true);
    try {
      await FirebaseFirestore.instance
          .collection('orders')
          .doc(widget.orderId)
          .update({
        'status': 'in_progress',
        'store_status_label': 'Выполняется',
        'handled_by': (_myPhone ?? '').trim(),
        'handled_by_name': _myName,
        'started_at': FieldValue.serverTimestamp(),
        'has_unread_update': true,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Заказ подтверждён — статус «Выполняется»!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  int _calcCrmMaxAllowedByTotal(double totalOrderSum) {
    if (!_canUseServiceBonuses || totalOrderSum <= 0) {
      return 0;
    }
    final int byPercent =
        ((totalOrderSum * _maxDiscountPercent) / 100.0).floor();
    return math.min(_clientBonuses, math.max(0, byPercent));
  }

  void _syncBonusModePaymentFields({bool autoSetMaxIfUntouched = false}) {
    final double total = roundCashAmount(
      math.max(0.0, parseOrderAmount(_serviceTotalCtrl.text)),
    );
    final int maxAllowed = _calcCrmMaxAllowedByTotal(total);
    int applied = _crmBonusesToUse;
    if (autoSetMaxIfUntouched && !_bonusSliderTouched) {
      applied = maxAllowed;
    }
    applied = applied.clamp(0, maxAllowed);
    _crmBonusesToUse = applied;
    final String bStr = applied.toString();
    if (_crmBonusesCtrl.text != bStr) {
      _crmBonusesCtrl.text = bStr;
      _crmBonusesCtrl.selection = TextSelection.fromPosition(
        TextPosition(offset: _crmBonusesCtrl.text.length),
      );
    }
    final double cashDue = roundCashAmount(math.max(0.0, total - applied));
    double manualDebt =
        roundCashAmount(math.max(0.0, parseOrderAmount(_debtCtrl.text)));
    if (manualDebt > cashDue) {
      manualDebt = cashDue;
      final String dStr =
          manualDebt > 0.009 ? formatOrderAmount(manualDebt) : '';
      if (_debtCtrl.text != dStr) {
        _debtCtrl.text = dStr;
        _debtCtrl.selection = TextSelection.fromPosition(
          TextPosition(offset: _debtCtrl.text.length),
        );
      }
    }
    final double paidCash =
        roundCashAmount(math.max(0.0, cashDue - manualDebt));
    final String pStr = total > 0 ? formatOrderAmount(paidCash) : '';
    if (_paidCtrl.text != pStr) {
      _paidCtrl.text = pStr;
      _paidCtrl.selection = TextSelection.fromPosition(
        TextPosition(offset: _paidCtrl.text.length),
      );
    }
  }

  void _setCrmBonuses(int value, int maxAllowed, {bool userTouched = true}) {
    final clamped = value.clamp(0, maxAllowed);
    setState(() {
      if (userTouched) _bonusSliderTouched = true;
      _crmBonusesToUse = clamped;
      _syncBonusModePaymentFields();
    });
  }

  Future<void> _refreshBonusClosingContext() async {
    await Future.wait([
      _fetchFreshClientSavedAddresses(),
      _loadLoyaltySettings(),
    ]);
    if (!mounted) return;
    setState(() {
      if (_isTimely &&
          _isBonusRequestedByClient &&
          _canUseServiceBonuses &&
          !_didAutoEnableRequestedBonuses) {
        _didAutoEnableRequestedBonuses = true;
        _useClientBonuses = true;
        _bonusSliderTouched = false;
        if (_serviceTotalCtrl.text.trim().isEmpty) {
          final double initialTotal = roundCashAmount(
            parseOrderAmount(_paidCtrl.text) + parseOrderAmount(_debtCtrl.text),
          );
          final double agreedPrice = _orderTotalPrice;
          final double seed = initialTotal > 0
              ? initialTotal
              : (agreedPrice > 0 ? agreedPrice : 0.0);
          if (seed > 0) {
            _serviceTotalCtrl.text = formatOrderAmount(seed);
          }
        }
        _syncBonusModePaymentFields(autoSetMaxIfUntouched: true);
      } else if (_useClientBonuses) {
        if (!_canUseServiceBonuses) {
          _useClientBonuses = false;
          _crmBonusesToUse = 0;
          _crmBonusesCtrl.clear();
        } else {
          _syncBonusModePaymentFields(autoSetMaxIfUntouched: true);
        }
      }
    });
  }

  Future<void> _processAdvancedCompletion({
    required bool isTimely,
    required bool isDelayed,
    required bool isCanceled,
    String? jobDetails,
    String? serviceTotalStr,
    String? paidStr,
    String? debtStr,
    int refillsAdded = 0,
    int crmBonusesRequested = 0,
    int warrantyDays = 0,
    Map<int, int>? storeItemWarranties,
    String paymentMethod = CashPaymentMethod.cash,
    bool creditToAssignedMaster = false,
    String? costPriceStr,
    String? delayNextTask,
    String? delayReason,
    String? cancelReason,
    String? cancelSum,
  }) async {
    final bool canComplete = _canActOnOrder;
    if (!canComplete) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Недостаточно прав для выполнения этого действия'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
      return;
    }

    setState(() => _isLoading = true);
    int? refreshedBalanceOnMismatch;
    int? refreshedMaxPercentOnMismatch;
    try {
      final db = FirebaseFirestore.instance;
      final orderRef = db.collection('orders').doc(widget.orderId);
      final counterRef = db.collection('settings').doc('counters');
      final loyaltyRef = db.collection('settings').doc('loyalty');
      final walletsRef = cashWalletsDocRef(db);
      final rawPhone = (_orderData['phone'] ?? '').toString().trim();
      final phone =
          rawPhone.isNotEmpty ? (normalizeTmPhone(rawPhone) ?? rawPhone) : '';
      final DocumentReference? clientRef =
          phone.isNotEmpty ? db.collection('clients').doc(phone) : null;
      final int existingOrdersCount =
          (!isCanceled && isDelayed) ? await countExistingOrders(db) : 0;

      // Автоматический снимок себестоимости (Магазин + возвратные расходы Сейфа) и категорий товаров
      final AutoOrderCostResult? autoCost = (!isCanceled && isTimely)
          ? await computeAutoOrderCost(
              db: db,
              orderId: widget.orderId,
              orderData: _orderData,
            )
          : null;

      bool refundedOnCancel = false;
      int refundedAmount = 0;

      await db.runTransaction((tx) async {
        // 1. Все чтения строго ДО любых записей
        final freshOrderSnap = await tx.get(orderRef);
        final freshOrder = freshOrderSnap.data() ?? _orderData;
        final String freshStatus =
            (freshOrder['status'] ?? '').toString().trim();
        if (freshStatus == 'completed' || freshStatus == 'canceled') {
          throw Exception('Заказ уже завершён или отменён.');
        }

        DocumentSnapshot<Map<String, dynamic>>? counterSnap;
        if (!isCanceled && isDelayed) {
          counterSnap = await tx.get(counterRef);
        }

        DocumentSnapshot<Map<String, dynamic>>? walletsSnap;
        if (!isCanceled && isTimely) {
          walletsSnap = await tx.get(walletsRef);
        }

        final int existingBonusesUsed =
            ((freshOrder['bonuses_used'] ?? 0) as num?)?.toInt() ?? 0;
        final bool alreadyRefundedOrTransferred =
            freshOrder['bonuses_refunded'] == true ||
            freshOrder['bonuses_transferred'] == true;
        final bool orderHasPrepaid =
            existingBonusesUsed > 0 && !alreadyRefundedOrTransferred;
        final bool transferStoreBonuses =
            _isStoreOrder && isDelayed && orderHasPrepaid;

        final bool needLoyaltyRead =
            !isCanceled && isTimely && !orderHasPrepaid && crmBonusesRequested > 0;
        DocumentSnapshot<Map<String, dynamic>>? loyaltySnap;
        if (needLoyaltyRead) {
          loyaltySnap = await tx.get(loyaltyRef);
        }

        final bool needClientRead = clientRef != null &&
            ((isCanceled && orderHasPrepaid) ||
                (isTimely && !orderHasPrepaid && crmBonusesRequested > 0) ||
                (isTimely && refillsAdded > 0));

        Map<String, dynamic>? clientData;
        if (needClientRead) {
          final cSnap = await tx.get(clientRef!);
          clientData = cSnap.data() as Map<String, dynamic>?;
        }

        if (isCanceled) {
          final Map<String, dynamic> cancelUpdates = {
            'status': 'canceled',
            'canceled_by': 'admin',
            'cancel_reason': cancelReason,
            if (!_isStoreOrder && cancelSum != null && cancelSum.isNotEmpty)
              'cancel_sum': cancelSum,
            'canceled_at': FieldValue.serverTimestamp(),
            'has_unread_update': true,
            'has_debt': false,
          };

          // Автовозврат ранее списанных бонусов при отмене заказа
          if (orderHasPrepaid && clientRef != null) {
            final int freshBalance = getClientBonuses(clientData);
            tx.set(
              clientRef,
              {'bonus_points': freshBalance + existingBonusesUsed},
              SetOptions(merge: true),
            );
            final histRef = clientRef.collection('bonus_history').doc();
            tx.set(histRef, {
              'type': 'refund',
              'amount': existingBonusesUsed,
              'description': 'Возврат бонусов за отменённый заказ',
              'created_at': FieldValue.serverTimestamp(),
            });
            cancelUpdates['bonuses_refunded'] = true;
            refundedOnCancel = true;
            refundedAmount = existingBonusesUsed;
          }

          tx.update(orderRef, cancelUpdates);
          return;
        }

        final Map<String, dynamic> updates = {
          'status': 'completed',
          'completed_at': FieldValue.serverTimestamp(),
          'has_unread_update': !(!isTimely && isDelayed),
        };

        // При завершении заказа обновляем суффикс {ММ}-{ГГ} в doc_number по дате завершения,
        // строго сохраняя сам сквозной порядковый номер order_number.
        final int currentOrderNumber =
            ((freshOrder['order_number'] ?? 0) as num?)?.toInt() ?? 0;
        if (isTimely && currentOrderNumber > 0) {
          updates['doc_number'] =
              formatOrderDocNumber(currentOrderNumber, DateTime.now());
        }

        if (isTimely) {
          // Раздельный расчёт «Общая сумма / Бонусами / К оплате деньгами (касса + долг)».
          final double explicitServiceTotal =
              (serviceTotalStr == null || serviceTotalStr.trim().isEmpty)
                  ? 0.0
                  : roundCashAmount(
                      math.max(0.0, parseOrderAmount(serviceTotalStr)),
                    );
          double paidCash = (paidStr == null || paidStr.trim().isEmpty)
              ? 0.0
              : roundCashAmount(math.max(0.0, parseOrderAmount(paidStr)));
          double manualDebt = (debtStr == null || debtStr.trim().isEmpty)
              ? 0.0
              : roundCashAmount(math.max(0.0, parseOrderAmount(debtStr)));
          if (manualDebt < 0.01) manualDebt = 0.0;

          int bonusesUsed;
          double cashDue;
          double totalPrice;

          if (orderHasPrepaid) {
            // Бонусы уже были списаны ранее (в корзине магазина) — повторно НЕ списываем!
            bonusesUsed = transferStoreBonuses ? 0 : existingBonusesUsed;
            cashDue = roundCashAmount(paidCash + manualDebt);
            totalPrice = roundCashAmount(paidCash + bonusesUsed + manualDebt);
          } else if (crmBonusesRequested > 0 && clientRef != null) {
            final int freshBalance = getClientBonuses(clientData);
            final int freshMaxPercent = ((loyaltySnap
                        ?.data()?['max_discount_percent'] ??
                    _maxDiscountPercent) as num)
                .toInt()
                .clamp(0, 100);
            final double expectedTotal = explicitServiceTotal > 0
                ? explicitServiceTotal
                : roundCashAmount(paidCash + manualDebt + crmBonusesRequested);
            final int maxByPercent = freshMaxPercent > 0
                ? ((expectedTotal * freshMaxPercent) / 100.0).floor()
                : 0;
            final int maxAllowedTx =
                math.min(freshBalance, math.max(0, maxByPercent));

            // Жёсткая транзакционная защита: баланс клиента НИКОГДА не уходит в минус,
            // а при одновременной трате бонусов в другом заказе расчёт безопасно обновляется.
            if (crmBonusesRequested > maxAllowedTx) {
              refreshedBalanceOnMismatch = freshBalance;
              refreshedMaxPercentOnMismatch = freshMaxPercent;
              throw Exception(
                'Доступный лимит бонусов клиента изменился (доступно $maxAllowedTx TMT при балансе $freshBalance TMT). Проверьте расчёт и повторите закрытие.',
              );
            }

            bonusesUsed = crmBonusesRequested;
            if (bonusesUsed > 0) {
              final int nextBalance = math.max(0, freshBalance - bonusesUsed);
              tx.set(
                clientRef,
                {'bonus_points': nextBalance},
                SetOptions(merge: true),
              );
              final histRef = clientRef.collection('bonus_history').doc();
              tx.set(histRef, {
                'type': 'spend',
                'amount': -bonusesUsed,
                'order_id': widget.orderId,
                'description': 'Оплата заказа бонусами',
                'created_at': FieldValue.serverTimestamp(),
              });
            }

            // Строго: в кассу и долг идёт ТОЛЬКО денежный остаток (total - bonusUsed)
            totalPrice = expectedTotal;
            cashDue = roundCashAmount(math.max(0.0, totalPrice - bonusesUsed));
            if (manualDebt > cashDue) manualDebt = cashDue;
            paidCash = roundCashAmount(math.max(0.0, cashDue - manualDebt));
          } else {
            bonusesUsed = 0;
            if (explicitServiceTotal > 0) {
              totalPrice = explicitServiceTotal;
              cashDue = totalPrice;
              if (manualDebt > cashDue) manualDebt = cashDue;
              paidCash = roundCashAmount(math.max(0.0, cashDue - manualDebt));
            } else {
              cashDue = roundCashAmount(paidCash + manualDebt);
              totalPrice = cashDue;
            }
          }

          final bool hasDebt = manualDebt > 0.009;

          final String cleanedJobDetails =
              cleanJobDetailsBeforeSave(jobDetails ?? '');
          updates['job_details'] = cleanedJobDetails.isNotEmpty
              ? cleanedJobDetails
              : (_isStoreOrder ? 'Заказ из магазина выдан' : '');

          // Автоматическое определение аналитических категорий
          final List<String> explicitCats = [];
          if (autoCost != null) {
            for (final sc in autoCost.storeCategories) {
              if (!explicitCats.contains(sc)) explicitCats.add(sc);
            }
          }
          final List<String> resolvedAnalyticsCategories =
              detectOrderAnalyticsCategories(
            data: freshOrder,
            dictionary: _analyticsDict,
            explicitCategories: explicitCats,
            jobDetailsOverride: cleanedJobDetails,
            refillsAddedOverride: refillsAdded,
          );
          updates['analytics_categories'] = resolvedAnalyticsCategories;
          updates['review_completed'] = false;

          // Себестоимость: ручной ввод (только для view_finance) либо автоснимок из Магазина/Сейфа
          if (_hasFinanceAccess &&
              costPriceStr != null &&
              costPriceStr.trim().isNotEmpty) {
            final double manualCost = roundCashAmount(
              math.max(0.0, parseOrderAmount(costPriceStr)),
            );
            updates['cost_price'] = manualCost;
            updates['cost_price_missing'] = false;
            updates['cost_price_confirmed'] = true;
          } else if (autoCost != null) {
            updates['cost_price'] = autoCost.totalCost;
            updates['cost_price_missing'] = autoCost.costPriceMissing;
            updates['cost_price_confirmed'] =
                !autoCost.costPriceMissing && autoCost.totalCost > 0.009;
          }
          updates['total_price'] = totalPrice;
          updates['bonuses_used'] = bonusesUsed;
          updates['cash_due'] = cashDue;
          updates['paid_cash'] = paidCash;
          updates['manual_debt'] = manualDebt;
          updates['price'] = formatOrderAmount(cashDue);
          updates['price_num'] = cashDue;
          updates['paid_amount'] = formatOrderAmount(paidCash);
          updates['paid_amount_num'] = paidCash;
          updates['debt_amount'] = formatOrderAmount(manualDebt);
          updates['debt_amount_num'] = manualDebt;
          updates['has_debt'] = hasDebt;
          if (hasDebt) {
            final String existingOwnerPhone = normalizeCashMasterPhone(
              (freshOrder['debt_owner_phone'] ?? '').toString(),
            );
            if (existingOwnerPhone.isEmpty) {
              final String assignedPhone = normalizeCashMasterPhone(
                (freshOrder['assigned_to'] ?? '').toString(),
              );
              final String assignedName =
                  (freshOrder['assigned_name'] ?? '').toString().trim();
              final String resolvedOwnerPhone = assignedPhone.isNotEmpty
                  ? assignedPhone
                  : normalizeCashMasterPhone((_myPhone ?? '').trim());
              final String resolvedOwnerName = assignedPhone.isNotEmpty
                  ? (assignedName.isNotEmpty ? assignedName : assignedPhone)
                  : _myName;
              updates['debt_owner_phone'] = resolvedOwnerPhone;
              updates['debt_owner_name'] = resolvedOwnerName;
            }
          }
          updates['is_just_delayed'] = false;

          final String normalizedMethod =
              CashPaymentMethod.normalize(paymentMethod);
          updates['payment_method'] = normalizedMethod;

          // Автозачисление в живую Кассу / справочный Безнал (защита от двойного зачисления)
          final bool alreadyCashCredited = freshOrder['cash_credited'] == true;
          if (paidCash > 0.009 && !alreadyCashCredited) {
            final String docNumCandidate =
                (updates['doc_number'] ?? freshOrder['doc_number'] ?? '')
                    .toString()
                    .trim();
            final String shortId = widget.orderId.trim().length > 6
                ? '#${widget.orderId.trim().substring(0, 6).toUpperCase()}'
                : '#${widget.orderId.trim().toUpperCase()}';
            final String orderNumLabel =
                docNumCandidate.isNotEmpty ? docNumCandidate : shortId;

            final creditRes = applyPaymentInTransaction(
              tx: tx,
              db: db,
              walletsRawData: walletsSnap?.data(),
              amount: paidCash,
              paymentMethod: normalizedMethod,
              operationType: CashOperationType.orderPayment,
              staffPhone: (_myPhone ?? '').trim(),
              staffName: _myName,
              staffRole: _myRole,
              staffPermissions: _myPermissions,
              creditToAssignedMaster: creditToAssignedMaster,
              assignedMasterPhone:
                  (freshOrder['assigned_to'] ?? '').toString().trim(),
              assignedMasterName:
                  (freshOrder['assigned_name'] ?? '').toString().trim(),
              orderId: widget.orderId,
              orderNumberLabel: orderNumLabel,
              clientName: (freshOrder['client_name'] ?? '').toString().trim(),
              clientPhone: phone,
              deterministicOpId: 'order_pay_${widget.orderId}',
            );

            if (creditRes.credited) {
              updates['cash_credited'] = true;
              updates['cash_credited_amount'] = paidCash;
              updates['cash_credited_wallet'] = creditRes.wallet;
              if (creditRes.masterPhone != null) {
                updates['cash_credited_master_phone'] = creditRes.masterPhone;
              }
              if (creditRes.masterName != null) {
                updates['cash_credited_master_name'] = creditRes.masterName;
              }
              if (creditRes.operationId != null) {
                updates['cash_credited_op_id'] = creditRes.operationId;
              }
              updates['cash_credited_at'] = FieldValue.serverTimestamp();
            }
          }

          // Гибкая электронная гарантия (0 = «Стартовая» по умолчанию)
          if (_isStoreOrder) {
            final freshItems = _extractStoreItemsList(freshOrder);
            if (freshItems.isNotEmpty) {
              final mergedItems = _mergeStoreItemWarranties(
                freshItems,
                storeItemWarranties ?? const {},
              );
              int maxW = 0;
              for (final it in mergedItems) {
                final d = parseWarrantyDays(it['warranty_days']);
                if (d > maxW) maxW = d;
              }
              updates['store_items'] = mergedItems;
              updates['warranty_days'] = maxW;
            } else {
              updates['warranty_days'] = warrantyDays.clamp(0, kMaxWarrantyDays);
            }
          } else {
            updates['warranty_days'] = warrantyDays.clamp(0, kMaxWarrantyDays);
          }

          if (refillsAdded > 0) {
            final int curRefills =
                clientRef != null ? getClientRefills(clientData) : _clientRefills;
            final freeRefills = calcFreeRefills(
              currentRefills: curRefills,
              added: refillsAdded,
              cycle: _punchCycle,
            );
            updates['refills_added'] = refillsAdded;
            if (freeRefills > 0) {
              updates['free_refills_count'] = freeRefills;
            }

            if (clientRef != null) {
              final int nextRefills = curRefills + refillsAdded;
              tx.set(
                clientRef,
                {
                  'phone': phone,
                  if ((_orderData['client_name'] ?? '')
                      .toString()
                      .trim()
                      .isNotEmpty)
                    'name': _orderData['client_name'].toString().trim(),
                  'refills_count': nextRefills,
                  'cartridge_refills': nextRefills,
                  'last_refill_added': refillsAdded,
                  'last_refill_at': FieldValue.serverTimestamp(),
                },
                SetOptions(merge: true),
              );
            }
          }
        } else {
          updates['has_debt'] = false;
        }

        if (isDelayed) {
          final cleanNextTask = (delayNextTask ?? '').trim();
          final cleanDelayReason = (delayReason ?? '').trim();
          final originalProblem =
              (_orderData['problem'] ?? _orderData['device_type'] ?? 'Заказ')
                  .toString()
                  .trim();
          final nextProblem =
              cleanNextTask.isNotEmpty ? cleanNextTask : originalProblem;

          if (cleanDelayReason.isNotEmpty) {
            updates['delay_reason'] = cleanDelayReason;
          }
          updates['deferred_next_task'] = nextProblem;
          if (!isTimely) {
            updates['is_just_delayed'] = true;
          }
          if (transferStoreBonuses) {
            // Бонусы переходят в новый перенесённый заказ (в т.ч. при _isTimely && _isDelayed),
            // чтобы исключить их дублирование или повторный возврат
            updates['bonuses_transferred'] = true;
          }

          final newOrderRef = db.collection('orders').doc();
          final int nextOrderNumber = computeNextOrderNumber(
            counterSnap?.data(),
            existingOrdersCount,
          );
          final String nextDocNumber =
              formatOrderDocNumber(nextOrderNumber, DateTime.now());
          final Map<String, dynamic> newOrderData;

          if (_isStoreOrder) {
            final copyCoords = _effectiveMapUrl.isNotEmpty
                ? parseMapCoordinates(_effectiveMapUrl)
                : null;
            // Для перенесённого магазинного заказа сохраняем состав, сумму, бонусы и доставку
            newOrderData = {
              'order_number': nextOrderNumber,
              'doc_number': nextDocNumber,
              'client_name': _orderData['client_name'] ?? 'Без имени',
              'phone': _orderData['phone'] ?? '',
              'address': _isOrderNoAddress ? '' : _effectiveAddress,
              'address_map_url': _isOrderNoAddress ? '' : _effectiveMapUrl,
              'lat': _isOrderNoAddress ? null : copyCoords?.lat,
              'lng': _isOrderNoAddress ? null : copyCoords?.lng,
              'no_address': _isOrderNoAddress,
              'device_type': 'Заказ из магазина',
              'source': 'store',
              'is_from_store': true,
              'is_offline': false,
              'delivery_type': 'delivery',
              if (_orderData['client_comment'] != null)
                'client_comment': _orderData['client_comment'],
              if (_orderData['store_items'] != null)
                'store_items': _orderData['store_items'],
              'subtotal': _orderTotalPrice,
              'total_price': _orderTotalPrice,
              'bonuses_used': transferStoreBonuses ? existingBonusesUsed : 0,
              'bonuses_refunded': false,
              'bonuses_transferred': false,
              'cash_due': _orderCashDue,
              'price': formatOrderAmount(_orderCashDue),
              'price_num': _orderCashDue,
              'status': 'new',
              'created_at': FieldValue.serverTimestamp(),
              'problem': originalProblem,
              if (cleanDelayReason.isNotEmpty) 'delay_reason': cleanDelayReason,
              'is_delayed_copy': true,
              'parent_order_id': widget.orderId,
              'has_unread_update': true,
              'has_debt': false,
            };
          } else {
            final copyCoords = _effectiveMapUrl.isNotEmpty
                ? parseMapCoordinates(_effectiveMapUrl)
                : null;
            // Для обычных заявок создаём чистую копию без старых полей Торга, цены, бонусов и долга
            newOrderData = {
              'order_number': nextOrderNumber,
              'doc_number': nextDocNumber,
              'client_name': _orderData['client_name'] ?? 'Без имени',
              'phone': _orderData['phone'] ?? '',
              'address': _isOrderNoAddress ? '' : _effectiveAddress,
              'address_map_url': _isOrderNoAddress ? '' : _effectiveMapUrl,
              'lat': _isOrderNoAddress ? null : copyCoords?.lat,
              'lng': _isOrderNoAddress ? null : copyCoords?.lng,
              'no_address': _isOrderNoAddress,
              'device_type': _orderData['device_type'] ?? 'Категория',
              if (_orderData['category'] != null)
                'category': _orderData['category'],
              if (_orderData['payment_method'] != null)
                'payment_method': _orderData['payment_method'],
              if (_orderData['use_bonuses_requested'] == true)
                'use_bonuses_requested': true,
              if (_orderData['max_bonus_percent'] != null)
                'max_bonus_percent': _orderData['max_bonus_percent'],
              'status': 'new',
              'created_at': FieldValue.serverTimestamp(),
              'problem': nextProblem,
              if (cleanDelayReason.isNotEmpty) 'delay_reason': cleanDelayReason,
              'is_delayed_copy': true,
              'parent_order_id': widget.orderId,
              'has_unread_update': true,
              'has_debt': false,
            };
          }

          tx.set(
            counterRef,
            {
              'order_seq': nextOrderNumber,
              'updated_at': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true),
          );
          tx.set(newOrderRef, newOrderData);
        }

        tx.update(orderRef, updates);
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              refundedOnCancel
                  ? 'Заказ отменён! Возвращено $refundedAmount бонусов клиенту.'
                  : 'Действие успешно выполнено!',
            ),
            backgroundColor: Colors.green,
          ),
        );

        if (mounted) {
          Navigator.pop(context);
        }
      }
    } catch (e) {
      if (mounted) {
        if (refreshedBalanceOnMismatch != null ||
            refreshedMaxPercentOnMismatch != null) {
          setState(() {
            if (refreshedBalanceOnMismatch != null) {
              _clientBonuses = refreshedBalanceOnMismatch!;
            }
            if (refreshedMaxPercentOnMismatch != null) {
              _maxDiscountPercent = refreshedMaxPercentOnMismatch!;
            }
            if (!_canUseServiceBonuses) {
              _useClientBonuses = false;
              _crmBonusesToUse = 0;
              _crmBonusesCtrl.clear();
            } else {
              _syncBonusModePaymentFields();
            }
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Ошибка: ${e.toString().replaceFirst('Exception: ', '')}',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showTorgBottomSheet() {
    if (!_canActOnOrder) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Недостаточно прав для согласования вариантов'),
          backgroundColor: context.appColors.danger,
        ),
      );
      return;
    }
    setState(() {
      for (final opt in _options) {
        opt['description']?.dispose();
        opt['price']?.dispose();
      }
      _options.clear();
      _options.add({
        'description': TextEditingController(),
        'price': TextEditingController(),
      });
    });

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        top: false,
        child: StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return Container(
              decoration: BoxDecoration(
                color: Theme.of(sheetCtx).scaffoldBackgroundColor,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(20)),
              ),
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(sheetCtx).viewInsets.bottom +
                    MediaQuery.of(sheetCtx).viewPadding.bottom +
                    16.0,
                left: 16,
                right: 16,
                top: 16,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Предложить варианты ремонта',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 16),
                    ...List.generate(_options.length, (index) {
                      return Card(
                        color: context.appColors.textSecondary.withOpacity(0.1),
                        margin: const EdgeInsets.only(bottom: 12),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Вариант ${index + 1}',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold),
                                  ),
                                  if (_options.length > 1)
                                    IconButton(
                                      icon: const Icon(Icons.delete,
                                          color: Colors.red),
                                      onPressed: () => setSheetState(() {
                                        _options[index]['description']
                                            ?.dispose();
                                        _options[index]['price']?.dispose();
                                        _options.removeAt(index);
                                      }),
                                    ),
                                ],
                              ),
                              TextField(
                                controller: _options[index]['description'],
                                decoration: const InputDecoration(
                                  labelText: 'Что делаем',
                                ),
                                maxLines: 2,
                              ),
                              const SizedBox(height: 8),
                              TextField(
                                controller: _options[index]['price'],
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Цена (TMT)',
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                    TextButton.icon(
                      onPressed: () => setSheetState(() => _options.add({
                            'description': TextEditingController(),
                            'price': TextEditingController(),
                          })),
                      icon: const Icon(Icons.add),
                      label: const Text('Добавить еще вариант'),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        backgroundColor: context.appColors.warning,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () async {
                        final List<Map<String, dynamic>> optionsData = [];
                        for (var opt in _options) {
                          final desc = opt['description']!.text.trim();
                          final price = opt['price']!.text.trim();
                          if (desc.isNotEmpty && price.isNotEmpty) {
                            optionsData
                                .add({'description': desc, 'price': price});
                          }
                        }
                        if (optionsData.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Заполните варианты'),
                              backgroundColor: Colors.red,
                            ),
                          );
                          return;
                        }

                        Navigator.pop(ctx);
                        setState(() => _isLoading = true);
                        try {
                          final Map<String, dynamic> updatePayload = {
                            'status': 'awaiting_approval',
                            'options': optionsData,
                            'selected_option_index': FieldValue.delete(),
                            'has_unread_update': true,
                          };
                          final prevOptions = _orderData['options'];
                          if (prevOptions is List && prevOptions.isNotEmpty) {
                            updatePayload['history'] = FieldValue.arrayUnion([
                              {
                                'options': prevOptions,
                                'archived_at': Timestamp.now(),
                              }
                            ]);
                          }
                          await FirebaseFirestore.instance
                              .collection('orders')
                              .doc(widget.orderId)
                              .update(updatePayload);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Варианты отправлены клиенту!'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        } catch (e) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Ошибка: $e'),
                                backgroundColor: Colors.red,
                              ),
                            );
                          }
                        } finally {
                          if (mounted) setState(() => _isLoading = false);
                        }
                      },
                      child: const Text('ОТПРАВИТЬ КЛИЕНТУ'),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildAuditTrail(Map<String, dynamic> data, bool isDark) {
    final options = data['options'] is List ? data['options'] as List : null;
    final selectedIndex = (data['selected_option_index'] as num?)?.toInt();

    if (options != null &&
        selectedIndex != null &&
        selectedIndex >= 0 &&
        selectedIndex < options.length) {
      final selected = options[selectedIndex] as Map<String, dynamic>? ?? {};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 16),
          Text(
            'Выбранный клиентом вариант:',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: context.appColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          Card(
            color: Colors.green.withOpacity(0.1),
            shape: RoundedRectangleBorder(
              side: const BorderSide(color: Colors.green, width: 2),
              borderRadius: BorderRadius.circular(8),
            ),
            child: ListTile(
              leading:
                  const Icon(Icons.check_circle, color: Colors.green, size: 28),
              title: Text(
                (selected['description'] ?? '').toString(),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Text(
                '${selected['price'] ?? ''} TMT',
                style: const TextStyle(
                  color: Colors.green,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
          ),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildStoreItemsSection(bool isDark) {
    final bool isFromStore = _orderData['is_from_store'] == true;
    final rawItems = _orderData['store_items'];
    final List<Map<String, dynamic>> items = [];
    if (rawItems is List) {
      for (final item in rawItems) {
        if (item is Map) {
          items.add(Map<String, dynamic>.from(item));
        }
      }
    }
    if (!isFromStore && items.isEmpty) return const SizedBox.shrink();

    const String deliveryLabel = 'Доставка';
    final String clientComment =
        (_orderData['client_comment'] ?? '').toString().trim();
    final double subtotal = parseStorePrice(_orderData['subtotal']);
    final int bonusesUsed =
        ((_orderData['bonuses_used'] ?? 0) as num?)?.toInt() ?? 0;
    final double totalPrice = parseStorePrice(_orderData['price']);

    final c = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.surfaceSubtle,
          borderRadius: BorderRadius.circular(AppTheme.radiusCard),
          border: Border.all(
            color: c.border,
            width: 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.local_mall_outlined,
                  size: 19,
                  color: c.accentText,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Состав заказа из магазина (${items.length})',
                    style: AppTheme.displayStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: c.accent.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    deliveryLabel,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: c.accentText,
                    ),
                  ),
                ),
              ],
            ),
            if (items.isNotEmpty) ...[
              const SizedBox(height: 10),
              ...items.map((item) {
                final itemName = (item['name'] ?? 'Товар').toString();
                final qty = ((item['quantity'] ?? 1) as num).toInt();
                final unitPrice = parseStorePrice(item['price']);
                final lineSum = unitPrice * qty;
                final cond = (item['condition'] ?? 'Новый').toString();
                final barcode = (item['barcode'] ?? '').toString().trim();
                final supplier = (item['supplier'] ?? '').toString().trim();
                final purchasePrice = parseStorePrice(item['purchase_price']);
                final productId = (item['product_id'] ?? '').toString().trim();

                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: context.appColors.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: context.appColors.border,
                    ),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _canOpenStoreManagement
                        ? () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => StoreManagementScreen(
                                  focusProductId:
                                      productId.isNotEmpty ? productId : null,
                                  initialSearchQuery:
                                      barcode.isNotEmpty ? barcode : itemName,
                                ),
                              ),
                            );
                          }
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  itemName,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14,
                                    color:
                                        context.appColors.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '${formatStorePrice(lineSum)} TMT',
                                style: AppTheme.displayStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                  color: c.success,
                                ),
                              ),
                              if (_canOpenStoreManagement) ...[
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.open_in_new,
                                  size: 15,
                                  color: context.appColors.accentText,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              Text(
                                '$qty шт. × ${formatStorePrice(unitPrice)} TMT',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: context.appColors.textSecondary,
                                ),
                              ),
                              if (cond == 'Б/У')
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 5, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: context.appColors.warning,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Text(
                                    'Б/У',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              if (barcode.isNotEmpty)
                                Text(
                                  'Арт: $barcode',
                                  style: TextStyle(
                                      fontSize: 11, color: context.appColors.textSecondary),
                                ),
                            ],
                          ),
                          // Блок только для сотрудников CRM: Поставщик (и Закупочная цена — строго только для view_finance!)
                          if (supplier.isNotEmpty || _hasFinanceAccess) ...[
                            const SizedBox(height: 6),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 5),
                              decoration: BoxDecoration(
                                color: context.appColors.warning.withOpacity(0.10),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.lock_outline,
                                      size: 13, color: context.appColors.warning),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      _hasFinanceAccess
                                          ? 'Поставщик: ${supplier.isNotEmpty ? supplier : 'не указан'}  •  Закуп: ${purchasePrice > 0 ? '${formatStorePrice(purchasePrice)} TMT' : 'не указан'}'
                                          : 'Поставщик: $supplier',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: context.appColors.warning,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ],
            if (clientComment.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Комментарий клиента: $clientComment',
                style: TextStyle(
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  color: context.appColors.textSecondary,
                ),
              ),
            ],
            if (subtotal > 0 || totalPrice > 0 || bonusesUsed > 0) ...[
              const Divider(height: 16),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: context.appColors.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: bonusesUsed > 0
                        ? context.appColors.warning.withOpacity(0.5)
                        : Colors.green.withOpacity(0.35),
                  ),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Сумма заказа:',
                            style: TextStyle(fontSize: 13)),
                        Text(
                          '${formatStorePrice(_orderTotalPrice > 0 ? _orderTotalPrice : subtotal)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    if (bonusesUsed > 0) ...[
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _orderData['bonuses_refunded'] == true
                                ? 'Бонусы (возвращены):'
                                : 'Уже оплачено бонусами:',
                            style: TextStyle(
                              fontSize: 13,
                              color: _orderData['bonuses_refunded'] == true
                                  ? context.appColors.textSecondary
                                  : context.appColors.warning,
                            ),
                          ),
                          Text(
                            _orderData['bonuses_refunded'] == true
                                ? '$bonusesUsed (возврат)'
                                : '−$bonusesUsed',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: _orderData['bonuses_refunded'] == true
                                  ? context.appColors.textSecondary
                                  : context.appColors.warning,
                            ),
                          ),
                        ],
                      ),
                    ],
                    const Divider(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text(
                            'К получению в кассу деньгами:',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        Text(
                          _orderCashDue < 0.009
                              ? '0 TMT (бонусами)'
                              : '${formatStorePrice(_orderCashDue)} TMT',
                          style: AppTheme.displayStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: c.success,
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
    );
  }

  Widget _buildOrderPhotoSection(bool isDark) {
    final driveFileId = (_orderData['drive_file_id'] ?? '').toString().trim();
    final mediaStatus = (_orderData['media_status'] ?? '').toString();

    if (driveFileId.isEmpty &&
        mediaStatus != 'uploading' &&
        mediaStatus != 'error') {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Фото от клиента:',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: context.appColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          if (driveFileId.isNotEmpty)
            DriveImageWidget(
              fileId: driveFileId,
              width: double.infinity,
              height: 200,
              fit: BoxFit.cover,
              thumbnail: true,
            )
          else
            MediaUploadStatusBox(
              status: mediaStatus,
              fileName: _orderData['file_name']?.toString(),
              errorText: _orderData['media_error']?.toString(),
              isDark: isDark,
            ),
        ],
      ),
    );
  }

  Future<void> _showClientOtherDebtsDialog(
    List<QueryDocumentSnapshot> debtOrders,
  ) async {
    await showDialog(
      context: context,
      builder: (ctx) => SafeArea(
        child: AlertDialog(
          title: Row(
            children: [
              Icon(Icons.money_off_csred, color: ctx.appColors.danger),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Долги клиента по другим заказам',
                  style: AppTheme.displayStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: ctx.appColors.textPrimary,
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
                children: debtOrders.map((doc) {
                  final d = doc.data() as Map<String, dynamic>;
                  final double debtVal = getOrderDebt(d);
                  final String rawNum = (d['doc_number'] ?? '').toString().trim();
                  final String shortId = doc.id.length > 6
                      ? '#${doc.id.substring(0, 6).toUpperCase()}'
                      : '#${doc.id.toUpperCase()}';
                  final String numLabel = rawNum.isNotEmpty ? rawNum : shortId;
                  final String title =
                      (d['device_type'] ?? d['problem'] ?? 'Заказ')
                          .toString()
                          .trim();
                  final ts = (d['completed_at'] ?? d['created_at']) as Timestamp?;
                  final String dateStr = ts != null
                      ? DateFormat('dd.MM.yyyy').format(ts.toDate())
                      : '';
                  final c = ctx.appColors;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.surfaceSubtle,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.danger.withOpacity(0.35)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '$numLabel${dateStr.isNotEmpty ? ' • $dateStr' : ''}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                  color: c.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Долг: ${formatOrderAmount(debtVal)} TMT',
                                style: AppTheme.displayStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: c.danger,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: c.success,
                            foregroundColor: Colors.white,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                          ),
                          onPressed: () async {
                            Navigator.pop(ctx);
                            await showPayDebtDialog(
                              context: context,
                              orderId: doc.id,
                              orderData: d,
                              staffPhone: (_myPhone ?? '').trim(),
                              staffName: _myName,
                              staffRole: _myRole,
                              staffPermissions: _myPermissions,
                            );
                          },
                          child: const Text(
                            'Принять',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOtherClientDebtsBanner() {
    if (_clientOtherOrdersStream == null) return const SizedBox.shrink();
    final c = context.appColors;

    return StreamBuilder<QuerySnapshot>(
      stream: _clientOtherOrdersStream,
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox.shrink();

        final debtOrders = snapshot.data!.docs.where((doc) {
          if (doc.id == widget.orderId) return false;
          final data = doc.data() as Map<String, dynamic>;
          if (data['status'] != 'completed') return false;
          return getOrderDebt(data) > 0.009;
        }).toList()
          ..sort((a, b) {
            final aData = a.data() as Map<String, dynamic>;
            final bData = b.data() as Map<String, dynamic>;
            final aTs = (aData['completed_at'] ?? aData['created_at']) as Timestamp?;
            final bTs = (bData['completed_at'] ?? bData['created_at']) as Timestamp?;
            if (aTs == null && bTs == null) return 0;
            if (aTs == null) return 1;
            if (bTs == null) return -1;
            return aTs.compareTo(bTs);
          });

        if (debtOrders.isEmpty) return const SizedBox.shrink();

        double totalOtherDebt = 0.0;
        for (final doc in debtOrders) {
          totalOtherDebt += getOrderDebt(doc.data() as Map<String, dynamic>);
        }
        totalOtherDebt = roundCashAmount(totalOtherDebt);
        if (totalOtherDebt <= 0.009) return const SizedBox.shrink();

        return Container(
          margin: const EdgeInsets.only(top: 12),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: c.danger.withOpacity(0.12),
            borderRadius: BorderRadius.circular(AppTheme.radiusCard),
            border: Border.all(color: c.danger, width: 1.3),
          ),
          child: Row(
            children: [
              Icon(Icons.money_off_csred, color: c.danger, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'У клиента есть долг: ${formatOrderAmount(totalOtherDebt)} TMT',
                      style: AppTheme.displayStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: c.danger,
                      ),
                    ),
                    if (debtOrders.length > 1)
                      Text(
                        'По ${debtOrders.length} другим заказам',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: c.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              if (_canActOnOrder) ...[
                const SizedBox(width: 8),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.danger,
                    foregroundColor: Colors.white,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                  ),
                  onPressed: () {
                    if (debtOrders.length == 1) {
                      final dDoc = debtOrders.first;
                      showPayDebtDialog(
                        context: context,
                        orderId: dDoc.id,
                        orderData: dDoc.data() as Map<String, dynamic>,
                        staffPhone: (_myPhone ?? '').trim(),
                        staffName: _myName,
                        staffRole: _myRole,
                        staffPermissions: _myPermissions,
                      );
                    } else {
                      _showClientOtherDebtsDialog(debtOrders);
                    }
                  },
                  child: const Text(
                    'Принять долг',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildDebtBlock(bool isDark) {
    final double debt = getOrderDebt(_orderData);
    final double cashDue = _orderCashDue;
    final double paid = parseOrderAmount(
      _orderData['paid_cash'] ??
          _orderData['paid_amount_num'] ??
          _orderData['paid_amount'],
    );
    final int bonusesUsed = _orderPrepaidBonuses;
    final debtPaidAt = _orderData['debt_paid_at'] as Timestamp?;
    final debtPaidByName = (_orderData['debt_paid_by_name'] ?? '').toString();

    if (debt > 0) {
      return Container(
        margin: const EdgeInsets.only(top: 16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.appColors.danger.withOpacity(0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.red, width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.money_off_csred, color: Colors.red, size: 28),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'НЕЗАКРЫТЫЙ ДОЛГ: ${formatOrderAmount(debt)} TMT',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                          color: context.appColors.danger,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Оплачено деньгами ${formatOrderAmount(paid)} из ${formatOrderAmount(cashDue)} TMT${bonusesUsed > 0 ? ' • Бонусами: $bonusesUsed' : ''}',
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? context.appColors.textSecondary : Colors.red[700],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (_canActOnOrder) ...[
              const SizedBox(height: 12),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green[600],
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => showPayDebtDialog(
                  context: context,
                  orderId: widget.orderId,
                  orderData: _orderData,
                  staffPhone: (_myPhone ?? '').trim(),
                  staffName: _myName,
                  staffRole: _myRole,
                  staffPermissions: _myPermissions,
                ),
                icon: const Icon(Icons.check_circle_outline),
                label: const Text(
                  'ОПЛАТИЛ ДОЛГ',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ],
        ),
      );
    }

    if (debtPaidAt != null) {
      final paidStr =
          DateFormat('dd.MM.yyyy HH:mm').format(debtPaidAt.toDate());
      return Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color:
              context.appColors.success.withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.green.withOpacity(0.4)),
        ),
        child: Row(
          children: [
            const Icon(Icons.verified, color: Colors.green, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Долг погашен $paidStr${debtPaidByName.isNotEmpty ? ' ($debtPaidByName)' : ''}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: context.appColors.success,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    final String status = (_orderData['status'] ?? 'new').toString();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool isInProgress = _isInProgressStatus(status);
    final bool isActiveOrder =
        status == 'new' || status == 'awaiting_approval' || isInProgress;
    final bool isJustDelayed = _orderData['is_just_delayed'] == true;

    String formattedDate = '—';
    if (_orderData['created_at'] is Timestamp) {
      formattedDate = DateFormat('dd.MM.yyyy в HH:mm')
          .format((_orderData['created_at'] as Timestamp).toDate());
    }

    final phone = (_orderData['phone'] ?? '').toString().trim();
    final String rawDocNumber =
        (_orderData['doc_number'] ?? '').toString().trim();
    final String shortFallbackId = widget.orderId.trim().length > 6
        ? '#${widget.orderId.trim().substring(0, 6).toUpperCase()}'
        : '#${widget.orderId.trim().toUpperCase()}';
    final String orderNumLabel =
        rawDocNumber.isNotEmpty ? rawDocNumber : shortFallbackId;

    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: Text('Заказ $orderNumLabel'),
      ),
      body: _myPhone == null || _isLoading
          ? Center(child: CircularProgressIndicator(color: c.accent))
          : SingleChildScrollView(
              padding: EdgeInsets.only(
                left: 16.0,
                right: 16.0,
                top: 16.0,
                bottom: MediaQuery.of(context).padding.bottom + 80.0,
              ),
              child: ResponsiveBody(
                preset: ResponsivePreset.details,
                child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // --- ВЕРХНЯЯ КАРТОЧКА КЛИЕНТА, АДРЕСА И ЗАДАЧИ ---
                  Card(
                    elevation: 0,
                    color: c.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                      side: BorderSide(color: c.border, width: 1),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(18.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // 0. Компактный бейдж сквозного номера заказа (только для Владельца/админа; у сотрудника номер виден в AppBar)
                          if (_canManageOrders)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  Clipboard.setData(
                                    ClipboardData(text: orderNumLabel),
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                          'Номер $orderNumLabel скопирован'),
                                      duration: const Duration(seconds: 2),
                                    ),
                                  );
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: rawDocNumber.isNotEmpty
                                        ? c.accent.withOpacity(0.12)
                                        : c.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: rawDocNumber.isNotEmpty
                                          ? c.accent.withOpacity(0.42)
                                          : c.border,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.confirmation_number_outlined,
                                        size: 15,
                                        color: rawDocNumber.isNotEmpty
                                            ? c.accentText
                                            : c.textSecondary,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        orderNumLabel,
                                        style: AppTheme.displayStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: rawDocNumber.isNotEmpty
                                              ? c.accentText
                                              : c.textSecondary,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Icon(
                                        Icons.copy_rounded,
                                        size: 13,
                                        color: c.textSecondary,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          // 1. Имя клиента (переход в профиль клиента только для Владельца/админа)
                          if (_canManageOrders)
                            InkWell(
                              onTap: widget.fromProfile
                                  ? null
                                  : _openClientProfile,
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.person,
                                          color:
                                              context.appColors.textSecondary,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            '${_orderData['client_name'] ?? 'Без имени'}',
                                            style: TextStyle(
                                              fontSize: 18,
                                              fontWeight: FontWeight.w900,
                                              color:
                                                  context.appColors.textPrimary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (!widget.fromProfile)
                                    Icon(Icons.chevron_right,
                                        color: context.appColors.textSecondary),
                                ],
                              ),
                            )
                          else
                            Row(
                              children: [
                                Icon(
                                  Icons.person,
                                  color: context.appColors.textSecondary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '${_orderData['client_name'] ?? 'Без имени'}',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w900,
                                      color: context.appColors.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          Divider(
                            height: 22,
                            color:
                                context.appColors.border,
                          ),

                          // 2. Телефон + Позвонить / SMS / Чат
                          Row(
                            children: [
                              Icon(Icons.phone,
                                  size: 18, color: context.appColors.textSecondary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  phone.isNotEmpty ? phone : 'Не указан',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: context.appColors.textSecondary,
                                  ),
                                ),
                              ),
                              if (phone.isNotEmpty) ...[
                                IconButton(
                                  tooltip: 'Позвонить',
                                  icon: const Icon(Icons.call,
                                      color: Colors.green),
                                  onPressed: () =>
                                      launchUrl(Uri.parse('tel:$phone')),
                                ),
                                IconButton(
                                  tooltip: 'Отправить SMS',
                                  icon: Icon(Icons.sms_outlined,
                                      color: context.appColors.warning),
                                  onPressed: () =>
                                      launchUrl(Uri.parse('sms:$phone')),
                                ),
                                if (_canOpenOrderClientChat)
                                  IconButton(
                                    tooltip: 'Чат в приложении',
                                    icon: Icon(Icons.chat,
                                        color: context.appColors.accentText),
                                    onPressed: () async {
                                      final roomId =
                                          await getOrCreateClientChatRoom(
                                              phone);
                                      if (context.mounted) {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => PrivateChatScreen(
                                              roomId: roomId,
                                              targetName:
                                                  _orderData['client_name'] ??
                                                      'Клиент',
                                            ),
                                          ),
                                        );
                                      }
                                    },
                                  ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 8),

                          // 3. Дата и время поступления
                          Row(
                            children: [
                              Icon(Icons.access_time,
                                  size: 18, color: context.appColors.textSecondary),
                              const SizedBox(width: 8),
                              Text(
                                'Поступил: $formattedDate',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: context.appColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),

                          // 4. Адаптивный блок АДРЕСА и GOOGLE КАРТ
                          // На мобилке (< 600px) текст адреса занимает всю ширину сверху, кнопки действий — ниже.
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: context.appColors.surfaceSubtle,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: LayoutBuilder(
                              builder: (addrCtx, constraints) {
                                final bool isWide = constraints.maxWidth >= 600;
                                final bool hasAnyAddress =
                                    !_isOrderNoAddress &&
                                        (_effectiveAddress.isNotEmpty ||
                                            _effectiveMapUrl.isNotEmpty);
                                final String addressText = _isOrderNoAddress
                                    ? 'Клиент не указал адрес'
                                    : (_effectiveAddress.isNotEmpty
                                        ? _effectiveAddress
                                        : (_effectiveMapUrl.isNotEmpty
                                            ? 'Точка на карте'
                                            : 'Клиент не указал адрес'));

                                final Widget addressTextRow = Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(top: 1),
                                      child: Icon(
                                        hasAnyAddress
                                            ? Icons.location_on
                                            : Icons.location_off_outlined,
                                        size: 20,
                                        color: hasAnyAddress
                                            ? Colors.redAccent
                                            : context.appColors.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        addressText,
                                        softWrap: true,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: hasAnyAddress
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                          color: hasAnyAddress
                                              ? context.appColors.textPrimary
                                              : context.appColors.textSecondary,
                                          height: 1.35,
                                        ),
                                      ),
                                    ),
                                  ],
                                );

                                final List<Widget> actionButtons = [
                                  if (_effectiveMapUrl.isNotEmpty)
                                    FindOnMapButton(mapUrl: _effectiveMapUrl),
                                  if (_effectiveAddress.isNotEmpty)
                                    IconButton(
                                      tooltip: 'Копировать адрес',
                                      icon: Icon(
                                        Icons.copy,
                                        size: 18,
                                        color: context.appColors.accentText,
                                      ),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 34,
                                        minHeight: 34,
                                      ),
                                      onPressed: () {
                                        Clipboard.setData(
                                          ClipboardData(
                                              text: _effectiveAddress),
                                        );
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          const SnackBar(
                                            content: Text('Адрес скопирован!'),
                                            duration: Duration(seconds: 2),
                                          ),
                                        );
                                      },
                                    ),
                                  IconButton(
                                    tooltip: !hasAnyAddress
                                        ? 'Добавить адрес и карту'
                                        : 'Изменить адрес и карту',
                                    icon: Icon(
                                      !hasAnyAddress
                                          ? Icons.add_location_alt_outlined
                                          : Icons.edit_location_alt_outlined,
                                      size: 20,
                                      color: context.appColors.warning,
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 34,
                                      minHeight: 34,
                                    ),
                                    onPressed: _showEditAddressDialog,
                                  ),
                                ];

                                if (isWide) {
                                  return Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      Expanded(child: addressTextRow),
                                      const SizedBox(width: 10),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: actionButtons,
                                      ),
                                    ],
                                  );
                                }

                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    addressTextRow,
                                    const SizedBox(height: 8),
                                    Padding(
                                      padding: const EdgeInsets.only(left: 28),
                                      child: Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: actionButtons,
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 14),

                          // 5. Суть работы и устройство (для сотрудника — без строки категории)
                          if (_isStoreOrder)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: context.appColors.warning.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: context.appColors.warning.withOpacity(0.55),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.shopping_cart_outlined,
                                    size: 20,
                                    color: context.appColors.warning,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Заказ из магазина',
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w900,
                                        color: context.appColors.warning,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: context.appColors.warning.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (_canManageOrders) ...[
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            'Категория: ${_orderData['device_type'] ?? 'Не указано'}',
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: context
                                                  .appColors.textSecondary,
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          icon: Icon(Icons.edit,
                                              size: 20,
                                              color: context
                                                  .appColors.textSecondary),
                                          onPressed: _showEditOrderDialog,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                  ],
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Icon(
                                        Icons.warning_amber_rounded,
                                        color: context.appColors.warning,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          '${_orderData['problem'] ?? 'Не указана'}',
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold,
                                            color: context.appColors.textPrimary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),

                          // 5.5. Оранжевый блок с причиной переноса (если это перенесённый заказ)
                          if (_orderData['is_delayed_copy'] == true &&
                              (_orderData['delay_reason'] ?? '')
                                  .toString()
                                  .trim()
                                  .isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? context.appColors.warning.withOpacity(0.32)
                                    : context.appColors.warning.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: context.appColors.warning,
                                  width: 1.2,
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.keyboard_return,
                                    color: context.appColors.warning,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Причина переноса:',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: context.appColors.warning,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _orderData['delay_reason']
                                              .toString()
                                              .trim(),
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                            color: context.appColors.textPrimary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          // 5.8. Состав заказа из магазина (с Поставщиком и закупкой для CRM)
                          _buildStoreItemsSection(isDark),

                          // 6. Фото поломки от клиента (Google Drive)
                          _buildOrderPhotoSection(isDark),

                          // 7. Назначенный мастер (+ Переназначить) — скрыт для обычного сотрудника
                          if (_canManageOrders &&
                              (_orderData['assigned_name'] ?? '')
                                  .toString()
                                  .trim()
                                  .isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: context.appColors.surfaceSubtle,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    _isStoreOrder
                                        ? Icons.local_shipping_outlined
                                        : Icons.engineering,
                                    color: context.appColors.textSecondary,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Мастер: ${_orderData['assigned_name']}',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            color:
                                                context.appColors.textPrimary,
                                          ),
                                        ),
                                        if (_isStoreOrder)
                                          Text(
                                            'Доставка / установка',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: context
                                                  .appColors.textSecondary,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (isActiveOrder && _canManageOrders)
                                    TextButton.icon(
                                      onPressed: () => _showAssignMasterSheet(
                                        isReassign: true,
                                      ),
                                      icon: const Icon(Icons.swap_horiz,
                                          size: 18),
                                      label: const Text('Переназначить'),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                  // --- ПЛАШКА СТАРОГО ДОЛГА КЛИЕНТА ПО ДРУГИМ ЗАКАЗАМ ---
                  _buildOtherClientDebtsBanner(),

                  // --- АКТИВНОЕ / ПРОСРОЧЕННОЕ НАПОМИНАНИЕ ---
                  _buildActiveReminderBanner(),

                  // --- ДЕЙСТВИЯ В ЗАКАЗЕ ---
                  // Для магазина строго разделяем 2 действия:
                  // 1) «Назначить мастера» (доставка / установка) — меняет ТОЛЬКО assigned_to/assigned_name, БЕЗ пуша клиенту;
                  // 2) «Подтвердить и начать сборку» — переводит в in_progress и шлёт клиенту 1 уведомление.
                  if (_isStoreOrder) ...[
                    if (isActiveOrder &&
                        (_orderData['assigned_to'] ?? '')
                            .toString()
                            .trim()
                            .isEmpty &&
                        _canManageOrders) ...[
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            vertical: 14,
                            horizontal: 14,
                          ),
                          side: BorderSide(
                            color: context.appColors.border,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () =>
                            _showAssignMasterSheet(isReassign: false),
                        icon: Icon(
                          Icons.person_add_alt_1,
                          color: context.appColors.accentText,
                        ),
                        label: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'НАЗНАЧИТЬ МАСТЕРА',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: context.appColors.textPrimary,
                              ),
                            ),
                            Text(
                              'доставка / установка (без уведомления клиенту)',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: context.appColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    if (status == 'new' && _canManageOrders)
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          backgroundColor: context.appColors.accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _startStoreOrderDelivery,
                        icon: const Icon(Icons.inventory_2_outlined),
                        label: const Text(
                          'ПРИНЯТЬ ЗАКАЗ (ВЫПОЛНЯЕТСЯ)',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                  ] else ...[
                    // Для обычных заявок: Назначить мастера + Торг
                    if (isActiveOrder &&
                        _orderData['assigned_to'] == null &&
                        _canManageOrders) ...[
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          side: BorderSide(
                            color: context.appColors.border,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () =>
                            _showAssignMasterSheet(isReassign: false),
                        icon: Icon(
                          Icons.person_add_alt_1,
                          color: context.appColors.textSecondary,
                        ),
                        label: Text(
                          'НАЗНАЧИТЬ МАСТЕРА',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: context.appColors.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ] else
                      const SizedBox(height: 16),

                    if (status == 'new' && _canActOnOrder) ...[
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          backgroundColor: context.appColors.warning,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _showTorgBottomSheet,
                        icon: const Icon(Icons.local_offer),
                        label: const Text(
                          'ПРЕДЛОЖИТЬ ВАРИАНТЫ (ТОРГ)',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ],

                  if (status == 'awaiting_approval') ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: context.appColors.warning.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.hourglass_bottom,
                              color: context.appColors.warning, size: 28),
                          SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Ожидаем решения клиента по предложенным вариантам',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: context.appColors.warning,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!_isStoreOrder && _canActOnOrder) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          side: BorderSide(color: context.appColors.warning),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _showTorgBottomSheet,
                        icon: Icon(Icons.local_offer, color: context.appColors.warning),
                        label: Text(
                          'ПРЕДЛОЖИТЬ ДРУГИЕ ВАРИАНТЫ (НОВЫЙ РАУНД)',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: context.appColors.warning,
                          ),
                        ),
                      ),
                    ],
                  ],

                  // --- БЫСТРАЯ ОТМЕНА ИЗ СТАТУСОВ new / awaiting_approval (или in_progress без мастера, кроме магазина где отмена в форме закрытия) ---
                  if (_canActOnOrder &&
                      (status == 'new' ||
                          status == 'awaiting_approval' ||
                          (!_isStoreOrder &&
                              isInProgress &&
                              _orderData['assigned_to'] == null))) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        side: const BorderSide(color: Colors.red),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _showQuickCancelDialog,
                      icon: const Icon(Icons.cancel_outlined),
                      label: const Text(
                        'ОТМЕНИТЬ ЗАКАЗ',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],

                  if (isInProgress) ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: context.appColors.accent.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _isStoreOrder
                                ? Icons.inventory_2_outlined
                                : Icons.handyman,
                            color: context.appColors.accentText,
                            size: 28,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _isStoreOrder
                                  ? 'Статус заказа: Выполняется.'
                                  : 'Заказ в процессе выполнения.',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: context.appColors.accentText,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!_isStoreOrder) _buildAuditTrail(_orderData, isDark),
                    _buildPdfDocumentActionButton(),
                  ],

                  if (status == 'completed') ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: isJustDelayed
                            ? (context.appColors.warning.withOpacity(0.12))
                            : (context.appColors.success.withOpacity(0.12)),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isJustDelayed
                                ? Icons.redo_rounded
                                : Icons.celebration,
                            color: isJustDelayed ? context.appColors.warning : Colors.green,
                            size: 28,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isJustDelayed
                                      ? (_isStoreOrder
                                          ? 'Доставка перенесена (создан новый заказ)'
                                          : 'Заказ перенесён (создана новая заявка)')
                                      : (_isStoreOrder
                                          ? 'Заказ из магазина выдан!'
                                          : 'Ремонт завершен!'),
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: isJustDelayed
                                        ? context.appColors.warning
                                        : Colors.green[700],
                                    fontSize: 16,
                                  ),
                                ),
                                if (!_isStoreOrder &&
                                    !isJustDelayed &&
                                    ((_orderData['job_details'] ??
                                            _orderData['admin_comment'] ??
                                            '')
                                        .toString()
                                        .trim()
                                        .isNotEmpty))
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Text(
                                      'Выполнено: ${(_orderData['job_details'] ?? _orderData['admin_comment']).toString().trim()}',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: context.appColors.textPrimary,
                                      ),
                                    ),
                                  ),
                                if (!isJustDelayed &&
                                    (_orderData['deferred_next_task'] ?? '')
                                        .toString()
                                        .trim()
                                        .isNotEmpty)
                                  Container(
                                    margin: const EdgeInsets.only(top: 8),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: context.appColors.warning.withOpacity(0.16),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: context.appColors.warning.withOpacity(0.5),
                                      ),
                                    ),
                                    child: Text(
                                      '+ Перенос: ${_orderData['deferred_next_task'].toString().trim()}',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                        color: context.appColors.warning,
                                      ),
                                    ),
                                  ),
                                if (!isJustDelayed &&
                                    (_orderTotalPrice > 0 ||
                                        _orderPrepaidBonuses > 0)) ...[
                                  const SizedBox(height: 8),
                                  Builder(
                                    builder: (_) {
                                      final double paidCashVal = parseOrderAmount(
                                        _orderData['paid_cash'] ??
                                            _orderData['paid_amount_num'] ??
                                            _orderData['paid_amount'] ??
                                            _orderData['cash_due'] ??
                                            _orderData['price'],
                                      );
                                      final int bUsed = _orderPrepaidBonuses;
                                      final String payMethod =
                                          CashPaymentMethod.normalize(
                                        _orderData['payment_method']
                                            ?.toString(),
                                      );
                                      return Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context)
                                              .cardColor
                                              .withOpacity(0.85),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          bUsed > 0
                                              ? 'Итого: ${formatOrderAmount(_orderTotalPrice)} TMT  •  Деньгами: ${formatOrderAmount(paidCashVal)} TMT ($payMethod)  •  Бонусами: $bUsed TMT'
                                              : 'Оплачено: ${formatOrderAmount(paidCashVal)} TMT ($payMethod)',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: context.appColors.success,
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                                if ((_orderData['delay_reason'] ?? '')
                                    .toString()
                                    .trim()
                                    .isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Text(
                                      'Причина переноса: ${_orderData['delay_reason'].toString().trim()}',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: context.appColors.warning,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    _buildDebtBlock(isDark),
                    if (!isJustDelayed && _hasFinanceAccess)
                      _buildCompletedFinanceAnalyticsCard(isDark),
                    if (!isJustDelayed) _buildWarrantyStatusCard(),
                    if (!isJustDelayed) _buildPdfDocumentActionButton(),
                    _buildAuditTrail(_orderData, isDark),
                  ],

                  if (status == 'canceled') ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: context.appColors.danger.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.error_outline,
                              color: Colors.red, size: 28),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Заказ отменен',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Colors.red,
                                    fontSize: 16,
                                  ),
                                ),
                                if (_orderData['cancel_reason'] != null)
                                  Text(
                                    'Причина: ${_orderData['cancel_reason']}',
                                    style: TextStyle(
                                      color: context.appColors.danger,
                                      fontSize: 14,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // ГАЛОЧКА «НАПОМНИТЬ ПОЗЖЕ»
                  _buildReminderCard(),

                  // ВНУТРЕННИЕ ПОМЕТКИ
                  const SizedBox(height: 24),
                  const Divider(),
                  const SizedBox(height: 16),
                  Text(
                    'Внутренние пометки (не видны клиенту):',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: context.appColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _internalNotesCtrl,
                    maxLines: 3,
                    style: TextStyle(color: context.appColors.textPrimary),
                    decoration: const InputDecoration(
                      hintText:
                          'Напишите важную информацию для других мастеров...',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: ElevatedButton.icon(
                      onPressed: _saveInternalNotes,
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: const Text('Сохранить пометку'),
                    ),
                  ),

                  // ВСТРОЕННЫЕ ЧЕКБОКСЫ ЗАКРЫТИЯ ЗАКАЗА
                  // Для магазина — доступно в in_progress Владельцу/менеджеру и назначенному мастеру
                  if (isInProgress &&
                      (_isStoreOrder
                          ? _canActOnOrder
                          : (_orderData['assigned_to'] != null &&
                              _canActOnOrder))) ...[
                    const SizedBox(height: 32),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: context.appColors.surface,
                        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                        border: Border.all(
                          color: context.appColors.border,
                          width: 1.4,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.task_alt_rounded,
                                color: context.appColors.accentText,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _isStoreOrder
                                      ? 'ЗАКРЫТИЕ ЗАКАЗА МАГАЗИНА'
                                      : 'ЗАКРЫТИЕ ЗАКАЗА',
                                  style: AppTheme.displayStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: context.appColors.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (_isBonusRequestedByClient) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: context.appColors.warning
                                    .withOpacity(0.14),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: context.appColors.warning
                                      .withOpacity(0.55),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.stars_rounded,
                                    size: 18,
                                    color: context.appColors.warning,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _clientBonuses > 0
                                          ? 'Клиент хочет списать бонусы (баланс: $_clientBonuses TMT, лимит до $_maxDiscountPercent%)'
                                          : 'Клиент отметил списание бонусов (текущий баланс: 0 TMT)',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: context.appColors.warning,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              _isStoreOrder
                                  ? 'Заказ доставлен / выдан'
                                  : 'Своевременное выполнение',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.green,
                              ),
                            ),
                            value: _isTimely,
                            activeColor: Colors.green,
                            onChanged: _isCanceled
                                ? null
                                : (val) {
                                    final checked = val ?? false;
                                    setState(() {
                                      _isTimely = checked;
                                      if (checked && !_didLoadAutoCost) {
                                        _loadAutoCostPreview();
                                      }
                                      if (checked && !_didPrefillStoreClosing) {
                                        if (_isStoreOrder ||
                                            _hasPrepaidBonuses) {
                                          if (_paidCtrl.text.trim().isEmpty) {
                                            _paidCtrl.text =
                                                formatOrderAmount(_orderCashDue);
                                          }
                                          _didPrefillStoreClosing = true;
                                        }
                                      }
                                      if (checked &&
                                          _isBonusRequestedByClient &&
                                          _canUseServiceBonuses &&
                                          !_didAutoEnableRequestedBonuses) {
                                        _didAutoEnableRequestedBonuses = true;
                                        _useClientBonuses = true;
                                        _bonusSliderTouched = false;
                                        if (_serviceTotalCtrl.text
                                            .trim()
                                            .isEmpty) {
                                          final double agreed =
                                              _orderTotalPrice;
                                          if (agreed > 0) {
                                            _serviceTotalCtrl.text =
                                                formatOrderAmount(agreed);
                                          }
                                        }
                                        _syncBonusModePaymentFields(
                                          autoSetMaxIfUntouched: true,
                                        );
                                      }
                                    });
                                    if (checked && !_isStoreOrder) {
                                      _refreshBonusClosingContext();
                                    }
                                  },
                          ),
                          if (_isTimely)
                            Padding(
                              padding: const EdgeInsets.only(
                                left: 0,
                                bottom: 16,
                                top: 8,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // --- ДЛЯ ОБЫЧНЫХ ЗАЯВОК: Счётчик картриджей + Детали выполненных работ ---
                                  // --- ДЛЯ МАГАЗИНА ЭТИ ПОЛЯ ПОЛНОСТЬЮ СКРЫТЫ ---
                                  if (!_isStoreOrder) ...[
                                    Builder(
                                      builder: (_) {
                                        final int progress =
                                            _clientRefills % _punchCycle;
                                        final int freeCount = calcFreeRefills(
                                          currentRefills: _clientRefills,
                                          added: _refillsAdded,
                                          cycle: _punchCycle,
                                        );
                                        final bool isNextFreeNow =
                                            progress == _punchCycle - 1;

                                        return Container(
                                          margin:
                                              const EdgeInsets.only(bottom: 12),
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: freeCount > 0 ||
                                                    isNextFreeNow
                                                ? (isDark
                                                    ? Colors.green[900]
                                                        ?.withOpacity(0.28)
                                                    : Colors.green[50])
                                                : (isDark
                                                    ? context.appColors.surfaceSubtle
                                                    : context.appColors.warning.withOpacity(0.12)),
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            border: Border.all(
                                              color: freeCount > 0 ||
                                                      isNextFreeNow
                                                  ? Colors.green
                                                  : context.appColors.warning
                                                      .withOpacity(0.5),
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment
                                                        .spaceBetween,
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.center,
                                                children: [
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Row(
                                                          crossAxisAlignment:
                                                              CrossAxisAlignment
                                                                  .start,
                                                          children: [
                                                            Padding(
                                                              padding:
                                                                  const EdgeInsets
                                                                      .only(
                                                                      top: 1),
                                                              child: Icon(
                                                                Icons.print,
                                                                color: context
                                                                    .appColors
                                                                    .warning,
                                                                size: 18,
                                                              ),
                                                            ),
                                                            const SizedBox(
                                                                width: 6),
                                                            Expanded(
                                                              child: Text(
                                                                'Заправка картриджей',
                                                                softWrap: true,
                                                                style: TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  fontSize: 14,
                                                                  color: isDark
                                                                      ? Colors
                                                                          .white
                                                                      : Colors
                                                                          .black87,
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                        const SizedBox(
                                                            height: 2),
                                                        Text(
                                                          'На карте заправок: $progress/$_punchCycle (всего $_clientRefills шт.)',
                                                          softWrap: true,
                                                          style: TextStyle(
                                                            fontSize: 12,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                            color: isDark
                                                                ? context
                                                                    .appColors
                                                                    .textSecondary
                                                                : Colors
                                                                    .blueGrey[
                                                                    700],
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Container(
                                                    decoration: BoxDecoration(
                                                      color: context.appColors.surfaceSubtle,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              20),
                                                      border: Border.all(
                                                        color: context.appColors.warning
                                                            .withOpacity(0.5),
                                                      ),
                                                    ),
                                                    child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        IconButton(
                                                          icon: const Icon(
                                                            Icons.remove,
                                                            size: 18,
                                                            color: Colors
                                                                .redAccent,
                                                          ),
                                                          constraints:
                                                              const BoxConstraints(
                                                            minWidth: 34,
                                                            minHeight: 34,
                                                          ),
                                                          padding:
                                                              EdgeInsets.zero,
                                                          onPressed:
                                                              _refillsAdded > 0
                                                                  ? () =>
                                                                      _changeRefillsAdded(
                                                                          -1)
                                                                  : null,
                                                        ),
                                                        Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                            horizontal: 6,
                                                          ),
                                                          child: Text(
                                                            '$_refillsAdded',
                                                            style: TextStyle(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w900,
                                                              fontSize: 16,
                                                              color: isDark
                                                                  ? Colors.white
                                                                  : Colors
                                                                      .black87,
                                                            ),
                                                          ),
                                                        ),
                                                        IconButton(
                                                          icon: const Icon(
                                                            Icons.add,
                                                            size: 18,
                                                            color: Colors.green,
                                                          ),
                                                          constraints:
                                                              const BoxConstraints(
                                                            minWidth: 34,
                                                            minHeight: 34,
                                                          ),
                                                          padding:
                                                              EdgeInsets.zero,
                                                          onPressed: () =>
                                                              _changeRefillsAdded(
                                                                  1),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              if (_isClientOffline) ...[
                                                const SizedBox(height: 6),
                                                Text(
                                                  'Оффлайн-клиент (заправки сохранятся до регистрации в приложении)',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontStyle: FontStyle.italic,
                                                    color: context.appColors.textSecondary,
                                                  ),
                                                ),
                                              ],
                                              if (freeCount > 0) ...[
                                                const SizedBox(height: 8),
                                                Container(
                                                  width: double.infinity,
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 10,
                                                    vertical: 6,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: Colors.green[700],
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            8),
                                                  ),
                                                  child: Text(
                                                    '🎁 По акции: $freeCount из $_refillsAdded шт. — БЕСПЛАТНО!',
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ),
                                              ] else if (isNextFreeNow) ...[
                                                const SizedBox(height: 8),
                                                Text(
                                                  '🎁 У клиента следующая заправка — БЕСПЛАТНО!',
                                                  style: TextStyle(
                                                    color: context.appColors.success,
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 12,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                    TextField(
                                      controller: _jobDetailsCtrl,
                                      style: TextStyle(
                                        color: context.appColors.textPrimary,
                                      ),
                                      decoration: InputDecoration(
                                        labelText:
                                            'Выполненные работы (детали)',
                                        labelStyle: TextStyle(
                                          color: context.appColors.textSecondary,
                                        ),
                                      ),
                                      maxLines: 3,
                                    ),
                                    const SizedBox(height: 8),
                                  ],
                                  if (_hasPrepaidBonuses)
                                    Container(
                                      margin: const EdgeInsets.only(bottom: 10),
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: context.appColors.warning
                                            .withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                            color: context.appColors.warning
                                                .withOpacity(0.5)),
                                      ),
                                      child: Text(
                                        'Бонусы уже списаны в корзине ($_orderPrepaidBonuses). К получению деньгами: ${formatOrderAmount(_orderCashDue)} TMT — повторного списания бонусов не будет.',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: context.appColors.warning,
                                        ),
                                      ),
                                    ),
                                  if (_useClientBonuses && _canUseServiceBonuses) ...[
                                    TextField(
                                      controller: _serviceTotalCtrl,
                                      onChanged: (_) {
                                        setState(() {
                                          _syncBonusModePaymentFields(
                                            autoSetMaxIfUntouched: true,
                                          );
                                        });
                                      },
                                      style: TextStyle(
                                        color: context.appColors.textPrimary,
                                        fontWeight: FontWeight.w700,
                                      ),
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                      decoration: InputDecoration(
                                        labelText:
                                            'Итоговая сумма заказа (TMT)',
                                        labelStyle: TextStyle(
                                          color:
                                              context.appColors.textSecondary,
                                        ),
                                        prefixIcon: Icon(
                                          Icons.receipt_long_rounded,
                                          color: context.appColors.accentText,
                                        ),
                                        helperText:
                                            'Полная стоимость услуги до вычета бонусов',
                                        helperStyle: TextStyle(
                                          color: isDark
                                              ? Colors.white38
                                              : context.appColors.textSecondary,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                  ],
                                  TextField(
                                    controller: _paidCtrl,
                                    readOnly: _useClientBonuses &&
                                        _canUseServiceBonuses,
                                    onChanged: (_) {
                                      setState(() {});
                                    },
                                    style: TextStyle(
                                      color: context.appColors.textPrimary,
                                    ),
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                    decoration: InputDecoration(
                                      labelText:
                                          'Получено деньгами в кассу (TMT)',
                                      labelStyle: TextStyle(
                                        color: context.appColors.textSecondary,
                                      ),
                                      prefixIcon: Icon(
                                        Icons.account_balance_wallet,
                                        color: context.appColors.success,
                                      ),
                                      helperText: (_useClientBonuses &&
                                              _canUseServiceBonuses)
                                          ? 'Рассчитывается автоматически: Общая сумма − Бонусы − Долг'
                                          : (_hasPrepaidBonuses &&
                                                  _orderCashDue < 0.009
                                              ? 'Заказ оплачен бонусами — можно оставить 0 TMT'
                                              : 'Может быть 0 (если оплатят позже или бесплатная заправка)'),
                                      helperMaxLines: 2,
                                      helperStyle: TextStyle(
                                        color: isDark
                                            ? Colors.white38
                                            : context.appColors.textSecondary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: _debtCtrl,
                                    onChanged: (_) {
                                      setState(() {
                                        if (_useClientBonuses &&
                                            _canUseServiceBonuses) {
                                          _syncBonusModePaymentFields();
                                        }
                                      });
                                    },
                                    style: TextStyle(
                                      color: context.appColors.textPrimary,
                                    ),
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                    decoration: InputDecoration(
                                      labelText:
                                          'Сумма долга (TMT, необязательно)',
                                      labelStyle: TextStyle(
                                        color: context.appColors.textSecondary,
                                      ),
                                      prefixIcon: Icon(
                                        Icons.money_off_csred_outlined,
                                        color: context.appColors.danger,
                                      ),
                                      helperText: (_useClientBonuses &&
                                              _canUseServiceBonuses)
                                          ? 'Считается строго от денежного остатка (Общая сумма − Бонусы)'
                                          : 'Оставьте пустым, если долга нет. Заполняется вручную.',
                                      helperMaxLines: 2,
                                      helperStyle: TextStyle(
                                        color: isDark
                                            ? Colors.white38
                                            : context.appColors.textSecondary,
                                      ),
                                    ),
                                  ),

                                  // СЕБЕСТОИМОСТЬ (СТРОГО ТОЛЬКО ДЛЯ ВЛАДЕЛЬЦА / view_finance)
                                  if (_hasFinanceAccess) ...[
                                    const SizedBox(height: 10),
                                    Builder(
                                      builder: (_) {
                                        final auto = _autoCostResult;
                                        String helper =
                                            'Необязательно • видно только Владельцу / финансам';
                                        if (auto != null) {
                                          final parts = <String>[];
                                          if (auto.storeCost > 0.009) {
                                            parts.add(
                                              'Магазин: ${formatCashAmount(auto.storeCost)} TMT',
                                            );
                                          }
                                          if (auto.safeRefundablesCost > 0.009) {
                                            parts.add(
                                              'Сейф: ${formatCashAmount(auto.safeRefundablesCost)} TMT',
                                            );
                                          }
                                          if (auto.costPriceMissing) {
                                            parts.add(
                                              'у части товаров нет закупочной цены',
                                            );
                                          }
                                          if (parts.isNotEmpty) {
                                            helper = 'Авто: ${parts.join(' • ')}';
                                          }
                                        }
                                        return TextField(
                                          controller: _costPriceCtrl,
                                          onChanged: (_) =>
                                              _costPriceManuallyEdited = true,
                                          style: TextStyle(
                                            color: context.appColors.textPrimary,
                                          ),
                                          keyboardType: const TextInputType
                                              .numberWithOptions(
                                            decimal: true,
                                          ),
                                          decoration: InputDecoration(
                                            labelText:
                                                'Себестоимость (TMT, необязательно)',
                                            labelStyle: TextStyle(
                                              color: context
                                                  .appColors.textSecondary,
                                            ),
                                            prefixIcon: Icon(
                                              Icons.price_change_outlined,
                                              color: context.appColors.warning,
                                            ),
                                            helperText: helper,
                                            helperMaxLines: 2,
                                            helperStyle: TextStyle(
                                              color: (auto?.costPriceMissing ==
                                                      true)
                                                  ? context.appColors.warning
                                                  : (isDark
                                                      ? Colors.white38
                                                      : context.appColors
                                                          .textSecondary),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ],

                                  // СПИСАНИЕ БОНУСОВ КЛИЕНТА ПРИ ЗАКРЫТИИ УСЛУГИ (ПОЛЗУНОК + РАСЧЁТ В РЕАЛЬНОМ ВРЕМЕНИ)
                                  if (_canUseServiceBonuses)
                                    Builder(
                                      builder: (_) {
                                        final double totalSum = roundCashAmount(
                                          math.max(
                                            0.0,
                                            parseOrderAmount(
                                              _serviceTotalCtrl.text,
                                            ),
                                          ),
                                        );
                                        final int maxAllowed =
                                            _calcCrmMaxAllowedByTotal(totalSum);
                                        final int appliedBonuses =
                                            _useClientBonuses
                                                ? _crmBonusesToUse.clamp(
                                                    0,
                                                    maxAllowed,
                                                  )
                                                : 0;
                                        final double cashDuePreview =
                                            roundCashAmount(
                                          math.max(
                                            0.0,
                                            totalSum - appliedBonuses,
                                          ),
                                        );
                                        final double enteredDebt =
                                            roundCashAmount(
                                          math.max(
                                            0.0,
                                            parseOrderAmount(_debtCtrl.text),
                                          ),
                                        );

                                        return Container(
                                          margin:
                                              const EdgeInsets.only(top: 10),
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? context
                                                    .appColors.surfaceSubtle
                                                : context.appColors.warning
                                                    .withOpacity(0.11),
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            border: Border.all(
                                              color: context.appColors.warning
                                                  .withOpacity(
                                                _isBonusRequestedByClient
                                                    ? 0.7
                                                    : 0.45,
                                              ),
                                              width: _isBonusRequestedByClient
                                                  ? 1.4
                                                  : 1.0,
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              SwitchListTile(
                                                dense: true,
                                                contentPadding: EdgeInsets.zero,
                                                secondary: Icon(
                                                  Icons.stars_rounded,
                                                  color:
                                                      context.appColors.warning,
                                                ),
                                                title: Text(
                                                  _isBonusRequestedByClient
                                                      ? 'Клиент хочет списать бонусы'
                                                      : 'Списать бонусы клиента',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 13.5,
                                                    color: context
                                                        .appColors.textPrimary,
                                                  ),
                                                ),
                                                subtitle: Text(
                                                  'Баланс: $_clientBonuses TMT • Лимит до $_maxDiscountPercent%',
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    color: context
                                                        .appColors.textSecondary,
                                                  ),
                                                ),
                                                activeColor:
                                                    context.appColors.warning,
                                                value: _useClientBonuses,
                                                onChanged: (val) {
                                                  setState(() {
                                                    _useClientBonuses = val;
                                                    if (val) {
                                                      _bonusSliderTouched =
                                                          false;
                                                      if (_serviceTotalCtrl.text
                                                          .trim()
                                                          .isEmpty) {
                                                        final double prevTotal =
                                                            roundCashAmount(
                                                          parseOrderAmount(
                                                                _paidCtrl.text,
                                                              ) +
                                                              parseOrderAmount(
                                                                _debtCtrl.text,
                                                              ),
                                                        );
                                                        final double seed =
                                                            prevTotal > 0
                                                                ? prevTotal
                                                                : _orderTotalPrice;
                                                        if (seed > 0) {
                                                          _serviceTotalCtrl
                                                                  .text =
                                                              formatOrderAmount(
                                                            seed,
                                                          );
                                                        }
                                                      }
                                                      _syncBonusModePaymentFields(
                                                        autoSetMaxIfUntouched:
                                                            true,
                                                      );
                                                    } else {
                                                      final double restored =
                                                          roundCashAmount(
                                                        math.max(
                                                          0.0,
                                                          parseOrderAmount(
                                                                _serviceTotalCtrl
                                                                    .text,
                                                              ) -
                                                              parseOrderAmount(
                                                                _debtCtrl.text,
                                                              ),
                                                        ),
                                                      );
                                                      _crmBonusesToUse = 0;
                                                      _crmBonusesCtrl.clear();
                                                      if (restored > 0) {
                                                        _paidCtrl.text =
                                                            formatOrderAmount(
                                                          restored,
                                                        );
                                                      }
                                                    }
                                                  });
                                                },
                                              ),
                                              if (_useClientBonuses) ...[
                                                if (totalSum <= 0 ||
                                                    maxAllowed <= 0)
                                                  Text(
                                                    'Введите «Итоговую сумму заказа (TMT)» выше, чтобы рассчитать доступное списание бонусов.',
                                                    style: TextStyle(
                                                      fontSize: 11.5,
                                                      color: context.appColors
                                                          .textSecondary,
                                                    ),
                                                  )
                                                else ...[
                                                  const SizedBox(height: 6),
                                                  Slider(
                                                    value: appliedBonuses
                                                        .toDouble(),
                                                    min: 0,
                                                    max: maxAllowed.toDouble(),
                                                    activeColor: context
                                                        .appColors.warning,
                                                    onChanged: (v) =>
                                                        _setCrmBonuses(
                                                      v.round(),
                                                      maxAllowed,
                                                    ),
                                                  ),
                                                  Row(
                                                    children: [
                                                      Expanded(
                                                        child: TextField(
                                                          controller:
                                                              _crmBonusesCtrl,
                                                          keyboardType:
                                                              TextInputType
                                                                  .number,
                                                          inputFormatters: [
                                                            FilteringTextInputFormatter
                                                                .digitsOnly,
                                                          ],
                                                          onChanged: (raw) {
                                                            final parsed =
                                                                int.tryParse(
                                                                      raw,
                                                                    ) ??
                                                                    0;
                                                            _setCrmBonuses(
                                                              parsed,
                                                              maxAllowed,
                                                            );
                                                          },
                                                          style: TextStyle(
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            color: context
                                                                .appColors
                                                                .textPrimary,
                                                          ),
                                                          decoration:
                                                              InputDecoration(
                                                            labelText:
                                                                'Списать бонусами (TMT)',
                                                            isDense: true,
                                                            suffixText:
                                                                'макс $maxAllowed',
                                                          ),
                                                        ),
                                                      ),
                                                      const SizedBox(width: 8),
                                                      ElevatedButton(
                                                        style: ElevatedButton
                                                            .styleFrom(
                                                          backgroundColor:
                                                              context.appColors
                                                                  .warning,
                                                          foregroundColor:
                                                              Colors.white,
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                            horizontal: 12,
                                                            vertical: 12,
                                                          ),
                                                        ),
                                                        onPressed: () =>
                                                            _setCrmBonuses(
                                                          maxAllowed,
                                                          maxAllowed,
                                                        ),
                                                        child: const Text(
                                                          'Максимум',
                                                          style: TextStyle(
                                                            fontWeight:
                                                                FontWeight.bold,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  const SizedBox(height: 10),
                                                  Container(
                                                    width: double.infinity,
                                                    padding:
                                                        const EdgeInsets.all(
                                                      10,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: context
                                                          .appColors.surface,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                        10,
                                                      ),
                                                      border: Border.all(
                                                        color: context
                                                            .appColors.border,
                                                      ),
                                                    ),
                                                    child: Column(
                                                      children: [
                                                        Row(
                                                          mainAxisAlignment:
                                                              MainAxisAlignment
                                                                  .spaceBetween,
                                                          children: [
                                                            Text(
                                                              'Общая сумма:',
                                                              style: TextStyle(
                                                                fontSize: 12.5,
                                                                color: context
                                                                    .appColors
                                                                    .textSecondary,
                                                              ),
                                                            ),
                                                            Text(
                                                              '${formatOrderAmount(totalSum)} TMT',
                                                              style: TextStyle(
                                                                fontSize: 13,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                                color: context
                                                                    .appColors
                                                                    .textPrimary,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                        const SizedBox(
                                                          height: 4,
                                                        ),
                                                        Row(
                                                          mainAxisAlignment:
                                                              MainAxisAlignment
                                                                  .spaceBetween,
                                                          children: [
                                                            Text(
                                                              'Списание бонусами:',
                                                              style: TextStyle(
                                                                fontSize: 12.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                                color: context
                                                                    .appColors
                                                                    .warning,
                                                              ),
                                                            ),
                                                            Text(
                                                              '−$appliedBonuses TMT',
                                                              style: TextStyle(
                                                                fontSize: 13,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w800,
                                                                color: context
                                                                    .appColors
                                                                    .warning,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                        const Divider(
                                                          height: 12,
                                                        ),
                                                        Row(
                                                          mainAxisAlignment:
                                                              MainAxisAlignment
                                                                  .spaceBetween,
                                                          children: [
                                                            Text(
                                                              'К оплате деньгами:',
                                                              style: TextStyle(
                                                                fontSize: 13,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                                color: context
                                                                    .appColors
                                                                    .textPrimary,
                                                              ),
                                                            ),
                                                            Text(
                                                              '${formatOrderAmount(cashDuePreview)} TMT',
                                                              style: TextStyle(
                                                                fontSize: 15,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w900,
                                                                color: context
                                                                    .appColors
                                                                    .success,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                        if (enteredDebt >
                                                            0.009) ...[
                                                          const SizedBox(
                                                            height: 4,
                                                          ),
                                                          Row(
                                                            mainAxisAlignment:
                                                                MainAxisAlignment
                                                                    .spaceBetween,
                                                            children: [
                                                              Text(
                                                                'Из них в долг:',
                                                                style:
                                                                    TextStyle(
                                                                  fontSize: 12,
                                                                  color: context
                                                                      .appColors
                                                                      .danger,
                                                                ),
                                                              ),
                                                              Text(
                                                                '${formatOrderAmount(math.min(enteredDebt, cashDuePreview))} TMT',
                                                                style:
                                                                    TextStyle(
                                                                  fontSize: 12,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w700,
                                                                  color: context
                                                                      .appColors
                                                                      .danger,
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                        ],
                                                      ],
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                  const SizedBox(height: 12),

                                  // ВЫБОР СПОСОБА ОПЛАТЫ И КОШЕЛЬКА КАССЫ
                                  Builder(
                                    builder: (_) {
                                      final bool isCash = CashPaymentMethod.isCash(
                                        _closingPaymentMethod,
                                      );
                                      final bool isOwner =
                                          isOwnerRole(_myRole);
                                      final String rawAssignedPhone =
                                          (_orderData['assigned_to'] ?? '')
                                              .toString()
                                              .trim();
                                      final String assignedPhone =
                                          rawAssignedPhone.isNotEmpty
                                              ? (normalizeTmPhone(
                                                      rawAssignedPhone) ??
                                                  rawAssignedPhone)
                                              : '';
                                      final String myNorm =
                                          normalizeTmPhone(_myPhone ?? '') ??
                                              (_myPhone ?? '').trim();
                                      final String rawAssignedName =
                                          (_orderData['assigned_name'] ?? '')
                                              .toString()
                                              .trim();
                                      final String targetMasterLabel =
                                          rawAssignedName.isNotEmpty
                                              ? rawAssignedName
                                              : _myName;
                                      // Владелец ВСЕГДА видит переключатель «В Общую кассу / В Кассу мастера»
                                      // при оплате наличными (даже если назначил мастером самого себя!).
                                      final bool canToggleMasterWallet =
                                          isCash &&
                                              (isOwner ||
                                                  (_isOfficeCash &&
                                                      assignedPhone.isNotEmpty &&
                                                      assignedPhone != myNorm));

                                      String cashHint;
                                      if (!isCash) {
                                        cashHint =
                                            'Оплата («$_closingPaymentMethod») запишется справочно в «Безнал» — наличные кошельки не изменятся.';
                                      } else if (isOwner || _isOfficeCash) {
                                        cashHint = (canToggleMasterWallet &&
                                                _closingCreditToMaster)
                                            ? 'Наличные поступят в Кассу мастера ($targetMasterLabel) — на руках до сдачи.'
                                            : 'Наличные поступят в Общую кассу (в офисе).';
                                      } else {
                                        cashHint =
                                            'Наличные поступят в вашу Кассу мастера.';
                                      }

                                      return Container(
                                        padding: const EdgeInsets.all(12),
                                        decoration: BoxDecoration(
                                          color: c.surfaceSubtle,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border: Border.all(color: c.border),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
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
                                              children: CashPaymentMethod.all
                                                  .map((method) {
                                                final selected =
                                                    _closingPaymentMethod ==
                                                        method;
                                                return ChoiceChip(
                                                  showCheckmark: false,
                                                  selected: selected,
                                                  selectedColor: c.accent,
                                                  backgroundColor: c.surface,
                                                  side: BorderSide(
                                                    color: selected
                                                        ? c.accent
                                                        : c.border,
                                                  ),
                                                  label: Text(
                                                    method,
                                                    style: TextStyle(
                                                      fontSize: 12.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: selected
                                                          ? Colors.white
                                                          : c.textPrimary,
                                                    ),
                                                  ),
                                                  onSelected: (_) =>
                                                      setState(() {
                                                    _closingPaymentMethod =
                                                        method;
                                                    if (!CashPaymentMethod
                                                        .isCash(method)) {
                                                      _closingCreditToMaster =
                                                          false;
                                                    }
                                                  }),
                                                );
                                              }).toList(),
                                            ),
                                            if (canToggleMasterWallet) ...[
                                              const SizedBox(height: 10),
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
                                                    selected:
                                                        !_closingCreditToMaster,
                                                    selectedColor: c.success,
                                                    backgroundColor: c.surface,
                                                    side: BorderSide(
                                                      color:
                                                          !_closingCreditToMaster
                                                              ? c.success
                                                              : c.border,
                                                    ),
                                                    label: Text(
                                                      'Общая касса',
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color:
                                                            !_closingCreditToMaster
                                                                ? Colors.white
                                                                : c.textPrimary,
                                                      ),
                                                    ),
                                                    onSelected: (_) => setState(
                                                      () =>
                                                          _closingCreditToMaster =
                                                              false,
                                                    ),
                                                  ),
                                                  ChoiceChip(
                                                    showCheckmark: false,
                                                    selected:
                                                        _closingCreditToMaster,
                                                    selectedColor: c.warning,
                                                    backgroundColor: c.surface,
                                                    side: BorderSide(
                                                      color:
                                                          _closingCreditToMaster
                                                              ? c.warning
                                                              : c.border,
                                                    ),
                                                    label: Text(
                                                      'Касса мастера ($targetMasterLabel)',
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color:
                                                            _closingCreditToMaster
                                                                ? Colors.white
                                                                : c.textPrimary,
                                                      ),
                                                    ),
                                                    onSelected: (_) => setState(
                                                      () =>
                                                          _closingCreditToMaster =
                                                              true,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
                                            const SizedBox(height: 8),
                                            Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Icon(
                                                  isCash
                                                      ? Icons
                                                          .account_balance_wallet_outlined
                                                      : Icons
                                                          .credit_card_outlined,
                                                  size: 16,
                                                  color: isCash
                                                      ? c.success
                                                      : c.accentText,
                                                ),
                                                const SizedBox(width: 6),
                                                Expanded(
                                                  child: Text(
                                                    cashHint,
                                                    style: TextStyle(
                                                      fontSize: 11.5,
                                                      color: c.textSecondary,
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
                                  const SizedBox(height: 12),
                                  if (!_isStoreOrder)
                                    WarrantyPickerWidget(
                                      value: _warrantyDays,
                                      title: 'Гарантия на работы (дней)',
                                      compact: true,
                                      onChanged: (d) =>
                                          setState(() => _warrantyDays = d),
                                    )
                                  else
                                    Builder(
                                      builder: (_) {
                                        final items =
                                            _extractStoreItemsList(_orderData);
                                        if (items.isEmpty) {
                                          return WarrantyPickerWidget(
                                            value: _warrantyDays,
                                            title: 'Гарантия на заказ (дней)',
                                            compact: true,
                                            onChanged: (d) => setState(
                                                () => _warrantyDays = d),
                                          );
                                        }
                                        return Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: items
                                              .asMap()
                                              .entries
                                              .map((entry) {
                                            final idx = entry.key;
                                            final item = entry.value;
                                            final itemName =
                                                (item['name'] ?? 'Товар')
                                                    .toString();
                                            final qty =
                                                ((item['quantity'] ?? 1) as num)
                                                    .toInt();
                                            final curDays =
                                                _storeItemWarranties[idx] ??
                                                    parseWarrantyDays(
                                                        item['warranty_days']);
                                            return Padding(
                                              padding: EdgeInsets.only(
                                                bottom: idx < items.length - 1
                                                    ? 10
                                                    : 0,
                                              ),
                                              child: WarrantyPickerWidget(
                                                value: curDays,
                                                title: qty > 1
                                                    ? 'Гарантия: $itemName × $qty'
                                                    : 'Гарантия: $itemName',
                                                compact: true,
                                                onChanged: (d) => setState(
                                                  () =>
                                                      _storeItemWarranties[idx] =
                                                          d,
                                                ),
                                              ),
                                            );
                                          }).toList(),
                                        );
                                      },
                                    ),
                                ],
                              ),
                            ),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              'Отложенное выполнение / Перенос',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: context.appColors.warning,
                              ),
                            ),
                            value: _isDelayed,
                            activeColor: context.appColors.warning,
                            onChanged: _isCanceled
                                ? null
                                : (val) => setState(() => _isDelayed = val!),
                          ),
                          if (_isDelayed)
                            Padding(
                              padding: const EdgeInsets.only(
                                left: 0,
                                bottom: 16,
                                top: 8,
                              ),
                              child: Column(
                                children: [
                                  if (!_isStoreOrder) ...[
                                    TextField(
                                      controller: _delayNextTaskCtrl,
                                      style: TextStyle(
                                        color: context.appColors.textPrimary,
                                      ),
                                      decoration: InputDecoration(
                                        labelText:
                                            'Что нужно сделать (новый заголовок)${_isTimely ? ' *' : ''}',
                                        labelStyle: TextStyle(
                                          color: context.appColors.textSecondary,
                                        ),
                                        helperText: _isTimely
                                            ? 'Обязательно: новая задача для перенесённого заказа'
                                            : 'Оставьте пустым, если задача осталась прежней',
                                        helperMaxLines: 2,
                                        helperStyle: TextStyle(
                                          color: isDark
                                              ? Colors.white38
                                              : context.appColors.textSecondary,
                                        ),
                                      ),
                                      maxLines: 2,
                                    ),
                                    const SizedBox(height: 10),
                                  ],
                                  TextField(
                                    controller: _delayReasonCtrl,
                                    style: TextStyle(
                                      color: context.appColors.textPrimary,
                                    ),
                                    decoration: InputDecoration(
                                      labelText: _isStoreOrder
                                          ? 'Причина переноса *'
                                          : 'Причина переноса',
                                      labelStyle: TextStyle(
                                        color: context.appColors.textSecondary,
                                      ),
                                      helperText: _isStoreOrder
                                          ? 'Например: нет на складе, склад закрыт, клиент попросил на другой день'
                                          : 'Например: клиент ушёл раньше, не успели сегодня, нет запчасти',
                                      helperMaxLines: 2,
                                      helperStyle: TextStyle(
                                        color: isDark
                                            ? Colors.white38
                                            : context.appColors.textSecondary,
                                      ),
                                    ),
                                    maxLines: 2,
                                  ),
                                ],
                              ),
                            ),
                          const Divider(height: 32),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Отмена заказа',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.red,
                              ),
                            ),
                            value: _isCanceled,
                            activeColor: Colors.red,
                            onChanged: (val) {
                              setState(() {
                                _isCanceled = val!;
                                if (_isCanceled) {
                                  _isTimely = false;
                                  _isDelayed = false;
                                }
                              });
                            },
                          ),
                          if (_isCanceled)
                            Padding(
                              padding: const EdgeInsets.only(
                                left: 0,
                                bottom: 16,
                                top: 8,
                              ),
                              child: Column(
                                children: [
                                  TextField(
                                    controller: _cancelReasonCtrl,
                                    style: TextStyle(
                                      color: context.appColors.textPrimary,
                                    ),
                                    decoration: InputDecoration(
                                      labelText: 'Причина отмены',
                                      labelStyle: TextStyle(
                                        color: context.appColors.textSecondary,
                                      ),
                                    ),
                                    maxLines: 2,
                                  ),
                                  if (!_isStoreOrder) ...[
                                    const SizedBox(height: 8),
                                    TextField(
                                      controller: _cancelSumCtrl,
                                      style: TextStyle(
                                        color: context.appColors.textPrimary,
                                      ),
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                      decoration: InputDecoration(
                                        labelText:
                                            'Сумма за вызов (Необязательно)',
                                        labelStyle: TextStyle(
                                          color: context.appColors.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (_hasPrepaidBonuses) ...[
                                    const SizedBox(height: 8),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        'Списанные бонусы ($_orderPrepaidBonuses) автоматически вернутся клиенту.',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: context.appColors.warning,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          if (_isTimely || _isDelayed || _isCanceled) ...[
                            const SizedBox(height: 24),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 16),
                                  backgroundColor: _isCanceled
                                      ? Colors.red[600]
                                      : Colors.green[600],
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: () async {
                                  if (_isCanceled &&
                                      _cancelReasonCtrl.text.trim().isEmpty) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('Укажите причину отмены'),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                    return;
                                  }
                                  if (_isTimely) {
                                    if (!_isStoreOrder &&
                                        _jobDetailsCtrl.text.trim().isEmpty) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                          content: Text(
                                              'Укажите детали выполненной работы'),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                      return;
                                    }
                                  }
                                  if (_isDelayed) {
                                    final nextTask =
                                        _delayNextTaskCtrl.text.trim();
                                    final reason =
                                        _delayReasonCtrl.text.trim();
                                    if (_isStoreOrder) {
                                      if (reason.isEmpty) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          const SnackBar(
                                            content: Text(
                                                'Укажите причину переноса заказа'),
                                            backgroundColor: Colors.red,
                                          ),
                                        );
                                        return;
                                      }
                                    } else {
                                      if (_isTimely && nextTask.isEmpty) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          const SnackBar(
                                            content: Text(
                                                'Укажите в поле «Что нужно сделать» задачу для нового заказа'),
                                            backgroundColor: Colors.red,
                                          ),
                                        );
                                        return;
                                      }
                                      if (!_isTimely &&
                                          nextTask.isEmpty &&
                                          reason.isEmpty) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          const SnackBar(
                                            content: Text(
                                                'Укажите новую задачу или причину переноса'),
                                            backgroundColor: Colors.red,
                                          ),
                                        );
                                        return;
                                      }
                                    }
                                  }

                                  final bool bonusModeActive = _isTimely &&
                                      _canUseServiceBonuses &&
                                      _useClientBonuses;
                                  final double enteredServiceTotal =
                                      bonusModeActive
                                          ? parseOrderAmount(
                                              _serviceTotalCtrl.text,
                                            )
                                          : 0.0;
                                  final int maxCrmBonuses = bonusModeActive
                                      ? _calcCrmMaxAllowedByTotal(
                                          enteredServiceTotal,
                                        )
                                      : 0;
                                  final int crmBonusesToApply = bonusModeActive
                                      ? _crmBonusesToUse.clamp(
                                          0,
                                          maxCrmBonuses,
                                        )
                                      : 0;

                                  await _processAdvancedCompletion(
                                    isTimely: _isTimely,
                                    isDelayed: _isDelayed,
                                    isCanceled: _isCanceled,
                                    jobDetails: _jobDetailsCtrl.text.trim(),
                                    serviceTotalStr: bonusModeActive
                                        ? _serviceTotalCtrl.text.trim()
                                        : null,
                                    paidStr: _paidCtrl.text.trim(),
                                    debtStr: _debtCtrl.text.trim(),
                                    refillsAdded: _isTimely ? _refillsAdded : 0,
                                    crmBonusesRequested: crmBonusesToApply,
                                    warrantyDays:
                                        _isTimely ? _warrantyDays : 0,
                                    storeItemWarranties:
                                        _isTimely && _isStoreOrder
                                            ? Map<int, int>.from(
                                                _storeItemWarranties)
                                            : null,
                                    paymentMethod: _closingPaymentMethod,
                                    creditToAssignedMaster:
                                        _closingCreditToMaster,
                                    costPriceStr: _hasFinanceAccess
                                        ? _costPriceCtrl.text.trim()
                                        : null,
                                    delayNextTask:
                                        _delayNextTaskCtrl.text.trim(),
                                    delayReason: _delayReasonCtrl.text.trim(),
                                    cancelReason: _cancelReasonCtrl.text.trim(),
                                    cancelSum: _isStoreOrder
                                        ? null
                                        : _cancelSumCtrl.text.trim(),
                                  );
                                },
                                icon: const Icon(Icons.check_circle_outline),
                                label: Text(
                                  _isCanceled
                                      ? 'ПОДТВЕРДИТЬ ОТМЕНУ'
                                      : 'ПРИМЕНИТЬ И ЗАКРЫТЬ',
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
    );
  }
}
