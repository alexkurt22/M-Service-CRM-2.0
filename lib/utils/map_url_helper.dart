import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Простая пара координат (широта / долгота).
class MapCoordinates {
  final double lat;
  final double lng;

  const MapCoordinates(this.lat, this.lng);
}

/// Формирует универсальную ссылку Google Карт по координатам выбранной точки.
String buildGoogleMapsPointUrl(double lat, double lng) {
  return 'https://maps.google.com/?q=${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}';
}

/// Пытается извлечь координаты (lat, lng) из ссылки карты или текстовой строки.
MapCoordinates? parseMapCoordinates(String rawInput) {
  final cleaned = rawInput.trim();
  if (cleaned.isEmpty) return null;

  final patterns = <RegExp>[
    RegExp(r'[?&](?:q|query|ll)=(-?\d{1,2}\.\d+)\s*[,+%2C\s]+\s*(-?\d{1,3}\.\d+)',
        caseSensitive: false),
    RegExp(r'@(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)'),
    RegExp(r'geo:(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)', caseSensitive: false),
    RegExp(r'^(-?\d{1,2}(?:\.\d+)?)\s*[,;\s]\s*(-?\d{1,3}(?:\.\d+)?)$'),
  ];

  for (final re in patterns) {
    final m = re.firstMatch(cleaned);
    if (m != null) {
      final lat = double.tryParse(m.group(1)!);
      final lng = double.tryParse(m.group(2)!);
      if (lat != null &&
          lng != null &&
          lat >= -90 &&
          lat <= 90 &&
          lng >= -180 &&
          lng <= 180) {
        return MapCoordinates(lat, lng);
      }
    }
  }
  return null;
}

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
