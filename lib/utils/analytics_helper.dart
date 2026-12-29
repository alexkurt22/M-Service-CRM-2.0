import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'cash_wallet_helper.dart';
import 'debt_helper.dart';
import 'phone_helper.dart';
import 'store_helper.dart';

/// Базовые константы направлений и категорий аналитики 2.0.
const String kDirectionComputerService = 'Компьютерный сервис';
const String kDirectionStore = 'Магазин';
const String kCategoryCartridgeRefill = 'Заправка картриджей';
const String kUncategorizedLabel = 'Без категории';

/// Короткие русские названия месяцев (индекс 0 = Январь .. 11 = Декабрь).
const List<String> kMonthShortRu = [
  'Янв',
  'Фев',
  'Мар',
  'Апр',
  'Май',
  'Июн',
  'Июл',
  'Авг',
  'Сен',
  'Окт',
  'Ноя',
  'Дек',
];

/// Полные русские названия месяцев (именительный падеж).
const List<String> kMonthFullRu = [
  'Январь',
  'Февраль',
  'Март',
  'Апрель',
  'Май',
  'Июнь',
  'Июль',
  'Август',
  'Сентябрь',
  'Октябрь',
  'Ноябрь',
  'Декабрь',
];

/// Русские названия месяцев в предложном падеже («в январе», «в феврале»...).
const List<String> kMonthInRu = [
  'январе',
  'феврале',
  'марте',
  'апреле',
  'мае',
  'июне',
  'июле',
  'августе',
  'сентябре',
  'октябре',
  'ноябре',
  'декабре',
];

// =============================================================================
// Блок 1: Единый словарь услуг (`settings/analytics_dictionary`) и автодополнение
// =============================================================================

DocumentReference<Map<String, dynamic>> analyticsDictionaryDocRef(
  FirebaseFirestore db,
) =>
    db.collection('settings').doc('analytics_dictionary');

class AnalyticsCategoryEntry {
  final String id;
  final String name;
  final String direction;
  final List<String> phrases;
  final List<String> keywords;

  const AnalyticsCategoryEntry({
    required this.id,
    required this.name,
    required this.direction,
    required this.phrases,
    required this.keywords,
  });

  AnalyticsCategoryEntry copyWith({
    String? id,
    String? name,
    String? direction,
    List<String>? phrases,
    List<String>? keywords,
  }) {
    return AnalyticsCategoryEntry(
      id: id ?? this.id,
      name: name ?? this.name,
      direction: direction ?? this.direction,
      phrases: phrases ?? List<String>.from(this.phrases),
      keywords: keywords ?? List<String>.from(this.keywords),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'direction': direction,
      'phrases': phrases,
      'keywords': keywords,
    };
  }

  factory AnalyticsCategoryEntry.fromMap(Map<String, dynamic> map) {
    final String rawName = (map['name'] ?? '').toString().trim();
    final String rawId = (map['id'] ?? '').toString().trim();
    final String rawDir = (map['direction'] ?? '').toString().trim();
    final List<String> phrases = [];
    if (map['phrases'] is List) {
      for (final p in (map['phrases'] as List)) {
        final s = p?.toString().trim() ?? '';
        if (s.isNotEmpty && !phrases.contains(s)) phrases.add(s);
      }
    }
    final List<String> keywords = [];
    if (map['keywords'] is List) {
      for (final k in (map['keywords'] as List)) {
        final s = k?.toString().trim().toLowerCase() ?? '';
        if (s.isNotEmpty && !keywords.contains(s)) keywords.add(s);
      }
    }
    return AnalyticsCategoryEntry(
      id: rawId.isNotEmpty ? rawId : _slugifyId(rawName),
      name: rawName,
      direction: rawDir.isNotEmpty ? rawDir : kDirectionComputerService,
      phrases: phrases,
      keywords: keywords,
    );
  }
}

String _slugifyId(String input) {
  final cleaned = input.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');
  if (cleaned.isEmpty) {
    return 'cat_${DateTime.now().millisecondsSinceEpoch}';
  }
  return cleaned;
}

class AnalyticsDictionary {
  final List<String> directions;
  final List<AnalyticsCategoryEntry> categories;

  const AnalyticsDictionary({
    required this.directions,
    required this.categories,
  });

  /// Встроенный базовый словарь на русском по умолчанию.
  factory AnalyticsDictionary.defaults() {
    return const AnalyticsDictionary(
      directions: [
        kDirectionComputerService,
        kDirectionStore,
      ],
      categories: [
        AnalyticsCategoryEntry(
          id: 'cartridge_refill',
          name: kCategoryCartridgeRefill,
          direction: kDirectionComputerService,
          phrases: [
            'Заправка картриджа',
            'Заправка и восстановление картриджа',
            'Замена фотобарабана',
            'Замена магнитного вала',
            'Замена ракеля картриджа',
            'Чистка картриджа',
          ],
          keywords: [
            'заправк',
            'картридж',
            'тонер',
            'фотобарабан',
            'фотовал',
            'ракел',
            'магнитн',
          ],
        ),
        AnalyticsCategoryEntry(
          id: 'software_os',
          name: 'ПО и ОС',
          direction: kDirectionComputerService,
          phrases: [
            'Переустановка Windows',
            'Установка Windows и драйверов',
            'Установка пакета Office',
            'Установка антивируса',
            'Установка программ',
            'Удаление вирусов и настройка ОС',
            'Переустановка ПО',
            'Переустановка антивируса',
            'Активация Windows / Office',
          ],
          keywords: [
            'windows',
            'виндовс',
            'винда',
            'office',
            'офис',
            'антивирус',
            'драйвер',
            'вирус',
            'программ',
            'переустановк',
            'установка по',
            'настройка ос',
            'macos',
            'linux',
            'bios',
            'биос',
          ],
        ),
        AnalyticsCategoryEntry(
          id: 'cleaning_maintenance',
          name: 'Чистка и профилактика',
          direction: kDirectionComputerService,
          phrases: [
            'Чистка ноутбука от пыли с заменой термопасты',
            'Чистка ПК от пыли с заменой термопасты',
            'Профилактика системы охлаждения',
            'Замена термопасты и термопрокладок',
          ],
          keywords: [
            'чистка',
            'пыл',
            'термопаст',
            'термопроклад',
            'профилактик',
            'охлажден',
            'перегрев',
            'кулер',
          ],
        ),
        AnalyticsCategoryEntry(
          id: 'laptop_repair',
          name: 'Ремонт ноутбуков',
          direction: kDirectionComputerService,
          phrases: [
            'Замена матрицы ноутбука',
            'Замена клавиатуры ноутбука',
            'Замена аккумулятора ноутбука',
            'Ремонт петель / корпуса ноутбука',
            'Ремонт разъёма питания ноутбука',
            'Замена шлейфа матрицы',
            'Ремонт материнской платы ноутбука',
          ],
          keywords: [
            'матриц',
            'клавиатур',
            'аккумулятор',
            'батаре',
            'петл',
            'корпус ноутбук',
            'разъём питан',
            'разъем питан',
            'гнезд',
            'шлейф',
            'тачпад',
            'ремонт ноутбук',
          ],
        ),
        AnalyticsCategoryEntry(
          id: 'pc_repair_build',
          name: 'Ремонт ПК и сборка',
          direction: kDirectionComputerService,
          phrases: [
            'Сборка ПК',
            'Апгрейд ПК (SSD / ОЗУ)',
            'Замена блока питания',
            'Замена материнской платы / комплектующих',
            'Ремонт системного блока',
            'Установка SSD / жёсткого диска',
            'Замена видеокарты / ОЗУ',
          ],
          keywords: [
            'сборка пк',
            'апгрейд',
            'ssd',
            'озу',
            'оперативн',
            'блок питан',
            'материнск',
            'системн',
            'видеокарт',
            'процессор',
            'жёстк',
            'жестк',
            'hdd',
            'комплектующ',
            'ремонт пк',
          ],
        ),
        AnalyticsCategoryEntry(
          id: 'printer_repair',
          name: 'Ремонт принтеров и МФУ',
          direction: kDirectionComputerService,
          phrases: [
            'Ремонт принтера / МФУ',
            'Чистка роликов захвата бумаги',
            'Прошивка принтера',
            'Замена термоплёнки',
            'Ремонт печки / узла закрепления',
            'Прочистка печатающей головки',
          ],
          keywords: [
            'ремонт принтер',
            'мфу',
            'ролик',
            'захват бумаг',
            'прошивк',
            'термоплёнк',
            'термопленк',
            'печк',
            'печатающ',
            'головк',
            'сканер',
            'замятие',
          ],
        ),
        AnalyticsCategoryEntry(
          id: 'diagnostics_setup',
          name: 'Диагностика и настройка',
          direction: kDirectionComputerService,
          phrases: [
            'Диагностика ПК / ноутбука',
            'Настройка Wi-Fi роутера и сети',
            'Подключение и настройка принтера',
            'Восстановление данных',
            'Настройка локальной сети',
            'Выездная диагностика',
          ],
          keywords: [
            'диагностик',
            'wi-fi',
            'wifi',
            'роутер',
            'маршрутизатор',
            'локальн',
            'подключение принтер',
            'настройка принтер',
            'восстановление данн',
            'настройка сет',
          ],
        ),
      ],
    );
  }

