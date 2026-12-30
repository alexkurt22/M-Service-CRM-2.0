import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import '../utils/client_address_helper.dart';
import '../utils/map_url_helper.dart';
import '../utils/order_number_helper.dart';
import '../utils/phone_helper.dart';
import 'map_picker_screen.dart';

class OfflineOrderScreen extends StatefulWidget {
  const OfflineOrderScreen({super.key});

  @override
  State<OfflineOrderScreen> createState() => _OfflineOrderScreenState();
}

class _OfflineOrderScreenState extends State<OfflineOrderScreen> {
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _addressController = TextEditingController();
  final TextEditingController _addressMapUrlController = TextEditingController();
  final TextEditingController _issueController = TextEditingController();

  static const String _fallbackDefaultCategory = 'Компьютерная техника';

  bool _isLoading = false;
  bool _showCategories = false;
  String _defaultCategoryName = _fallbackDefaultCategory;
  List<String> _categories = [_fallbackDefaultCategory];
  Map<String, List<String>> _subCategoriesByDir = {};
  String _selectedCategory = _fallbackDefaultCategory;
  String? _selectedSubCategory;

  // Переменные для умного поиска клиента по номеру
  List<DocumentSnapshot> _suggestedClients = [];
  bool _isSearchingClient = false;
  bool _isClientSelectedFromDb = false;

  // Сохранённые адреса выбранного клиента
  List<ClientAddress> _selectedClientAddresses = [];
  String? _selectedAddressId; // null = ввод нового адреса вручную

  @override
  void initState() {
    super.initState();
    _loadCategories();
  }

  Future<void> _loadCategories() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc('categories_v2')
          .get();
      if (!doc.exists || doc.data() == null || !mounted) return;

      final raw = doc.data()!;
      final bool showCats = raw['show_categories'] == true;
      final String rawDefault =
          (raw['default_category'] ?? '').toString().trim();
      final String resolvedDefault =
          rawDefault.isNotEmpty ? rawDefault : _fallbackDefaultCategory;

      final Map<String, List<String>> parsed = {};
      raw.forEach((key, value) {
        final cleanKey = key.trim();
        if (cleanKey.isNotEmpty &&
            cleanKey != 'show_categories' &&
            cleanKey != 'default_category' &&
            value is List) {
          final subs = value
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList()
            ..sort();
          parsed[cleanKey] = subs;
        }
      });

      final List<String> dirs = parsed.keys.toList()..sort();
      if (dirs.isEmpty) {
        dirs.add(resolvedDefault);
      } else if (dirs.contains(resolvedDefault)) {
        dirs.remove(resolvedDefault);
        dirs.insert(0, resolvedDefault);
      }

