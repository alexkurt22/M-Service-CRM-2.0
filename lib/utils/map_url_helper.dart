import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Преобразует введённую ссылку Google Карт или координаты (`37.95, 58.38`)
/// в корректный внешний `Uri` для открытия навигации/маршрута.
Uri? buildExternalMapUri(String rawInput) {
  final cleaned = rawInput.trim();
  if (cleaned.isEmpty) return null;

  // 1. Готовый URL со схемой (https://, http://, geo:)
  final lower = cleaned.toLowerCase();
  if (lower.startsWith('https://') ||
      lower.startsWith('http://') ||
      lower.startsWith('geo:')) {
    return Uri.tryParse(cleaned);
  }

  // 2. Координаты вида "37.9512, 58.3811" или "37.9512 58.3811"
  final coordMatch = RegExp(
    r'^(-?\d{1,2}(?:\.\d+)?)\s*[,;\s]\s*(-?\d{1,3}(?:\.\d+)?)$',
  ).firstMatch(cleaned);
  if (coordMatch != null) {
    final lat = coordMatch.group(1)!;
    final lng = coordMatch.group(2)!;
    return Uri.parse(
      'https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent('$lat,$lng')}',
    );
  }

  // 3. Ссылка без схемы (например maps.app.goo.gl/... или google.com/maps/...)
  if (cleaned.contains('.') && !cleaned.contains(' ')) {
    return Uri.tryParse('https://$cleaned');
  }

  // 4. Иначе — открываем как поисковый запрос в Google Картах
  return Uri.parse(
    'https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(cleaned)}',
  );
}

/// Открывает `address_map_url` во внешнем приложении (Google Карты / браузер).
Future<bool> launchExternalMapUrl(
  BuildContext context,
  String rawMapUrl,
) async {
  final uri = buildExternalMapUri(rawMapUrl);
  if (uri == null) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Некорректная ссылка на карту')),
      );
    }
    return false;
  }

  try {
    final launched = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );
    if (!launched && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось открыть карту')),
      );
    }
    return launched;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ошибка открытия карты: $e')),
      );
    }
    return false;
  }
}
