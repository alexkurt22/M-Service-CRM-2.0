import '../theme/app_theme.dart';
import 'package:flutter/material.dart';
import '../widgets/drive_media_widgets.dart';

/// Константы статусов наличия товара в магазине.
class ProductAvailability {
  static const String inStock = 'in_stock';
  static const String onOrder = 'on_order';
  static const String outOfStock = 'out_of_stock';

  static String normalize(Map<String, dynamic> data) {
    final raw = (data['availability'] ?? '').toString().trim();
    if (raw == inStock || raw == onOrder || raw == outOfStock) {
      return raw;
    }
    // Обратная совместимость со старыми товарами без поля availability
    final stockVal = data['stock'];
    final int stock = stockVal is num
        ? stockVal.toInt()
        : (int.tryParse(stockVal?.toString() ?? '') ?? 1);
    return stock > 0 ? inStock : outOfStock;
  }

  static String label(String status) {
    switch (status) {
      case onOrder:
        return 'Под заказ';
      case outOfStock:
        return 'Нет в наличии';
      case inStock:
      default:
        return 'В наличии';
    }
  }

  static Color color(String status) {
    switch (status) {
      case onOrder:
        return AppColors.dark.accent;
      case outOfStock:
        return AppColors.light.danger;
      case inStock:
      default:
        return AppColors.light.success;
    }
  }
}

/// Безопасный парсинг числа (цена, старая цена, закупка).
double parseStorePrice(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value.toDouble();
  final cleaned = value.toString().replaceAll(',', '.').replaceAll(' ', '').trim();
  return double.tryParse(cleaned) ?? 0;
}

/// Форматирует цену без лишних нулей после запятой.
String formatStorePrice(double value) {
  if ((value - value.roundToDouble()).abs() < 0.001) {
    return value.round().toString();
  }
  return value.toStringAsFixed(2);
}

/// Вычисляет процент скидки, если old_price > price.
int calcDiscountPercent(double price, double oldPrice) {
  if (oldPrice <= 0 || price <= 0 || oldPrice <= price) return 0;
  return (((oldPrice - price) / oldPrice) * 100).round().clamp(1, 99);
}

/// Извлекает упорядоченный список Google Drive file IDs из документа товара.
List<String> extractProductDriveIds(Map<String, dynamic> data) {
  final result = <String>[];
  final rawList = data['drive_file_ids'];
  if (rawList is List) {
    for (final item in rawList) {
      final id = item?.toString().trim() ?? '';
      if (id.isNotEmpty && !result.contains(id)) {
        result.add(id);
      }
    }
  }
  final single = (data['drive_file_id'] ?? '').toString().trim();
  if (single.isNotEmpty && !result.contains(single)) {
    result.insert(0, single);
  }
  return result;
}

/// Извлекает список характеристик «Параметр — Значение».
List<Map<String, String>> extractProductSpecs(Map<String, dynamic> data) {
  final result = <Map<String, String>>[];
  final raw = data['specs'];
  if (raw is List) {
    for (final item in raw) {
      if (item is Map) {
        final k = (item['key'] ?? '').toString().trim();
        final v = (item['value'] ?? '').toString().trim();
        if (k.isNotEmpty && v.isNotEmpty) {
          result.add({'key': k, 'value': v});
        }
      }
    }
  }
  return result;
}

/// Превью фото товара в CRM строго через Google Drive с бейджем «Б/У».
class StoreProductThumb extends StatelessWidget {
  final Map<String, dynamic> data;
  final double size;

  const StoreProductThumb({
    super.key,
    required this.data,
    this.size = 92,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final driveIds = extractProductDriveIds(data);
    final bool isUsed = (data['condition'] ?? 'Новый').toString() == 'Б/У';

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (driveIds.isNotEmpty)
            DriveImageWidget(
              fileId: driveIds.first,
              width: size,
              height: size,
              fit: BoxFit.contain,
              thumbnail: true,
              borderRadius: BorderRadius.circular(10),
              enableFullScreenTap: false,
            )
          else
            Center(
              child: Icon(
                Icons.image_not_supported_outlined,
                color: c.textSecondary.withOpacity(0.6),
                size: 30,
              ),
            ),
          if (isUsed)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 2),
                color: c.warning.withOpacity(0.92),
                alignment: Alignment.center,
                child: const Text(
                  'Б/У',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
