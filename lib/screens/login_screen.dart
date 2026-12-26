import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'dashboard_screen.dart';
import '../services/push_navigation_service.dart';
import '../theme/app_theme.dart';
import '../theme/brand_config.dart';
import '../utils/phone_helper.dart';
import '../widgets/brand_widgets.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _phoneController = TextEditingController();
  final _passController = TextEditingController();
  final _confirmPassController = TextEditingController();
  final _nameController = TextEditingController();

  bool _isRegistering = false;
  bool _isLoading = false;
  bool _isWaitingForApproval = false;
  bool _obscurePassword = true;
  bool _obscureConfirm = true;

  // Лог ошибки БД на случай отладки
  String? _uiCrashLog;

  final String ownerPhone = BrandConfig.primaryPhoneRaw;

  Future<void> _handleAuth() async {
    FocusScope.of(context).unfocus();

    if (!_formKey.currentState!.validate()) return;

    final rawPhone = _phoneController.text.trim();
    final phone = normalizeTmPhone(rawPhone) ?? '+993$rawPhone';

    setState(() {
      _isLoading = true;
      _uiCrashLog = null;
    });

    try {
      final doc = await FirebaseFirestore.instance
          .collection('employees')
          .doc(phone)
          .get()
          .timeout(const Duration(seconds: 15));

      if (_isRegistering) {
        if (_passController.text != _confirmPassController.text) {
          _showSnack('Пароли не совпадают', isError: true);
          setState(() => _isLoading = false);
          return;
        }
        if (doc.exists) {
          _showSnack('Этот номер уже зарегистрирован. Выполните вход.',
              isWarning: true);
          setState(() => _isLoading = false);
          return;
        }

        final String code = (Random().nextInt(900000) + 100000).toString();

        await FirebaseFirestore.instance.collection('employees').doc(phone).set({
          'name': _nameController.text.trim(),
          'phone': phone,
          'password': _passController.text.trim(),
          'is_approved': false,
          'role': 'waiting',
          'verification_code': code,
          'created_at': FieldValue.serverTimestamp(),
        });

        final String smsBody =
            'Регистрация сотрудника ${BrandConfig.name}.\nИмя: ${_nameController.text.trim()}\nКод: $code';
        final Uri smsUri = Uri(
          scheme: 'sms',
          path: ownerPhone,
          query: 'body=${Uri.encodeComponent(smsBody)}',
        );

        if (await canLaunchUrl(smsUri)) {
          await launchUrl(smsUri);
        }

        setState(() {
          _isRegistering = false;
          _isWaitingForApproval = true;
        });
      } else {
        if (!doc.exists) {
          _showSnack('Сотрудник не найден. Подайте заявку на регистрацию.',
              isError: true);
        } else {
          final data = doc.data() as Map<String, dynamic>? ?? {};
          final dbPassword = data['password']?.toString() ?? '';
          final isApproved = data['is_approved'] ?? false;

          if (dbPassword != _passController.text.trim()) {
            _showSnack('Неверный пароль', isError: true);
          } else if (isApproved == false) {
            setState(() => _isWaitingForApproval = true);
          } else {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString('employee_phone', phone);
            unawaited(
              CrmPushNavigationService.instance.syncEmployeeFcmToken(phone),
            );

            if (mounted) {
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(builder: (_) => const DashboardScreen()),
              );
            }
          }
        }
      }
    } catch (e, stackTrace) {
      if (mounted) {
        setState(() {
          _uiCrashLog = 'КРАШ БАЗЫ ДАННЫХ:\n$e\n\n$stackTrace';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _showSnack(String text, {bool isError = false, bool isWarning = false}) {
    if (!mounted) return;
    final c = context.appColors;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: isError
            ? c.danger
            : (isWarning ? c.warning : c.accent),
      ),
    );
  }

  @override
  void dispose() {
    _phoneController.dispose();
    _passController.dispose();
    _confirmPassController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _isWaitingForApproval
                  ? _buildWaitingScreen()
                  : _buildAuthForm(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWaitingScreen() {
    final c = context.appColors;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                color: c.warning.withOpacity(0.14),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(Icons.hourglass_top_rounded,
                  size: 36, color: c.warning),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Заявка на рассмотрении',
            textAlign: TextAlign.center,
            style: AppTheme.displayStyle(fontSize: 21, color: c.textPrimary),
          ),
          const SizedBox(height: 10),
          Text(
            'Ваши данные отправлены Владельцу.\nОжидайте, пока вам назначат права доступа.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: c.textSecondary, height: 1.45),
          ),
          const SizedBox(height: 24),
          AppButton(
            label: 'Вернуться на экран входа',
            variant: AppButtonVariant.outlined,
            onPressed: () => setState(() {
              _isWaitingForApproval = false;
              _isLoading = false;
              _passController.clear();
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildAuthForm() {
    final c = context.appColors;
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Center(child: BrandLogo(height: 92)),
          const SizedBox(height: 12),
          Text(
            'Панель управления CRM',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.6,
              color: c.textSecondary,
            ),
          ),
          const SizedBox(height: 22),

          Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(AppTheme.radiusCard),
              border: Border.all(color: c.border, width: 1),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _isRegistering ? 'Регистрация сотрудника' : 'Вход в CRM',
                  style: AppTheme.displayStyle(
                    fontSize: 19,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(height: 18),

                if (_uiCrashLog != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.danger,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _uiCrashLog!,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],

                if (_isRegistering) ...[
                  TextFormField(
                    controller: _nameController,
                    keyboardType: TextInputType.name,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Ваше имя',
                      prefixIcon: Icon(Icons.person_outline_rounded),
                    ),
                    validator: (val) =>
                        val == null || val.trim().isEmpty ? 'Введите имя' : null,
                  ),
                  const SizedBox(height: 14),
                ],

                TextFormField(
                  controller: _phoneController,
                  keyboardType: TextInputType.number,
                  maxLength: 8,
                  decoration: const InputDecoration(
                    labelText: 'Номер телефона',
                    prefixText: '+993 ',
                    prefixIcon: Icon(Icons.phone_outlined),
                    counterText: '',
                  ),
                  validator: (val) {
                    if (val == null || val.isEmpty) return 'Введите номер';
                    if (val.length != 8) return 'Введите 8 цифр';
                    if (!isValidTmShortPhone(val)) {
                      return 'Неверный код оператора (60–65, 70–72)';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),

                TextFormField(
                  controller: _passController,
                  obscureText: _obscurePassword,
                  decoration: InputDecoration(
                    labelText: 'Пароль',
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 20,
                      ),
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                  validator: (val) =>
                      val == null || val.length < 6 ? 'Минимум 6 символов' : null,
                ),

                if (_isRegistering) ...[
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _confirmPassController,
                    obscureText: _obscureConfirm,
                    decoration: InputDecoration(
                      labelText: 'Подтвердите пароль',
                      prefixIcon: const Icon(Icons.lock_reset_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureConfirm
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                        ),
                        onPressed: () =>
                            setState(() => _obscureConfirm = !_obscureConfirm),
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 22),
                AppButton(
                  label: _isRegistering ? 'Отправить заявку и СМС' : 'Войти',
                  isLoading: _isLoading,
                  onPressed: _handleAuth,
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),
          TextButton(
            onPressed: () => setState(() {
              _isRegistering = !_isRegistering;
              _formKey.currentState?.reset();
              _uiCrashLog = null;
            }),
            child: Text(
              _isRegistering
                  ? 'Уже есть аккаунт? Войти'
                  : 'Нет аккаунта? Подать заявку',
              style: TextStyle(color: c.accentText),
            ),
          ),
        ],
      ),
    );
  }
}
