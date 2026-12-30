import 'dart:io' show File, Platform;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../main.dart' show crmThemeNotifier;
import '../services/windows_desktop_service.dart';
import '../theme/app_theme.dart';
import '../theme/brand_config.dart';
import '../utils/auth_helper.dart';
import '../utils/cash_wallet_helper.dart';
import '../widgets/responsive_layout.dart';
import 'bonus_distribution_screen.dart';
import 'categories_management_screen.dart';
import 'employees_management_screen.dart';
import 'reviews_management_screen.dart';
import 'statistics_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const String _crmAppVersion = '1.0.0';
  static const String _defaultInviteSmsTemplate =
      'Я отправил тебе {amount} бонусов в M-Service! Скачай приложение и забери их.';

  final TextEditingController _welcomeController = TextEditingController();
  final TextEditingController _punchCycleController = TextEditingController();
  final TextEditingController _inviteSmsTemplateController =
      TextEditingController();

  // Реквизиты компании для PDF-документов (settings/company)
  final TextEditingController _companyNameCtrl = TextEditingController();
  final TextEditingController _companyAddressCtrl = TextEditingController();
  final TextEditingController _companyPhone1Ctrl = TextEditingController();
  final TextEditingController _companyPhone2Ctrl = TextEditingController();
  final TextEditingController _companyScheduleCtrl = TextEditingController();
  final TextEditingController _companyExtraCtrl = TextEditingController();

  int _maxDiscountPercent = 100;

  bool _pushOnNegotiation = true;
  bool _pushOnBonus = true;
  bool _pushOnChat = true;
  bool _isWelcomeBonusEnabled = false;
  bool _isDarkMode = false;

  String _myPhone = '';
  String _userName = '';
  String _userRole = 'Исполнитель (Мастер)'; // По умолчанию считаем мастером для безопасности
  List<dynamic> _userPermissions = [];
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isLoggingOut = false;

  bool get _isAdmin {
    return _userRole == 'Владелец' ||
        _userRole == 'Администратор' ||
        _userRole == 'Менеджер' ||
        _userPermissions.contains('manage_settings');
  }

  bool get _hasFinanceAccess =>
      canViewFullCashRegister(_userRole, _userPermissions);

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _welcomeController.dispose();
    _punchCycleController.dispose();
    _inviteSmsTemplateController.dispose();
    _companyNameCtrl.dispose();
    _companyAddressCtrl.dispose();
    _companyPhone1Ctrl.dispose();
    _companyPhone2Ctrl.dispose();
    _companyScheduleCtrl.dispose();
    _companyExtraCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    _isDarkMode = prefs.getBool('is_dark_mode') ?? false;
    final myPhone = (prefs.getString('employee_phone') ?? '').trim();
    _myPhone = myPhone;

    try {
      // 1. Проверяем роль текущего сотрудника
      if (myPhone.isNotEmpty) {
        final empDoc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(myPhone)
            .get();
        if (empDoc.exists && empDoc.data() != null) {
          final empData = empDoc.data()!;
          _userName = (empData['name'] ?? '').toString().trim();
          _userRole =
              (empData['role'] ?? 'Исполнитель (Мастер)').toString();
          _userPermissions = empData['permissions'] ?? [];
        }
      }

      // 2. Если это Админ/Менеджер/Владелец, загружаем системные настройки
      if (_isAdmin) {
        final loyaltyDoc = await FirebaseFirestore.instance
            .collection('settings')
            .doc('loyalty')
            .get();
        if (loyaltyDoc.exists && loyaltyDoc.data() != null) {
          final data = loyaltyDoc.data()!;
          _isWelcomeBonusEnabled = data['is_welcome_bonus_enabled'] ?? false;
          _welcomeController.text = (data['welcome_points'] ?? 10).toString();
          final rawDiscount =
              ((data['max_discount_percent'] ?? 100) as num).toInt().clamp(0, 100);
          _maxDiscountPercent = ((rawDiscount / 5).round() * 5).clamp(0, 100);
          _punchCycleController.text = (data['punch_cycle'] ?? 5).toString();
          final rawSmsTpl = (data['invite_sms_template'] ?? '').toString().trim();
          _inviteSmsTemplateController.text =
              rawSmsTpl.isNotEmpty ? rawSmsTpl : _defaultInviteSmsTemplate;
        } else {
          _isWelcomeBonusEnabled = false;
          _welcomeController.text = '10';
          _maxDiscountPercent = 100;
          _punchCycleController.text = '5';
          _inviteSmsTemplateController.text = _defaultInviteSmsTemplate;
        }

        final pushDoc = await FirebaseFirestore.instance
            .collection('settings')
            .doc('notifications')
            .get();
        if (pushDoc.exists && pushDoc.data() != null) {
          final data = pushDoc.data()!;
          _pushOnNegotiation = data['push_on_negotiation'] ?? true;
          _pushOnBonus = data['push_on_bonus'] ?? true;
          _pushOnChat = data['push_on_chat'] ?? true;
        }

        final companyDoc = await FirebaseFirestore.instance
            .collection('settings')
            .doc('company')
            .get();
        final cData = companyDoc.data() ?? {};
        final rawName = (cData['company_name'] ?? '').toString().trim();
        final rawAddress = (cData['address'] ?? '').toString().trim();
        final rawPhone1 = (cData['primary_phone'] ?? '').toString().trim();
        final rawPhone2 = (cData['secondary_phone'] ?? '').toString().trim();
        final rawSchedule = (cData['schedule'] ?? '').toString().trim();
        final rawExtra = (cData['extra_requisites'] ?? '').toString().trim();

        _companyNameCtrl.text = rawName.isNotEmpty ? rawName : BrandConfig.name;
        _companyAddressCtrl.text =
            rawAddress.isNotEmpty ? rawAddress : BrandConfig.address;
        _companyPhone1Ctrl.text =
            rawPhone1.isNotEmpty ? rawPhone1 : BrandConfig.primaryPhone;
        _companyPhone2Ctrl.text =
            rawPhone2.isNotEmpty ? rawPhone2 : BrandConfig.secondaryPhone;
        _companyScheduleCtrl.text =
            rawSchedule.isNotEmpty ? rawSchedule : BrandConfig.schedule;
        _companyExtraCtrl.text = rawExtra;
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка загрузки: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _toggleTheme(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_dark_mode', value);
    crmThemeNotifier.value = value ? ThemeMode.dark : ThemeMode.light;
    setState(() {
      _isDarkMode = value;
    });
  }

  Future<void> _safeSignOut() async {
    if (_isLoggingOut) return;
    await confirmAndSignOutEmployee(
      context,
      currentPhone: _myPhone,
      onConfirmedBeforeCleanup: () {
        if (mounted) setState(() => _isLoggingOut = true);
      },
    );
    if (mounted) {
      setState(() => _isLoggingOut = false);
    }
  }

  Future<void> _saveAllSettings() async {
    if (!_isAdmin) return;
    setState(() => _isSaving = true);

    int welcome = int.tryParse(_welcomeController.text.trim()) ?? 10;
    int discount = _maxDiscountPercent.clamp(0, 100);
    int punchCycle = int.tryParse(_punchCycleController.text.trim()) ?? 5;
    final String rawSmsTemplate = _inviteSmsTemplateController.text.trim();
    final String inviteSmsTemplate = rawSmsTemplate.isNotEmpty
        ? rawSmsTemplate
        : _defaultInviteSmsTemplate;
    if (rawSmsTemplate.isEmpty) {
      _inviteSmsTemplateController.text = _defaultInviteSmsTemplate;
    }

    if (welcome < 0) welcome = 0;
    if (discount > 100) discount = 100;
    if (discount < 0) discount = 0;
    if (punchCycle < 2) punchCycle = 2;
    if (punchCycle > 20) punchCycle = 20;

    try {
      final db = FirebaseFirestore.instance;
      final WriteBatch batch = db.batch();

      batch.set(
        db.collection('settings').doc('loyalty'),
        {
          'is_welcome_bonus_enabled': _isWelcomeBonusEnabled,
          'welcome_points': welcome,
          'max_discount_percent': discount,
          'punch_cycle': punchCycle,
          'invite_sms_template': inviteSmsTemplate,
          'updated_at': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      batch.set(
        db.collection('settings').doc('notifications'),
        {
          'push_on_negotiation': _pushOnNegotiation,
          'push_on_bonus': _pushOnBonus,
          'push_on_chat': _pushOnChat,
          'updated_at': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      final companyName = _companyNameCtrl.text.trim().isNotEmpty
          ? _companyNameCtrl.text.trim()
          : BrandConfig.name;
      final companyAddress = _companyAddressCtrl.text.trim().isNotEmpty
          ? _companyAddressCtrl.text.trim()
          : BrandConfig.address;
      final companyPhone1 = _companyPhone1Ctrl.text.trim().isNotEmpty
          ? _companyPhone1Ctrl.text.trim()
          : BrandConfig.primaryPhone;
      final companyPhone2 = _companyPhone2Ctrl.text.trim().isNotEmpty
          ? _companyPhone2Ctrl.text.trim()
          : BrandConfig.secondaryPhone;
      final companySchedule = _companyScheduleCtrl.text.trim().isNotEmpty
          ? _companyScheduleCtrl.text.trim()
          : BrandConfig.schedule;

      batch.set(
        db.collection('settings').doc('company'),
        {
          'company_name': companyName,
          'address': companyAddress,
          'primary_phone': companyPhone1,
          'secondary_phone': companyPhone2,
          'schedule': companySchedule,
          'extra_requisites': _companyExtraCtrl.text.trim(),
          'updated_at': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      await batch.commit();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Все настройки успешно сохранены!'),
            backgroundColor: context.appColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка сохранения: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<bool> _pickCustomWavFile({required bool forOrder}) async {
    if (kIsWeb || !Platform.isWindows) return false;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['wav'],
        dialogTitle: forOrder
            ? 'Выберите .wav для новых заказов'
            : 'Выберите .wav для чатов и сообщений',
      );
      final pickedPath = result?.files.single.path;
      if (pickedPath == null || pickedPath.isEmpty) return false;
      if (!File(pickedPath).existsSync()) return false;

      if (forOrder) {
        await windowsDesktopService.setCustomOrderSoundPath(pickedPath);
        windowsDesktopService.previewOrderSound();
      } else {
        await windowsDesktopService.setCustomChatSoundPath(pickedPath);
        windowsDesktopService.previewChatSound();
      }
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось выбрать .wav: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
      return false;
    }
  }

  String _wavFileLabel(String path) {
    if (path.trim().isEmpty) return 'Файл не выбран';
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }

  Widget _buildWindowsSoundSelector({
    required String title,
    required IconData icon,
    required Color iconColor,
    required ValueNotifier<String> soundIdNotifier,
    required ValueNotifier<String> customPathNotifier,
    required bool forOrder,
    required VoidCallback onPreview,
  }) {
    const soundOptions = <MapEntry<String, String>>[
      MapEntry(WindowsDesktopService.soundOrder, 'Заказ (звоночек)'),
      MapEntry(WindowsDesktopService.soundChat, 'Чат (пинг)'),
      MapEntry(
          WindowsDesktopService.soundReminder, 'Напоминание (колокольчик)'),
      MapEntry(WindowsDesktopService.soundCustom, 'Свой .wav'),
      MapEntry(WindowsDesktopService.soundNone, 'Без звука'),
    ];

    return ValueListenableBuilder<String>(
      valueListenable: soundIdNotifier,
      builder: (_, selectedId, __) {
        return ValueListenableBuilder<String>(
          valueListenable: customPathNotifier,
          builder: (_, customPath, __) {
            final c = context.appColors;
            final bool isCustom =
                selectedId == WindowsDesktopService.soundCustom;
            final bool isNone = selectedId == WindowsDesktopService.soundNone;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 20, color: iconColor),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13.5,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: selectedId,
                          isDense: true,
                          dropdownColor: c.surfaceSubtle,
                          style: TextStyle(
                            fontSize: 13,
                            color: c.textPrimary,
                          ),
                          items: soundOptions
                              .map(
                                (e) => DropdownMenuItem<String>(
                                  value: e.key,
                                  child: Text(e.value),
                                ),
                              )
                              .toList(),
                          onChanged: (val) async {
                            if (val == null) return;
                            if (val == WindowsDesktopService.soundCustom) {
                              if (customPath.trim().isEmpty ||
                                  !File(customPath).existsSync()) {
                                await _pickCustomWavFile(forOrder: forOrder);
                              } else {
                                if (forOrder) {
                                  await windowsDesktopService
                                      .setOrderSoundId(val);
                                  windowsDesktopService.previewOrderSound();
                                } else {
                                  await windowsDesktopService
                                      .setChatSoundId(val);
                                  windowsDesktopService.previewChatSound();
                                }
                              }
                            } else {
                              if (forOrder) {
                                await windowsDesktopService
                                    .setOrderSoundId(val);
                                if (val != WindowsDesktopService.soundNone) {
                                  windowsDesktopService.previewOrderSound();
                                }
                              } else {
                                await windowsDesktopService.setChatSoundId(val);
                                if (val != WindowsDesktopService.soundNone) {
                                  windowsDesktopService.previewChatSound();
                                }
                              }
                            }
                          },
                        ),
                      ),
                      IconButton(
                        tooltip: 'Прослушать мелодию',
                        icon: Icon(
                          Icons.play_arrow_rounded,
                          color: isNone ? c.textSecondary : c.accentText,
                        ),
                        onPressed: isNone ? null : onPreview,
                      ),
                    ],
                  ),
                  if (isCustom)
                    Padding(
                      padding: const EdgeInsets.only(left: 30, top: 2),
                      child: Row(
                        children: [
                          Icon(
                            Icons.audio_file_outlined,
                            size: 16,
                            color: c.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _wavFileLabel(customPath),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () =>
                                _pickCustomWavFile(forOrder: forOrder),
                            icon: const Icon(Icons.folder_open, size: 16),
                            label: const Text(
                              'Выбрать .wav',
                              style: TextStyle(fontSize: 12),
                            ),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSubLabel(String text) {
    final c = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          color: c.textSecondary,
          fontWeight: FontWeight.w700,
          fontSize: 11.5,
          letterSpacing: 1.0,
        ),
      ),
    );
  }

  Widget _buildCategoryCard({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required List<Widget> children,
    bool initiallyExpanded = false,
  }) {
    final c = context.appColors;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: c.surface,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border, width: 1),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          collapsedIconColor: c.textSecondary,
          iconColor: c.accentText,
          leading: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: iconColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: iconColor, size: 22),
          ),
          title: Text(
            title,
            style: AppTheme.displayStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: c.textPrimary,
            ),
          ),
          subtitle: Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: c.textSecondary,
            ),
          ),
          children: [
            Divider(height: 12, color: c.border),
            const SizedBox(height: 6),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _buildNavRow({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool highlight = false,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: highlight
            ? Color.alphaBlend(
                iconColor.withOpacity(isDark ? 0.14 : 0.08),
                c.surfaceSubtle,
              )
            : c.surfaceSubtle,
        borderRadius: BorderRadius.circular(AppTheme.radiusControl),
        border: Border.all(
          color: highlight ? iconColor.withOpacity(0.45) : c.border,
          width: 1,
        ),
      ),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: iconColor.withOpacity(0.14),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, color: iconColor, size: 20),
        ),
        title: Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            color: c.textPrimary,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(color: c.textSecondary, fontSize: 12),
        ),
        trailing: Icon(Icons.chevron_right_rounded, color: c.textSecondary),
        onTap: onTap,
      ),
    );
  }

  List<Widget> _buildCompanyPdfContent() {
    final c = context.appColors;
    return [
      Text(
        'Данные шапки актов и товарных чеков (A4). Подпись и печать (М.П.) ставятся вручную после печати.',
        style: TextStyle(fontSize: 12, color: c.textSecondary, height: 1.35),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _companyNameCtrl,
        style: TextStyle(color: c.textPrimary),
        decoration: const InputDecoration(
          labelText: 'Название сервиса / компании',
          prefixIcon: Icon(Icons.business_outlined),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _companyAddressCtrl,
        minLines: 1,
        maxLines: 2,
        style: TextStyle(color: c.textPrimary),
        decoration: const InputDecoration(
          labelText: 'Адрес',
          prefixIcon: Icon(Icons.location_on_outlined),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _companyPhone1Ctrl,
        style: TextStyle(color: c.textPrimary),
        decoration: const InputDecoration(
          labelText: 'Основной телефон',
          prefixIcon: Icon(Icons.phone_outlined),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _companyPhone2Ctrl,
        style: TextStyle(color: c.textPrimary),
        decoration: const InputDecoration(
          labelText: 'Дополнительный телефон',
          prefixIcon: Icon(Icons.phone_in_talk_outlined),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _companyScheduleCtrl,
        style: TextStyle(color: c.textPrimary),
        decoration: const InputDecoration(
          labelText: 'График работы',
          prefixIcon: Icon(Icons.schedule_outlined),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _companyExtraCtrl,
        minLines: 2,
        maxLines: 4,
        style: TextStyle(color: c.textPrimary),
        decoration: const InputDecoration(
          labelText: 'Доп. реквизиты (ИНН, р/с)',
          hintText: 'Оставьте пустым, если не нужно печатать в PDF',
          alignLabelWithHint: true,
          prefixIcon: Icon(Icons.description_outlined),
        ),
      ),
    ];
  }

  List<Widget> _buildLoyaltyContent() {
    final c = context.appColors;
    final int smsLen = _inviteSmsTemplateController.text.length;
    final int smsParts =
        smsLen == 0 ? 1 : (smsLen <= 70 ? 1 : ((smsLen - 1) ~/ 67) + 1);

    return [
      _buildNavRow(
        icon: Icons.card_giftcard_outlined,
        iconColor: c.warning,
        title: 'Рассылка бонусов клиентам',
        subtitle: 'Индивидуальное или массовое начисление',
        highlight: true,
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const BonusDistributionScreen()),
        ),
      ),
      const SizedBox(height: 4),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          'Приветственный бонус',
          style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
        ),
        subtitle: Text(
          'Начислять новым клиентам при регистрации',
          style: TextStyle(color: c.textSecondary, fontSize: 12),
        ),
        value: _isWelcomeBonusEnabled,
        onChanged: (val) => setState(() => _isWelcomeBonusEnabled = val),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _welcomeController,
        keyboardType: TextInputType.number,
        style: TextStyle(color: c.textPrimary),
        decoration: InputDecoration(
          labelText: 'Бонус за регистрацию',
          prefixIcon: Icon(Icons.person_add_outlined, color: c.success),
        ),
      ),
      const SizedBox(height: 14),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.surfaceSubtle,
          borderRadius: BorderRadius.circular(AppTheme.radiusCard),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'Лимит оплаты бонусами (1 бонус = 1 TMT)',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: (_maxDiscountPercent == 0 ? c.danger : c.accent)
                        .withOpacity(0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '$_maxDiscountPercent%',
                    style: AppTheme.displayStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      color:
                          _maxDiscountPercent == 0 ? c.danger : c.accentText,
                    ),
                  ),
                ),
              ],
            ),
            Slider(
              value: _maxDiscountPercent.toDouble(),
              min: 0,
              max: 100,
              divisions: 20,
              label: '$_maxDiscountPercent%',
              activeColor: _maxDiscountPercent == 0 ? c.danger : c.accent,
              onChanged: (val) {
                setState(() {
                  _maxDiscountPercent = ((val / 5).round() * 5).clamp(0, 100);
                });
              },
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [20, 30, 50, 100].map((preset) {
                final selected = _maxDiscountPercent == preset;
                return ChoiceChip(
                  label: Text(
                    '$preset%',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                      color: selected ? Colors.white : c.textPrimary,
                    ),
                  ),
                  selected: selected,
                  selectedColor: c.accent,
                  backgroundColor: c.surface,
                  showCheckmark: false,
                  onSelected: (_) =>
                      setState(() => _maxDiscountPercent = preset),
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            Text(
              _maxDiscountPercent == 100
                  ? 'Клиенты могут оплачивать заказы бонусами полностью (100%)'
                  : (_maxDiscountPercent == 0
                      ? 'Списание бонусов временно отключено'
                      : 'Оплата бонусами до $_maxDiscountPercent% от суммы заказа'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: _maxDiscountPercent == 0
                    ? c.danger
                    : (_maxDiscountPercent == 100
                        ? c.success
                        : c.textSecondary),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      TextField(
        controller: _punchCycleController,
        keyboardType: TextInputType.number,
        style: TextStyle(color: c.textPrimary),
        decoration: InputDecoration(
          labelText: 'Цикл Punch-карты заправок (N-я бесплатно)',
          helperText:
              'По умолчанию: 5 (каждая 5-я заправка картриджа бесплатно)',
          helperMaxLines: 2,
          prefixIcon: Icon(Icons.print_outlined, color: c.accentText),
        ),
      ),
      const SizedBox(height: 14),
      TextField(
        controller: _inviteSmsTemplateController,
        minLines: 2,
        maxLines: 4,
        onChanged: (_) => setState(() {}),
        style: TextStyle(color: c.textPrimary),
        decoration: InputDecoration(
          labelText: 'Текст СМС-приглашения',
          prefixIcon: Icon(Icons.sms_outlined, color: c.accentText),
        ),
      ),
      const SizedBox(height: 6),
      Text(
        'Используйте {amount} — вместо него подставится сумма бонусов. 1 СМС на кириллице = до 70 символов.',
        style: TextStyle(fontSize: 12, color: c.textSecondary, height: 1.35),
      ),
      const SizedBox(height: 4),
      Text(
        'Символов: $smsLen (≈ $smsParts СМС)',
        style: TextStyle(
          fontSize: 12,
          color: smsLen > 70 ? c.warning : c.textSecondary,
          fontWeight: smsLen > 70 ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    ];
  }

  List<Widget> _buildOrdersAndReferencesContent({
    required bool isAdmin,
    required bool hasFinanceAccess,
  }) {
    final c = context.appColors;
    return [
      if (hasFinanceAccess)
        _buildNavRow(
          icon: Icons.analytics_outlined,
          iconColor: c.accentText,
          title: 'Категории услуг и аналитика',
          subtitle: 'Словарь направлений, категорий и ключевых слов статистики',
          onTap: () => showAnalyticsDictionaryEditorSheet(
            context,
            updatedBy: _userName.isNotEmpty ? _userName : _userRole,
          ),
        ),
      if (isAdmin) ...[
        _buildNavRow(
          icon: Icons.category_outlined,
          iconColor: c.accentText,
          title: 'Категории заявок',
          subtitle: 'Справочник settings/categories_v2 и направления ремонта',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => const CategoriesManagementScreen()),
          ),
        ),
        _buildNavRow(
          icon: Icons.people_alt_outlined,
          iconColor: c.accentText,
          title: 'Сотрудники и доступы',
          subtitle: 'Модерация заявок, роли и права RBAC',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => const EmployeesManagementScreen()),
          ),
        ),
        _buildNavRow(
          icon: Icons.forum_outlined,
          iconColor: c.accentText,
          title: 'Модерация отзывов',
          subtitle: 'Проверка и публикация оценок клиентов',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ReviewsManagementScreen()),
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildNotificationsAndWindowsContent({
    required bool isAdmin,
    required bool isWindows,
  }) {
    final c = context.appColors;
    final List<Widget> items = [];

    if (isAdmin) {
      items.addAll([
        _buildSubLabel('PUSH-УВЕДОМЛЕНИЯ КЛИЕНТАМ'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            'Согласование ремонта',
            style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
          ),
          subtitle: Text(
            'Отправка цен и вариантов клиенту',
            style: TextStyle(color: c.textSecondary, fontSize: 12),
          ),
          value: _pushOnNegotiation,
          onChanged: (val) => setState(() => _pushOnNegotiation = val),
        ),
        Divider(height: 1, color: c.border),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            'Начисление бонусов',
            style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
          ),
          subtitle: Text(
            'Уведомление при начислении или подарке бонусов',
            style: TextStyle(color: c.textSecondary, fontSize: 12),
          ),
          value: _pushOnBonus,
          onChanged: (val) => setState(() => _pushOnBonus = val),
        ),
        Divider(height: 1, color: c.border),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            'Чат поддержки',
            style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
          ),
          subtitle: Text(
            'Новые сообщения от администратора',
            style: TextStyle(color: c.textSecondary, fontSize: 12),
          ),
          value: _pushOnChat,
          onChanged: (val) => setState(() => _pushOnChat = val),
        ),
      ]);
    }

    if (isWindows) {
      if (isAdmin) {
        items.add(const SizedBox(height: 10));
        items.add(Divider(height: 12, color: c.border));
      }
      items.addAll([
        _buildSubLabel('WINDOWS DESKTOP (ТРЕЙ, АВТОЗАПУСК И ЗВУК)'),
        ValueListenableBuilder<bool>(
          valueListenable: windowsDesktopService.autostartEnabled,
          builder: (_, enabled, __) => SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(Icons.power_settings_new, color: c.accentText),
            title: Text(
              'Запускать вместе с Windows',
              style:
                  TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
            ),
            subtitle: Text(
              'Автозапуск при входе в систему (без прав администратора)',
              style: TextStyle(fontSize: 12, color: c.textSecondary),
            ),
            value: enabled,
            onChanged: (val) async {
              final ok = await windowsDesktopService.setAutostartEnabled(val);
              if (!ok && mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: const Text(
                        'Не удалось обновить автозапуск в реестре Windows'),
                    backgroundColor: c.danger,
                  ),
                );
              }
            },
          ),
        ),
        Divider(height: 1, color: c.border),
        ValueListenableBuilder<bool>(
          valueListenable: windowsDesktopService.startMinimized,
          builder: (_, minimized, __) => SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(Icons.minimize_rounded, color: c.accentText),
            title: Text(
              'Запускать свёрнутым в трей',
              style:
                  TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
            ),
            subtitle: Text(
              'При автозапуске CRM стартует тихо в системном трее (--minimized)',
              style: TextStyle(fontSize: 12, color: c.textSecondary),
            ),
            value: minimized,
            onChanged: (val) => windowsDesktopService.setStartMinimized(val),
          ),
        ),
        Divider(height: 1, color: c.border),
        ValueListenableBuilder<bool>(
          valueListenable: windowsDesktopService.notificationsEnabled,
          builder: (_, notifOn, __) => SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(
              Icons.notifications_active_outlined,
              color: c.accentText,
            ),
            title: Text(
              'Показывать Windows-уведомления',
              style:
                  TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
            ),
            subtitle: Text(
              'Новые заказы, магазин, чаты и напоминания (в т.ч. из трея)',
              style: TextStyle(fontSize: 12, color: c.textSecondary),
            ),
            value: notifOn,
            onChanged: (val) =>
                windowsDesktopService.setNotificationsEnabled(val),
          ),
        ),
        Divider(height: 1, color: c.border),
        ValueListenableBuilder<bool>(
          valueListenable: windowsDesktopService.notificationsSound,
          builder: (_, soundOn, __) => Column(
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: Icon(
                  soundOn
                      ? Icons.volume_up_outlined
                      : Icons.volume_off_outlined,
                  color: c.accentText,
                ),
                title: Text(
                  'Звук уведомлений',
                  style: TextStyle(
                      fontWeight: FontWeight.w600, color: c.textPrimary),
                ),
                subtitle: Text(
                  'Собственные .wav-мелодии (независимо от системного звука Windows)',
                  style: TextStyle(fontSize: 12, color: c.textSecondary),
                ),
                value: soundOn,
                onChanged: (val) =>
                    windowsDesktopService.setNotificationsSound(val),
              ),
              Opacity(
                opacity: soundOn ? 1.0 : 0.45,
                child: Column(
                  children: [
                    _buildWindowsSoundSelector(
                      title: 'Звук для заказов',
                      icon: Icons.shopping_bag_outlined,
                      iconColor: c.accentText,
                      soundIdNotifier: windowsDesktopService.orderSoundId,
                      customPathNotifier:
                          windowsDesktopService.customOrderSoundPath,
                      forOrder: true,
                      onPreview: () =>
                          windowsDesktopService.previewOrderSound(),
                    ),
                    _buildWindowsSoundSelector(
                      title: 'Звук для чатов и сообщений',
                      icon: Icons.chat_bubble_outline,
                      iconColor: c.accentText,
                      soundIdNotifier: windowsDesktopService.chatSoundId,
                      customPathNotifier:
                          windowsDesktopService.customChatSoundPath,
                      forOrder: false,
                      onPreview: () => windowsDesktopService.previewChatSound(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () => windowsDesktopService.showTestNotification(),
            icon: const Icon(Icons.notifications_none_rounded),
            label: const Text('Проверить уведомление'),
          ),
        ),
      ]);
    }

    return items;
  }

  List<Widget> _buildAccountAndAppContent() {
    final c = context.appColors;
    final String accountLabel = _userName.isNotEmpty ? _userName : _userRole;
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        secondary: Icon(
          _isDarkMode
              ? Icons.dark_mode_outlined
              : Icons.light_mode_outlined,
          color: c.accentText,
        ),
        title: Text(
          'Тёмная тема',
          style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary),
        ),
        subtitle: Text(
          'Переключается мгновенно',
          style: TextStyle(color: c.textSecondary, fontSize: 12),
        ),
        value: _isDarkMode,
        onChanged: _toggleTheme,
      ),
      Divider(height: 16, color: c.border),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.surfaceSubtle,
          borderRadius: BorderRadius.circular(AppTheme.radiusControl),
          border: Border.all(color: c.border),
        ),
        child: Column(
          children: [
            Row(
              children: [
                Icon(Icons.badge_outlined, size: 19, color: c.accentText),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        accountLabel,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: c.textPrimary,
                        ),
                      ),
                      Text(
                        _myPhone.isNotEmpty
                            ? '$_userRole • $_myPhone'
                            : _userRole,
                        style: TextStyle(fontSize: 12, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Divider(height: 18, color: c.border),
            Row(
              children: [
                Icon(Icons.info_outline_rounded,
                    size: 19, color: c.textSecondary),
                const SizedBox(width: 10),
                Text(
                  'Версия приложения',
                  style: TextStyle(fontSize: 13, color: c.textSecondary),
                ),
                const Spacer(),
                Text(
                  '${BrandConfig.name} CRM v$_crmAppVersion',
                  style: AppTheme.displayStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: c.danger,
            side: BorderSide(color: c.danger.withOpacity(0.5)),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          onPressed: _isLoggingOut ? null : _safeSignOut,
          icon: _isLoggingOut
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: c.danger,
                  ),
                )
              : Icon(Icons.logout_rounded, color: c.danger, size: 20),
          label: Text(
            _isLoggingOut ? 'Выход...' : 'Выход из аккаунта',
            style: TextStyle(fontWeight: FontWeight.w600, color: c.danger),
          ),
        ),
      ),
    ];
  }

  Widget _buildEmployeeProfileInfoBody() {
    final c = context.appColors;
    final String displayName =
        _userName.isNotEmpty ? _userName : 'Сотрудник';
    final String displayRole =
        _userRole.trim().isNotEmpty ? _userRole.trim() : 'Исполнитель / Мастер';
    final String displayPhone =
        _myPhone.isNotEmpty ? _myPhone : 'Не указан';

    Widget infoRow({
      required IconData icon,
      required String label,
      required String value,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 20, color: c.accentText),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: 16),
          color: c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusCard),
            side: BorderSide(color: c.border, width: 1),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                infoRow(
                  icon: Icons.person_outline_rounded,
                  label: 'Имя',
                  value: displayName,
                ),
                Divider(height: 1, color: c.border),
                infoRow(
                  icon: Icons.badge_outlined,
                  label: 'Роль',
                  value: displayRole,
                ),
                Divider(height: 1, color: c.border),
                infoRow(
                  icon: Icons.phone_outlined,
                  label: 'Привязанный номер телефона',
                  value: displayPhone,
                ),
                Divider(height: 1, color: c.border),
                infoRow(
                  icon: Icons.info_outline_rounded,
                  label: 'Версия приложения',
                  value: '${BrandConfig.name} CRM v$_crmAppVersion',
                ),
              ],
            ),
          ),
        ),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: c.danger,
              side: BorderSide(color: c.danger.withOpacity(0.55)),
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: _isLoggingOut ? null : _safeSignOut,
            icon: _isLoggingOut
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: c.danger,
                    ),
                  )
                : Icon(Icons.logout_rounded, color: c.danger, size: 20),
            label: Text(
              _isLoggingOut ? 'Выход...' : 'Выход из аккаунта',
              style: TextStyle(fontWeight: FontWeight.w700, color: c.danger),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final bool isAdmin = _isAdmin;
    final bool hasFinanceAccess = _hasFinanceAccess;
    final bool isWindows = !kIsWeb && Platform.isWindows;
    final bool showNotificationsCategory = isAdmin || isWindows;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: Text(isAdmin ? 'Настройки' : 'Информация о профиле'),
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: c.accent))
          : ResponsiveBody(
              preset: ResponsivePreset.form,
              child: SafeArea(
                top: false,
                child: !isAdmin
                    ? _buildEmployeeProfileInfoBody()
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                        children: [
                          // 1. КОМПАНИЯ И РЕКВИЗИТЫ PDF (только для ролей с правами)
                          _buildCategoryCard(
                            icon: Icons.business_outlined,
                            iconColor: c.accentText,
                            title: 'Компания и реквизиты PDF',
                            subtitle:
                                'Название, телефоны, адрес, режим работы, доп. реквизиты',
                            children: _buildCompanyPdfContent(),
                          ),

                          // 2. ЛОЯЛЬНОСТЬ И БОНУСЫ (только для ролей с правами)
                          _buildCategoryCard(
                            icon: Icons.stars_rounded,
                            iconColor: c.warning,
                            title: 'Лояльность и бонусы',
                            subtitle:
                                'Приветственные баллы, лимит $_maxDiscountPercent%, Punch-карта и рассылки',
                            children: _buildLoyaltyContent(),
                          ),

                          // 3. ЗАКАЗЫ И СПРАВОЧНИКИ (строго по RBAC; «Помощь» вынесена в боковое меню)
                          _buildCategoryCard(
                            icon: Icons.tune_rounded,
                            iconColor: c.accentText,
                            title: 'Заказы и справочники',
                            subtitle:
                                'Категории услуг и заявок, сотрудники и отзывы',
                            initiallyExpanded: false,
                            children: _buildOrdersAndReferencesContent(
                              isAdmin: isAdmin,
                              hasFinanceAccess: hasFinanceAccess,
                            ),
                          ),

                          // 4. УВЕДОМЛЕНИЯ И WINDOWS DESKTOP
                          if (showNotificationsCategory)
                            _buildCategoryCard(
                              icon: Icons.notifications_active_outlined,
                              iconColor: c.accentText,
                              title: isWindows
                                  ? 'Уведомления и Windows Desktop'
                                  : 'Уведомления',
                              subtitle: isWindows
                                  ? 'Push-уведомления, автозапуск, трей и .wav-звуки'
                                  : 'Согласование ремонта, бонусы и чат поддержки',
                              initiallyExpanded: false,
                              children: _buildNotificationsAndWindowsContent(
                                isAdmin: isAdmin,
                                isWindows: isWindows,
                              ),
                            ),

                          // 5. АККАУНТ И ПРИЛОЖЕНИЕ
                          _buildCategoryCard(
                            icon: Icons.account_circle_outlined,
                            iconColor: c.textSecondary,
                            title: 'Аккаунт и приложение',
                            subtitle:
                                'Тема оформления, роль, версия и выход из аккаунта',
                            initiallyExpanded: false,
                            children: _buildAccountAndAppContent(),
                          ),

                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            height: 50,
                            child: ElevatedButton.icon(
                              onPressed: _isSaving ? null : _saveAllSettings,
                              icon: _isSaving
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.save_outlined,
                                      color: Colors.white),
                              label: Text(
                                _isSaving
                                    ? 'Сохранение...'
                                    : 'Сохранить все настройки',
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
    );
  }
}