      setState(() {
        _showCategories = showCats;
        _defaultCategoryName = resolvedDefault;
        _categories = dirs;
        _subCategoriesByDir = parsed;
        _selectedCategory =
            dirs.contains(resolvedDefault) ? resolvedDefault : dirs.first;
        _selectedSubCategory = null;
      });
    } catch (_) {
      // При ошибке сети выбор категорий скрыт, используется категория по умолчанию
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    _addressMapUrlController.dispose();
    _issueController.dispose();
    super.dispose();
  }

  // Поиск клиентов по базе на лету при вводе телефона
  Future<void> _onPhoneChanged(String value) async {
    if (_isClientSelectedFromDb) return; 

    final cleanVal = value.trim();
    if (cleanVal.length < 3) {
      setState(() => _suggestedClients = []);
      return;
    }

    setState(() => _isSearchingClient = true);

    try {
      final querySnapshot = await FirebaseFirestore.instance
          .collection('clients')
          .orderBy('phone')
          .startAt(['+993$cleanVal'])
          .endAt(['+993$cleanVal\uf8ff'])
          .limit(5)
          .get();

      if (!mounted) return;
      setState(() {
        _suggestedClients = querySnapshot.docs;
        _isSearchingClient = false;
      });
    } catch (e) {
      if (mounted) setState(() => _isSearchingClient = false);
    }
  }

  // Выбор клиента из подсказок
  void _selectClient(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    final fullPhone = (data['phone'] ?? '').toString();
    final shortPhone =
        fullPhone.startsWith('+993') ? fullPhone.substring(4) : fullPhone;
    final parsedAddresses = parseClientAddresses(data);

    setState(() {
      _phoneController.text = shortPhone;
      _nameController.text = (data['name'] ?? '').toString();
      _selectedClientAddresses = parsedAddresses;
      if (parsedAddresses.isNotEmpty) {
        final first = parsedAddresses.first;
        _selectedAddressId = first.id;
        _addressController.text = first.address;
        _addressMapUrlController.text = first.effectiveMapUrl;
      } else {
        _selectedAddressId = null;
        _addressController.clear();
        _addressMapUrlController.clear();
      }
      _isClientSelectedFromDb = true; // Блокируем поле имени
      _suggestedClients = [];
    });
  }

  Future<void> _submitOrder() async {
    if (!_formKey.currentState!.validate()) return;
    
    setState(() => _isLoading = true);
    
    final finalPhone = normalizeTmPhone(_phoneController.text.trim());
    if (finalPhone == null) {
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Неверный номер телефона'), backgroundColor: Colors.red),
      );
      return;
    }
    String clientName = _nameController.text.trim();
    String clientAddress = _addressController.text.trim();
    String clientAddressMapUrl = _addressMapUrlController.text.trim();
    if (_selectedAddressId != null && _selectedClientAddresses.isNotEmpty) {
      final matched = _selectedClientAddresses
          .where((a) => a.id == _selectedAddressId)
          .toList();
      if (matched.isNotEmpty) {
        clientAddress = matched.first.address.trim();
        clientAddressMapUrl = matched.first.effectiveMapUrl;
      }
    }
    String problemDesc = _issueController.text.trim();

    try {
      final String fallbackCat = _defaultCategoryName.trim().isNotEmpty
          ? _defaultCategoryName.trim()
          : 'Общая заявка';
      final String effectiveCategory =
          _showCategories ? _selectedCategory : fallbackCat;
      final String effectiveDeviceType = (_showCategories &&
              _selectedSubCategory != null &&
              _selectedSubCategory!.isNotEmpty)
          ? '$effectiveCategory • $_selectedSubCategory'
          : effectiveCategory;

      // 1. Создаем сам заказ в транзакции со сквозным order_number и doc_number
      final db = FirebaseFirestore.instance;
      final orderRef = db.collection('orders').doc();
      final counterRef = db.collection('settings').doc('counters');
      final int existingOrdersCount = await countExistingOrders(db);

      await db.runTransaction((tx) async {
        final counterSnap = await tx.get(counterRef);
        final int nextOrderNumber = computeNextOrderNumber(
          counterSnap.data(),
          existingOrdersCount,
        );
        final String docNumber =
            formatOrderDocNumber(nextOrderNumber, DateTime.now());

        tx.set(
          counterRef,
          {
            'order_seq': nextOrderNumber,
            'updated_at': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
        final bool isNoAddress =
            clientAddress.isEmpty && clientAddressMapUrl.isEmpty;
        final parsedCoords = (!isNoAddress && clientAddressMapUrl.isNotEmpty)
            ? parseMapCoordinates(clientAddressMapUrl)
            : null;
        tx.set(orderRef, {
          'order_number': nextOrderNumber,
          'doc_number': docNumber,
          'client_name': clientName,
          'phone': finalPhone,
          'address': isNoAddress ? '' : clientAddress,
          'address_map_url': isNoAddress ? '' : clientAddressMapUrl,
          'lat': isNoAddress ? null : parsedCoords?.lat,
          'lng': isNoAddress ? null : parsedCoords?.lng,
          'no_address': isNoAddress,
          'category': effectiveCategory,
          'device_type': effectiveDeviceType,
          'problem': problemDesc,
          'status': 'new',
          'created_at': FieldValue.serverTimestamp(),
          'source': 'Оффлайн',
          'is_offline': true,
          'has_unread_update': false,
          'has_debt': false,
        });
      });

      // 2. Проверяем, есть ли такой клиент в базе (по doc(phone) и по полю phone)
      // и автосохраняем новый/уточнённый адрес в `addresses` (с защитой от дублей и синхронизацией индекса 0)
      final clientRef =
          FirebaseFirestore.instance.collection('clients').doc(finalPhone);
      final directClient = await clientRef.get();
      if (!directClient.exists) {
        final clientQuery = await FirebaseFirestore.instance
            .collection('clients')
            .where('phone', isEqualTo: finalPhone)
            .limit(1)
            .get();
        if (clientQuery.docs.isEmpty) {
          final initialAddresses = (clientAddress.isNotEmpty ||
                  clientAddressMapUrl.isNotEmpty)
              ? [
                  ClientAddress.create(
                    address: clientAddress,
                    mapUrl: clientAddressMapUrl,
                  ),
                ]
              : const <ClientAddress>[];
          await clientRef.set({
            'name': clientName,
            'phone': finalPhone,
            if (initialAddresses.isNotEmpty)
              ...buildClientAddressesFirestorePayload(initialAddresses),
            'is_approved': true,
            'is_offline': true,
            'created_at': FieldValue.serverTimestamp(),
            'source': 'Оффлайн',
          }, SetOptions(merge: true));
        } else if (clientAddress.isNotEmpty ||
            clientAddressMapUrl.isNotEmpty) {
          await upsertAddressInClientProfile(
            db: FirebaseFirestore.instance,
            rawPhone: finalPhone,
            address: clientAddress,
            mapUrl: clientAddressMapUrl,
          );
        }
      } else if (clientAddress.isNotEmpty || clientAddressMapUrl.isNotEmpty) {
        await upsertAddressInClientProfile(
          db: FirebaseFirestore.instance,
          rawPhone: finalPhone,
          address: clientAddress,
          mapUrl: clientAddressMapUrl,
        );
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Оффлайн-заказ успешно создан!'), backgroundColor: Colors.green),
        );
        Navigator.pop(context); 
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

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Новый оффлайн-заказ'),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.form,
        child: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              top: false,
              child: SingleChildScrollView(
              padding: EdgeInsets.only(
                left: 16.0,
                right: 16.0,
                top: 16.0,
                bottom: MediaQuery.of(context).padding.bottom + 24.0, 
              ),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // --- 1. НОМЕР ТЕЛЕФОНА ---
                    TextFormField(
                      controller: _phoneController,
                      keyboardType: TextInputType.phone,
                      maxLength: 8,
                      style: TextStyle(color: context.appColors.textPrimary),
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly, 
                        TextInputFormatter.withFunction((oldValue, newValue) {
                          String text = newValue.text;
                          if (text.startsWith('993') && text.length > 3) {
                            text = text.substring(3);
                          } else if (text.startsWith('8') && text.length > 1) {
                            text = text.substring(1);
                          }
                          if (text.length > 8) {
                            text = text.substring(text.length - 8);
                          }
                          return TextEditingValue(
                            text: text,
                            selection: TextSelection.collapsed(offset: text.length),
                          );
                        }),
                      ],
                      decoration: InputDecoration(
                        labelText: 'Номер телефона',
                        prefixText: '+993 ', 
                        prefixStyle: TextStyle(fontSize: 16, color: context.appColors.textPrimary, fontWeight: FontWeight.bold),
                        prefixIcon: Icon(Icons.phone, color: context.appColors.textSecondary),
                        suffixIcon: _isClientSelectedFromDb 
                            ? IconButton(
                                icon: const Icon(Icons.clear, color: Colors.red),
                                onPressed: () {
                                  setState(() {
                                    _isClientSelectedFromDb = false;
                                    _selectedClientAddresses = [];
                                    _selectedAddressId = null;
                                    _nameController.clear();
                                    _phoneController.clear();
                                    _addressController.clear();
                                    _addressMapUrlController.clear();
                                  });
                                },
                                tooltip: 'Сбросить выбор клиента',
                              )
                            : (_isSearchingClient ? const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2)) : null),
                        filled: true,
                        counterText: "", 
                      ),
                      onChanged: _onPhoneChanged,
                      validator: (val) {
                        if (val == null || val.isEmpty) return 'Введите номер телефона';
                        if (val.length != 8) return 'Введите ровно 8 цифр (без +993)';
                        if (!isValidTmShortPhone(val)) {
                          return 'Неверный код оператора (доступны: 60–65, 70–72)';
                        }
                        return null;
                      },
                    ),

                    // ВЫПАДАЮЩИЙ СПИСОК ПОДСКАЗОК
                    if (_suggestedClients.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        decoration: BoxDecoration(
                          color: context.appColors.surface,
                          border: Border.all(color: context.appColors.border),
                          borderRadius: BorderRadius.circular(8),
                          boxShadow: [BoxShadow(color: Colors.black.withOpacity(isDark ? 0.3 : 0.05), blurRadius: 4, offset: const Offset(0, 2))],
                        ),
                        child: ListView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: _suggestedClients.length,
                          itemBuilder: (context, index) {
                            final doc = _suggestedClients[index];
                            final data = doc.data() as Map<String, dynamic>;
                            final name = data['name'] ?? 'Без имени';
                            final phone = data['phone'] ?? '';

                            return ListTile(
                              leading: Icon(Icons.person_pin, color: context.appColors.accentText),
                              title: Text(name, style: TextStyle(fontWeight: FontWeight.bold, color: context.appColors.textPrimary)),
                              subtitle: Text(phone, style: TextStyle(color: context.appColors.textSecondary)),
                              trailing: const Text('Выбрать', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                              onTap: () => _selectClient(doc),
                            );
                          },
                        ),
                      ),

                    const SizedBox(height: 16),

                    // --- 2. ИМЯ КЛИЕНТА (БЛОКИРУЕТСЯ, ЕСЛИ ИЗ БАЗЫ) ---
                    TextFormField(
                      controller: _nameController,
                      readOnly: _isClientSelectedFromDb, // Строгая блокировка
                      style: TextStyle(color: context.appColors.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Имя клиента',
                        prefixIcon: Icon(Icons.person, color: context.appColors.textSecondary),
                        filled: true,
                        fillColor: _isClientSelectedFromDb 
                            ? (context.appColors.surfaceSubtle) // Серый фон для заблокированного поля
                            : (context.appColors.surfaceSubtle),
                      ),
                      validator: (val) => val == null || val.isEmpty ? 'Введите имя' : null,
                    ),
                    
                    const SizedBox(height: 16),

                    // --- 2.5. АДРЕС И ТОЧКА НА КАРТЕ (выбор из сохранённых или новый) ---
                    if (_selectedClientAddresses.isNotEmpty) ...[
                      Text(
                        'АДРЕС КЛИЕНТА',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ..._selectedClientAddresses.map((addr) {
                        final bool isSelected = _selectedAddressId == addr.id;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: ClientAddressRow(
                            item: addr,
                            selected: isSelected,
                            leading: Icon(
                              isSelected
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              size: 20,
                              color: isSelected ? c.accent : c.textSecondary,
                            ),
                            onTap: () {
                              setState(() {
                                _selectedAddressId = addr.id;
                                _addressController.text = addr.address;
                                _addressMapUrlController.text =
                                    addr.effectiveMapUrl;
                              });
                            },
                          ),
                        );
                      }),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _selectedAddressId == null
                                ? c.accent
                                : c.accentText,
                            side: BorderSide(
                              color: _selectedAddressId == null
                                  ? c.accent
                                  : c.accent.withOpacity(0.55),
                              width: _selectedAddressId == null ? 1.5 : 1.0,
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () {
                            setState(() {
                              _selectedAddressId = null;
                              _addressController.clear();
                              _addressMapUrlController.clear();
                            });
                          },
                          icon: const Icon(
                            Icons.add_location_alt_outlined,
                            size: 17,
                          ),
                          label: const Text(
                            '+ Ввести новый адрес',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      if (_selectedAddressId == null)
                        const SizedBox(height: 12),
                    ],
                    if (_selectedClientAddresses.isEmpty ||
                        _selectedAddressId == null) ...[
                      TextFormField(
                        controller: _addressController,
                        style: TextStyle(color: context.appColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'Адрес (необязательно)',
                          prefixIcon: Icon(Icons.location_on_outlined,
                              color: context.appColors.textSecondary),
                          filled: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _addressMapUrlController,
                        keyboardType: TextInputType.url,
                        style: TextStyle(color: context.appColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'Google Карты / координаты (необязательно)',
                          hintText:
                              'https://maps.app.goo.gl/... или 37.95, 58.38',
                          prefixIcon: Icon(Icons.map_outlined,
                              color: context.appColors.textSecondary),
                          filled: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: context.appColors.accentText,
                            side: BorderSide(
                              color: context.appColors.accent.withOpacity(0.6),
                            ),
                          ),
                          onPressed: () async {
                            final pickedUrl = await Navigator.push<String>(
                              context,
                              MaterialPageRoute(
                                builder: (_) => MapPickerScreen(
                                  initialMapUrl:
                                      _addressMapUrlController.text.trim(),
                                ),
                              ),
                            );
                            if (pickedUrl != null &&
                                pickedUrl.trim().isNotEmpty &&
                                mounted) {
                              setState(() {
                                _addressMapUrlController.text =
                                    pickedUrl.trim();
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
                      ),
                    ],

                    // --- 2.7. КАТЕГОРИЯ ЗАЯВКИ (только если включено show_categories в settings/categories_v2) ---
                    if (_showCategories) ...[
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        value: _categories.contains(_selectedCategory)
                            ? _selectedCategory
                            : _categories.first,
                        decoration: InputDecoration(
                          labelText: 'Категория заявки',
                          prefixIcon: Icon(Icons.category_outlined,
                              color: context.appColors.textSecondary),
                          filled: true,
                        ),
                        items: _categories
                            .map((cat) => DropdownMenuItem(
                                  value: cat,
                                  child: Text(cat),
                                ))
                            .toList(),
                        onChanged: (val) {
                          if (val == null) return;
                          setState(() {
                            _selectedCategory = val;
                            _selectedSubCategory = null;
                          });
                        },
                      ),
                      if ((_subCategoriesByDir[_selectedCategory] ?? const [])
                          .isNotEmpty) ...[
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String?>(
                          value: (_subCategoriesByDir[_selectedCategory] ??
                                      const [])
                                  .contains(_selectedSubCategory)
                              ? _selectedSubCategory
                              : null,
                          decoration: InputDecoration(
                            labelText: 'Устройство / тип (необязательно)',
                            prefixIcon: Icon(Icons.devices_other_outlined,
                                color: context.appColors.textSecondary),
                            filled: true,
                          ),
                          items: [
                            const DropdownMenuItem<String?>(
                              value: null,
                              child: Text('Не уточнять'),
                            ),
                            ...(_subCategoriesByDir[_selectedCategory] ??
                                    const [])
                                .map((sub) => DropdownMenuItem<String?>(
                                      value: sub,
                                      child: Text(sub),
                                    )),
                          ],
                          onChanged: (val) =>
                              setState(() => _selectedSubCategory = val),
                        ),
                      ],
                    ],

                    const SizedBox(height: 24),

                    // --- 3. ОПИСАНИЕ ---
                    TextFormField(
                      controller: _issueController,
                      maxLines: 5,
                      style: TextStyle(color: context.appColors.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Описание',
                        alignLabelWithHint: true,
                        filled: true,
                      ),
                      validator: (val) => val == null || val.isEmpty ? 'Введите описание' : null,
                    ),

                    const SizedBox(height: 40),
                    
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: context.appColors.accent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _submitOrder,
                      icon: const Icon(Icons.check_circle_outline),
                      label: const Text('ОФОРМИТЬ ЗАКАЗ', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, letterSpacing: 1.0)),
                    ),
                  ],
                ),
              ),
            ),
            ),
      ),
    );
  }
}

