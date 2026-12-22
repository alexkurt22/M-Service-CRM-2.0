import 'dart:io' show File, Platform;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../main.dart' show crmThemeNotifier;
import '../services/windows_desktop_service.dart';
import '../theme/app_theme.dart';
import '../theme/brand_config.dart';
import '../widgets/responsive_layout.dart';
import 'categories_management_screen.dart'; 
import 'catalog_editor_screen.dart'; 
import 'employees_management_screen.dart'; 
import 'bonus_distribution_screen.dart';
import 'reviews_management_screen.dart'; 

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const String _defaultInviteSmsTemplate =
      'Я отправил тебе {amount} бонусов в M-Service! Скачай приложение и забери их.';

  final TextEditingController _welcomeController = TextEditingController();
  final TextEditingController _punchCycleController = TextEditingController();
  final TextEditingController _inviteSmsTemplateController = TextEditingController();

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

  String _userRole = 'Исполнитель (Мастер)'; // По умолчанию считаем мастером для безопасности
  List<dynamic> _userPermissions = [];
  bool _isLoading = true;
  bool _isSaving = false;

  bool get _isAdmin {
    final lower = _userRole.toLowerCase();
    return _userRole == 'Владелец' ||
        _userRole == 'Администратор' ||
        _userRole == 'Менеджер' ||
        lower == 'admin' ||
        _userPermissions.contains('manage_settings');
  }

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
    final myPhone = prefs.getString('employee_phone') ?? '';

    try {
      // 1. Проверяем роль текущего сотрудника
      if (myPhone.isNotEmpty) {
        final empDoc = await FirebaseFirestore.instance.collection('employees').doc(myPhone).get();
        if (empDoc.exists && empDoc.data() != null) {
          _userRole = (empDoc.data()!['role'] ?? 'Исполнитель (Мастер)').toString();
          _userPermissions = empDoc.data()!['permissions'] ?? [];
        }
      }

      // 2. Если это Админ/Владелец, загружаем системные настройки
      if (_isAdmin) {
        final loyaltyDoc = await FirebaseFirestore.instance.collection('settings').doc('loyalty').get();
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

        final pushDoc = await FirebaseFirestore.instance.collection('settings').doc('notifications').get();
        if (pushDoc.exists && pushDoc.data() != null) {
          final data = pushDoc.data()!;
          _pushOnNegotiation = data['push_on_negotiation'] ?? true;
          _pushOnBonus = data['push_on_bonus'] ?? true;
          _pushOnChat = data['push_on_chat'] ?? true;
        }

        final companyDoc = await FirebaseFirestore.instance.collection('settings').doc('company').get();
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
        _companyPhone1Ctrl.text = rawPhone1.isNotEmpty
            ? rawPhone1
            : BrandConfig.primaryPhone;
        _companyPhone2Ctrl.text = rawPhone2.isNotEmpty
            ? rawPhone2
            : BrandConfig.secondaryPhone;
        _companyScheduleCtrl.text =
            rawSchedule.isNotEmpty ? rawSchedule : BrandConfig.schedule;
        _companyExtraCtrl.text = rawExtra;
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка загрузки: $e')));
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

  Future<void> _saveAllSettings() async {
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
      WriteBatch batch = db.batch();

      batch.set(db.collection('settings').doc('loyalty'), {
        'is_welcome_bonus_enabled': _isWelcomeBonusEnabled,
        'welcome_points': welcome,
        'max_discount_percent': discount,
        'punch_cycle': punchCycle,
        'invite_sms_template': inviteSmsTemplate,
        'updated_at': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      batch.set(db.collection('settings').doc('notifications'), {
        'push_on_negotiation': _pushOnNegotiation,
        'push_on_bonus': _pushOnBonus,
        'push_on_chat': _pushOnChat,
        'updated_at': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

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

      batch.set(db.collection('settings').doc('company'), {
        'company_name': companyName,
        'address': companyAddress,
        'primary_phone': companyPhone1,
        'secondary_phone': companyPhone2,
        'schedule': companySchedule,
        'extra_requisites': _companyExtraCtrl.text.trim(),
        'updated_at': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      await batch.commit();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Все настройки успешно сохранены!'), backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка сохранения: $e'), backgroundColor: Colors.red));
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Widget _buildSectionHeader(String title, bool isDark) {
    final c = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(top: 18.0, bottom: 8.0),
      child: Text(
        title,
        style: TextStyle(
          color: c.textSecondary,
          fontWeight: FontWeight.w600,
          fontSize: 12,
          letterSpacing: 1.2,
        ),
      ),
    );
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
            backgroundColor: Colors.red,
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
    required bool isDark,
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
            final bool isCustom =
                selectedId == WindowsDesktopService.soundCustom;
            final bool isNone = selectedId == WindowsDesktopService.soundNone;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 20, color: iconColor),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: selectedId,
                          isDense: true,
                          dropdownColor:
                              isDark ? Colors.grey[850] : Colors.white,
                          style: TextStyle(
                            fontSize: 13,
                            color: isDark ? Colors.white : Colors.black87,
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
                          color: isNone
                              ? context.appColors.textSecondary
                              : context.appColors.accentText,
                        ),
                        onPressed: isNone ? null : onPreview,
                      ),
                    ],
                  ),
                  if (isCustom)
                    Padding(
                      padding: const EdgeInsets.only(left: 32, top: 2),
                      child: Row(
                        children: [
                          Icon(
                            Icons.audio_file_outlined,
                            size: 16,
                            color: isDark ? Colors.white54 : Colors.grey[600],
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _wavFileLabel(customPath),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? Colors.white60
                                    : Colors.grey[700],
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

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.appColors;
    final bool isAdmin = _isAdmin;

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Настройки'),
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: c.accent))
          : ResponsiveBody(
              preset: ResponsivePreset.form,
              child: ListView(
                  padding: const EdgeInsets.all(16.0),
                  children: [
                    // --- БЛОК 1: ИНТЕРФЕЙС (ВИДЕН ВСЕМ, ВКЛЮЧАЯ МАСТЕРОВ) ---
                    _buildSectionHeader('ИНТЕРФЕЙС', isDark),
                    Card(
                      color: c.surface,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                        side: BorderSide(color: c.border, width: 1),
                      ),
                      child: SwitchListTile(
                        secondary: Icon(
                          _isDarkMode
                              ? Icons.dark_mode_outlined
                              : Icons.light_mode_outlined,
                          color: c.accentText,
                        ),
                        title: Text(
                          'Тёмная тема',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: c.textPrimary,
                          ),
                        ),
                        subtitle: Text(
                          'Переключается мгновенно',
                          style: TextStyle(color: c.textSecondary, fontSize: 12),
                        ),
                        value: _isDarkMode,
                        onChanged: (val) {
                          _toggleTheme(val);
                        },
                      ),
                    ),

                    // --- БЛОК 1.5: WINDOWS DESKTOP (ВИДЕН ТОЛЬКО НА WINDOWS) ---
                    if (!kIsWeb && Platform.isWindows) ...[
                      const SizedBox(height: 6),
                      _buildSectionHeader('WINDOWS DESKTOP', isDark),
                      Card(
                        color: c.surface,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.radiusCard),
                          side: BorderSide(color: c.border, width: 1),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6.0),
                          child: Column(
                            children: [
                              ValueListenableBuilder<bool>(
                                valueListenable:
                                    windowsDesktopService.autostartEnabled,
                                builder: (_, enabled, __) => SwitchListTile(
                                  secondary: Icon(Icons.power_settings_new,
                                      color: c.accentText),
                                  title: Text(
                                    'Запускать вместе с Windows',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                  subtitle: Text(
                                    'Автозапуск при входе в систему (без прав администратора)',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  value: enabled,
                                  onChanged: (val) async {
                                    final ok = await windowsDesktopService
                                        .setAutostartEnabled(val);
                                    if (!ok && mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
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
                              Divider(indent: 16, endIndent: 16, color: c.border),
                              ValueListenableBuilder<bool>(
                                valueListenable:
                                    windowsDesktopService.startMinimized,
                                builder: (_, minimized, __) => SwitchListTile(
                                  secondary: Icon(Icons.minimize_rounded,
                                      color: c.accentText),
                                  title: Text(
                                    'Запускать свёрнутым в трей',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                  subtitle: Text(
                                    'При автозапуске CRM стартует тихо в системном трее (--minimized)',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  value: minimized,
                                  onChanged: (val) => windowsDesktopService
                                      .setStartMinimized(val),
                                ),
                              ),
                              Divider(indent: 16, endIndent: 16, color: c.border),
                              ValueListenableBuilder<bool>(
                                valueListenable:
                                    windowsDesktopService.notificationsEnabled,
                                builder: (_, notifOn, __) => SwitchListTile(
                                  secondary: Icon(
                                    Icons.notifications_active_outlined,
                                    color: c.accentText,
                                  ),
                                  title: Text(
                                    'Показывать Windows-уведомления',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                  subtitle: Text(
                                    'Новые заказы, магазин, чаты и напоминания (в т.ч. из трея)',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  value: notifOn,
                                  onChanged: (val) => windowsDesktopService
                                      .setNotificationsEnabled(val),
                                ),
                              ),
                              Divider(indent: 16, endIndent: 16, color: c.border),
                              ValueListenableBuilder<bool>(
                                valueListenable:
                                    windowsDesktopService.notificationsSound,
                                builder: (_, soundOn, __) => Column(
                                  children: [
                                    SwitchListTile(
                                      secondary: Icon(
                                        soundOn
                                            ? Icons.volume_up_outlined
                                            : Icons.volume_off_outlined,
                                        color: c.accentText,
                                      ),
                                      title: Text(
                                        'Звук уведомлений',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      subtitle: Text(
                                        'Собственные .wav-мелодии (независимо от системного звука Windows)',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                      value: soundOn,
                                      onChanged: (val) => windowsDesktopService
                                          .setNotificationsSound(val),
                                    ),
                                    Opacity(
                                      opacity: soundOn ? 1.0 : 0.45,
                                      child: Column(
                                        children: [
                                          _buildWindowsSoundSelector(
                                            isDark: isDark,
                                            title: 'Звук для заказов',
                                            icon: Icons.shopping_bag_outlined,
                                            iconColor: c.accentText,
                                            soundIdNotifier:
                                                windowsDesktopService
                                                    .orderSoundId,
                                            customPathNotifier:
                                                windowsDesktopService
                                                    .customOrderSoundPath,
                                            forOrder: true,
                                            onPreview: () =>
                                                windowsDesktopService
                                                    .previewOrderSound(),
                                          ),
                                          _buildWindowsSoundSelector(
                                            isDark: isDark,
                                            title: 'Звук для чатов и сообщений',
                                            icon: Icons.chat_bubble_outline,
                                            iconColor: c.accentText,
                                            soundIdNotifier:
                                                windowsDesktopService
                                                    .chatSoundId,
                                            customPathNotifier:
                                                windowsDesktopService
                                                    .customChatSoundPath,
                                            forOrder: false,
                                            onPreview: () =>
                                                windowsDesktopService
                                                    .previewChatSound(),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 4, 16, 10),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    onPressed: () => windowsDesktopService
                                        .showTestNotification(),
                                    icon: const Icon(
                                        Icons.notifications_none_rounded),
                                    label: const Text('Проверить уведомление'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],

                // --- ВСЁ ЧТО НИЖЕ — ВИДНО ТОЛЬКО АДМИНУ / ВЛАДЕЛЬЦУ ---
                if (isAdmin) ...[
                  Divider(color: isDark ? Colors.grey[800] : Colors.grey[300]),

                  _buildSectionHeader('КОМАНДА', isDark),
                  ListTile(
                    leading: Icon(Icons.people_alt, color: isDark ? Colors.white54 : Colors.blueGrey),
                    title: Text('Сотрудники и доступы', style: TextStyle(color: isDark ? Colors.white : Colors.black87)),
                    subtitle: Text('Модерация заявок и роли', style: TextStyle(color: isDark ? Colors.white54 : Colors.grey[600])),
                    trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      Navigator.push(context, MaterialPageRoute(builder: (_) => const EmployeesManagementScreen()));
                    },
                  ),
                  Divider(color: isDark ? Colors.grey[800] : Colors.grey[300]),

                  _buildSectionHeader('БАЗА И СПРАВОЧНИКИ', isDark),
                  ListTile(
                    leading: Icon(Icons.category, color: isDark ? Colors.white54 : Colors.blueGrey),
                    title: Text('Категории устройств', style: TextStyle(color: isDark ? Colors.white : Colors.black87)),
                    subtitle: Text('Смартфон, Ноутбук и т.д.', style: TextStyle(color: isDark ? Colors.white54 : Colors.grey[600])),
                    trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      Navigator.push(context, MaterialPageRoute(builder: (_) => const CategoriesManagementScreen()));
                    },
                  ),
                  Divider(color: isDark ? Colors.grey[800] : Colors.grey[300]),

                  ListTile(
                    leading: Icon(Icons.monetization_on, color: isDark ? Colors.white54 : Colors.blueGrey),
                    title: Text('Прайс-лист услуг', style: TextStyle(color: isDark ? Colors.white : Colors.black87)),
                    subtitle: Text('Редактирование цен на услуги', style: TextStyle(color: isDark ? Colors.white54 : Colors.grey[600])),
                    trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      Navigator.push(context, MaterialPageRoute(builder: (_) => const CatalogEditorScreen()));
                    },
                  ),
                  Divider(color: isDark ? Colors.grey[800] : Colors.grey[300]),

                  ListTile(
                    leading: Icon(Icons.forum, color: isDark ? Colors.white54 : Colors.blueGrey),
                    title: Text('Модерация отзывов', style: TextStyle(color: isDark ? Colors.white : Colors.black87)),
                    subtitle: Text('Проверка и публикация оценок клиентов', style: TextStyle(color: isDark ? Colors.white54 : Colors.grey[600])),
                    trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      Navigator.push(context, MaterialPageRoute(builder: (_) => const ReviewsManagementScreen()));
                    },
                  ),
                  Divider(color: isDark ? Colors.grey[800] : Colors.grey[300]),

                  _buildSectionHeader('УПРАВЛЕНИЕ УВЕДОМЛЕНИЯМИ', isDark),
                  Card(
                    color: c.surface,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                      side: BorderSide(color: c.border, width: 1),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6.0),
                      child: Column(
                        children: [
                          SwitchListTile(
                            title: Text('Согласование ремонта', style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary)),
                            subtitle: Text('Отправка цен и вариантов клиенту', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                            value: _pushOnNegotiation,
                            onChanged: (val) => setState(() => _pushOnNegotiation = val),
                          ),
                          Divider(indent: 16, endIndent: 16, color: c.border),
                          SwitchListTile(
                            title: Text('Начисление бонусов', style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary)),
                            subtitle: Text('Уведомление при начислении или подарке бонусов', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                            value: _pushOnBonus,
                            onChanged: (val) => setState(() => _pushOnBonus = val),
                          ),
                          Divider(indent: 16, endIndent: 16, color: c.border),
                          SwitchListTile(
                            title: Text('Чат поддержки', style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary)),
                            subtitle: Text('Новые сообщения от администратора', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                            value: _pushOnChat,
                            onChanged: (val) => setState(() => _pushOnChat = val),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Divider(color: isDark ? Colors.grey[800] : Colors.grey[300]),

                  _buildSectionHeader('СИСТЕМА ЛОЯЛЬНОСТИ', isDark),
                  Card(
                    elevation: 1,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(color: isDark ? Colors.orange[900]! : Colors.transparent)
                    ),
                    color: isDark ? Colors.orange[900]?.withOpacity(0.2) : Colors.orange[50],
                    child: ListTile(
                      contentPadding: const EdgeInsets.all(12),
                      leading: CircleAvatar(backgroundColor: isDark ? Colors.orange[900] : Colors.orange[200], child: Icon(Icons.card_giftcard, color: isDark ? Colors.white : Colors.deepOrange)),
                      title: Text('Рассылка бонусов клиентам', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: isDark ? Colors.orange[300] : Colors.black87)),
                      subtitle: Text('Индивидуально или массово', style: TextStyle(color: isDark ? Colors.white54 : Colors.grey[700])),
                      trailing: Icon(Icons.arrow_forward_ios, color: isDark ? Colors.orange[300] : Colors.orange),
                      onTap: () {
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const BonusDistributionScreen()));
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  
                  Card(
                    elevation: 1,
                    color: Theme.of(context).cardColor,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(color: isDark ? Colors.grey[800]! : Colors.transparent)
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Автоматические правила', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: isDark ? Colors.white : Colors.black87)),
                          const SizedBox(height: 8),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text('Приветственный бонус', style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary)),
                            subtitle: Text('Начислять новым клиентам при регистрации', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                            value: _isWelcomeBonusEnabled,
                            onChanged: (val) => setState(() => _isWelcomeBonusEnabled = val),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _welcomeController,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: isDark ? Colors.white : Colors.black87),
                            decoration: InputDecoration(
                              labelText: 'Бонус за регистрацию',
                              labelStyle: TextStyle(color: isDark ? Colors.white54 : Colors.grey[700]),
                              prefixIcon: const Icon(Icons.person_add, color: Colors.green), 
                              border: const OutlineInputBorder(),
                              enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: isDark ? Colors.grey[700]! : Colors.grey)),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: isDark ? Colors.grey[850] : Colors.blueGrey[50],
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isDark ? Colors.grey[700]! : Colors.blueGrey.withOpacity(0.2),
                              ),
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
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                          color: isDark ? Colors.white : Colors.black87,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: _maxDiscountPercent == 0
                                            ? Colors.red.withOpacity(0.16)
                                            : (_maxDiscountPercent == 100
                                                ? Colors.green.withOpacity(0.18)
                                                : Colors.blue.withOpacity(0.16)),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        '$_maxDiscountPercent%',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w900,
                                          fontSize: 15,
                                          color: _maxDiscountPercent == 0
                                              ? Colors.red[700]
                                              : (_maxDiscountPercent == 100
                                                  ? Colors.green[700]
                                                  : Colors.blue[700]),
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
                                  activeColor: _maxDiscountPercent == 0
                                      ? Colors.red
                                      : (_maxDiscountPercent == 100
                                          ? Colors.green
                                          : Colors.blue),
                                  onChanged: (val) {
                                    setState(() {
                                      _maxDiscountPercent =
                                          ((val / 5).round() * 5).clamp(0, 100);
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
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12,
                                          color: selected
                                              ? Colors.white
                                              : (isDark ? Colors.white70 : Colors.black87),
                                        ),
                                      ),
                                      selected: selected,
                                      selectedColor: preset == 100
                                          ? Colors.green[700]
                                          : Colors.blue[700],
                                      showCheckmark: false,
                                      onSelected: (_) => setState(
                                        () => _maxDiscountPercent = preset,
                                      ),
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
                                        ? Colors.red[600]
                                        : (_maxDiscountPercent == 100
                                            ? Colors.green[700]
                                            : (isDark ? Colors.white70 : Colors.blueGrey[700])),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _punchCycleController,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: isDark ? Colors.white : Colors.black87),
                            decoration: InputDecoration(
                              labelText: 'Цикл карты заправок (каждая N-я заправка бесплатно)',
                              helperText: 'По умолчанию: 5 (каждая 5-я заправка картриджа бесплатно)',
                              labelStyle: TextStyle(color: isDark ? Colors.white54 : Colors.grey[700]),
                              prefixIcon: const Icon(Icons.print, color: Colors.orange),
                              border: const OutlineInputBorder(),
                              enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: isDark ? Colors.grey[700]! : Colors.grey)),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Builder(
                            builder: (_) {
                              final int len = _inviteSmsTemplateController.text.length;
                              final int smsParts = len == 0 ? 1 : (len <= 70 ? 1 : ((len - 1) ~/ 67) + 1);
                              return TextField(
                                controller: _inviteSmsTemplateController,
                                minLines: 2,
                                maxLines: 4,
                                onChanged: (_) => setState(() {}),
                                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
                                decoration: InputDecoration(
                                  labelText: 'Текст СМС-приглашения (при переводе бонусов)',
                                  helperText:
                                      'Используйте {amount} — вместо него подставится сумма бонусов. 1 СМС на кириллице = до 70 символов',
                                  helperMaxLines: 3,
                                  counterText: 'Символов: $len (≈ $smsParts СМС)',
                                  counterStyle: TextStyle(
                                    color: len > 70
                                        ? Colors.orange[700]
                                        : (isDark ? Colors.white54 : Colors.grey[600]),
                                    fontWeight: len > 70 ? FontWeight.bold : FontWeight.normal,
                                  ),
                                  labelStyle: TextStyle(color: isDark ? Colors.white54 : Colors.grey[700]),
                                  prefixIcon: const Icon(Icons.sms_outlined, color: Colors.teal),
                                  border: const OutlineInputBorder(),
                                  enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: isDark ? Colors.grey[700]! : Colors.grey)),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  _buildSectionHeader('РЕКВИЗИТЫ ДЛЯ PDF-ДОКУМЕНТОВ', isDark),
                  Card(
                    color: c.surface,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                      side: BorderSide(color: c.border, width: 1),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Данные шапки актов и товарных чеков (A4)',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: c.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Подпись и печать (М.П.) ставятся вручную после печати — сканы загружать не требуется.',
                            style: TextStyle(
                              fontSize: 12,
                              color: c.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 14),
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
                              labelText: 'Доп. реквизиты (ИНН, р/с — для юрлиц)',
                              hintText: 'Оставьте пустым, если не нужно печатать в PDF',
                              alignLabelWithHint: true,
                              prefixIcon: Icon(Icons.description_outlined),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),

                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 24),
                      child: SizedBox(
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
                              : const Icon(Icons.save_outlined, color: Colors.white),
                          label: Text(
                            _isSaving ? 'Сохранение...' : 'Сохранить все настройки',
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
    );
  }
}