  factory AnalyticsDictionary.fromDoc(Map<String, dynamic>? data) {
    if (data == null) return AnalyticsDictionary.defaults();
    final rawCats = data['categories'];
    final List<AnalyticsCategoryEntry> parsedCats = [];
    if (rawCats is List) {
      for (final item in rawCats) {
        if (item is Map) {
          final entry =
              AnalyticsCategoryEntry.fromMap(Map<String, dynamic>.from(item));
          if (entry.name.isNotEmpty) {
            parsedCats.add(entry);
          }
        }
      }
    }
    if (parsedCats.isEmpty) {
      return AnalyticsDictionary.defaults();
    }

    final List<String> dirs = [kDirectionComputerService, kDirectionStore];
    if (data['directions'] is List) {
      for (final d in (data['directions'] as List)) {
        final s = d?.toString().trim() ?? '';
        if (s.isNotEmpty && !dirs.contains(s)) dirs.add(s);
      }
    }
    for (final cat in parsedCats) {
      if (cat.direction.isNotEmpty && !dirs.contains(cat.direction)) {
        dirs.add(cat.direction);
      }
    }

    return AnalyticsDictionary(directions: dirs, categories: parsedCats);
  }

  Map<String, dynamic> toFirestoreMap({required String updatedBy}) {
    final List<String> allDirs = [kDirectionComputerService, kDirectionStore];
    for (final d in directions) {
      final clean = d.trim();
      if (clean.isNotEmpty && !allDirs.contains(clean)) allDirs.add(clean);
    }
    for (final cat in categories) {
      final clean = cat.direction.trim();
      if (clean.isNotEmpty && !allDirs.contains(clean)) allDirs.add(clean);
    }

    return {
      'directions': allDirs,
      'categories': categories.map((c) => c.toMap()).toList(),
      'updated_by': updatedBy,
      'updated_at': FieldValue.serverTimestamp(),
    };
  }

  String directionForCategory(String categoryName) {
    final lower = categoryName.trim().toLowerCase();
    for (final cat in categories) {
      if (cat.name.trim().toLowerCase() == lower) {
        return cat.direction;
      }
    }
    if (lower == kDirectionStore.toLowerCase()) {
      return kDirectionStore;
    }
    return kDirectionComputerService;
  }

  List<String> get allCategoryNames =>
      categories.map((c) => c.name).toList(growable: false);
}

Future<void> saveAnalyticsDictionary({
  required FirebaseFirestore db,
  required AnalyticsDictionary dictionary,
  required String updatedBy,
}) async {
  await analyticsDictionaryDocRef(db).set(
    dictionary.toFirestoreMap(updatedBy: updatedBy),
  );
}

/// Подсказка живого автодополнения в поле «Выполненные работы».
class WorkPhraseSuggestion {
  final String phrase;
  final String categoryName;
  final String direction;

  const WorkPhraseSuggestion({
    required this.phrase,
    required this.categoryName,
    required this.direction,
  });
}

/// Извлекает текущий набираемый фрагмент после последней запятой / точки с запятой / переноса строки.
String extractActiveWorkFragment(String text) {
  int lastSep = -1;
  for (final sep in [',', ';', '\n']) {
    final idx = text.lastIndexOf(sep);
    if (idx > lastSep) lastSep = idx;
  }
  final fragment = lastSep >= 0 ? text.substring(lastSep + 1) : text;
  return fragment.trim();
}

/// Возвращает до [maxResults] подходящих фраз для автодополнения по текущему фрагменту.
List<WorkPhraseSuggestion> suggestWorkPhrases({
  required String text,
  required AnalyticsDictionary dictionary,
  int maxResults = 6,
}) {
  final fragment = extractActiveWorkFragment(text).toLowerCase();
  if (fragment.length < 2) return const [];

  final String lowerFull = text.toLowerCase();
  final List<_ScoredSuggestion> scored = [];

  for (final cat in dictionary.categories) {
    for (final phrase in cat.phrases) {
      final pLow = phrase.toLowerCase();
      // Не предлагаем фразу, которая уже полностью добавлена ранее (до текущего фрагмента)
      if (lowerFull.contains(pLow) && pLow != fragment) continue;

      int score = 0;
      if (pLow.startsWith(fragment)) {
        score = 100;
      } else if (pLow
          .split(RegExp(r'[\s/\-(),]+'))
          .any((w) => w.startsWith(fragment))) {
        score = 80;
      } else if (pLow.contains(fragment)) {
        score = 60;
      } else if (cat.name.toLowerCase().contains(fragment) ||
          cat.keywords.any((k) => k.contains(fragment) || fragment.contains(k))) {
        score = 35;
      }

      if (score > 0) {
        scored.add(
          _ScoredSuggestion(
            suggestion: WorkPhraseSuggestion(
              phrase: phrase,
              categoryName: cat.name,
              direction: cat.direction,
            ),
            score: score,
          ),
        );
      }
    }
  }

  scored.sort((a, b) {
    final cmp = b.score.compareTo(a.score);
    if (cmp != 0) return cmp;
    return a.suggestion.phrase.length.compareTo(b.suggestion.phrase.length);
  });

  final List<WorkPhraseSuggestion> out = [];
  final Set<String> seen = {};
  for (final s in scored) {
    final key = s.suggestion.phrase.toLowerCase();
    if (seen.add(key)) {
      out.add(s.suggestion);
      if (out.length >= maxResults) break;
    }
  }
  return out;
}

class _ScoredSuggestion {
  final WorkPhraseSuggestion suggestion;
  final int score;
  const _ScoredSuggestion({required this.suggestion, required this.score});
}

/// Заменяет текущий набираемый фрагмент (после последней запятой) на выбранную фразу
/// и аккуратно подставляет `, ` для продолжения ввода следующей работы.
String applyWorkPhraseSuggestion(String currentText, String phrase) {
  int lastSep = -1;
  for (final sep in [',', ';', '\n']) {
    final idx = currentText.lastIndexOf(sep);
    if (idx > lastSep) lastSep = idx;
  }

  final String cleanPhrase = phrase.trim();
  if (lastSep < 0) {
    return '$cleanPhrase, ';
  }

  final String prefix = currentText.substring(0, lastSep + 1).trimRight();
  final String sepChar = currentText[lastSep];
  if (sepChar == '\n') {
    return '$prefix\n$cleanPhrase, ';
  }
  return '$prefix $cleanPhrase, ';
}

/// Очищает завершающие запятые/пробелы в «Выполненных работах» перед сохранением.
String cleanJobDetailsBeforeSave(String text) {
  return text.trim().replaceFirst(RegExp(r'[,;\s]+$'), '').trim();
}

// =============================================================================
// Определение типа заказа, категорий, направлений и себестоимости
// =============================================================================

bool isStoreOrderData(Map<String, dynamic> data) {
  if (data['is_from_store'] == true || data['is_store_order'] == true) {
    return true;
  }
  final String orderType = (data['order_type'] ?? '').toString().trim();
  final String source = (data['source'] ?? '').toString().trim().toLowerCase();
  if (orderType == 'store' || source == 'store') return true;
  final rawItems = data['store_items'];
  if (rawItems is List && rawItems.isNotEmpty) return true;
  return false;
}

