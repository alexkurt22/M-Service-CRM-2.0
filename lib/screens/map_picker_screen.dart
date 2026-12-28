import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:location/location.dart';
import '../theme/app_theme.dart';
import '../utils/map_url_helper.dart';

/// Встроенный экран выбора точки на карте (без Google Cloud Billing, работает без VPN).
/// Возвращает строку вида `https://maps.google.com/?q={lat},{lng}`.
class MapPickerScreen extends StatefulWidget {
  final String? initialMapUrl;

  const MapPickerScreen({super.key, this.initialMapUrl});

  @override
  State<MapPickerScreen> createState() => _MapPickerScreenState();
}

class _MapPickerScreenState extends State<MapPickerScreen> {
  static const LatLng _ashgabatCenter = LatLng(37.9601, 58.3261);

  final MapController _mapController = MapController();
  late LatLng _selectedPoint;
  double _currentZoom = 15.0;
  bool _isSatellite = false;
  bool _isLocating = false;

  bool get _supportsMobileGps =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    final parsed = parseMapCoordinates(widget.initialMapUrl ?? '');
    if (parsed != null) {
      _selectedPoint = LatLng(parsed.lat, parsed.lng);
      _currentZoom = 17.0;
    } else {
      _selectedPoint = _ashgabatCenter;
      _currentZoom = 15.0;
    }
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  void _zoomBy(double delta) {
    final nextZoom = (_currentZoom + delta).clamp(4.0, 19.0);
    _mapController.move(_selectedPoint, nextZoom);
    setState(() => _currentZoom = nextZoom);
  }

  Future<void> _goToMyLocation() async {
    if (!_supportsMobileGps || _isLocating) return;
    setState(() => _isLocating = true);

    try {
      final location = Location();
      bool serviceEnabled = await location.serviceEnabled();
      if (!serviceEnabled) {
        serviceEnabled = await location.requestService();
        if (!serviceEnabled) {
          _showMessage('Включите геолокацию (GPS) на устройстве');
          return;
        }
      }

      PermissionStatus permission = await location.hasPermission();
      if (permission == PermissionStatus.denied) {
        permission = await location.requestPermission();
      }
      if (permission != PermissionStatus.granted &&
          permission != PermissionStatus.grantedLimited) {
        _showMessage('Нет разрешения на определение местоположения');
        return;
      }

      final locData = await location
          .getLocation()
          .timeout(const Duration(seconds: 15));
      final lat = locData.latitude;
      final lng = locData.longitude;
      if (lat == null || lng == null) {
        _showMessage('Не удалось получить координаты GPS');
        return;
      }

      final target = LatLng(lat, lng);
      _mapController.move(target, 17.0);
      if (mounted) {
        setState(() {
          _selectedPoint = target;
          _currentZoom = 17.0;
        });
      }
    } catch (e) {
      _showMessage('Не удалось определить местоположение: $e');
    } finally {
      if (mounted) setState(() => _isLocating = false);
    }
  }

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _confirmSelection() {
    final url = buildGoogleMapsPointUrl(
      _selectedPoint.latitude,
      _selectedPoint.longitude,
    );
    Navigator.pop(context, url);
  }

  Widget _buildMapActionButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool active = false,
    bool loading = false,
  }) {
    final c = context.appColors;
    return Material(
      color: active ? c.accent : c.surface,
      elevation: 3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: active ? c.accent : c.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onPressed,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: loading
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: active ? Colors.white : c.accent,
                      ),
                    )
                  : Icon(
                      icon,
                      size: 22,
                      color: active ? Colors.white : c.textPrimary,
                    ),
            ),
          ),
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
        title: const Text('Выбор точки на карте'),
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: _selectedPoint,
              initialZoom: _currentZoom,
              minZoom: 4.0,
              maxZoom: 19.0,
              onPositionChanged: (camera, hasGesture) {
                final center = camera.center;
                final zoom = camera.zoom;
                setState(() {
                  _selectedPoint = center;
                  _currentZoom = zoom;
                });
              },
            ),
            children: [
              TileLayer(
                urlTemplate: _isSatellite
                    ? 'https://mt1.google.com/vt/lyrs=y&x={x}&y={y}&z={z}&hl=ru'
                    : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                fallbackUrl: _isSatellite
                    ? 'https://tile.openstreetmap.org/{z}/{x}/{y}.png'
                    : 'https://tile.openstreetmap.de/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.mservice.admin',
                maxZoom: 19,
              ),
            ],
          ),

          // Неподвижная булавка по центру экрана (как в такси)
          IgnorePointer(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Transform.translate(
                    offset: const Offset(0, -18),
                    child: Icon(
                      Icons.location_pin,
                      size: 46,
                      color: c.danger,
                      shadows: const [
                        Shadow(
                          color: Colors.black38,
                          blurRadius: 8,
                          offset: Offset(0, 3),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Верхняя компактная плашка с координатами
          Positioned(
            top: 12,
            left: 16,
            right: 16,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: c.surface.withOpacity(0.95),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: c.border),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black12,
                      blurRadius: 8,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.my_location_rounded,
                        size: 15, color: c.accentText),
                    const SizedBox(width: 6),
                    Text(
                      '${_selectedPoint.latitude.toStringAsFixed(6)}, ${_selectedPoint.longitude.toStringAsFixed(6)}',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Правая панель управления: Слой / Зум / Моё местоположение (на Android)
          Positioned(
            right: 14,
            bottom: 108,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildMapActionButton(
                  icon: _isSatellite
                      ? Icons.map_outlined
                      : Icons.satellite_alt_outlined,
                  tooltip: _isSatellite ? 'Схема (OSM)' : 'Спутник',
                  active: _isSatellite,
                  onPressed: () => setState(() => _isSatellite = !_isSatellite),
                ),
                const SizedBox(height: 8),
                _buildMapActionButton(
                  icon: Icons.add_rounded,
                  tooltip: 'Приблизить',
                  onPressed: () => _zoomBy(1.0),
                ),
                const SizedBox(height: 8),
                _buildMapActionButton(
                  icon: Icons.remove_rounded,
                  tooltip: 'Отдалить',
                  onPressed: () => _zoomBy(-1.0),
                ),
                if (_supportsMobileGps) ...[
                  const SizedBox(height: 10),
                  _buildMapActionButton(
                    icon: Icons.my_location_rounded,
                    tooltip: 'Моё местоположение',
                    loading: _isLocating,
                    onPressed: _isLocating ? null : _goToMyLocation,
                  ),
                ],
              ],
            ),
          ),

          // Нижняя кнопка подтверждения точки
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: c.accent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.radiusControl),
                        ),
                        elevation: 4,
                      ),
                      onPressed: _confirmSelection,
                      icon: const Icon(Icons.check_circle_outline_rounded),
                      label: const Text(
                        'Выбрать эту точку',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
