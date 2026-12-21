import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/media_service.dart';
import '../utils/debt_helper.dart';
import '../utils/store_helper.dart';
import '../widgets/drive_media_widgets.dart';
import 'shop_categories_screen.dart';

class StoreManagementScreen extends StatefulWidget {
  const StoreManagementScreen({super.key});

  @override
  State<StoreManagementScreen> createState() => _StoreManagementScreenState();
}

class _StoreManagementScreenState extends State<StoreManagementScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _conditionFilter = 'Все'; // 'Все' | 'Новый' | 'Б/У'
  String? _selectedCategoryId;

  bool _canManageStore = false;
  bool _isLoadingRole = true;

  @override
  void initState() {
    super.initState();
    _loadEmployeeRole();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadEmployeeRole() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = prefs.getString('employee_phone') ?? 'admin';
      String role = phone == 'admin' ? 'admin' : 'Сотрудник';
      List<dynamic> perms = [];

      if (phone != 'admin') {
        final empDoc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (empDoc.exists && empDoc.data() != null) {
          role = (empDoc.data()!['role'] ?? 'Сотрудник').toString();
          perms = (empDoc.data()!['permissions'] as List<dynamic>?) ?? [];
        }
      }

      if (mounted) {
        setState(() {
          _canManageStore = canManageOrdersAndDebts(role, perms);
          _isLoadingRole = false;
        });
      }
    } catch (e) {
      debugPrint('Ошибка загрузки прав для магазина: $e');
      if (mounted) {
        setState(() => _isLoadingRole = false);
      }
    }
  }

  Future<bool> _ensureCameraPermission() async {
    var status = await Permission.camera.status;
    if (!status.isGranted) {
      status = await Permission.camera.request();
    }
    if (status.isGranted) return true;

    if (!mounted) return false;
    if (status.isPermanentlyDenied) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
              'Доступ к камере заблокирован. Откройте настройки приложения.'),
          backgroundColor: Colors.red[700],
          action: SnackBarAction(
            label: 'НАСТРОЙКИ',
            textColor: Colors.white,
            onPressed: () => openAppSettings(),
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'Нет доступа к камере! Разрешите доступ для сканирования.'),
          backgroundColor: Colors.red,
        ),
      );
    }
    return false;
  }

  Future<void> _scanBarcodeForSearch() async {
    if (kIsWeb || Platform.isWindows) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Сканер камеры доступен только на Android. На ПК введите штрихкод в строку поиска или используйте USB-сканер.'),
          ),
        );
      }
      return;
    }
    final hasPermission = await _ensureCameraPermission();
    if (!hasPermission || !mounted) return;

    final result = await Navigator.push(
      context,
      MaterialPageRoute(
          builder: (context) => const SimpleBarcodeScannerPage()),
    );

    if (result != null && result is String && result.isNotEmpty) {
      setState(() {
        _searchController.text = result;
        _searchQuery = result.toLowerCase();
      });
    }
  }

  void _openProductForm({
    DocumentSnapshot? existingDoc,
    required List<QueryDocumentSnapshot> categories,
    required List<String> knownSuppliers,
  }) {
    if (!_canManageStore) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _ProductEditorSheet(
        existingDoc: existingDoc,
        categories: categories,
        knownSuppliers: knownSuppliers,
        ensureCameraPermission: _ensureCameraPermission,
      ),
    );
  }

  Future<void> _confirmDeleteProduct(DocumentSnapshot doc) async {
    if (!_canManageStore) return;
    final data = doc.data() as Map<String, dynamic>;
    final name = (data['name'] ?? 'товар').toString();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Удалить товар?',
          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red),
        ),
        content: Text(
          'Вы уверены, что хотите безвозвратно удалить «$name» из магазина?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm != true) return;
    try {
      await FirebaseFirestore.instance
          .collection('products')
          .doc(doc.id)
          .delete();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Товар «$name» удалён'),
            backgroundColor: Colors.orange[800],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка удаления: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  int _compareCategories(QueryDocumentSnapshot a, QueryDocumentSnapshot b) {
    final aMap = a.data() as Map<String, dynamic>;
    final bMap = b.data() as Map<String, dynamic>;
    final aSort = ((aMap['sort_order'] ?? 0) as num).toInt();
    final bSort = ((bMap['sort_order'] ?? 0) as num).toInt();
    if (aSort != bSort) return aSort.compareTo(bSort);
    return (aMap['name'] ?? '')
        .toString()
        .toLowerCase()
        .compareTo((bMap['name'] ?? '').toString().toLowerCase());
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return StreamBuilder<QuerySnapshot>(
      stream:
          FirebaseFirestore.instance.collection('shop_categories').snapshots(),
      builder: (context, catSnap) {
        final allCategories = (catSnap.data?.docs.toList() ?? [])
          ..sort(_compareCategories);
        final Map<String, String> catNameById = {
          for (final c in allCategories)
            c.id: ((c.data() as Map<String, dynamic>)['name'] ?? '').toString(),
        };
        final Map<String, String?> catParentById = {
          for (final c in allCategories)
            c.id: ((c.data() as Map<String, dynamic>)['parent_id'] ?? '')
                    .toString()
                    .trim()
                    .isNotEmpty
                ? ((c.data() as Map<String, dynamic>)['parent_id']).toString().trim()
                : null,
        };

        return StreamBuilder<QuerySnapshot>(
          stream: FirebaseFirestore.instance.collection('products').snapshots(),
          builder: (context, prodSnap) {
            final allProducts = (prodSnap.data?.docs.toList() ?? [])
              ..sort((a, b) {
                final aTs =
                    (a.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
                final bTs =
                    (b.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
                if (aTs == null && bTs == null) return 0;
                if (aTs == null) return 1;
                if (bTs == null) return -1;
                return bTs.compareTo(aTs);
              });

            // Собираем уникальных поставщиков для автоподсказок
            final knownSuppliersSet = <String>{};
            for (final doc in allProducts) {
              final s =
                  ((doc.data() as Map<String, dynamic>)['supplier'] ?? '')
                      .toString()
                      .trim();
              if (s.isNotEmpty) knownSuppliersSet.add(s);
            }
            final knownSuppliers = knownSuppliersSet.toList()..sort();

            // Фильтрация
            var docs = allProducts;

            if (_conditionFilter != 'Все') {
              docs = docs.where((doc) {
                final data = doc.data() as Map<String, dynamic>;
                final cond = (data['condition'] ?? 'Новый').toString();
                return cond == _conditionFilter;
              }).toList();
            }

            if (_selectedCategoryId != null) {
              docs = docs.where((doc) {
                final data = doc.data() as Map<String, dynamic>;
                final cid = (data['category_id'] ?? '').toString().trim();
                if (cid == _selectedCategoryId) return true;
                // Если выбрана родительская категория — включаем и подкатегории
                if (cid.isNotEmpty && catParentById[cid] == _selectedCategoryId) {
                  return true;
                }
                return false;
              }).toList();
            }

            if (_searchQuery.isNotEmpty) {
              docs = docs.where((doc) {
                final data = doc.data() as Map<String, dynamic>;
                final name = (data['name'] ?? '').toString().toLowerCase();
                final barcode =
                    (data['barcode'] ?? '').toString().toLowerCase();
                final supplier =
                    (data['supplier'] ?? '').toString().toLowerCase();
                final catName =
                    (data['category_name'] ?? '').toString().toLowerCase();
                return name.contains(_searchQuery) ||
                    barcode.contains(_searchQuery) ||
                    supplier.contains(_searchQuery) ||
                    catName.contains(_searchQuery);
              }).toList();
            }

            final rootCategories = allCategories
                .where((c) => catParentById[c.id] == null)
                .toList();

            return Scaffold(
              backgroundColor: Theme.of(context).scaffoldBackgroundColor,
              appBar: AppBar(
                backgroundColor:
                    isDark ? Colors.grey[900] : Colors.blueGrey[900],
                foregroundColor: Colors.white,
                title: const Text('Склад и Витрина',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                actions: [
                  if (_canManageStore)
                    TextButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const ShopCategoriesScreen(),
                          ),
                        );
                      },
                      icon: const Icon(Icons.category_outlined,
                          color: Colors.white, size: 19),
                      label: const Text(
                        'Категории',
                        style: TextStyle(
                            color: Colors.white, fontWeight: FontWeight.bold),
                      ),
                    ),
                ],
              ),
              floatingActionButton: _canManageStore
                  ? FloatingActionButton.extended(
                      onPressed: () => _openProductForm(
                        categories: allCategories,
                        knownSuppliers: knownSuppliers,
                      ),
                      backgroundColor: Colors.blueGrey[800],
                      icon: const Icon(Icons.add_shopping_cart,
                          color: Colors.white),
                      label: const Text('Добавить товар',
                          style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold)),
                    )
                  : null,
              body: Column(
                children: [
                  // Поиск + фильтр Все / Новые / Б/У + категории
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: Theme.of(context).cardColor,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black
                              .withOpacity(isDark ? 0.3 : 0.05),
                          blurRadius: 5,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Column(
                      children: [
                        TextField(
                          controller: _searchController,
                          style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87),
                          onChanged: (val) => setState(
                              () => _searchQuery = val.trim().toLowerCase()),
                          decoration: InputDecoration(
                            hintText:
                                'Поиск по названию, артикулу, поставщику...',
                            hintStyle: TextStyle(
                                color: isDark ? Colors.white54 : Colors.grey),
                            prefixIcon: Icon(Icons.search,
                                color: isDark ? Colors.white54 : Colors.grey),
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_searchQuery.isNotEmpty)
                                  IconButton(
                                    icon: const Icon(Icons.close, size: 18),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _searchQuery = '');
                                    },
                                  ),
                                IconButton(
                                  icon: const Icon(Icons.qr_code_scanner,
                                      color: Colors.blueAccent),
                                  onPressed: _scanBarcodeForSearch,
                                ),
                              ],
                            ),
                            filled: true,
                            fillColor:
                                isDark ? Colors.grey[800] : Colors.grey[100],
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 0),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: ['Все', 'Новый', 'Б/У'].map((cond) {
                            final selected = _conditionFilter == cond;
                            final label =
                                cond == 'Новый' ? 'Новые' : cond;
                            return Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 3),
                                child: ChoiceChip(
                                  label: Center(
                                    child: Text(
                                      label,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12,
                                        color: selected
                                            ? Colors.white
                                            : (isDark
                                                ? Colors.white70
                                                : Colors.black87),
                                      ),
                                    ),
                                  ),
                                  selected: selected,
                                  selectedColor: cond == 'Б/У'
                                      ? Colors.orange[700]
                                      : Colors.blueGrey[800],
                                  backgroundColor: isDark
                                      ? Colors.grey[850]
                                      : Colors.grey[100],
                                  showCheckmark: false,
                                  onSelected: (_) => setState(
                                      () => _conditionFilter = cond),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                        if (rootCategories.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          SizedBox(
                            height: 34,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: FilterChip(
                                    label: const Text('Все категории',
                                        style: TextStyle(fontSize: 12)),
                                    selected: _selectedCategoryId == null,
                                    onSelected: (_) => setState(
                                        () => _selectedCategoryId = null),
                                  ),
                                ),
                                ...rootCategories.map((c) {
                                  final cName = catNameById[c.id] ?? '';
                                  final isSel = _selectedCategoryId == c.id;
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: FilterChip(
                                      label: Text(cName,
                                          style: const TextStyle(fontSize: 12)),
                                      selected: isSel,
                                      onSelected: (_) => setState(() =>
                                          _selectedCategoryId =
                                              isSel ? null : c.id),
                                    ),
                                  );
                                }),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                  if (!_isLoadingRole && !_canManageStore)
                    Container(
                      width: double.infinity,
                      color: Colors.amber.withOpacity(0.15),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 6),
                      child: const Text(
                        'Режим просмотра (изменение товаров доступно Владельцу / Админу / Менеджеру)',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),

                  Expanded(
                    child: prodSnap.connectionState == ConnectionState.waiting
                        ? const Center(child: CircularProgressIndicator())
                        : docs.isEmpty
                            ? Center(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.inventory_2_outlined,
                                        size: 64,
                                        color: isDark
                                            ? Colors.grey[700]
                                            : Colors.blueGrey[200]),
                                    const SizedBox(height: 14),
                                    Text(
                                      allProducts.isEmpty
                                          ? 'Витрина пуста'
                                          : 'Ничего не найдено по фильтру',
                                      style: TextStyle(
                                        color: isDark
                                            ? Colors.grey[400]
                                            : Colors.blueGrey[400],
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : ListView.builder(
                                padding: EdgeInsets.only(
                                  top: 12,
                                  left: 12,
                                  right: 12,
                                  bottom:
                                      MediaQuery.of(context).padding.bottom +
                                          90,
                                ),
                                itemCount: docs.length,
                                itemBuilder: (context, index) {
                                  final doc = docs[index];
                                  final data =
                                      doc.data() as Map<String, dynamic>;
                                  final name =
                                      (data['name'] ?? 'Без названия').toString();
                                  final price = parseStorePrice(data['price']);
                                  final oldPrice =
                                      parseStorePrice(data['old_price']);
                                  final discount =
                                      calcDiscountPercent(price, oldPrice);
                                  final condition =
                                      (data['condition'] ?? 'Новый').toString();
                                  final availability =
                                      ProductAvailability.normalize(data);
                                  final availLabel =
                                      ProductAvailability.label(availability);
                                  final availColor =
                                      ProductAvailability.color(availability);
                                  final isHit = data['is_hit'] == true;
                                  final catId =
                                      (data['category_id'] ?? '').toString();
                                  final catLabel = catNameById[catId] ??
                                      (data['category_name'] ?? '').toString();
                                  final barcode =
                                      (data['barcode'] ?? '').toString().trim();
                                  final supplier =
                                      (data['supplier'] ?? '').toString().trim();
                                  final purchasePrice =
                                      parseStorePrice(data['purchase_price']);

                                  return Card(
                                    elevation: 1,
                                    color: Theme.of(context).cardColor,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      side: BorderSide(
                                        color: isDark
                                            ? Colors.grey[800]!
                                            : Colors.grey.shade200,
                                      ),
                                    ),
                                    margin: const EdgeInsets.only(bottom: 10),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: _canManageStore
                                          ? () => _openProductForm(
                                                existingDoc: doc,
                                                categories: allCategories,
                                                knownSuppliers: knownSuppliers,
                                              )
                                          : null,
                                      child: Padding(
                                        padding: const EdgeInsets.all(10),
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            StoreProductThumb(
                                                data: data, size: 88),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Row(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Expanded(
                                                        child: Text(
                                                          name,
                                                          maxLines: 2,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            fontSize: 15,
                                                            color: isDark
                                                                ? Colors.white
                                                                : Colors
                                                                    .black87,
                                                          ),
                                                        ),
                                                      ),
                                                      if (_canManageStore) ...[
                                                        IconButton(
                                                          padding:
                                                              EdgeInsets.zero,
                                                          constraints:
                                                              const BoxConstraints(
                                                            minWidth: 30,
                                                            minHeight: 30,
                                                          ),
                                                          icon: Icon(
                                                            Icons.edit,
                                                            color: isDark
                                                                ? Colors
                                                                    .blue[300]
                                                                : Colors
                                                                    .blue[600],
                                                            size: 20,
                                                          ),
                                                          onPressed: () =>
                                                              _openProductForm(
                                                            existingDoc: doc,
                                                            categories:
                                                                allCategories,
                                                            knownSuppliers:
                                                                knownSuppliers,
                                                          ),
                                                        ),
                                                        IconButton(
                                                          padding:
                                                              EdgeInsets.zero,
                                                          constraints:
                                                              const BoxConstraints(
                                                            minWidth: 30,
                                                            minHeight: 30,
                                                          ),
                                                          icon: const Icon(
                                                            Icons
                                                                .delete_outline,
                                                            color: Colors.red,
                                                            size: 20,
                                                          ),
                                                          onPressed: () =>
                                                              _confirmDeleteProduct(
                                                                  doc),
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                  const SizedBox(height: 3),
                                                  Wrap(
                                                    spacing: 8,
                                                    crossAxisAlignment:
                                                        WrapCrossAlignment
                                                            .center,
                                                    children: [
                                                      Text(
                                                        '${formatStorePrice(price)} TMT',
                                                        style: const TextStyle(
                                                          fontWeight:
                                                              FontWeight.w900,
                                                          color: Colors.green,
                                                          fontSize: 16,
                                                        ),
                                                      ),
                                                      if (oldPrice > price)
                                                        Text(
                                                          '${formatStorePrice(oldPrice)} TMT',
                                                          style:
                                                              const TextStyle(
                                                            fontSize: 12,
                                                            color: Colors.grey,
                                                            decoration:
                                                                TextDecoration
                                                                    .lineThrough,
                                                          ),
                                                        ),
                                                      if (discount > 0)
                                                        Container(
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                            horizontal: 5,
                                                            vertical: 1,
                                                          ),
                                                          decoration:
                                                              BoxDecoration(
                                                            color: Colors.red,
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        4),
                                                          ),
                                                          child: Text(
                                                            '-$discount%',
                                                            style:
                                                                const TextStyle(
                                                              color:
                                                                  Colors.white,
                                                              fontSize: 10,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                            ),
                                                          ),
                                                        ),
                                                      if (isHit)
                                                        Container(
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                            horizontal: 5,
                                                            vertical: 1,
                                                          ),
                                                          decoration:
                                                              BoxDecoration(
                                                            color: Colors
                                                                .deepOrange,
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        4),
                                                          ),
                                                          child:
                                                              const Text(
                                                            'Хит',
                                                            style: TextStyle(
                                                              color:
                                                                  Colors.white,
                                                              fontSize: 10,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                            ),
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                  const SizedBox(height: 6),
                                                  Wrap(
                                                    spacing: 6,
                                                    runSpacing: 4,
                                                    children: [
                                                      Container(
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                          horizontal: 6,
                                                          vertical: 2,
                                                        ),
                                                        decoration:
                                                            BoxDecoration(
                                                          color: condition ==
                                                                  'Новый'
                                                              ? Colors.blue
                                                                  .withOpacity(
                                                                      0.15)
                                                              : Colors.orange
                                                                  .withOpacity(
                                                                      0.18),
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(4),
                                                        ),
                                                        child: Text(
                                                          condition,
                                                          style: TextStyle(
                                                            fontSize: 10,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            color: condition ==
                                                                    'Новый'
                                                                ? Colors
                                                                    .blue[700]
                                                                : Colors
                                                                    .orange[800],
                                                          ),
                                                        ),
                                                      ),
                                                      Container(
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                          horizontal: 6,
                                                          vertical: 2,
                                                        ),
                                                        decoration:
                                                            BoxDecoration(
                                                          color: availColor
                                                              .withOpacity(
                                                                  0.14),
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(4),
                                                        ),
                                                        child: Text(
                                                          availLabel,
                                                          style: TextStyle(
                                                            fontSize: 10,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            color: availColor,
                                                          ),
                                                        ),
                                                      ),
                                                      if (catLabel.isNotEmpty)
                                                        Container(
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                            horizontal: 6,
                                                            vertical: 2,
                                                          ),
                                                          decoration:
                                                              BoxDecoration(
                                                            color: Colors.grey
                                                                .withOpacity(
                                                                    0.16),
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        4),
                                                          ),
                                                          child: Text(
                                                            catLabel,
                                                            style: TextStyle(
                                                              fontSize: 10,
                                                              color: isDark
                                                                  ? Colors
                                                                      .white70
                                                                  : Colors
                                                                      .blueGrey[
                                                                      700],
                                                            ),
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                  if (barcode.isNotEmpty ||
                                                      supplier.isNotEmpty ||
                                                      purchasePrice > 0) ...[
                                                    const SizedBox(height: 6),
                                                    Text(
                                                      [
                                                        if (barcode.isNotEmpty)
                                                          'Арт: $barcode',
                                                        if (supplier.isNotEmpty)
                                                          'Пост: $supplier',
                                                        if (purchasePrice > 0)
                                                          'Закуп: ${formatStorePrice(purchasePrice)} TMT',
                                                      ].join(' • '),
                                                      maxLines: 2,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        color: isDark
                                                            ? Colors.white60
                                                            : Colors
                                                                .blueGrey[600],
                                                      ),
                                                    ),
                                                  ],
                                                ],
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
              ),
            );
          },
        );
      },
    );
  }
}

// ============================================================================
// ФОРМА ДОБАВЛЕНИЯ И РЕДАКТИРОВАНИЯ ТОВАРА (3 БЛОКА + 1–5 ФОТО GOOGLE DRIVE)
// ============================================================================

class _PhotoEntry {
  final String? driveFileId;
  final File? localFile;

  const _PhotoEntry.drive(this.driveFileId) : localFile = null;
  const _PhotoEntry.local(this.localFile) : driveFileId = null;

  bool get isDrive => driveFileId != null && driveFileId!.isNotEmpty;
}

class _SpecRow {
  final TextEditingController keyCtrl;
  final TextEditingController valueCtrl;

  _SpecRow({String keyText = '', String valueText = ''})
      : keyCtrl = TextEditingController(text: keyText),
        valueCtrl = TextEditingController(text: valueText);

  void dispose() {
    keyCtrl.dispose();
    valueCtrl.dispose();
  }
}

class _ProductEditorSheet extends StatefulWidget {
  final DocumentSnapshot? existingDoc;
  final List<QueryDocumentSnapshot> categories;
  final List<String> knownSuppliers;
  final Future<bool> Function() ensureCameraPermission;

  const _ProductEditorSheet({
    required this.existingDoc,
    required this.categories,
    required this.knownSuppliers,
    required this.ensureCameraPermission,
  });

  @override
  State<_ProductEditorSheet> createState() => _ProductEditorSheetState();
}

class _ProductEditorSheetState extends State<_ProductEditorSheet> {
  static const int _maxPhotos = 5;

  late final TextEditingController _nameCtrl;
  late final TextEditingController _priceCtrl;
  late final TextEditingController _oldPriceCtrl;
  late final TextEditingController _barcodeCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _supplierCtrl;
  late final TextEditingController _purchasePriceCtrl;

  late String _condition;
  late String _availability;
  String? _selectedCategoryId;
  bool _isHit = false;

  final List<_PhotoEntry> _photos = [];
  final List<_SpecRow> _specRows = [];

  bool _isSaving = false;
  String _savingStatus = '';

  @override
  void initState() {
    super.initState();
    final data = widget.existingDoc?.data() as Map<String, dynamic>? ?? {};

    _nameCtrl = TextEditingController(text: (data['name'] ?? '').toString());
    final priceNum = parseStorePrice(data['price']);
    _priceCtrl = TextEditingController(
      text: priceNum > 0 ? formatStorePrice(priceNum) : '',
    );
    final oldPriceNum = parseStorePrice(data['old_price']);
    _oldPriceCtrl = TextEditingController(
      text: oldPriceNum > 0 ? formatStorePrice(oldPriceNum) : '',
    );
    _barcodeCtrl =
        TextEditingController(text: (data['barcode'] ?? '').toString());
    _descCtrl =
        TextEditingController(text: (data['description'] ?? '').toString());
    _supplierCtrl =
        TextEditingController(text: (data['supplier'] ?? '').toString());
    final purchaseNum = parseStorePrice(data['purchase_price']);
    _purchasePriceCtrl = TextEditingController(
      text: purchaseNum > 0 ? formatStorePrice(purchaseNum) : '',
    );

    _condition = (data['condition'] ?? 'Новый').toString() == 'Б/У'
        ? 'Б/У'
        : 'Новый';
    _availability = widget.existingDoc != null
        ? ProductAvailability.normalize(data)
        : ProductAvailability.inStock;
    _isHit = data['is_hit'] == true;

    final rawCatId = (data['category_id'] ?? '').toString().trim();
    if (rawCatId.isNotEmpty &&
        widget.categories.any((c) => c.id == rawCatId)) {
      _selectedCategoryId = rawCatId;
    }

    final driveIds = extractProductDriveIds(data);
    for (final id in driveIds.take(_maxPhotos)) {
      _photos.add(_PhotoEntry.drive(id));
    }

    final specs = extractProductSpecs(data);
    for (final sp in specs) {
      _specRows.add(
        _SpecRow(keyText: sp['key'] ?? '', valueText: sp['value'] ?? ''),
      );
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _priceCtrl.dispose();
    _oldPriceCtrl.dispose();
    _barcodeCtrl.dispose();
    _descCtrl.dispose();
    _supplierCtrl.dispose();
    _purchasePriceCtrl.dispose();
    for (final r in _specRows) {
      r.dispose();
    }
    super.dispose();
  }

  Future<void> _pickPhotos({bool fromCamera = false}) async {
    if (_photos.length >= _maxPhotos) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Можно добавить максимум 5 фотографий')),
      );
      return;
    }

    try {
      final remaining = _maxPhotos - _photos.length;
      final pickedFiles = <File>[];

      if (!kIsWeb && Platform.isWindows) {
        final res = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: remaining > 1,
        );
        if (res != null) {
          for (final pf in res.files.take(remaining)) {
            if (pf.path != null && pf.path!.isNotEmpty) {
              pickedFiles.add(File(pf.path!));
            }
          }
        }
      } else {
        final picker = ImagePicker();
        if (fromCamera) {
          final xFile = await picker.pickImage(
            source: ImageSource.camera,
            imageQuality: 85,
            maxWidth: 1600,
          );
          if (xFile != null) pickedFiles.add(File(xFile.path));
        } else if (remaining > 1) {
          final xFiles = await picker.pickMultiImage(
            imageQuality: 85,
            maxWidth: 1600,
          );
          for (final xf in xFiles.take(remaining)) {
            pickedFiles.add(File(xf.path));
          }
        } else {
          final xFile = await picker.pickImage(
            source: ImageSource.gallery,
            imageQuality: 85,
            maxWidth: 1600,
          );
          if (xFile != null) pickedFiles.add(File(xFile.path));
        }
      }

      if (pickedFiles.isEmpty) return;

      for (final file in pickedFiles) {
        try {
          await MediaService.validateFileSize(file);
          if (mounted && _photos.length < _maxPhotos) {
            setState(() {
              _photos.add(_PhotoEntry.local(file));
            });
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(e.toString().replaceFirst('Exception: ', '')),
                backgroundColor: Colors.red,
              ),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выбора фото: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _openBarcodeScanner() async {
    if (kIsWeb || Platform.isWindows) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'Сканер камеры доступен только на Android. На ПК введите штрихкод вручную или через USB-сканер.'),
        ),
      );
      return;
    }
    final ok = await widget.ensureCameraPermission();
    if (!ok || !mounted) return;

    final result = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SimpleBarcodeScannerPage()),
    );
    if (result != null && result is String && result.isNotEmpty && mounted) {
      setState(() => _barcodeCtrl.text = result);
    }
  }

  List<DropdownMenuItem<String?>> _buildCategoryDropdownItems() {
    final roots = widget.categories.where((c) {
      final pid =
          ((c.data() as Map<String, dynamic>)['parent_id'] ?? '').toString().trim();
      return pid.isEmpty;
    }).toList();

    final items = <DropdownMenuItem<String?>>[
      const DropdownMenuItem<String?>(
        value: null,
        child: Text('— Выберите категорию —'),
      ),
    ];

    for (final root in roots) {
      final rootName =
          ((root.data() as Map<String, dynamic>)['name'] ?? '').toString();
      items.add(
        DropdownMenuItem<String?>(
          value: root.id,
          child: Text(rootName, style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
      );

      final subs = widget.categories.where((c) {
        final pid = ((c.data() as Map<String, dynamic>)['parent_id'] ?? '')
            .toString()
            .trim();
        return pid == root.id;
      }).toList();

      for (final sub in subs) {
        final subName =
            ((sub.data() as Map<String, dynamic>)['name'] ?? '').toString();
        items.add(
          DropdownMenuItem<String?>(
            value: sub.id,
            child: Text('   ↳ $subName'),
          ),
        );
      }
    }
    return items;
  }

  Future<void> _saveProduct() async {
    final name = _nameCtrl.text.trim();
    final price = parseStorePrice(_priceCtrl.text);
    final oldPrice = parseStorePrice(_oldPriceCtrl.text);
    final purchasePrice = parseStorePrice(_purchasePriceCtrl.text);

    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Укажите название товара'),
            backgroundColor: Colors.red),
      );
      return;
    }
    if (price <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Укажите цену больше нуля'),
            backgroundColor: Colors.red),
      );
      return;
    }
    if (_photos.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Добавьте хотя бы 1 фотографию товара'),
            backgroundColor: Colors.red),
      );
      return;
    }
    if (widget.categories.isNotEmpty && _selectedCategoryId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Выберите категорию товара'),
            backgroundColor: Colors.red),
      );
      return;
    }
    if (oldPrice > 0 && oldPrice <= price) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Старая цена должна быть выше текущей (или оставьте пустой)'),
            backgroundColor: Colors.orange),
      );
      return;
    }

    setState(() {
      _isSaving = true;
      _savingStatus = 'Подготовка...';
    });

    try {
      final finalDriveIds = <String>[];
      final newLocalCount = _photos.where((p) => !p.isDrive).length;
      int uploadedCount = 0;

      for (final photo in _photos) {
        if (photo.isDrive) {
          finalDriveIds.add(photo.driveFileId!);
        } else if (photo.localFile != null) {
          uploadedCount++;
          if (mounted) {
            setState(() => _savingStatus =
                'Загрузка фото $uploadedCount из $newLocalCount на Google Диск...');
          }
          final res = await MediaService.uploadFileToDrive(
            file: photo.localFile!,
            folder: 'store',
            waitForResult: true,
          );
          if (res != null && res.fileId.isNotEmpty) {
            finalDriveIds.add(res.fileId);
          }
        }
      }

      if (mounted) {
        setState(() => _savingStatus = 'Сохранение карточки товара...');
      }

      String categoryName = '';
      if (_selectedCategoryId != null) {
        final match = widget.categories
            .where((c) => c.id == _selectedCategoryId)
            .toList();
        if (match.isNotEmpty) {
          categoryName =
              ((match.first.data() as Map<String, dynamic>)['name'] ?? '')
                  .toString();
        }
      }

      final specsList = <Map<String, String>>[];
      for (final row in _specRows) {
        final k = row.keyCtrl.text.trim();
        final v = row.valueCtrl.text.trim();
        if (k.isNotEmpty && v.isNotEmpty) {
          specsList.add({'key': k, 'value': v});
        }
      }

      final int compatStock = _availability == ProductAvailability.outOfStock
          ? 0
          : (widget.existingDoc != null
              ? (((widget.existingDoc!.data() as Map<String, dynamic>)['stock']
                          as num?)
                      ?.toInt() ??
                  1)
              : 1);
      final int safeStock =
          _availability == ProductAvailability.outOfStock ? 0 : (compatStock > 0 ? compatStock : 1);

      final Map<String, dynamic> payload = {
        'name': name,
        'category_id': _selectedCategoryId,
        'category_name': categoryName,
        'price': price,
        'old_price': oldPrice > price ? oldPrice : null,
        'condition': _condition,
        'availability': _availability,
        'is_hit': _isHit,
        'specs': specsList,
        'description': _descCtrl.text.trim(),
        'barcode': _barcodeCtrl.text.trim(),
        'supplier': _supplierCtrl.text.trim(),
        'purchase_price': purchasePrice > 0 ? purchasePrice : null,
        'drive_file_ids': finalDriveIds,
        'drive_file_id': finalDriveIds.isNotEmpty ? finalDriveIds.first : null,
        'stock': safeStock,
        'is_active': true,
        'updated_at': FieldValue.serverTimestamp(),
      };

      if (widget.existingDoc == null) {
        payload['created_at'] = FieldValue.serverTimestamp();
        await FirebaseFirestore.instance.collection('products').add(payload);
      } else {
        await FirebaseFirestore.instance
            .collection('products')
            .doc(widget.existingDoc!.id)
            .update(payload);
      }

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(widget.existingDoc == null
                ? 'Товар опубликован в магазин!'
                : 'Товар обновлён!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка сохранения: ${e.toString().replaceFirst('Exception: ', '')}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _savingStatus = '';
        });
      }
    }
  }

  Widget _buildSectionBox({
    required String title,
    required IconData icon,
    required Color accentColor,
    String? subtitle,
    required List<Widget> children,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, color: accentColor, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? Colors.white54 : Colors.grey[600],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final priceVal = parseStorePrice(_priceCtrl.text);
    final oldPriceVal = parseStorePrice(_oldPriceCtrl.text);
    final discountPct = calcDiscountPercent(priceVal, oldPriceVal);
    final purchaseVal = parseStorePrice(_purchasePriceCtrl.text);
    final marginVal =
        (priceVal > 0 && purchaseVal > 0) ? (priceVal - purchaseVal) : null;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: FractionallySizedBox(
        heightFactor: 0.94,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 44,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[400],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.existingDoc == null
                          ? 'Добавление товара'
                          : 'Редактирование товара',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // === БЛОК 1: ГЛАВНОЕ (ОБЯЗАТЕЛЬНЫЕ ПОЛЯ) ===
                    _buildSectionBox(
                      title: 'Главное (обязательно)',
                      subtitle: 'Фото (1–5 шт.), название, категория, цена, состояние и наличие',
                      icon: Icons.star_outline_rounded,
                      accentColor: Colors.blue[700]!,
                      children: [
                        // Галерея фото 1–5 шт.
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Фотографии (${_photos.length}/$_maxPhotos)',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                                color: isDark ? Colors.white70 : Colors.black87,
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!kIsWeb && !Platform.isWindows)
                                  TextButton.icon(
                                    onPressed: _isSaving ||
                                            _photos.length >= _maxPhotos
                                        ? null
                                        : () => _pickPhotos(fromCamera: true),
                                    icon: const Icon(Icons.camera_alt, size: 16),
                                    label: const Text('Камера',
                                        style: TextStyle(fontSize: 12)),
                                  ),
                                TextButton.icon(
                                  onPressed: _isSaving ||
                                          _photos.length >= _maxPhotos
                                      ? null
                                      : () => _pickPhotos(fromCamera: false),
                                  icon: const Icon(Icons.add_photo_alternate,
                                      size: 18),
                                  label: const Text('Добавить',
                                      style: TextStyle(fontSize: 12)),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (_photos.isEmpty)
                          InkWell(
                            onTap: _isSaving ? null : () => _pickPhotos(),
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              height: 104,
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.grey[850]
                                    : Colors.grey[100],
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: Colors.blueGrey.withOpacity(0.35),
                                ),
                              ),
                              child: const Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.add_a_photo_outlined,
                                      size: 32, color: Colors.blueGrey),
                                  SizedBox(height: 6),
                                  Text(
                                    'Нажмите, чтобы добавить 1–5 фото (Google Диск)',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.blueGrey,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else
                          SizedBox(
                            height: 112,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: _photos.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: 10),
                              itemBuilder: (_, idx) {
                                final item = _photos[idx];
                                final isMain = idx == 0;
                                return Stack(
                                  children: [
                                    Container(
                                      width: 104,
                                      height: 104,
                                      decoration: BoxDecoration(
                                        color: Colors.grey[100],
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: isMain
                                              ? Colors.blue
                                              : Colors.grey.shade300,
                                          width: isMain ? 2 : 1,
                                        ),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: item.isDrive
                                          ? DriveImageWidget(
                                              fileId: item.driveFileId!,
                                              width: 104,
                                              height: 104,
                                              fit: BoxFit.contain,
                                              thumbnail: true,
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              enableFullScreenTap: false,
                                            )
                                          : Image.file(
                                              item.localFile!,
                                              width: 104,
                                              height: 104,
                                              fit: BoxFit.contain,
                                            ),
                                    ),
                                    Positioned(
                                      top: 2,
                                      right: 2,
                                      child: InkWell(
                                        onTap: _isSaving
                                            ? null
                                            : () => setState(
                                                () => _photos.removeAt(idx)),
                                        child: Container(
                                          padding: const EdgeInsets.all(3),
                                          decoration: const BoxDecoration(
                                            color: Colors.black54,
                                            shape: BoxShape.circle,
                                          ),
                                          child: const Icon(Icons.close,
                                              size: 14, color: Colors.white),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 2,
                                      right: 2,
                                      bottom: 2,
                                      child: isMain
                                          ? Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      vertical: 2),
                                              decoration: BoxDecoration(
                                                color: Colors.blue[700]!
                                                    .withOpacity(0.9),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              alignment: Alignment.center,
                                              child: const Text(
                                                'Главное',
                                                style: TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            )
                                          : InkWell(
                                              onTap: _isSaving
                                                  ? null
                                                  : () {
                                                      setState(() {
                                                        final moved =
                                                            _photos.removeAt(idx);
                                                        _photos.insert(0, moved);
                                                      });
                                                    },
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: Colors.black54,
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                alignment: Alignment.center,
                                                child: const Text(
                                                  '★ Главным',
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 10,
                                                  ),
                                                ),
                                              ),
                                            ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                        const SizedBox(height: 14),

                        TextField(
                          controller: _nameCtrl,
                          style: TextStyle(
                            color: isDark ? Colors.white : Colors.black87,
                            fontWeight: FontWeight.bold,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Название товара *',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),

                        if (widget.categories.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.orange.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text(
                              'Категории пока не созданы. Вы можете сохранить товар сейчас и добавить категории через кнопку «Категории» в шапке.',
                              style: TextStyle(fontSize: 12),
                            ),
                          )
                        else
                          DropdownButtonFormField<String?>(
                            value: _selectedCategoryId,
                            isExpanded: true,
                            dropdownColor: Theme.of(context).cardColor,
                            style: TextStyle(
                                color: isDark ? Colors.white : Colors.black87),
                            decoration: const InputDecoration(
                              labelText: 'Категория *',
                              border: OutlineInputBorder(),
                              prefixIcon: Icon(Icons.category_outlined),
                            ),
                            items: _buildCategoryDropdownItems(),
                            onChanged: (val) =>
                                setState(() => _selectedCategoryId = val),
                          ),
                        const SizedBox(height: 12),

                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _priceCtrl,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                onChanged: (_) => setState(() {}),
                                style: TextStyle(
                                    color:
                                        isDark ? Colors.white : Colors.black87,
                                    fontWeight: FontWeight.bold),
                                decoration: const InputDecoration(
                                  labelText: 'Цена (TMT) *',
                                  border: OutlineInputBorder(),
                                  prefixIcon:
                                      Icon(Icons.sell, color: Colors.green),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: DropdownButtonFormField<String>(
                                value: _condition,
                                dropdownColor: Theme.of(context).cardColor,
                                style: TextStyle(
                                    color:
                                        isDark ? Colors.white : Colors.black87),
                                decoration: const InputDecoration(
                                  labelText: 'Состояние *',
                                  border: OutlineInputBorder(),
                                ),
                                items: const [
                                  DropdownMenuItem(
                                      value: 'Новый', child: Text('Новый')),
                                  DropdownMenuItem(
                                      value: 'Б/У', child: Text('Б/У')),
                                ],
                                onChanged: (val) {
                                  if (val != null) {
                                    setState(() => _condition = val);
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),

                        DropdownButtonFormField<String>(
                          value: _availability,
                          dropdownColor: Theme.of(context).cardColor,
                          style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87),
                          decoration: const InputDecoration(
                            labelText: 'Статус наличия *',
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.inventory_2_outlined),
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: ProductAvailability.inStock,
                              child: Text('В наличии'),
                            ),
                            DropdownMenuItem(
                              value: ProductAvailability.onOrder,
                              child: Text('Под заказ'),
                            ),
                            DropdownMenuItem(
                              value: ProductAvailability.outOfStock,
                              child: Text('Нет в наличии'),
                            ),
                          ],
                          onChanged: (val) {
                            if (val != null) {
                              setState(() => _availability = val);
                            }
                          },
                        ),
                      ],
                    ),

                    // === БЛОК 2: ВИТРИНА (НЕОБЯЗАТЕЛЬНЫЕ ПОЛЯ) ===
                    _buildSectionBox(
                      title: 'Витрина (необязательно)',
                      subtitle:
                          'Скидка, Хит, характеристики, описание и артикул',
                      icon: Icons.storefront_outlined,
                      accentColor: Colors.teal,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _oldPriceCtrl,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                onChanged: (_) => setState(() {}),
                                style: TextStyle(
                                    color:
                                        isDark ? Colors.white : Colors.black87),
                                decoration: const InputDecoration(
                                  labelText: 'Старая цена (для скидки)',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            if (discountPct > 0) ...[
                              const SizedBox(width: 10),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 10),
                                decoration: BoxDecoration(
                                  color: Colors.red,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  '-$discountPct%',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 8),

                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Хит / Акция',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: isDark ? Colors.white : Colors.black87,
                            ),
                          ),
                          subtitle: const Text(
                            'Попадёт в горизонтальную полку «🔥 Хиты и скидки»',
                            style: TextStyle(fontSize: 12),
                          ),
                          activeColor: Colors.deepOrange,
                          value: _isHit,
                          onChanged: (val) => setState(() => _isHit = val),
                        ),
                        const Divider(height: 16),

                        // Динамические характеристики
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Характеристики (Параметр — Значение)',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                                color: isDark ? Colors.white70 : Colors.black87,
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () =>
                                  setState(() => _specRows.add(_SpecRow())),
                              icon: const Icon(Icons.add, size: 18),
                              label: const Text('Добавить строку'),
                            ),
                          ],
                        ),
                        if (_specRows.isEmpty)
                          Text(
                            'Например: Цвет — Чёрный, Память — 256 ГБ, Гарантия — 6 мес.',
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark ? Colors.white54 : Colors.grey[600],
                            ),
                          ),
                        ..._specRows.asMap().entries.map((entry) {
                          final idx = entry.key;
                          final row = entry.value;
                          return Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: row.keyCtrl,
                                    style: TextStyle(
                                        fontSize: 13,
                                        color: isDark
                                            ? Colors.white
                                            : Colors.black87),
                                    decoration: const InputDecoration(
                                      labelText: 'Параметр',
                                      isDense: true,
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: row.valueCtrl,
                                    style: TextStyle(
                                        fontSize: 13,
                                        color: isDark
                                            ? Colors.white
                                            : Colors.black87),
                                    decoration: const InputDecoration(
                                      labelText: 'Значение',
                                      isDense: true,
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.remove_circle_outline,
                                      color: Colors.redAccent, size: 20),
                                  onPressed: () {
                                    setState(() {
                                      final removed = _specRows.removeAt(idx);
                                      removed.dispose();
                                    });
                                  },
                                ),
                              ],
                            ),
                          );
                        }),
                        const SizedBox(height: 14),

                        TextField(
                          controller: _descCtrl,
                          maxLines: 3,
                          style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87),
                          decoration: const InputDecoration(
                            labelText: 'Описание товара',
                            alignLabelWithHint: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),

                        TextField(
                          controller: _barcodeCtrl,
                          style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87),
                          decoration: InputDecoration(
                            labelText: 'Артикул / Штрих-код',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: 'Сканировать штрих-код',
                              icon: const Icon(Icons.qr_code_scanner,
                                  color: Colors.blue),
                              onPressed: _openBarcodeScanner,
                            ),
                          ),
                        ),
                      ],
                    ),

                    // === БЛОК 3: ТОЛЬКО ДЛЯ СОТРУДНИКОВ (СКРЫТО ОТ КЛИЕНТА!) ===
                    _buildSectionBox(
                      title: 'Только для сотрудников',
                      subtitle:
                          'Строго скрыто от клиентов в приложении mservice-app',
                      icon: Icons.lock_outline,
                      accentColor: Colors.deepOrange,
                      children: [
                        TextField(
                          controller: _supplierCtrl,
                          style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87),
                          decoration: const InputDecoration(
                            labelText: 'Поставщик',
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.local_shipping_outlined),
                          ),
                        ),
                        if (widget.knownSuppliers.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: widget.knownSuppliers.take(10).map((sup) {
                              return ActionChip(
                                label: Text(sup,
                                    style: const TextStyle(fontSize: 11)),
                                onPressed: () =>
                                    setState(() => _supplierCtrl.text = sup),
                              );
                            }).toList(),
                          ),
                        ],
                        const SizedBox(height: 12),
                        TextField(
                          controller: _purchasePriceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          onChanged: (_) => setState(() {}),
                          style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87),
                          decoration: InputDecoration(
                            labelText: 'Закупочная цена (TMT)',
                            border: const OutlineInputBorder(),
                            prefixIcon: const Icon(Icons.account_balance_wallet,
                                color: Colors.deepOrange),
                            helperText: marginVal != null
                                ? 'Ориентировочная маржа: ${marginVal >= 0 ? '+' : ''}${formatStorePrice(marginVal)} TMT'
                                : null,
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blueGrey[800],
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _isSaving ? null : _saveProduct,
                    child: _isSaving
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 2,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Flexible(
                                child: Text(
                                  _savingStatus.isNotEmpty
                                      ? _savingStatus
                                      : 'Сохранение...',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          )
                        : Text(
                            widget.existingDoc == null
                                ? 'ОПУБЛИКОВАТЬ В МАГАЗИН'
                                : 'СОХРАНИТЬ ИЗМЕНЕНИЯ',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.1,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================================
// ПРОСМОТР И РЕДАКТИРОВАНИЕ ТОВАРА ИЗ КАРТОЧКИ ЗАКАЗА CRM (ПО product_id / АРТИКУЛУ / НАЗВАНИЮ)
// ============================================================================

/// Открывает карточку товара магазина прямо из «Состава заказа» в CRM.
/// Ищет документ в `products` по [productId], с fallback по [barcode] или [fallbackName].
/// Показывает фото, артикул, цену, поставщика, закупочную цену и кнопку «Редактировать» (если [canEdit]).
Future<void> openStoreProductFromOrder({
  required BuildContext context,
  String? productId,
  String? barcode,
  String? fallbackName,
  Map<String, dynamic>? itemSnapshot,
  required bool canEdit,
}) async {
  final db = FirebaseFirestore.instance;
  DocumentSnapshot? foundDoc;

  try {
    final pid = (productId ?? '').trim();
    if (pid.isNotEmpty) {
      final direct = await db.collection('products').doc(pid).get();
      if (direct.exists) foundDoc = direct;
    }

    if (foundDoc == null) {
      final bc = (barcode ?? '').trim();
      if (bc.isNotEmpty) {
        final q = await db
            .collection('products')
            .where('barcode', isEqualTo: bc)
            .limit(1)
            .get();
        if (q.docs.isNotEmpty) foundDoc = q.docs.first;
      }
    }

    if (foundDoc == null) {
      final fn = (fallbackName ?? '').trim().toLowerCase();
      if (fn.isNotEmpty) {
        final all = await db.collection('products').get();
        for (final doc in all.docs) {
          final n = (doc.data()['name'] ?? '').toString().trim().toLowerCase();
          if (n == fn) {
            foundDoc = doc;
            break;
          }
        }
      }
    }
  } catch (e) {
    debugPrint('Ошибка поиска товара из заказа: $e');
  }

  if (!context.mounted) return;

  final Map<String, dynamic> displayData = foundDoc != null && foundDoc.data() != null
      ? Map<String, dynamic>.from(foundDoc.data() as Map<String, dynamic>)
      : Map<String, dynamic>.from(itemSnapshot ?? {});

  final isDark = Theme.of(context).brightness == Brightness.dark;
  final name = (displayData['name'] ?? fallbackName ?? 'Товар').toString();
  final price = parseStorePrice(displayData['price']);
  final oldPrice = parseStorePrice(displayData['old_price']);
  final condition = (displayData['condition'] ?? 'Новый').toString();
  final avail = ProductAvailability.normalize(displayData);
  final availLabel = ProductAvailability.label(avail);
  final availColor = ProductAvailability.color(avail);
  final bc = (displayData['barcode'] ?? barcode ?? '').toString().trim();
  final catName = (displayData['category_name'] ?? '').toString().trim();
  final supplier = (displayData['supplier'] ?? itemSnapshot?['supplier'] ?? '')
      .toString()
      .trim();
  final purchasePrice = parseStorePrice(
      displayData['purchase_price'] ?? itemSnapshot?['purchase_price']);
  final desc = (displayData['description'] ?? '').toString().trim();
  final specs = extractProductSpecs(displayData);

  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey[400],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                StoreProductThumb(data: displayData, size: 96),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          Text(
                            '${formatStorePrice(price)} TMT',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                              color: Colors.green,
                            ),
                          ),
                          if (oldPrice > price)
                            Text(
                              '${formatStorePrice(oldPrice)} TMT',
                              style: const TextStyle(
                                fontSize: 13,
                                color: Colors.grey,
                                decoration: TextDecoration.lineThrough,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: condition == 'Б/У'
                                  ? Colors.orange[800]
                                  : Colors.blue.withOpacity(0.15),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              condition,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: condition == 'Б/У'
                                    ? Colors.white
                                    : Colors.blue[700],
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: availColor.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              availLabel,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: availColor,
                              ),
                            ),
                          ),
                          if (catName.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.grey.withOpacity(0.16),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                catName,
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (foundDoc == null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'Этот товар больше не найден в каталоге магазина (показаны данные на момент заказа).',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
            if (bc.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                'Артикул / Штрих-код: $bc',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white70 : Colors.blueGrey[700],
                ),
              ),
            ],
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.deepOrange.withOpacity(0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.deepOrange.withOpacity(0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.lock_outline,
                          size: 15, color: Colors.deepOrange),
                      SizedBox(width: 6),
                      Text(
                        'Только для сотрудников',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Colors.deepOrange,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Поставщик: ${supplier.isNotEmpty ? supplier : 'не указан'}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Закупочная цена: ${purchasePrice > 0 ? '${formatStorePrice(purchasePrice)} TMT' : 'не указана'}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ],
              ),
            ),
            if (specs.isNotEmpty) ...[
              const SizedBox(height: 12),
              ...specs.map((sp) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(sp['key'] ?? '',
                            style: const TextStyle(
                                fontSize: 12, color: Colors.grey)),
                        Text(sp['value'] ?? '',
                            style: const TextStyle(
                                fontSize: 12, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  )),
            ],
            if (desc.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                desc,
                style: TextStyle(
                  fontSize: 13,
                  color: isDark ? Colors.white70 : Colors.black87,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(sheetCtx),
                    child: const Text('Закрыть'),
                  ),
                ),
                if (foundDoc != null && canEdit) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blueGrey[800],
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () async {
                        Navigator.pop(sheetCtx);
                        final catsSnap =
                            await db.collection('shop_categories').get();
                        final cats = catsSnap.docs.toList()
                          ..sort((a, b) {
                            final asort = ((a.data()['sort_order'] ?? 0) as num).toInt();
                            final bsort = ((b.data()['sort_order'] ?? 0) as num).toInt();
                            if (asort != bsort) return asort.compareTo(bsort);
                            return (a.data()['name'] ?? '')
                                .toString()
                                .toLowerCase()
                                .compareTo(
                                    (b.data()['name'] ?? '').toString().toLowerCase());
                          });
                        final prodsSnap = await db.collection('products').get();
                        final suppliers = <String>{};
                        for (final p in prodsSnap.docs) {
                          final s = (p.data()['supplier'] ?? '').toString().trim();
                          if (s.isNotEmpty) suppliers.add(s);
                        }
                        if (!context.mounted) return;
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          useSafeArea: true,
                          backgroundColor:
                              Theme.of(context).scaffoldBackgroundColor,
                          shape: const RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.vertical(top: Radius.circular(20)),
                          ),
                          builder: (_) => _ProductEditorSheet(
                            existingDoc: foundDoc,
                            categories: cats,
                            knownSuppliers: suppliers.toList()..sort(),
                            ensureCameraPermission: () async {
                              var st = await Permission.camera.status;
                              if (!st.isGranted) {
                                st = await Permission.camera.request();
                              }
                              return st.isGranted;
                            },
                          ),
                        );
                      },
                      icon: const Icon(Icons.edit, size: 18),
                      label: const Text('Редактировать'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

// === ЭКРАН СКАНЕРА (MOBILE_SCANNER 7.x С КОНТРОЛЛЕРОМ И КАСТОМНЫМ ERROR BUILDER) ===
class SimpleBarcodeScannerPage extends StatefulWidget {
  const SimpleBarcodeScannerPage({super.key});

  @override
  State<SimpleBarcodeScannerPage> createState() =>
      _SimpleBarcodeScannerPageState();
}

class _SimpleBarcodeScannerPageState extends State<SimpleBarcodeScannerPage> {
  // autoStart: true по умолчанию — виджет MobileScanner сам запускает камеру 1 раз (без двойного start())
  late final MobileScannerController _controller;
  bool _isScanned = false;
  bool _torchOn = false;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.normal,
      facing: CameraFacing.back,
      torchEnabled: false,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _restartCamera() async {
    try {
      await _controller.stop();
    } catch (_) {}
    try {
      await _controller.start();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Наведите камеру на штрихкод',
            style: TextStyle(fontSize: 16)),
        backgroundColor: Colors.blueGrey[900],
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: Icon(_torchOn ? Icons.flash_on : Icons.flash_off),
            tooltip: 'Фонарик',
            onPressed: () async {
              try {
                await _controller.toggleTorch();
                if (mounted) setState(() => _torchOn = !_torchOn);
              } catch (_) {}
            },
          ),
        ],
      ),
      body: MobileScanner(
        controller: _controller,
        errorBuilder: (BuildContext context, MobileScannerException error) {
          final String codeName = error.errorCode.name;
          final String details =
              error.errorDetails?.message ?? 'Подробности отсутствуют';
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline,
                      color: Colors.redAccent, size: 56),
                  const SizedBox(height: 16),
                  const Text(
                    'Ошибка запуска камеры',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Код: $codeName\n$details',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      ElevatedButton.icon(
                        onPressed: _restartCamera,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Повторить'),
                      ),
                      if (error.errorCode ==
                          MobileScannerErrorCode.permissionDenied)
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white),
                          onPressed: () => openAppSettings(),
                          icon: const Icon(Icons.settings),
                          label: const Text('Настройки'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
        onDetect: (BarcodeCapture capture) {
          if (_isScanned) return;
          final barcodes = capture.barcodes;
          if (barcodes.isNotEmpty && barcodes.first.rawValue != null) {
            final value = barcodes.first.rawValue!;
            _isScanned = true;
            _controller.stop();
            Navigator.pop(context, value);
          }
        },
      ),
    );
  }
}