/// Определяет, связан ли заказ с заправкой картриджей.
bool isCartridgeRefillOrder(Map<String, dynamic> data) {
  final rawRefills = data['refills_added'];
  if (rawRefills is num && rawRefills > 0) return true;
  if (rawRefills is String) {
    final parsed = int.tryParse(rawRefills.trim()) ?? 0;
    if (parsed > 0) return true;
  }

  final String jobDetails =
      (data['job_details'] ?? '').toString().toLowerCase();
  final String problem = (data['problem'] ?? '').toString().toLowerCase();
  final String deviceType =
      (data['device_type'] ?? '').toString().toLowerCase();
  final String category = (data['category'] ?? '').toString().toLowerCase();

  if (jobDetails.contains('заправка картридж') ||
      (jobDetails.contains('заправк') && jobDetails.contains('картридж'))) {
    return true;
  }
  if (category.contains('заправк') ||
      deviceType.contains('заправк') ||
      problem.contains('заправк')) {
    return true;
  }

  return false;
}

/// Извлекает сохранённые вручную/автоматически категории из поля `analytics_categories`.
List<String> extractSavedAnalyticsCategories(Map<String, dynamic> data) {
  final raw = data['analytics_categories'];
  final List<String> result = [];
  if (raw is List) {
    for (final item in raw) {
      final s = item?.toString().trim() ?? '';
      if (s.isNotEmpty && s != kUncategorizedLabel && !result.contains(s)) {
        result.add(s);
      }
    }
  }
  return result;
}

/// Автоматически определяет список категорий заказа по правилам Этапа 5.13:
/// 1) выбранные подсказки / ручные категории (`explicitCategories`);
/// 2) `refills_added > 0` → `Заправка картриджей`;
/// 3) товары Магазина (`store_items` -> `category_name` / `products` / `shop_categories`);
/// 4) совпадения по фразам и ключевым словам словаря в `job_details` (и fallback по `problem`/`device_type`).
List<String> detectOrderAnalyticsCategories({
  required Map<String, dynamic> data,
  required AnalyticsDictionary dictionary,
  Iterable<String> explicitCategories = const [],
  String? jobDetailsOverride,
  int? refillsAddedOverride,
  Map<String, String> productCategoryById = const {},
  Map<String, String> shopCategoryNameById = const {},
}) {
  final List<String> found = [];
  void addCat(String name) {
    final clean = name.trim();
    if (clean.isNotEmpty &&
        clean != kUncategorizedLabel &&
        !found.contains(clean)) {
      found.add(clean);
    }
  }

  // 1. Выбранные подсказки автодополнения / явные категории
  for (final c in explicitCategories) {
    addCat(c);
  }

  // 2. Заказы Магазина — категории из проданных товаров
  final bool isStore = isStoreOrderData(data);
  if (isStore) {
    final rawItems = data['store_items'];
    if (rawItems is List) {
      for (final item in rawItems) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        String catName = (m['category_name'] ?? '').toString().trim();
        if (catName.isEmpty) {
          final cid = (m['category_id'] ?? '').toString().trim();
          if (cid.isNotEmpty && shopCategoryNameById.containsKey(cid)) {
            catName = shopCategoryNameById[cid]!;
          }
        }
        if (catName.isEmpty) {
          final pid = (m['product_id'] ?? '').toString().trim();
          if (pid.isNotEmpty && productCategoryById.containsKey(pid)) {
            catName = productCategoryById[pid]!;
          }
        }
        if (catName.isNotEmpty) {
          addCat(catName);
        }
      }
    }
    if (found.isEmpty) {
      addCat(kDirectionStore);
    }
    return found;
  }

  // 3. refills_added > 0 → Заправка картриджей
  final int refills = refillsAddedOverride ??
      ((data['refills_added'] is num)
          ? (data['refills_added'] as num).toInt()
          : (int.tryParse((data['refills_added'] ?? '').toString().trim()) ??
              0));
  if (refills > 0) {
    addCat(kCategoryCartridgeRefill);
  }

  // 4. Поиск по фразам и ключевым словам словаря в «Выполненных работах»
  final String jobDetails =
      (jobDetailsOverride ?? data['job_details'] ?? data['admin_comment'] ?? '')
          .toString()
          .trim()
          .toLowerCase();

  void matchText(String text) {
    if (text.isEmpty) return;
    for (final entry in dictionary.categories) {
      bool matched = false;
      for (final phrase in entry.phrases) {
        final pLow = phrase.trim().toLowerCase();
        if (pLow.length >= 3 && text.contains(pLow)) {
          matched = true;
          break;
        }
      }
      if (!matched) {
        for (final kw in entry.keywords) {
          final kLow = kw.trim().toLowerCase();
          if (kLow.length >= 2 && text.contains(kLow)) {
            matched = true;
            break;
          }
        }
      }
      if (matched) {
        addCat(entry.name);
      }
    }
  }

  matchText(jobDetails);

  // Для старых заказов с пустым/неинформативным job_details аккуратно проверяем problem и device_type
  if (found.isEmpty) {
    final String fallbackText = [
      (data['problem'] ?? '').toString(),
      (data['device_type'] ?? '').toString(),
      (data['category'] ?? '').toString(),
    ].join(' ').trim().toLowerCase();
    matchText(fallbackText);
  }

  return found;
}

/// Возвращает итоговые категории заказа (сначала `analytics_categories`, затем авторазметка на лету).
/// Если ничего не совпало — `['Без категории']`.
List<String> resolveOrderAnalyticsCategories({
  required Map<String, dynamic> data,
  required AnalyticsDictionary dictionary,
  Map<String, String> productCategoryById = const {},
  Map<String, String> shopCategoryNameById = const {},
}) {
  final saved = extractSavedAnalyticsCategories(data);
  if (saved.isNotEmpty) return saved;

  final detected = detectOrderAnalyticsCategories(
    data: data,
    dictionary: dictionary,
    productCategoryById: productCategoryById,
    shopCategoryNameById: shopCategoryNameById,
  );
  if (detected.isNotEmpty) return detected;

  return const [kUncategorizedLabel];
}

/// Возвращает направления, к которым относится заказ.
List<String> resolveOrderDirections({
  required Map<String, dynamic> data,
  required List<String> resolvedCategories,
  required AnalyticsDictionary dictionary,
  Set<String> knownStoreCategories = const {},
}) {
  if (isStoreOrderData(data)) {
    return const [kDirectionStore];
  }

  final List<String> dirs = [];
  for (final cat in resolvedCategories) {
    if (cat == kUncategorizedLabel) continue;
    final String dir;
    if (cat == kDirectionStore || knownStoreCategories.contains(cat)) {
      dir = kDirectionStore;
    } else {
      dir = dictionary.directionForCategory(cat);
    }
    if (!dirs.contains(dir)) dirs.add(dir);
  }

  if (dirs.isEmpty) {
    return const [kDirectionComputerService];
  }
  return dirs;
}

// =============================================================================
// Блок 2: Себестоимость и честная математика чистой прибыли
// =============================================================================

/// Фактическая оплаченная выручка по честной логике `debt_helper.dart`
/// (с отсечкой `is_just_delayed == true`).
double getOrderRevenue(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return 0.0;
  return roundCashAmount(getOrderPaidCash(data));
}

/// Зафиксированная себестоимость заказа (`cost_price`, всегда >= 0).
double getOrderCostPrice(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return 0.0;
  final double raw = parseOrderAmount(data['cost_price']);
  return raw > 0.009 ? roundCashAmount(raw) : 0.0;
}

/// Честная чистая прибыль: `net_profit = revenue - cost_price`.
double getOrderNetProfit(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return 0.0;
  return roundCashAmount(getOrderRevenue(data) - getOrderCostPrice(data));
}

/// Возвращает true, если по заказу отсутствует обязательная себестоимость
/// (явный флаг `cost_price_missing: true` или старый заказ Магазина без `cost_price`).
bool isOrderCostMissing(Map<String, dynamic> data) {
  if (isOrderJustDelayed(data)) return false;
  if (data['cost_price_missing'] == true) return true;
  if (isStoreOrderData(data) &&
      data['cost_price'] == null &&
      data['cost_price_confirmed'] != true) {
    return true;
  }
  return false;
}

