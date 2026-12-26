import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

class CategoriesManagementScreen extends StatefulWidget {
  const CategoriesManagementScreen({super.key});

  static const String defaultCategoryName = 'Компьютерная техника';
  static const List<String> defaultSubCategories = [
    'Компьютер (ПК)',
    'Ноутбук',
    'Принтер / Картридж',
    'Монитор',
    'Комплектующие',
    'Другое',
  ];

  @override
  State<CategoriesManagementScreen> createState() =>
      _CategoriesManagementScreenState();
}

class _CategoriesManagementScreenState
    extends State<CategoriesManagementScreen> {
  static const String _metaShowCategoriesKey = 'show_categories';
  static const String _metaDefaultCategoryKey = 'default_category';

  // Путь к единому справочнику категорий заявок в Firestore
  late final DocumentReference _categoriesDoc;
  late final Stream<DocumentSnapshot> _categoriesStream;

  @override
  void initState() {
    super.initState();
    _categoriesDoc =
        FirebaseFirestore.instance.collection('settings').doc('categories_v2');
    _categoriesStream = _categoriesDoc.snapshots();
  }

  Future<void> _setShowCategories(bool enabled) async {
    await _categoriesDoc.set(
      {_metaShowCategoriesKey: enabled},
      SetOptions(merge: true),
    );
  }

  Future<void> _setDefaultCategory(String categoryName) async {
    final clean = categoryName.trim();
    if (clean.isEmpty) return;
    await _categoriesDoc.set(
      {_metaDefaultCategoryKey: clean},
      SetOptions(merge: true),
    );
  }

  // --- 1. ДОБАВИТЬ НОВОЕ НАПРАВЛЕНИЕ ---
  Future<void> _addDirection(BuildContext context) async {
    final controller = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Новое направление',
            style: TextStyle(
                fontWeight: FontWeight.bold,
                color: context.appColors.textPrimary)),
        content: TextField(
          controller: controller,
          style: TextStyle(color: context.appColors.textPrimary),
          decoration: const InputDecoration(
            hintText: 'Например: Ремонт принтеров',
          ),
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Отмена',
                  style: TextStyle(color: context.appColors.textSecondary))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: context.appColors.accent,
                foregroundColor: Colors.white),
            onPressed: () async {
              final val = controller.text.trim();
              if (val.isNotEmpty &&
                  val != _metaShowCategoriesKey &&
                  val != _metaDefaultCategoryKey) {
                await _categoriesDoc.set({val: []}, SetOptions(merge: true));
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    Future.delayed(const Duration(milliseconds: 300), controller.dispose);
  }

  // --- 2. ДОБАВИТЬ ПОДКАТЕГОРИЮ В НАПРАВЛЕНИЕ ---
  Future<void> _addSubCategory(BuildContext context, String direction) async {
    final controller = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Новая подкатегория в\n"$direction"',
            style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: context.appColors.textPrimary)),
        content: TextField(
          controller: controller,
          style: TextStyle(color: context.appColors.textPrimary),
          decoration: const InputDecoration(
            hintText: 'Например: Ноутбук',
          ),
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Отмена',
                  style: TextStyle(color: context.appColors.textSecondary))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: context.appColors.accent,
                foregroundColor: Colors.white),
            onPressed: () async {
              final val = controller.text.trim();
              if (val.isNotEmpty) {
                await _categoriesDoc.set({
                  direction: FieldValue.arrayUnion([val])
                }, SetOptions(merge: true));
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    Future.delayed(const Duration(milliseconds: 300), controller.dispose);
  }

  // --- 3. ПЕРЕИМЕНОВАТЬ ПОДКАТЕГОРИЮ ---
  Future<void> _editSubCategory(
      BuildContext context, String direction, String oldName) async {
    final controller = TextEditingController(text: oldName);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Переименовать',
            style: TextStyle(
                fontWeight: FontWeight.bold,
                color: context.appColors.textPrimary)),
        content: TextField(
          controller: controller,
          style: TextStyle(color: context.appColors.textPrimary),
          decoration: const InputDecoration(border: OutlineInputBorder()),
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Отмена',
                  style: TextStyle(color: context.appColors.textSecondary))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: context.appColors.accent,
                foregroundColor: Colors.white),
            onPressed: () async {
              final val = controller.text.trim();
              if (val.isNotEmpty && val != oldName) {
                await _categoriesDoc.update({
                  direction: FieldValue.arrayRemove([oldName])
                });
                await _categoriesDoc.update({
                  direction: FieldValue.arrayUnion([val])
                });
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    Future.delayed(const Duration(milliseconds: 300), controller.dispose);
  }

  // --- 4. УДАЛИТЬ ПОДКАТЕГОРИЮ ---
  Future<void> _removeSubCategory(String direction, String subCategory) async {
    await _categoriesDoc.set({
      direction: FieldValue.arrayRemove([subCategory])
    }, SetOptions(merge: true));
  }

  // --- 5. УДАЛИТЬ ЦЕЛОЕ НАПРАВЛЕНИЕ ---
  Future<void> _removeDirection(String direction) async {
    await _categoriesDoc.update({direction: FieldValue.delete()});
  }

  // --- ЗАГРУЗКА 1 БАЗОВОЙ КАТЕГОРИИ ПО УМОЛЧАНИЮ ---
  Future<void> _loadDefaultBaseCategory() async {
    await _categoriesDoc.set({
      CategoriesManagementScreen.defaultCategoryName:
          CategoriesManagementScreen.defaultSubCategories,
      _metaDefaultCategoryKey: CategoriesManagementScreen.defaultCategoryName,
    }, SetOptions(merge: true));
  }

  Widget _buildCategorySettingsCard(
    BuildContext context, {
    required bool showCategories,
    required String defaultCategory,
    required List<String> availableDirections,
  }) {
    final c = context.appColors;
    final List<String> dropdownItems = <String>[
      ...availableDirections,
    ];
    if (!dropdownItems.contains(defaultCategory)) {
      dropdownItems.insert(0, defaultCategory);
    }
    if (!dropdownItems.contains(CategoriesManagementScreen.defaultCategoryName)) {
      dropdownItems.add(CategoriesManagementScreen.defaultCategoryName);
    }

    return Card(
      elevation: 0,
      color: c.surface,
      margin: const EdgeInsets.only(bottom: 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        side: BorderSide(color: c.border, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              secondary: Icon(
                showCategories
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                color: showCategories ? c.accentText : c.textSecondary,
              ),
              title: Text(
                'Показывать выбор категорий при оформлении заказа',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14.5,
                  color: c.textPrimary,
                ),
              ),
              subtitle: Text(
                showCategories
                    ? 'Клиент и оффлайн-форма выбирают категорию (первой стоит категория по умолчанию)'
                    : 'Выключено: выбор категорий скрыт, в заявку автоматически пишется категория по умолчанию',
                style: TextStyle(fontSize: 12, color: c.textSecondary),
              ),
              value: showCategories,
              onChanged: _setShowCategories,
            ),
            Divider(indent: 14, endIndent: 14, color: c.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
              child: DropdownButtonFormField<String>(
                value: defaultCategory,
                dropdownColor: c.surface,
                style: TextStyle(color: c.textPrimary, fontSize: 14.5),
                decoration: InputDecoration(
                  labelText: 'Категория по умолчанию',
                  helperText:
                      'Используется, когда выбор категорий выключен, и выбирается первой при включённом списке',
                  helperMaxLines: 2,
                  prefixIcon: Icon(Icons.star_outline_rounded, color: c.accentText),
                  filled: true,
                ),
                items: dropdownItems
                    .map(
                      (cat) => DropdownMenuItem<String>(
                        value: cat,
                        child: Text(cat),
                      ),
                    )
                    .toList(),
                onChanged: (val) {
                  if (val != null) _setDefaultCategory(val);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Категории заявок'),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: c.accent,
        foregroundColor: Colors.white,
        onPressed: () => _addDirection(context),
        icon: const Icon(Icons.add),
        label: const Text('Добавить категорию',
            style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.list,
        child: StreamBuilder<DocumentSnapshot>(
          stream: _categoriesStream,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            final Map<String, List<String>> parsed = {};
            bool showCategories = false;
            String defaultCategory =
                CategoriesManagementScreen.defaultCategoryName;

            if (snapshot.hasData &&
                snapshot.data!.exists &&
                snapshot.data!.data() != null) {
              final raw = snapshot.data!.data() as Map<String, dynamic>;
              showCategories = raw[_metaShowCategoriesKey] == true;
              final rawDefault =
                  (raw[_metaDefaultCategoryKey] ?? '').toString().trim();
              if (rawDefault.isNotEmpty) {
                defaultCategory = rawDefault;
              }
              raw.forEach((key, value) {
                final cleanKey = key.trim();
                if (cleanKey.isNotEmpty &&
                    cleanKey != _metaShowCategoriesKey &&
                    cleanKey != _metaDefaultCategoryKey &&
                    value is List) {
                  parsed[cleanKey] = value
                      .map((e) => e.toString().trim())
                      .where((e) => e.isNotEmpty)
                      .toList();
                }
              });
            }

            final directions = parsed.keys.toList()..sort();
            if (directions.contains(defaultCategory)) {
              directions.remove(defaultCategory);
              directions.insert(0, defaultCategory);
            }

            return SafeArea(
              top: false,
              child: ListView(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: MediaQuery.of(context).padding.bottom + 84,
                ),
                children: [
                  _buildCategorySettingsCard(
                    context,
                    showCategories: showCategories,
                    defaultCategory: defaultCategory,
                    availableDirections: directions,
                  ),
                  if (directions.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.computer_outlined,
                              size: 56, color: c.textSecondary),
                          const SizedBox(height: 14),
                          Text(
                            'Список категорий пуст.\nПо умолчанию используется «$defaultCategory».\nВы можете загрузить базовую категорию или добавить свои направления.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 14),
                          ),
                          const SizedBox(height: 20),
                          ElevatedButton.icon(
                            onPressed: _loadDefaultBaseCategory,
                            icon: const Icon(Icons.download_outlined),
                            label: const Text('Загрузить базовую категорию'),
                          ),
                        ],
                      ),
                    )
                  else
                    ...directions.map((dirName) {
                      final subCategories =
                          List<String>.from(parsed[dirName] ?? [])..sort();
                      final bool isDefaultDir = dirName == defaultCategory;

                      return Card(
                        elevation: 0,
                        color: c.surface,
                        margin: const EdgeInsets.only(bottom: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.radiusCard),
                          side: BorderSide(
                            color: isDefaultDir
                                ? c.accent.withOpacity(0.5)
                                : c.border,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: ExpansionTile(
                          backgroundColor: c.surfaceSubtle,
                          leading: Icon(
                            isDefaultDir
                                ? Icons.star_rounded
                                : Icons.category_outlined,
                            color: c.accentText,
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  dirName,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15.5,
                                    color: c.textPrimary,
                                  ),
                                ),
                              ),
                              if (isDefaultDir)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: c.accent.withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    'По умолчанию',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: c.accentText,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          childrenPadding: const EdgeInsets.only(bottom: 8),
                          children: [
                            Divider(height: 1, color: c.border),
                            ...subCategories.map((sub) => ListTile(
                                  contentPadding: const EdgeInsets.only(
                                      left: 32, right: 16),
                                  leading: Icon(
                                      Icons.subdirectory_arrow_right,
                                      size: 20,
                                      color: c.textSecondary),
                                  title: Text(sub,
                                      style: TextStyle(
                                          fontSize: 14,
                                          color: c.textSecondary)),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: Icon(Icons.edit,
                                            color: c.accentText, size: 20),
                                        onPressed: () => _editSubCategory(
                                            context, dirName, sub),
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.delete_outline,
                                            color: c.danger, size: 20),
                                        onPressed: () =>
                                            _removeSubCategory(dirName, sub),
                                      ),
                                    ],
                                  ),
                                )),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 8),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  TextButton.icon(
                                    style: TextButton.styleFrom(
                                        foregroundColor: c.danger),
                                    onPressed: () =>
                                        _removeDirection(dirName),
                                    icon: const Icon(Icons.delete_forever,
                                        size: 18),
                                    label: const Text('Удалить категорию'),
                                  ),
                                  ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: c.surfaceSubtle,
                                      foregroundColor: c.textPrimary,
                                      elevation: 0,
                                    ),
                                    onPressed: () =>
                                        _addSubCategory(context, dirName),
                                    icon: const Icon(Icons.add, size: 18),
                                    label: const Text('Добавить пункт'),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