/// Возвращает true, если у заказа не определена категория.
bool isOrderCategoryMissing(List<String> resolvedCategories) {
  return resolvedCategories.isEmpty ||
      (resolvedCategories.length == 1 &&
          resolvedCategories.first == kUncategorizedLabel);
}

/// Результат авторасчёта себестоимости заказа (Магазин + возвратные расходы Сейфа).
class AutoOrderCostResult {
  final double storeCost;
  final double safeRefundablesCost;
  final double totalCost;
  final bool costPriceMissing;
  final List<String> storeCategories;
  final int linkedRefundablesCount;

  const AutoOrderCostResult({
    required this.storeCost,
    required this.safeRefundablesCost,
    required this.totalCost,
    required this.costPriceMissing,
    required this.storeCategories,
    required this.linkedRefundablesCount,
  });
}

/// Вычисляет автоматическую себестоимость заказа:
/// 1) для заказов Магазина — суммирует `purchase_price * qty` из `products` (+ fallback на `store_items`)
///    и ставит `costPriceMissing = true`, если у какого-либо товара нет `purchase_price > 0`;
/// 2) для любых заказов — суммирует все записи `safe_refundable_expenses` с `linked_order_id == orderId`
///    (однопольный запрос, 0 новых составных индексов).
Future<AutoOrderCostResult> computeAutoOrderCost({
  required FirebaseFirestore db,
  required String orderId,
  required Map<String, dynamic> orderData,
}) async {
  double storeCost = 0.0;
  bool missingProductCost = false;
  final List<String> storeCategories = [];

  final bool isStore = isStoreOrderData(orderData);
  if (isStore) {
    final rawItems = orderData['store_items'];
    if (rawItems is List && rawItems.isNotEmpty) {
      final Map<String, Map<String, dynamic>?> productCache = {};
      final Set<String> uniqueProductIds = {};
      for (final item in rawItems) {
        if (item is Map) {
          final pid = (item['product_id'] ?? '').toString().trim();
          if (pid.isNotEmpty) uniqueProductIds.add(pid);
        }
      }

      if (uniqueProductIds.isNotEmpty) {
        await Future.wait(uniqueProductIds.map((pid) async {
          try {
            final doc = await db.collection('products').doc(pid).get();
            productCache[pid] = doc.exists ? doc.data() : null;
          } catch (_) {
            productCache[pid] = null;
          }
        }));
      }

      for (final item in rawItems) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        final int qty = math.max(1, ((m['quantity'] ?? 1) as num).toInt());
        final String pid = (m['product_id'] ?? '').toString().trim();
        final prodData = pid.isNotEmpty ? productCache[pid] : null;

        double unitPurchase = 0.0;
        if (prodData != null) {
          unitPurchase = parseStorePrice(prodData['purchase_price']);
          final String pCat = (prodData['category_name'] ?? '').toString().trim();
          if (pCat.isNotEmpty && !storeCategories.contains(pCat)) {
            storeCategories.add(pCat);
          }
        }
        if (unitPurchase <= 0.009) {
          unitPurchase = parseStorePrice(m['purchase_price']);
        }
        final String itemCat = (m['category_name'] ?? '').toString().trim();
        if (itemCat.isNotEmpty && !storeCategories.contains(itemCat)) {
          storeCategories.add(itemCat);
        }

        if (unitPurchase <= 0.009) {
          missingProductCost = true;
        } else {
          storeCost += unitPurchase * qty;
        }
      }
    }
  }

  double safeCost = 0.0;
  int linkedCount = 0;
  if (orderId.trim().isNotEmpty) {
    try {
      final refSnap = await safeRefundableExpensesColRef(db)
          .where('linked_order_id', isEqualTo: orderId.trim())
          .get();
      for (final doc in refSnap.docs) {
        final amt = roundCashAmount(parseOrderAmount(doc.data()['amount']));
        if (amt > 0.009) {
          safeCost += amt;
          linkedCount++;
        }
      }
    } catch (_) {}
  }

  storeCost = roundCashAmount(storeCost);
  safeCost = roundCashAmount(safeCost);
  final double totalCost = roundCashAmount(storeCost + safeCost);

  return AutoOrderCostResult(
    storeCost: storeCost,
    safeRefundablesCost: safeCost,
    totalCost: totalCost,
    costPriceMissing: missingProductCost,
    storeCategories: storeCategories,
    linkedRefundablesCount: linkedCount,
  );
}

// =============================================================================
// Даты и диапазоны
// =============================================================================

/// Дата заказа для аналитики: приоритетно `completed_at`, fallback `created_at`.
DateTime? getOrderAnalyticsDate(Map<String, dynamic> data) {
  final raw = data['completed_at'] ?? data['created_at'];
  if (raw is Timestamp) return raw.toDate();
  return null;
}

/// Возвращает начало календарного дня (00:00:00).
DateTime startOfDay(DateTime dt) => DateTime(dt.year, dt.month, dt.day);

/// Возвращает конец календарного дня (23:59:59.999).
DateTime endOfDay(DateTime dt) =>
    DateTime(dt.year, dt.month, dt.day, 23, 59, 59, 999);

/// Диапазон по умолчанию для Статистики 2.0 (последние 3 месяца по сегодня).
DateTimeRange defaultStatsDateRange({DateTime? nowOverride}) {
  final now = nowOverride ?? DateTime.now();
  return DateTimeRange(
    start: DateTime(now.year, now.month - 3, now.day),
    end: endOfDay(now),
  );
}

/// Проверяет, попадает ли дата заказа в выбранный период.
bool isDateWithinRange(DateTime? date, DateTimeRange? range) {
  if (range == null) return true;
  if (date == null) return false;
  return !date.isBefore(startOfDay(range.start)) &&
      !date.isAfter(endOfDay(range.end));
}

/// Извлекает название услуги/направления для персональной аналитики клиента.
String extractClientServiceLabel(Map<String, dynamic> data) {
  final saved = extractSavedAnalyticsCategories(data);
  if (saved.isNotEmpty) return saved.first;
  if (isStoreOrderData(data)) {
    return 'Покупка в магазине';
  }
  if (isCartridgeRefillOrder(data)) {
    return kCategoryCartridgeRefill;
  }
  final rawDevice = (data['device_type'] ?? '').toString().trim();
  if (rawDevice.isNotEmpty) {
    return rawDevice;
  }
  final rawCat = (data['category'] ?? '').toString().trim();
  if (rawCat.isNotEmpty) {
    return rawCat;
  }
  return 'Общая заявка';
}

/// Нормализует телефон клиента (или возвращает очищенный исходный).
String normalizeAnalyticsPhone(dynamic raw) {
  final str = (raw ?? '').toString().trim();
  if (str.isEmpty) return '';
  return normalizeTmPhone(str) ?? str;
}

/// Красиво форматирует ось Y компактно (1.2k, 15k, -500 и т.д.).
String formatCompactAxisValue(double value) {
  final absVal = value.abs();
  if (absVal >= 1000000) {
    final m = value / 1000000.0;
    return '${m.toStringAsFixed(m >= 10 ? 0 : 1)}M';
  }
  if (absVal >= 1000) {
    final k = value / 1000.0;
    return '${k.toStringAsFixed(k >= 10 ? 0 : 1)}k';
  }
  return value.round().toString();
}

/// Безопасный максимум оси Y (чтобы fl_chart никогда не получал maxY == 0).
double computeNiceMaxY(double rawMax, {bool isCount = false}) {
  if (rawMax <= 0) return isCount ? 4.0 : 100.0;
  final target = rawMax * 1.18;
  if (isCount) {
    if (target <= 4) return 4.0;
    if (target <= 10) return (target.ceil()).toDouble();
    final step =
        math.pow(10, (math.log(target) / math.ln10).floor()).toDouble();
    final normalized = target / step;
    double nice;
    if (normalized <= 1.5) {
      nice = 1.5;
    } else if (normalized <= 2) {
      nice = 2;
    } else if (normalized <= 3) {
      nice = 3;
    } else if (normalized <= 5) {
      nice = 5;
    } else {
      nice = 10;
    }
    return nice * step;
  }

  final exp = (math.log(target) / math.ln10).floor();
  final magnitude = math.pow(10, exp).toDouble();
  final fraction = target / magnitude;
  double niceFraction;
  if (fraction <= 1.2) {
    niceFraction = 1.2;
  } else if (fraction <= 1.5) {
    niceFraction = 1.5;
  } else if (fraction <= 2.0) {
    niceFraction = 2.0;
  } else if (fraction <= 2.5) {
    niceFraction = 2.5;
  } else if (fraction <= 3.0) {
    niceFraction = 3.0;
  } else if (fraction <= 4.0) {
    niceFraction = 4.0;
  } else if (fraction <= 5.0) {
    niceFraction = 5.0;
  } else if (fraction <= 6.0) {
    niceFraction = 6.0;
  } else if (fraction <= 8.0) {
    niceFraction = 8.0;
  } else {
    niceFraction = 10.0;
  }
  return niceFraction * magnitude;
}

/// Безопасный минимум оси Y (0 для неотрицательных данных, аккуратный отрицательный предел при убытке).
double computeNiceMinY(double rawMin) {
  if (rawMin >= 0) return 0.0;
  return -computeNiceMaxY(rawMin.abs());
}

// =============================================================================
// Блок 3: Единый фильтр Статистики 2.0 и обогащённые расчёты
// =============================================================================

class StatsFilterConfig {
  /// `null` = выбраны все направления.
  final Set<String>? selectedDirections;

  /// `null` = выбраны все категории/услуги.
  final Set<String>? selectedCategories;

  /// `null` = все мастера.
  final String? selectedMasterKey;

  /// `null` = все способы оплаты (`Наличные` | `Карта` | `Перечисление`).
  final String? selectedPaymentMethod;

  const StatsFilterConfig({
    this.selectedDirections,
    this.selectedCategories,
    this.selectedMasterKey,
    this.selectedPaymentMethod,
  });

  static const StatsFilterConfig empty = StatsFilterConfig();

  int get activeCount {
    int count = 0;
    if (selectedDirections != null) count++;
    if (selectedCategories != null) count++;
    if (selectedMasterKey != null && selectedMasterKey!.isNotEmpty) count++;
    if (selectedPaymentMethod != null && selectedPaymentMethod!.isNotEmpty) {
      count++;
    }
    return count;
  }

  bool get isDefault => activeCount == 0;
}

/// Обогащённая запись завершённого заказа (готова для фильтрации и расчётов).
class EnrichedAnalyticsOrder {
  final String orderId;
  final Map<String, dynamic> data;
  final DateTime? date;
  final double totalOrderPrice;
  final double bonusesUsed;
  final double cashDue;
  final double revenue;
  final double debt;
  final double costPrice;
  final double netProfit;
  final List<String> categories;
  final List<String> directions;
  final String masterKey;
  final String masterName;
  final String masterPhone;
  final String paymentMethod;
  final bool isStore;
  final bool missingCategory;
  final bool missingCost;

  const EnrichedAnalyticsOrder({
    required this.orderId,
    required this.data,
    required this.date,
    required this.totalOrderPrice,
    required this.bonusesUsed,
    required this.cashDue,
    required this.revenue,
    required this.debt,
    required this.costPrice,
    required this.netProfit,
    required this.categories,
    required this.directions,
    required this.masterKey,
    required this.masterName,
    required this.masterPhone,
    required this.paymentMethod,
    required this.isStore,
    required this.missingCategory,
    required this.missingCost,
  });

  bool get needsReview => missingCategory || missingCost;
}

EnrichedAnalyticsOrder enrichOrderForAnalytics({
  required String orderId,
  required Map<String, dynamic> data,
  required AnalyticsDictionary dictionary,
  Map<String, String> productCategoryById = const {},
  Map<String, String> shopCategoryNameById = const {},
  Set<String> knownStoreCategories = const {},
}) {
  final bool isStore = isStoreOrderData(data);
  final categories = resolveOrderAnalyticsCategories(
    data: data,
    dictionary: dictionary,
    productCategoryById: productCategoryById,
    shopCategoryNameById: shopCategoryNameById,
  );
  final directions = resolveOrderDirections(
    data: data,
    resolvedCategories: categories,
    dictionary: dictionary,
    knownStoreCategories: knownStoreCategories,
  );

  final rawPhone = normalizeAnalyticsPhone(data['assigned_to']);
  final rawName = (data['assigned_name'] ?? '').toString().trim();

  String masterKey;
  String masterName;
  if (rawPhone.isNotEmpty) {
    masterKey = rawPhone;
    masterName = rawName.isNotEmpty ? rawName : rawPhone;
  } else if (rawName.isNotEmpty) {
    masterKey = 'name:${rawName.toLowerCase()}';
    masterName = rawName;
  } else if (isStore) {
    masterKey = '_store_office';
    masterName = 'Магазин / Офис';
  } else {
    masterKey = '_unassigned';
    masterName = 'Без мастера / Офис';
  }

  final double totalOrderPrice = getOrderTotalPrice(data);
  final double bonusesUsed = getOrderBonusesUsed(data);
  final double cashDue = getOrderCashDue(data);
  final double revenue = getOrderRevenue(data);
  final double debt = getOrderDebt(data);
  final double costPrice = getOrderCostPrice(data);
  final double netProfit = roundCashAmount(revenue - costPrice);
  final String paymentMethod =
      CashPaymentMethod.normalize(data['payment_method']?.toString());

  return EnrichedAnalyticsOrder(
    orderId: orderId,
    data: data,
    date: getOrderAnalyticsDate(data),
    totalOrderPrice: totalOrderPrice,
    bonusesUsed: bonusesUsed,
    cashDue: cashDue,
    revenue: revenue,
    debt: debt,
    costPrice: costPrice,
    netProfit: netProfit,
    categories: categories,
    directions: directions,
    masterKey: masterKey,
    masterName: masterName,
    masterPhone: rawPhone,
    paymentMethod: paymentMethod,
    isStore: isStore,
    missingCategory: isOrderCategoryMissing(categories),
    missingCost: isOrderCostMissing(data),
  );
}

/// Заказ, прошедший Единый фильтр, с точным весом `weight` при 2+ категориях.
class FilteredOrderMatch {
  final EnrichedAnalyticsOrder order;
  final List<String> matchedCategories;
  final double weight;

  const FilteredOrderMatch({
    required this.order,
    required this.matchedCategories,
    required this.weight,
  });

  double get revenue => order.revenue * weight;
  double get costPrice => order.costPrice * weight;
  double get netProfit => order.netProfit * weight;
  double get totalOrderPrice => order.totalOrderPrice * weight;
  double get debt => order.debt * weight;
}

/// Применяет Единый фильтр к списку обогащённых заказов (сохраняет 100% сходимость сумм
/// при выборе подмножества категорий/направлений).
List<FilteredOrderMatch> applyStatsFilter({
  required List<EnrichedAnalyticsOrder> orders,
  required StatsFilterConfig filter,
  required AnalyticsDictionary dictionary,
  Set<String> knownStoreCategories = const {},
}) {
  final List<FilteredOrderMatch> result = [];

  for (final order in orders) {
    // 1. Мастер
    if (filter.selectedMasterKey != null &&
        filter.selectedMasterKey!.isNotEmpty &&
        order.masterKey != filter.selectedMasterKey) {
      continue;
    }

    // 2. Способ оплаты
    if (filter.selectedPaymentMethod != null &&
        filter.selectedPaymentMethod!.isNotEmpty &&
        order.paymentMethod != filter.selectedPaymentMethod) {
      continue;
    }

    // 3. Направления и Категории (проверяем каждую категорию заказа)
    final List<String> matchedCats = [];
    for (final cat in order.categories) {
      final String catDir;
      if (order.isStore ||
          cat == kDirectionStore ||
          knownStoreCategories.contains(cat)) {
        catDir = kDirectionStore;
      } else if (cat == kUncategorizedLabel) {
        catDir = kDirectionComputerService;
      } else {
        catDir = dictionary.directionForCategory(cat);
      }

      if (filter.selectedDirections != null &&
          !filter.selectedDirections!.contains(catDir)) {
        continue;
      }

      if (filter.selectedCategories != null &&
          !filter.selectedCategories!.contains(cat)) {
        continue;
      }

      matchedCats.add(cat);
    }

    if (matchedCats.isEmpty) continue;

    final double weight = order.categories.isEmpty
        ? 1.0
        : (matchedCats.length / order.categories.length);

    result.add(
      FilteredOrderMatch(
        order: order,
        matchedCategories: matchedCats,
        weight: weight,
      ),
    );
  }

  return result;
}

/// Точка на графике динамики за период (день или месяц).
class DynamicsBucket {
  final String key;
  final String shortLabel;
  final String fullLabel;
  double revenue;
  double costPrice;
  double netProfit;
  double totalPrice;
  int ordersCount;

  DynamicsBucket({
    required this.key,
    required this.shortLabel,
    required this.fullLabel,
    this.revenue = 0,
    this.costPrice = 0,
    this.netProfit = 0,
    this.totalPrice = 0,
    this.ordersCount = 0,
  });
}

class DynamicsSeries {
  final bool isMonthly;
  final List<DynamicsBucket> buckets;

  const DynamicsSeries({
    required this.isMonthly,
    required this.buckets,
  });
}

/// Строит временной ряд динамики: по дням если период <= 45 дней, иначе по месяцам.
DynamicsSeries buildDynamicsSeries({
  required List<FilteredOrderMatch> matches,
  required DateTimeRange? effectiveRange,
}) {
  DateTime? rangeStart = effectiveRange?.start;
  DateTime? rangeEnd = effectiveRange?.end;

  if (rangeStart == null || rangeEnd == null) {
    for (final m in matches) {
      final dt = m.order.date;
      if (dt == null) continue;
      if (rangeStart == null || dt.isBefore(rangeStart)) rangeStart = dt;
      if (rangeEnd == null || dt.isAfter(rangeEnd)) rangeEnd = dt;
    }
  }

  if (rangeStart == null || rangeEnd == null) {
    return const DynamicsSeries(isMonthly: false, buckets: []);
  }

  final DateTime sDay = startOfDay(rangeStart);
  final DateTime eDay = startOfDay(rangeEnd);
  final int spanDays = eDay.difference(sDay).inDays + 1;
  final bool isMonthly = spanDays > 45;

  final Map<String, DynamicsBucket> map = {};
  final List<DynamicsBucket> ordered = [];

  if (!isMonthly) {
    final int safeSpan = math.max(1, math.min(spanDays, 46));
    for (int i = 0; i < safeSpan; i++) {
      final d = sDay.add(Duration(days: i));
      final key =
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final shortLbl =
          '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';
      final fullLbl =
          '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
      final bucket = DynamicsBucket(
        key: key,
        shortLabel: shortLbl,
        fullLabel: fullLbl,
      );
      map[key] = bucket;
      ordered.add(bucket);
    }

    for (final m in matches) {
      final dt = m.order.date;
      if (dt == null) continue;
      final key =
          '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
      final bucket = map[key];
      if (bucket == null) continue;
      bucket.revenue += m.revenue;
      bucket.costPrice += m.costPrice;
      bucket.netProfit += m.netProfit;
      bucket.totalPrice += m.totalOrderPrice;
      bucket.ordersCount++;
    }
  } else {
    DateTime cursor = DateTime(sDay.year, sDay.month, 1);
    final DateTime endMonth = DateTime(eDay.year, eDay.month, 1);
    final bool multiYear = sDay.year != eDay.year;

    int guard = 0;
    while (!cursor.isAfter(endMonth) && guard < 120) {
      guard++;
      final key = '${cursor.year}-${cursor.month.toString().padLeft(2, '0')}';
      final mShort = kMonthShortRu[cursor.month - 1];
      final mFull = kMonthFullRu[cursor.month - 1];
      final shortLbl = multiYear
          ? '$mShort ${(cursor.year % 100).toString().padLeft(2, '0')}'
          : mShort;
      final fullLbl = '$mFull ${cursor.year}';
      final bucket = DynamicsBucket(
        key: key,
        shortLabel: shortLbl,
        fullLabel: fullLbl,
      );
      map[key] = bucket;
      ordered.add(bucket);
      cursor = DateTime(cursor.year, cursor.month + 1, 1);
    }

    for (final m in matches) {
      final dt = m.order.date;
      if (dt == null) continue;
      final key = '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
      final bucket = map[key];
      if (bucket == null) continue;
      bucket.revenue += m.revenue;
      bucket.costPrice += m.costPrice;
      bucket.netProfit += m.netProfit;
      bucket.totalPrice += m.totalOrderPrice;
      bucket.ordersCount++;
    }
  }

  return DynamicsSeries(isMonthly: isMonthly, buckets: ordered);
}

/// Данные сезонности по одному году (12 месяцев: индекс 0..11).
class YearSeasonalitySeries {
  final int year;
  final List<double> monthlyRevenue;
  final List<double> monthlyCostPrice;
  final List<double> monthlyNetProfit;
  final List<int> monthlyOrdersCount;

  YearSeasonalitySeries({required this.year})
      : monthlyRevenue = List<double>.filled(12, 0.0),
        monthlyCostPrice = List<double>.filled(12, 0.0),
        monthlyNetProfit = List<double>.filled(12, 0.0),
        monthlyOrdersCount = List<int>.filled(12, 0);

  double get yearRevenue =>
      monthlyRevenue.fold(0.0, (prev, el) => prev + el);
  double get yearCostPrice =>
      monthlyCostPrice.fold(0.0, (prev, el) => prev + el);
  double get yearNetProfit =>
      monthlyNetProfit.fold(0.0, (prev, el) => prev + el);
  int get yearOrdersCount =>
      monthlyOrdersCount.fold(0, (prev, el) => prev + el);
}

/// Строит матрицу «Сезонность» строго по отфильтрованным заказам за все годы.
List<YearSeasonalitySeries> buildYoYSeasonality(
  List<FilteredOrderMatch> allFilteredMatches,
) {
  final Map<int, YearSeasonalitySeries> byYear = {};

  for (final m in allFilteredMatches) {
    final dt = m.order.date;
    if (dt == null) continue;
    final series = byYear.putIfAbsent(
      dt.year,
      () => YearSeasonalitySeries(year: dt.year),
    );
    final int mIdx = dt.month - 1;
    series.monthlyRevenue[mIdx] += m.revenue;
    series.monthlyCostPrice[mIdx] += m.costPrice;
    series.monthlyNetProfit[mIdx] += m.netProfit;
    series.monthlyOrdersCount[mIdx] += 1;
  }

  final years = byYear.keys.toList()..sort();
  return years.map((y) => byYear[y]!).toList();
}

/// Статистика по категории услуг (точное равное деление суммы при 2+ категориях в заказе).
class CategoryStat {
  final String name;
  final double revenue;
  final double costPrice;
  final double netProfit;
  final int ordersCount;
  final double sharePercent;

  const CategoryStat({
    required this.name,
    required this.revenue,
    required this.costPrice,
    required this.netProfit,
    required this.ordersCount,
    required this.sharePercent,
  });

  double primaryValue(bool useNetProfit) => useNetProfit ? netProfit : revenue;
}

List<CategoryStat> buildCategoryStats(
  List<FilteredOrderMatch> matches, {
  required bool useNetProfit,
}) {
  final Map<String, _MutableCategoryAcc> map = {};
  double grandMetric = 0;

  for (final m in matches) {
    final cats = m.matchedCategories;
    if (cats.isEmpty) continue;
    final int divisor = cats.length;
    final double partRev = m.revenue / divisor;
    final double partCost = m.costPrice / divisor;
    final double partProfit = m.netProfit / divisor;

    for (final cat in cats) {
      final acc = map.putIfAbsent(cat, () => _MutableCategoryAcc(cat));
      acc.revenue += partRev;
      acc.costPrice += partCost;
      acc.netProfit += partProfit;
      acc.ordersCount += 1;
    }

    grandMetric += useNetProfit ? m.netProfit : m.revenue;
  }

  final list = map.values.toList()
    ..sort((a, b) {
      final double av = useNetProfit ? a.netProfit : a.revenue;
      final double bv = useNetProfit ? b.netProfit : b.revenue;
      final cmp = bv.compareTo(av);
      if (cmp != 0) return cmp;
      return b.ordersCount.compareTo(a.ordersCount);
    });

  final int totalTouches =
      list.fold<int>(0, (sum, item) => sum + item.ordersCount);
  final double positiveBase = list.fold<double>(
    0.0,
    (sum, item) {
      final v = useNetProfit ? item.netProfit : item.revenue;
      return sum + (v > 0 ? v : 0.0);
    },
  );
  final double shareDenom =
      grandMetric > 0.009 ? grandMetric : positiveBase;

  return list.map((acc) {
    final double metric = useNetProfit ? acc.netProfit : acc.revenue;
    final double share = shareDenom > 0.009
        ? ((metric > 0 ? metric : 0.0) / shareDenom) * 100.0
        : (totalTouches > 0 ? (acc.ordersCount / totalTouches) * 100.0 : 0.0);
    return CategoryStat(
      name: acc.name,
      revenue: roundCashAmount(acc.revenue),
      costPrice: roundCashAmount(acc.costPrice),
      netProfit: roundCashAmount(acc.netProfit),
      ordersCount: acc.ordersCount,
      sharePercent: share,
    );
  }).toList();
}

class _MutableCategoryAcc {
  final String name;
  double revenue = 0;
  double costPrice = 0;
  double netProfit = 0;
  int ordersCount = 0;
  _MutableCategoryAcc(this.name);
}

/// KPI одного мастера / сотрудника с учётом Единого фильтра.
class MasterKpiStat {
  final String key;
  final String name;
  final String phone;
  final int ordersCount;
  final double revenue;
  final double costPrice;
  final double netProfit;
  final double averageCheck;
  final double averageProfit;

  const MasterKpiStat({
    required this.key,
    required this.name,
    required this.phone,
    required this.ordersCount,
    required this.revenue,
    required this.costPrice,
    required this.netProfit,
    required this.averageCheck,
    required this.averageProfit,
  });
}

List<MasterKpiStat> buildMasterKpiStats(
  List<FilteredOrderMatch> matches, {
  required bool useNetProfit,
}) {
  final Map<String, _MutableMasterAcc> map = {};

  for (final m in matches) {
    final o = m.order;
    final acc = map.putIfAbsent(
      o.masterKey,
      () => _MutableMasterAcc(
        key: o.masterKey,
        name: o.masterName,
        phone: o.masterPhone,
      ),
    );
    if (o.masterName.isNotEmpty &&
        (acc.name == acc.phone || acc.name.startsWith('+'))) {
      acc.name = o.masterName;
    }
    acc.ordersCount++;
    acc.revenue += m.revenue;
    acc.costPrice += m.costPrice;
    acc.netProfit += m.netProfit;
  }

  final list = map.values.toList()
    ..sort((a, b) {
      final double av = useNetProfit ? a.netProfit : a.revenue;
      final double bv = useNetProfit ? b.netProfit : b.revenue;
      final cmp = bv.compareTo(av);
      if (cmp != 0) return cmp;
      return b.ordersCount.compareTo(a.ordersCount);
    });

  return list.map((acc) {
    final double avgRev =
        acc.ordersCount > 0 ? (acc.revenue / acc.ordersCount) : 0.0;
    final double avgProf =
        acc.ordersCount > 0 ? (acc.netProfit / acc.ordersCount) : 0.0;
    return MasterKpiStat(
      key: acc.key,
      name: acc.name,
      phone: acc.phone,
      ordersCount: acc.ordersCount,
      revenue: roundCashAmount(acc.revenue),
      costPrice: roundCashAmount(acc.costPrice),
      netProfit: roundCashAmount(acc.netProfit),
      averageCheck: roundCashAmount(avgRev),
      averageProfit: roundCashAmount(avgProf),
    );
  }).toList();
}

class _MutableMasterAcc {
  final String key;
  String name;
  final String phone;
  int ordersCount = 0;
  double revenue = 0;
  double costPrice = 0;
  double netProfit = 0;

  _MutableMasterAcc({
    required this.key,
    required this.name,
    required this.phone,
  });
}

/// Запись рейтинга «Топ-10 клиентов (честный LTV)».
class TopClientStat {
  final String clientId;
  final String phone;
  final String name;
  final double revenue;
  final double costPrice;
  final double netProfit;
  final int ordersCount;
  final DateTime? lastOrderAt;

  const TopClientStat({
    required this.clientId,
    required this.phone,
    required this.name,
    required this.revenue,
    required this.costPrice,
    required this.netProfit,
    required this.ordersCount,
    this.lastOrderAt,
  });
}

bool _isPlaceholderClientName(String name) {
  final low = name.trim().toLowerCase();
  return low.isEmpty ||
      low == 'без имени' ||
      low == 'неизвестный клиент' ||
      low == 'неизвестный пользователь' ||
      low == 'клиент';
}

List<TopClientStat> buildTopClients(
  List<FilteredOrderMatch> matches, {
  required bool useNetProfit,
  int limit = 10,
}) {
  final Map<String, _MutableClientAcc> map = {};

  for (final m in matches) {
    final data = m.order.data;
    final phone = normalizeAnalyticsPhone(data['phone']);
    final rawName = (data['client_name'] ?? '').toString().trim();

    if (phone.isEmpty && _isPlaceholderClientName(rawName)) continue;

    final String key =
        phone.isNotEmpty ? phone : 'name:${rawName.toLowerCase()}';
    final acc = map.putIfAbsent(
      key,
      () => _MutableClientAcc(
        clientId: phone.isNotEmpty ? phone : key,
        phone: phone,
        name: _isPlaceholderClientName(rawName)
            ? (phone.isNotEmpty ? phone : 'Без имени')
            : rawName,
      ),
    );

    if (!_isPlaceholderClientName(rawName) &&
        (_isPlaceholderClientName(acc.name) || acc.name == acc.phone)) {
      acc.name = rawName;
    }

    acc.ordersCount++;
    acc.revenue += m.revenue;
    acc.costPrice += m.costPrice;
    acc.netProfit += m.netProfit;

    final dt = m.order.date;
    if (dt != null &&
        (acc.lastOrderAt == null || dt.isAfter(acc.lastOrderAt!))) {
      acc.lastOrderAt = dt;
    }
  }

  final list = map.values.toList()
    ..sort((a, b) {
      if (useNetProfit) {
        final cmpProfit = b.netProfit.compareTo(a.netProfit);
        if (cmpProfit != 0) return cmpProfit;
        final cmpRev = b.revenue.compareTo(a.revenue);
        if (cmpRev != 0) return cmpRev;
      } else {
        final cmpRev = b.revenue.compareTo(a.revenue);
        if (cmpRev != 0) return cmpRev;
        final cmpProfit = b.netProfit.compareTo(a.netProfit);
        if (cmpProfit != 0) return cmpProfit;
      }
      return b.ordersCount.compareTo(a.ordersCount);
    });

  return list.take(limit).map((acc) {
    return TopClientStat(
      clientId: acc.clientId,
      phone: acc.phone,
      name: acc.name,
      revenue: roundCashAmount(acc.revenue),
      costPrice: roundCashAmount(acc.costPrice),
      netProfit: roundCashAmount(acc.netProfit),
      ordersCount: acc.ordersCount,
      lastOrderAt: acc.lastOrderAt,
    );
  }).toList();
}

class _MutableClientAcc {
  final String clientId;
  final String phone;
  String name;
  double revenue = 0;
  double costPrice = 0;
  double netProfit = 0;
  int ordersCount = 0;
  DateTime? lastOrderAt;

  _MutableClientAcc({
    required this.clientId,
    required this.phone,
    required this.name,
  });
}

// =============================================================================
// Персональная аналитика клиента «Сезонность и частота» (ClientProfileScreen)
// =============================================================================

class ClientServiceStat {
  final String name;
  final int count;
  final double sharePercent;

  const ClientServiceStat({
    required this.name,
    required this.count,
    required this.sharePercent,
  });
}

class ClientFollowUpHint {
  final String title;
  final String message;
  final bool isUrgent;

  const ClientFollowUpHint({
    required this.title,
    required this.message,
    required this.isUrgent,
  });
}

class ClientSeasonalityAnalytics {
  /// 12 значений (индекс 0 = Янв .. 11 = Дек): количество визитов клиента.
  final List<int> monthlyCounts;

  /// 12 значений: сумма заказов по месяцам.
  final List<double> monthlyRevenue;

  /// Максимальное число обращений в одном месяце.
  final int maxMonthlyCount;

  /// Номера пиковых месяцев (1..12).
  final List<int> peakMonths;

  /// Всего учтённых визитов (не перенесённые, не отменённые, с датой).
  final int totalVisits;

  /// Количество уникальных дней визитов.
  final int uniqueVisitDays;

  /// Средний интервал между визитами (в днях), null если < 2 визитов в разные дни.
  final double? averageIntervalDays;

  /// Сколько дней прошло с последнего визита.
  final int? daysSinceLastVisit;

  /// Дата последнего визита.
  final DateTime? lastVisitDate;

  /// Умная подсказка «Повод написать», если сработало условие.
  final ClientFollowUpHint? followUpHint;

  /// Частые услуги/категории клиента (Топ-5).
  final List<ClientServiceStat> topServices;

  const ClientSeasonalityAnalytics({
    required this.monthlyCounts,
    required this.monthlyRevenue,
    required this.maxMonthlyCount,
    required this.peakMonths,
    required this.totalVisits,
    required this.uniqueVisitDays,
    required this.averageIntervalDays,
    required this.daysSinceLastVisit,
    required this.lastVisitDate,
    required this.followUpHint,
    required this.topServices,
  });
}

/// Рассчитывает персональную аналитику «Сезонность и частота» строго локально
/// по уже загруженным заказам клиента (0 запросов в Firestore).
ClientSeasonalityAnalytics buildClientSeasonalityAnalytics(
  List<QueryDocumentSnapshot> orderDocs, {
  DateTime? nowOverride,
}) {
  final now = nowOverride ?? DateTime.now();
  final today = startOfDay(now);

  final List<int> monthlyCounts = List<int>.filled(12, 0);
  final List<double> monthlyRevenue = List<double>.filled(12, 0.0);
  final Set<DateTime> uniqueDays = {};
  final Set<int> monthsVisitedThisYear = {};
  final Map<int, Set<int>> monthYearsMap = {};
  final Map<String, int> servicesMap = {};

  int totalVisits = 0;
  DateTime? lastVisitDate;

  for (final doc in orderDocs) {
    final data = doc.data() as Map<String, dynamic>;
    if (isOrderJustDelayed(data)) continue;
    final status = (data['status'] ?? '').toString();
    if (status == 'canceled') continue;

    final dt = getOrderAnalyticsDate(data);
    if (dt == null) continue;

    totalVisits++;
    final int mIdx = dt.month - 1;
    monthlyCounts[mIdx]++;
    if (status == 'completed') {
      monthlyRevenue[mIdx] += getOrderTotalPrice(data);
    }

    final dayOnly = startOfDay(dt);
    uniqueDays.add(dayOnly);

    if (dt.year == now.year) {
      monthsVisitedThisYear.add(dt.month);
    }
    monthYearsMap.putIfAbsent(dt.month, () => <int>{}).add(dt.year);

    if (lastVisitDate == null || dt.isAfter(lastVisitDate)) {
      lastVisitDate = dt;
    }

    final serviceLabel = extractClientServiceLabel(data);
    servicesMap[serviceLabel] = (servicesMap[serviceLabel] ?? 0) + 1;
  }

  int maxMonthly = 0;
  for (final c in monthlyCounts) {
    if (c > maxMonthly) maxMonthly = c;
  }

  final List<int> peakMonths = [];
  if (maxMonthly > 0) {
    for (int i = 0; i < 12; i++) {
      if (monthlyCounts[i] == maxMonthly) {
        peakMonths.add(i + 1);
      }
    }
  }

  final sortedDays = uniqueDays.toList()..sort();
  double? averageIntervalDays;
  if (sortedDays.length >= 2) {
    final int totalSpanDays =
        sortedDays.last.difference(sortedDays.first).inDays;
    averageIntervalDays = totalSpanDays / (sortedDays.length - 1);
  }

  int? daysSinceLastVisit;
  if (lastVisitDate != null) {
    final diff = today.difference(startOfDay(lastVisitDate)).inDays;
    daysSinceLastVisit = diff < 0 ? 0 : diff;
  }

  // Умная подсказка «Повод написать»
  ClientFollowUpHint? hint;
  final bool overdueByInterval = averageIntervalDays != null &&
      averageIntervalDays >= 7.0 &&
      daysSinceLastVisit != null &&
      daysSinceLastVisit > averageIntervalDays;

  int? missedPeakMonth;
  if (peakMonths.isNotEmpty &&
      (daysSinceLastVisit == null || daysSinceLastVisit >= 14)) {
    final int currentMonth = now.month;
    final int prevMonth = currentMonth == 1 ? 12 : currentMonth - 1;
    final List<int> candidates = [currentMonth, prevMonth];

    for (final m in candidates) {
      if (!peakMonths.contains(m)) continue;
      final yearsForM = monthYearsMap[m] ?? const <int>{};
      final bool hasHistoryBeforeCurrentYear =
          yearsForM.any((y) => y < now.year);
      final bool alreadyOrderedInCandidate =
          (m == currentMonth && monthsVisitedThisYear.contains(currentMonth)) ||
              (m == prevMonth &&
                  ((currentMonth > 1 &&
                          monthsVisitedThisYear.contains(prevMonth)) ||
                      (currentMonth == 1 &&
                          yearsForM.contains(now.year - 1) &&
                          (daysSinceLastVisit ?? 999) < 35)));

      if (hasHistoryBeforeCurrentYear && !alreadyOrderedInCandidate) {
        missedPeakMonth = m;
        break;
      }
    }
  }

  if (overdueByInterval &&
      averageIntervalDays != null &&
      daysSinceLastVisit != null &&
      missedPeakMonth != null) {
    final avgRounded = averageIntervalDays.round();
    hint = ClientFollowUpHint(
      title: 'Отличный повод написать!',
      message:
          'Прошло $daysSinceLastVisit дн. с последнего визита (обычно раз в ~$avgRounded дн.), '
          'а в ${kMonthInRu[missedPeakMonth - 1]} клиент традиционно обращается чаще всего — '
          'нового заказа пока не было.',
      isUrgent: true,
    );
  } else if (overdueByInterval &&
      averageIntervalDays != null &&
      daysSinceLastVisit != null) {
    final avgRounded = averageIntervalDays.round();
    hint = ClientFollowUpHint(
      title: 'Пора напомнить о себе',
      message:
          'С последнего визита прошло $daysSinceLastVisit дн., хотя в среднем клиент обращается раз в ~$avgRounded дн. '
          'Можно уточнить, всё ли исправно работает.',
      isUrgent: daysSinceLastVisit > (averageIntervalDays * 1.5),
    );
  } else if (missedPeakMonth != null) {
    final bool isCurrent = missedPeakMonth == now.month;
    hint = ClientFollowUpHint(
      title: 'Сезонный пик клиента',
      message: isCurrent
          ? 'В ${kMonthInRu[missedPeakMonth - 1]} клиент обычно обращается чаще всего, но в этом году заказа ещё не было.'
          : 'Прошёл пиковый месяц клиента (${kMonthFullRu[missedPeakMonth - 1].toLowerCase()}), а нового обращения не было. Хороший повод написать!',
      isUrgent: false,
    );
  }

  final serviceEntries = servicesMap.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final List<ClientServiceStat> topServices = serviceEntries.take(5).map((e) {
    final double share = totalVisits > 0 ? (e.value / totalVisits) * 100.0 : 0;
    return ClientServiceStat(
      name: e.key,
      count: e.value,
      sharePercent: share,
    );
  }).toList();

  return ClientSeasonalityAnalytics(
    monthlyCounts: monthlyCounts,
    monthlyRevenue: monthlyRevenue,
    maxMonthlyCount: maxMonthly,
    peakMonths: peakMonths,
    totalVisits: totalVisits,
    uniqueVisitDays: uniqueDays.length,
    averageIntervalDays: averageIntervalDays,
    daysSinceLastVisit: daysSinceLastVisit,
    lastVisitDate: lastVisitDate,
    followUpHint: hint,
    topServices: topServices,
  );
}
