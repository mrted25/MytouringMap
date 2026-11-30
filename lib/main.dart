import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'package:agora_rtc_engine/agora_rtc_engine.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:http/http.dart' as http;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_options.dart';
import 'services/touring_service.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter_compass/flutter_compass.dart';

const String agoraAppId = '398d30b96cae43aeac064c7a0fa9add8';

const String trialStartDateKey = 'trial_start_date';
const int trialDurationDays = 60;

Future<bool> isTrialExpired() async {
  final prefs = await SharedPreferences.getInstance();

  final savedDate = prefs.getString(trialStartDateKey);

  // Pertama kali aplikasi dijalankan
  if (savedDate == null) {
    await prefs.setString(
      trialStartDateKey,
      DateTime.now().toIso8601String(),
    );

    return false;
  }

  final startDate = DateTime.tryParse(savedDate);

  if (startDate == null) {
    return false;
  }

  final elapsed = DateTime.now().difference(startDate);

  return elapsed.inDays >= trialDurationDays;
}

Future main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  final trialExpired = await isTrialExpired();

  if (!trialExpired) {
    if (FirebaseAuth.instance.currentUser == null) {
      await FirebaseAuth.instance.signInAnonymously();
    }
  }

  runApp(
    MyApp(
      trialExpired: trialExpired,
    ),
  );
}

class MyApp extends StatelessWidget {
  final bool trialExpired;

  const MyApp({
    super.key,
    required this.trialExpired,
  });
  
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Touring Map',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        colorSchemeSeed: Colors.blue,
      ),
      home: trialExpired
    ? const TrialExpiredScreen()
    : const MapScreen(),
    );
  }
}
class TrialExpiredScreen extends StatelessWidget {
  const TrialExpiredScreen({super.key});

  void _exitApp() {
    SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(30),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.lock_clock,
                  size: 80,
                ),

                const SizedBox(height: 25),

                const Text(
                  'Versi Uji Coba 60 Hari',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),

                const SizedBox(height: 15),

                const Text(
                  'Masa uji coba aplikasi telah berakhir.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 17,
                  ),
                ),

                const SizedBox(height: 12),

                const Text(
                  'Untuk melanjutkan penggunaan aplikasi, '
                  'silakan hubungi Mr. Ted. Email mr.ted252907@gmail.com',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                  ),
                ),

                const SizedBox(height: 35),

                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _exitApp,
                    icon: const Icon(Icons.exit_to_app),
                    label: const Text('Keluar'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}


class RouteOption {
  final String label;
  final List<LatLng> points;
  final double distanceKm;
  final double durationMinutes;

  const RouteOption({
    required this.label,
    required this.points,
    required this.distanceKm,
    required this.durationMinutes,
  });
}


class Member {
  final String id;
  final String name;
  final LatLng location;
  final String status;
  final Color color;
  final String vehicleType;
  final double heading;

  Member({
    required this.id,
    required this.name,
    required this.location,
    required this.status,
    required this.color,
    required this.vehicleType,
    required this.heading,
  });
}

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with TickerProviderStateMixin, WidgetsBindingObserver {
  final MapController _mapController = MapController();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  // ==========================================================
  // LOCAL SESSION
  // ==========================================================

  static const String _prefTouringId = 'active_touring_id';
  static const String _prefTouringCode = 'active_touring_code';
  static const String _prefTouringName = 'active_touring_name';
  static const String _prefIsCaptain = 'active_touring_is_captain';
  static const String _prefMyName = 'active_touring_my_name';
  static const String _prefVehicleType = 'active_touring_vehicle_type';
  static const String _prefIsTouring = 'active_touring_is_touring';

  bool _isRestoringSession = false;

  // ==========================================================
  // ROUTE (NULLABLE - DIBUAT KOSONG SECARA DEFAULT)
  // ==========================================================

  LatLng? _titikKumpul;
  LatLng? _destinasi;

  
List<LatLng> _routePoints = [];


  double _routeDistanceKm = 0;
  double _routeDurationMinutes = 0;

  bool _isLoadingRoute = false;
  List _routeOptions = [];

  int _selectedRouteIndex = 0;

  Position? _lastRoutePosition;
  
  // Deteksi penyimpangan dari rute aktif
int _offRouteCount = 0;
DateTime? _lastRerouteTime;

// Ambang awal untuk pengujian
static const double _offRouteThresholdMeters = 45.0;
static const double _maxGpsAccuracyMeters = 25.0;
static const int _offRouteRequiredReadings = 4;
static const int _rerouteCooldownSeconds = 20;

  final double _rerouteDistanceMeters = 50;

  bool _mapPickingMode = false;
  String _pickingTarget = '';

  double _distanceToRouteMeters(
  LatLng position,
  List<LatLng> route,
) {
  if (route.isEmpty) {
    return double.infinity;
  }

  if (route.length == 1) {
    return Geolocator.distanceBetween(
      position.latitude,
      position.longitude,
      route.first.latitude,
      route.first.longitude,
    );
  }

  final latScale = 111320.0;
  final lngScale =
      111320.0 *
      math.cos(position.latitude * math.pi / 180);

  double minDistanceSquared = double.infinity;

  for (int i = 0; i < route.length - 1; i++) {
    final a = route[i];
    final b = route[i + 1];

    final ax =
        (a.longitude - position.longitude) * lngScale;
    final ay =
        (a.latitude - position.latitude) * latScale;

    final bx =
        (b.longitude - position.longitude) * lngScale;
    final by =
        (b.latitude - position.latitude) * latScale;

    final dx = bx - ax;
    final dy = by - ay;
    final lengthSquared = dx * dx + dy * dy;

    double t = 0;

    if (lengthSquared > 0) {
      t = (-(ax * dx) - (ay * dy)) / lengthSquared;
      t = t.clamp(0.0, 1.0);
    }

    final nearestX = ax + t * dx;
    final nearestY = ay + t * dy;

    final distanceSquared =
        nearestX * nearestX + nearestY * nearestY;

    if (distanceSquared < minDistanceSquared) {
      minDistanceSquared = distanceSquared;
    }
  }

  return math.sqrt(minDistanceSquared);
}

  // ==========================================================
  // GPS
  // ==========================================================

  Position? _currentPosition;

  // ==========================================================
  // GPS ANIMATION OPTIMIZATION
  // ==========================================================
  late AnimationController _markerAnimController;
  late Animation<LatLng> _markerAnimation;
  LatLng _oldMarkerPosition = const LatLng(0, 0);

  StreamSubscription? _positionStream;

  double _distanceInKm = 0;
  int _estimatedMinutes = 0;

  String _gpsStatus = 'GPS belum aktif';
  bool _locationReady = false;

  double _heading = 0;
  double _smoothHeading = 0;
bool _hasSmoothHeading = false;
bool _followNavigation = false;
  LatLng? _displayMarkerPosition;
Timer? _markerAnimationTimer;
double _displayMapRotation = 0;
static const double _touringMapZoom = 17;
  
  // ==========================================================
  // TOURING
  // ==========================================================

  bool _isTouring = false;

  DateTime? _touringStartTime = null;

  String? _activeTouringId;
  String? _activeTouringCode;
  String? _activeTouringName;

  bool _isCaptain = false;

  String _myName = 'Road Captain';
  String _myVehicleType = 'Motor';

  StreamSubscription<QuerySnapshot>?
    _membersSubscription;
  
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
    _touringSubscription;

  DateTime? _lastMemberUpload;

  // ==========================================================
  // MEMBERS
  // ==========================================================

  final List _groupMembers = [];

  // ==========================================================
  // VEHICLE
  // ==========================================================

  bool _isMotorMode = true;

  // ==========================================================
  // MAP TILE
  // ==========================================================

  final Map _tileProviders = {
     'Standard': 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    'Standard 1': 'https://api.maptiler.com/maps/streets-v2/{z}/{x}/{y}.png?key=RkfpNHuZd0xE4QOPpOsH',
    'Dark Mode': 'https://api.maptiler.com/maps/streets-v2-dark/{z}/{x}/{y}.png?key=RkfpNHuZd0xE4QOPpOsH',
    'Outdoor': 'https://api.maptiler.com/maps/outdoor-v2/{z}/{x}/{y}.png?key=RkfpNHuZd0xE4QOPpOsH',
    'Satelit': 'https://api.maptiler.com/maps/hybrid/{z}/{x}/{y}.jpg?key=RkfpNHuZd0xE4QOPpOsH',
  };

  String _selectedTile = 'Standard';

  // ==========================================================
  // AGORA PTT
  // ==========================================================

  RtcEngine? _engine;

String? _agoraChannelName;

bool _isPttInitialized = false;
bool _isTalking = false;
bool _isIntercomEnabled = false;
bool _microphoneEnabled = false;
bool _microphoneConnecting = false;
bool _isTestPttJoined = false;
bool _isTestPttTalking = false;

// Volume audio Agora (0-100), disimpan di perangkat masing-masing.
static const String _prefMicVolume = 'agora_mic_volume';
static const String _prefSpeakerVolume = 'agora_speaker_volume';
static const String _prefLanguage = 'app_language';
String _language = 'id';
int _micVolume = 100;
int _speakerVolume = 100;

  // ==========================================================
  // INIT
  // ==========================================================
  
StreamSubscription<CompassEvent>? _compassSubscription;

  @override
@override
void initState() {
  super.initState();
  WidgetsBinding.instance.addObserver(this);

  // 1. Inisialisasi AnimationController
  _markerAnimController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  );

  // 2. Inisialisasi dummy animation agar aman dari LateInitializationError
  _markerAnimation = LatLngTween(
    begin: const LatLng(0, 0),
    end: const LatLng(0, 0),
  ).animate(_markerAnimController);

  // 3. Pasang listener
  _markerAnimController.addListener(() {
    if (mounted) {
      setState(() {
        _displayMarkerPosition = _markerAnimation.value;
      });
    }
  });

  // 4. Tetap nyalakan layar
  WakelockPlus.enable();

  // 5. Inisialisasi GPS
  _initializeGPS();

  // 6. Dengarkan kompas HP
  _compassSubscription = FlutterCompass.events?.listen((event) {
    if (mounted && event.heading != null) {
      setState(() {
        _heading = event.heading!;
      });
    }
  });

  // 7. Post frame callback (Agora & Restore Session)
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    await _loadAudioSettings();
    if (!kIsWeb) {
      await _initAgoraPTT();
    }
    await _restoreTouringSession();
  });
}

  // ==========================================================
  // SAVE LOCAL TOURING SESSION
  // ==========================================================

  Future _saveTouringSession() async {
    if (_activeTouringId == null) {
      return;
    }

    try {
      final prefs = await SharedPreferences.getInstance();

      await prefs.setString(_prefTouringId, _activeTouringId!);
      await prefs.setString(_prefTouringCode, _activeTouringCode ?? '');
      await prefs.setString(_prefTouringName, _activeTouringName ?? '');
      await prefs.setBool(_prefIsCaptain, _isCaptain);
      await prefs.setString(_prefMyName, _myName);
      await prefs.setString(_prefVehicleType, _myVehicleType);
      await prefs.setBool(_prefIsTouring, _isTouring);
    } catch (e) {
      debugPrint('Save touring session error: $e');
    }
  }

  // ==========================================================
  // CLEAR LOCAL TOURING SESSION
  // ==========================================================

  Future _clearTouringSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      await prefs.remove(_prefTouringId);
      await prefs.remove(_prefTouringCode);
      await prefs.remove(_prefTouringName);
      await prefs.remove(_prefIsCaptain);
      await prefs.remove(_prefMyName);
      await prefs.remove(_prefVehicleType);
      await prefs.remove(_prefIsTouring);
    } catch (e) {
      debugPrint('Clear touring session error: $e');
    }
  }

  // ==========================================================
  // RESTORE TOURING SESSION
  // ==========================================================

  Future _restoreTouringSession() async {
    if (_isRestoringSession || !mounted) {
      return;
    }

    _isRestoringSession = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      final touringId = prefs.getString(_prefTouringId);

      if (touringId == null || touringId.isEmpty) {
        return;
      }

      final touringDoc =
          await _firestore.collection('tourings').doc(touringId).get();

      if (!touringDoc.exists) {
        await _clearTouringSession();
        return;
      }

      final data = touringDoc.data();
      if (data == null) {
        await _clearTouringSession();
        return;
      }

      final rootStatus = data['status']?.toString() ?? 'waiting';
      if (rootStatus == 'finished') {
        await _clearTouringSession();
        return;
      }

      final savedCode = prefs.getString(_prefTouringCode) ??
          data['code']?.toString() ??
          '';
      final savedName = prefs.getString(_prefTouringName) ??
          data['name']?.toString() ??
          'Touring';
      final savedIsCaptain = prefs.getBool(_prefIsCaptain) ?? false;
      final savedMyName = prefs.getString(_prefMyName) ??
          (savedIsCaptain ? 'Road Captain' : 'Member');
      final savedVehicle = prefs.getString(_prefVehicleType) ?? 'Motor';
      final savedIsTouring = prefs.getBool(_prefIsTouring) ?? false;

      
final startLat = (data['startLat'] as num?)?.toDouble();
final startLng = (data['startLng'] as num?)?.toDouble();

final rawDestinationLat =
    (data['destinationLat'] as num?)?.toDouble();
final rawDestinationLng =
    (data['destinationLng'] as num?)?.toDouble();

final bool hasValidDestination =
    rawDestinationLat != null &&
    rawDestinationLng != null &&
    rawDestinationLat >= -90 &&
    rawDestinationLat <= 90 &&
    rawDestinationLng >= -180 &&
    rawDestinationLng <= 180 &&
    !(rawDestinationLat == 0 && rawDestinationLng == 0);

final double? destinationLat =
    hasValidDestination ? rawDestinationLat : null;
final double? destinationLng =
    hasValidDestination ? rawDestinationLng : null;

      if (!mounted) return;

      final shouldContinue = await _showResumeTouringDialog(
        touringName: savedName,
        touringCode: savedCode,
        isCaptain: savedIsCaptain,
        isTouring: savedIsTouring,
      );

      if (!shouldContinue) {
        setState(() {
          _activeTouringId = touringId;
          _activeTouringCode = savedCode;
          _activeTouringName = savedName;
          _isCaptain = savedIsCaptain;
          _myName = savedMyName;
          _myVehicleType = savedVehicle;
          _isMotorMode = savedVehicle.toLowerCase() == 'motor' ||
              savedVehicle.toLowerCase() == 'scooter';
        });

        await _saveMyMember(status: 'Left');
        await _clearTouringSession();

        if (mounted) {
          setState(() {
            _activeTouringId = null;
            _activeTouringCode = null;
            _activeTouringName = null;
            _isCaptain = false;
            _isTouring = false;
            _groupMembers.clear();
          });
        }
        return;
      }

      setState(() {
        _activeTouringId = touringId;
        _activeTouringCode = savedCode;
        _activeTouringName = savedName;
        _isCaptain = savedIsCaptain;
        _myName = savedMyName;
        _myVehicleType = savedVehicle;
        _isTouring = savedIsTouring;
          _followNavigation = savedIsTouring;
        _isMotorMode = savedVehicle.toLowerCase() == 'motor' ||
            savedVehicle.toLowerCase() == 'scooter';

        if (startLat != null && startLng != null) {
          _titikKumpul = LatLng(startLat, startLng);
        }

        if (destinationLat != null && destinationLng != null) {
  _destinasi = LatLng(destinationLat, destinationLng);
} else {
  _destinasi = null;
  _routePoints.clear();
}
      });

      await WakelockPlus.enable();

      _subscribeToTouringMembers(touringId);

      await _joinAgoraTouringChannel(
  touringId,
);

      await _saveMyMember(
        status: _isTouring ? 'Riding' : 'Joined',
      );

      if (_currentPosition != null && _destinasi != null) {
        await _getRoadRoute(fromCurrentLocation: _isTouring);
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _isTouring
                  ? 'Touring sebelumnya dilanjutkan.'
                  : 'Touring sebelumnya ditemukan.',
            ),
          ),
        );
      }
    } catch (e) {
      debugPrint('Restore touring session error: $e');
    } finally {
      _isRestoringSession = false;
    }
  }

  // ==========================================================
  // RESUME DIALOG
  // ==========================================================

  Future _showResumeTouringDialog({
    required String touringName,
    required String touringCode,
    required bool isCaptain,
    required bool isTouring,
  }) async {
    if (!mounted) return false;

    final result = await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.restore, color: Colors.blue),
              const SizedBox(width: 10),
              const Expanded(child: Text('Touring Sebelumnya Ditemukan')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                touringName.isEmpty ? 'Touring' : touringName,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(Icons.confirmation_number, size: 18),
                  const SizedBox(width: 8),
                  Text('Kode: $touringCode'),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    isCaptain
                        ? Icons.admin_panel_settings
                        : Icons.person,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(isCaptain ? 'Road Captain' : 'Anggota'),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.directions_car, size: 18),
                  const SizedBox(width: 8),
                  Text(
                    isTouring
                        ? 'Status: Sedang Touring'
                        : 'Status: Belum dimulai',
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const Text('Data touring masih tersimpan di perangkat ini.'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keluar dari Sesi'),
            ),
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(context, true),
              icon: const Icon(Icons.play_arrow),
              label: const Text('Lanjutkan Touring'),
            ),
          ],
        );
      },
    );

    return result == true;
  }

  // ==========================================================
  // GPS
  // ==========================================================

  Future _initializeGPS() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();

      if (!serviceEnabled) {
        if (mounted) {
          setState(() {
            _gpsStatus = 'GPS mati';
          });
        }
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();

      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() {
            _gpsStatus = 'Izin GPS ditolak';
          });
        }
        return;
      }

      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );

      _handlePosition(position);

      // LANGSUNG GESER PETA KE LOKASI GPS PERTAMA KALI KETEMU
      _mapController.move(
        LatLng(position.latitude, position.longitude),
        16,
      );

      _positionStream = Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 1, // Perbarui setiap bergeser 1 meter
          forceLocationManager: true, // Paksa hardware GPS tetap mengirim data
          intervalDuration: const Duration(milliseconds: 1000),
        ),
      ).listen(_handlePosition);

      if (mounted) {
        setState(() {
          _gpsStatus = 'GPS aktif';
          _locationReady = true;
        });
      }
    } catch (e) {
      debugPrint('GPS error: $e');

      if (mounted) {
        setState(() {
          _gpsStatus = 'GPS error';
        });
      }
    }
  }

  // ==========================================================
  // REFRESH / RECONNECT GPS
  // ==========================================================

  Future _refreshGPS() async {
    try {
      if (mounted) {
        setState(() {
          _locationReady = false;
          _gpsStatus = 'Menghubungkan GPS...';
        });
      }

      await _positionStream?.cancel();
      _positionStream = null;

      await Future.delayed(const Duration(milliseconds: 300));
      await _initializeGPS();
    } catch (e) {
      debugPrint('GPS refresh error: $e');

      if (mounted) {
        setState(() {
          _locationReady = false;
          _gpsStatus = 'GPS error';
        });
      }
    }
  }

  void _smoothMapRotation(double targetHeading) {
  if (!_followNavigation) return;

  double target = -targetHeading;

  double diff = target - _displayMapRotation;

  // Ambil rotasi terpendek
  while (diff > 180) {
    diff -= 360;
  }

  while (diff < -180) {
    diff += 360;
  }

  // Semakin kecil nilainya, semakin halus
  _displayMapRotation += diff * 0.12;

  if (_displayMapRotation > 180) {
    _displayMapRotation -= 360;
  } else if (_displayMapRotation < -180) {
    _displayMapRotation += 360;
  }

  _mapController.rotate(_displayMapRotation);
}
  
  
// ==========================================================
  // ANIMASI MARKER REAL-TIME (OPTIMAL UNTUK KECEPATAN TINGGI)
  // ==========================================================
  void _animateMarkerTo(Position position) {
    final target = LatLng(
      position.latitude,
      position.longitude,
    );

    // 1. Jika posisi awal belum ada, langsung set ke target
    if (_displayMarkerPosition == null) {
      setState(() {
        _displayMarkerPosition = target;
        _oldMarkerPosition = target;
      });
      return;
    }

    // 2. Hitung jarak perpindahan GPS
    final distanceMeters = Geolocator.distanceBetween(
      _displayMarkerPosition!.latitude,
      _displayMarkerPosition!.longitude,
      target.latitude,
      target.longitude,
    );

    // 3. Jika GPS melompat terlalu jauh (> 50m), langsung pindahkan tanpa animasi
    if (distanceMeters > 50) {
      _markerAnimController.stop();
      setState(() {
        _displayMarkerPosition = target;
        _oldMarkerPosition = target;
      });
      return;
    }

    // 4. Jalankan animasi dari titik saat ini ke koordinat baru
    _oldMarkerPosition = _displayMarkerPosition!;

    _markerAnimation = LatLngTween(
      begin: _oldMarkerPosition,
      end: target,
    ).animate(
      CurvedAnimation(
        parent: _markerAnimController,
        curve: Curves.linear, // Linier agar gerakan konstan mengejar GPS
      ),
    );

    // Reset dan jalankan animasi dari 0ms ke 1000ms
    _markerAnimController.forward(from: 0.0);
  }
      
void _handlePosition(Position position) {
  if (!mounted) return;

  // 1. UPDATE HEADING DENGAN SMOOTHING
  if (position.heading >= 0 && position.speed > 1.0) {
    final newHeading = position.heading;

    if (!_hasSmoothHeading) {
      _smoothHeading = newHeading;
      _hasSmoothHeading = true;
    } else {
      double diff = newHeading - _smoothHeading;

      if (diff > 180) {
        diff -= 360;
      } else if (diff < -180) {
        diff += 360;
      }

      _smoothHeading += diff * 0.35;

      if (_smoothHeading < 0) {
        _smoothHeading += 360;
      } else if (_smoothHeading >= 360) {
        _smoothHeading -= 360;
      }
    }

    _heading = _smoothHeading;
  }

  // 2. UPDATE POSISI + MARKER SEGERA (TANPA DELAY/ANIMASI BERAT)
  final newLocation = LatLng(position.latitude, position.longitude);

  setState(() {
    _currentPosition = position;
    _displayMarkerPosition = newLocation; // Langsung update posisi marker

    if (_destinasi != null) {
      _distanceInKm = Geolocator.distanceBetween(
            position.latitude,
            position.longitude,
            _destinasi!.latitude,
            _destinasi!.longitude,
          ) / 1000;

      _estimatedMinutes = (_distanceInKm / 40 * 60).round();
    }

    _gpsStatus = 'GPS aktif';
    _locationReady = true;
  });

  // 3. AUTO ROTASI / IKUTI NAVIGASI PETA
  if (_followNavigation) {
    _mapController.moveAndRotate(
      newLocation,
      _mapController.camera.zoom,
      -_heading,
    );
  }

  // 4. KIRIM LOKASI KE FIRESTORE (DEBOUNCE / TIMED)
  if (_activeTouringId != null) {
    _updateMyMemberLocation(position);
  }

    // 6. REROUTE OTOMATIS
    if (_isCaptain && _isTouring && _destinasi != null) {
      if (_routePoints.isEmpty) {
        _offRouteCount = 0;

        if (!_isLoadingRoute) {
          _getRoadRoute(fromCurrentLocation: true);
        }
      } else if (!_isLoadingRoute) {
        if (position.accuracy > _maxGpsAccuracyMeters) {
          _offRouteCount = 0;
        } else {
          final currentPoint = LatLng(
            position.latitude,
            position.longitude,
          );

          final distanceToRoute = _distanceToRouteMeters(
            currentPoint,
            _routePoints,
          );

          if (distanceToRoute > _offRouteThresholdMeters) {
            _offRouteCount++;
          } else {
            _offRouteCount = 0;
          }

          final now = DateTime.now();
          final canReroute = _lastRerouteTime == null ||
              now.difference(_lastRerouteTime!).inSeconds >=
                  _rerouteCooldownSeconds;

          if (_offRouteCount >= _offRouteRequiredReadings && canReroute) {
            _offRouteCount = 0;
            _lastRerouteTime = now;

            _getRoadRoute(fromCurrentLocation: true);
          }
        }
      }
    }
  }

// ==========================================================
// CENTER LOCATION
// ==========================================================

void _centerMyLocation() {
  if (_currentPosition == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Lokasi GPS belum tersedia.'),
      ),
    );
    return;
  }

  final point = LatLng(
    _currentPosition!.latitude,
    _currentPosition!.longitude,
  );

  _mapController.move(
    point,
    _mapController.camera.zoom,
  );
}

// ==========================================================
// FOLLOW TOURING POSITION
// ==========================================================

void _followTouringPosition(Position position) {
  if (!_followNavigation) return;

  final point = LatLng(
    position.latitude,
    position.longitude,
  );

  _mapController.move(
    point,
    _touringMapZoom,
  );
}

    // ==========================================================
  // OSRM ROUTE
  // ==========================================================
    Future _getRoadRoute({
  bool fromCurrentLocation = true,
}) async {
  
  if (_isLoadingRoute) return;

  final destination = _destinasi;

  if (destination == null) {
    debugPrint('Rute dibatalkan: tujuan belum ditentukan.');
    return;
  }

  // Validasi koordinat tujuan.
  if (!destination.latitude.isFinite ||
      !destination.longitude.isFinite ||
      destination.latitude < -90 ||
      destination.latitude > 90 ||
      destination.longitude < -180 ||
      destination.longitude > 180 ||
      (destination.latitude == 0 &&
          destination.longitude == 0)) {
    debugPrint(
      'Rute dibatalkan: koordinat tujuan tidak valid '
      '${destination.latitude}, ${destination.longitude}',
    );
    return;
  }

  LatLng? start;

  if (fromCurrentLocation) {
    if (_currentPosition == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Lokasi GPS belum tersedia.'),
          ),
        );
      }
      return;
    }

    start = LatLng(
      _currentPosition!.latitude,
      _currentPosition!.longitude,
    );
  } else {
    start = _titikKumpul;
  }

  if (start == null) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Titik kumpul belum ditentukan.'),
        ),
      );
    }
    return;
  }

  // Validasi koordinat awal.
  if (!start.latitude.isFinite ||
      !start.longitude.isFinite ||
      start.latitude < -90 ||
      start.latitude > 90 ||
      start.longitude < -180 ||
      start.longitude > 180 ||
      (start.latitude == 0 && start.longitude == 0)) {
    debugPrint('Rute dibatalkan: koordinat awal tidak valid.');
    return;
  }

  // Hindari permintaan rute jika kedua titik sama.
  if (start.latitude == destination.latitude &&
      start.longitude == destination.longitude) {
    debugPrint('Rute dibatalkan: titik awal dan tujuan sama.');
    return;
  }

  if (mounted) {
    setState(() {
      _isLoadingRoute = true;
    });
  }


  try {
    // ========================================================
    // HEIGIT VIA VERCEL
    // ========================================================
    
debugPrint(
  'ROUTE START LAT=${start.latitude}, LNG=${start.longitude}',
);

debugPrint(
  'ROUTE DEST LAT=${destination.latitude}, LNG=${destination.longitude}',
);
    final uri = Uri.parse(
      'https://mytouringmap.vercel.app/api/route',
    ).replace(
      queryParameters: {
        'start':
            '${start.longitude},${start.latitude}',
        'end':
    '${destination.longitude},${destination.latitude}',
        'profile': 'driving-car',
      },
    );

    debugPrint(
      'HEIGIT REQUEST: $uri',
    );

    final response = await http.get(uri);

    debugPrint(
      'HEIGIT RESPONSE: ${response.statusCode}',
    );

    debugPrint(
      'HEIGIT BODY LENGTH: ${response.body.length}',
    );

    if (response.statusCode != 200) {
      throw Exception(
        'HeiGIT HTTP ${response.statusCode}: '
        '${response.body}',
      );
    }

    final data = jsonDecode(response.body);

    // ========================================================
    // FEATURE
    // ========================================================

    final features = data['features'] as List?;

    if (features == null || features.isEmpty) {
      throw Exception(
        'HeiGIT tidak mengembalikan rute.',
      );
    }

    final feature = features.first as Map;

    // ========================================================
    // GEOMETRY
    // ========================================================

    final geometry = feature['geometry'] as Map?;

    if (geometry == null) {
      throw Exception(
        'Geometry HeiGIT tidak ditemukan.',
      );
    }

    final coordinates =
        geometry['coordinates'] as List?;

    if (coordinates == null ||
        coordinates.isEmpty) {
      throw Exception(
        'Geometry rute kosong.',
      );
    }

    // ========================================================
    // KONVERSI COORDINATE
    //
    // HeiGIT:
    // [longitude, latitude]
    //
    // Flutter:
    // LatLng(latitude, longitude)
    // ========================================================

    final points = <LatLng>[];

    for (final item in coordinates) {
      if (item is List &&
          item.length >= 2 &&
          item[0] is num &&
          item[1] is num) {
        points.add(
          LatLng(
            (item[1] as num).toDouble(),
            (item[0] as num).toDouble(),
          ),
        );
      }
    }

    if (points.length < 2) {
      throw Exception(
        'Jumlah titik rute tidak cukup: ${points.length}',
      );
    }

    debugPrint(
      'HEIGIT POINTS: ${points.length}',
    );

    // ========================================================
    // DISTANCE & DURATION
    // ========================================================

    final properties =
        feature['properties'] as Map?;

    if (properties == null) {
      throw Exception(
        'Properties HeiGIT tidak ditemukan.',
      );
    }

    final summary =
    properties['summary'] as Map?;

if (summary == null) {
  throw Exception(
    'Summary HeiGIT tidak ditemukan.',
  );
}
    
final distanceValue = summary['distance'];
final durationValue = summary['duration'];

if (distanceValue is! num ||
    durationValue is! num) {
  throw Exception(
    'Jarak atau durasi HeiGIT tidak valid.',
  );
}

final distanceMeters = distanceValue.toDouble();
final durationSeconds = durationValue.toDouble();

if (!distanceMeters.isFinite ||
    !durationSeconds.isFinite ||
    distanceMeters <= 0 ||
    durationSeconds <= 0) {
  throw Exception(
    'Jarak atau durasi HeiGIT tidak masuk akal.',
  );
}

final distanceKm = distanceMeters / 1000;
final durationMinutes = durationSeconds / 60;

debugPrint('HEIGIT DISTANCE: $distanceKm km');
debugPrint('HEIGIT DURATION: $durationMinutes min');


    // ========================================================
    // ROUTE OPTION
    // ========================================================

    final options = <RouteOption>[
      RouteOption(
        label: _t('Rute tercepat'),
        points: points,
        distanceKm: distanceKm,
        durationMinutes: durationMinutes,
      ),
    ];

    int selectedIndex = _selectedRouteIndex;

    if (selectedIndex >= options.length) {
      selectedIndex = 0;
    }

    final selected = options[selectedIndex];

    // ========================================================
    // PENTING:
    // TAMPILKAN RUTE KE MAP TERLEBIH DAHULU
    // JANGAN MENUNGGU FIRESTORE
    // ========================================================

    if (mounted) {
      setState(() {
        _routeOptions = options;
        _selectedRouteIndex = selectedIndex;
        _routePoints = selected.points;
        _routeDistanceKm =
            selected.distanceKm;
        _routeDurationMinutes =
            selected.durationMinutes;
        _isLoadingRoute = false;
      });
    }

    // ========================================================
    // SIMPAN POSISI UNTUK REROUTE
    // ========================================================

    if (fromCurrentLocation) {
      _lastRoutePosition =
          _currentPosition;
    }

    // ========================================================
    // SIMPAN ROUTE KE FIRESTORE
    //
    // Dilakukan SETELAH garis tampil.
    // Jadi kalau Firestore bermasalah,
    // garis tetap terlihat.
    // ========================================================

    if (_isCaptain &&
        _activeTouringId != null) {
      try {
        final routeGeoPoints =
            selected.points
                .map<GeoPoint>(
                  (point) => GeoPoint(
                    point.latitude,
                    point.longitude,
                  ),
                )
                .toList();

        await TouringService()
            .updateTouringRoute(
          touringId:
              _activeTouringId!,
          routePoints:
              routeGeoPoints,
          startLat:
              start.latitude,
          startLng:
              start.longitude,
          destinationLat:
    destination.latitude,
destinationLng:
    destination.longitude,
          distanceKm:
              selected.distanceKm,
          durationMinutes:
              selected.durationMinutes,
        );

        debugPrint(
          'HEIGIT ROUTE SAVED TO FIRESTORE',
        );
      } catch (e) {
        debugPrint(
          'Save touring route error: $e',
        );
      }
    }

    // ========================================================
    // BERHASIL
    // ========================================================

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${_t('Rute HeiGIT berhasil:')} '
            '${distanceKm.toStringAsFixed(1)} km • '
            '${durationMinutes.round()} ${_t('menit')}',
          ),
          duration:
              const Duration(seconds: 3),
        ),
      );
    }

  } catch (e) {
    debugPrint('HeiGIT Route error: $e');

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${_t('Rute HeiGIT gagal:')}\n$e'),
          duration: const Duration(seconds: 6),
        ),
      );
    }
  } finally {
    if (mounted) {
      setState(() {
        _isLoadingRoute = false;
      });
    }
  }
}


  // ==========================================================
  // START TOURING
  // ==========================================================

  Future _startTouring() async {
    if (_activeTouringId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_t('Buat atau join touring terlebih dahulu.')),
        ),
      );
      return;
    }

    if (_currentPosition == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Lokasi GPS belum tersedia.')),
      );
      return;
    }

    setState(() {
  _isTouring = true;
  _touringStartTime = DateTime.now();
  _followNavigation = true;
});
    
await WakelockPlus.enable();
    
    if (_isCaptain && _activeTouringId != null) {
      try {
        await _firestore
            .collection('tourings')
            .doc(_activeTouringId)
            .set(
          {
            'status': 'active',
            'startedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      } catch (e) {
        debugPrint('Update touring active error: $e');
      }
    }

    await _getRoadRoute(fromCurrentLocation: true);
    if (_currentPosition != null) {
  _followTouringPosition(_currentPosition!);
}
    await _saveMyMember(status: 'Riding');
    await _saveTouringSession();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Touring dimulai')),
      );
    }
  }

  // ==========================================================
  // STOP TOURING
  // ==========================================================

  Future _stopTouring() async {
    setState(() {
  _isTouring = false;
  _followNavigation = false;
});

    await _saveMyMember(status: 'Stopped');
    await _saveTouringSession();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Touring dihentikan sementara')),
      );
    }
  }

  // ==========================================================
  // FINISH TOURING
  // ==========================================================

  Future _finishTouring() async {
  final touringId = _activeTouringId;
  if (touringId == null) return;

  final confirmed = await showDialog(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: const Text('Selesaikan Touring?'),
        content: const Text(
          'Touring akan ditandai sebagai selesai. '
          'Setelah selesai, sesi ini tidak akan ditawarkan lagi '
          'saat aplikasi dibuka.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_t('Batal')),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.flag),
            label: const Text('Selesaikan'),
          ),
        ],
      );
    },
  );

  if (confirmed != true) return;

  try {
    // Matikan wakelock
    await WakelockPlus.disable();

    // Tandai touring berhenti
    if (mounted) {
      setState(() {
        _isTouring = false;
      });
    }

    // Simpan status member
    await _saveMyMember(status: 'Finished');

    // Kalau Road Captain, tandai touring selesai di Firestore
    if (_isCaptain) {
      await _firestore
          .collection('tourings')
          .doc(touringId)
          .set(
        {
          'status': 'finished',
          'finishedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    }

    // Keluar dari channel Agora
    if (_engine != null) {
      try {
        await _engine!.leaveChannel();
      } catch (_) {}
    }

    _agoraChannelName = null;

    // Hapus session lokal
    await _clearTouringSession();

    // Hentikan listener member
    await _membersSubscription?.cancel();

    if (mounted) {
      setState(() {
        _activeTouringId = null;
        _activeTouringCode = null;
        _activeTouringName = null;
        _isCaptain = false;
        _isTouring = false;
        _groupMembers.clear();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Touring telah diselesaikan.'),
        ),
      );
    }
  } catch (e) {
    debugPrint('Finish touring error: $e');
  }
}

  // ==========================================================
  // LEAVE TOURING - MEMBER
  // ==========================================================

  Future _leaveTouring() async {
    final touringId = _activeTouringId;
    if (touringId == null) return;

    final confirmed = await showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Keluar dari Touring?'),
          content: const Text(
            'Anda akan keluar dari sesi touring di perangkat ini. '
            'Touring tetap berjalan untuk anggota lainnya.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_t('Batal')),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Keluar'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;

    try {
      await _saveMyMember(status: 'Left');
      await _clearTouringSession();
      await _membersSubscription?.cancel();

      if (mounted) {
        setState(() {
          _activeTouringId = null;
          _activeTouringCode = null;
          _activeTouringName = null;
          _isCaptain = false;
          _isTouring = false;
          _groupMembers.clear();
        });

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Anda telah keluar dari touring.')),
        );
      }
    } catch (e) {
      debugPrint('Leave touring error: $e');
    }
  }

  // ==========================================================
  // NOMINATIM SEARCH
  // ==========================================================

  Future<List<Map<String, dynamic>>> _searchPlaces(
  String query,
) async {
    final trimmed = query.trim();

    if (trimmed.isEmpty) return [];

    final uri = Uri.https(
      'nominatim.openstreetmap.org',
      '/search',
      {
        'q': trimmed,
        'format': 'jsonv2',
        'limit': '8',
        'countrycodes': 'id',
        'addressdetails': '1',
        'accept-language': 'id',
      },
    );

    final response = await http.get(
      uri,
      headers: const {
        'User-Agent':
            'TouringMap/1.0 (Flutter OpenStreetMap Nominatim client)',
        'Accept': 'application/json',
      },
    );

    if (response.statusCode != 200) {
      throw Exception('Pencarian tempat gagal (HTTP ${response.statusCode})');
    }

    final decoded = jsonDecode(response.body);

    if (decoded is! List) return [];

    return decoded
    .whereType<Map>()
    .map<Map<String, dynamic>>(
      (item) => Map<String, dynamic>.from(item),
    )
    .toList();
  }

  // ==========================================================
  // SEARCH PLACE DIALOG
  // ==========================================================

  Future<void> _showPlaceSearchDialog(String target) async {
  final controller = TextEditingController();
  List<Map<String, dynamic>> results = [];
  bool isSearching = false;

    await showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            Future doSearch() async {
              final query = controller.text.trim();
              if (query.isEmpty) return;

              setDialogState(() {
                isSearching = true;
                results = [];
              });

              try {
                final searchResults = await _searchPlaces(query);

                if (context.mounted) {
                  setDialogState(() {
                    results = searchResults;
                    isSearching = false;
                  });
                }
              } catch (e) {
                if (context.mounted) {
                  setDialogState(() {
                    isSearching = false;
                  });

                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Gagal mencari tempat: $e')),
                  );
                }
              }
            }

            return AlertDialog(
              title: Row(
                children: [
                  Icon(
                    target == 'start' ? Icons.location_on : Icons.flag,
                    color: target == 'start' ? Colors.green : Colors.red,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      target == 'start'
                          ? _t('Cari Titik Kumpul')
                          : _t('Cari Destinasi'),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: double.maxFinite,
                height: 420,
                child: Column(
                  children: [
                    TextField(
                      controller: controller,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => doSearch(),
                      decoration: InputDecoration(
                        hintText: _t('Contoh: Indomaret Cibinong'),
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: IconButton(
                          onPressed: isSearching ? null : doSearch,
                          icon: const Icon(Icons.search),
                        ),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (isSearching)
                      const Padding(
                        padding: EdgeInsets.all(20),
                        child: CircularProgressIndicator(),
                      )
                    else if (results.isEmpty)
                      const Expanded(
                        child: Center(
                          child: Text(
                            _t('Ketik nama tempat lalu tekan cari.'),,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    else
                      Expanded(
                        child: ListView.separated(
                          itemCount: results.length,
                          separatorBuilder: (context, index) =>
                              const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final result = results[index];
                            final displayName =
                                result['display_name']?.toString() ??
                                    'Tempat tanpa nama';

                            final lat = double.tryParse(
                              result['lat']?.toString() ?? '',
                            );
                            final lon = double.tryParse(
                              result['lon']?.toString() ?? '',
                            );

                            return ListTile(
                              leading: Icon(
                                target == 'start'
                                    ? Icons.location_on
                                    : Icons.flag,
                                color: target == 'start'
                                    ? Colors.green
                                    : Colors.red,
                              ),
                              title: Text(
                                displayName,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: lat == null || lon == null
                                  ? null
                                  : () {
                                      final point = LatLng(lat, lon);

                                      if (target == 'start') {
                                        setState(() {
                                          _titikKumpul = point;
                                        });
                                      } else {
                                        setState(() {
                                          _destinasi = point;
                                        });
                                      }

                                      Navigator.pop(context);

                                      if (_destinasi != null) {
                                        _getRoadRoute(
                                          fromCurrentLocation: _isTouring,
                                        );
                                      }

                                      _mapController.move(point, 16);
                                    },
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(_t('Tutup')),
                ),
              ],
            );
          },
        );
      },
    );

    controller.dispose();
  }

  // ==========================================================
  // SET ROUTE
  // ==========================================================

  Future _showSetRouteDialog() async {
    await showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(_t('Atur Rute')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.location_on, color: Colors.green),
                  title: Text(
                    _t('Titik Kumpul'),
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(
                    _titikKumpul != null
                        ? '${_titikKumpul!.latitude.toStringAsFixed(6)}, '
                            '${_titikKumpul!.longitude.toStringAsFixed(6)}'
                        : _t('Belum ditentukan'),
                  ),
                  trailing: IconButton(
                    tooltip: _t('Cari tempat'),
                    icon: const Icon(Icons.search),
                    onPressed: () {
                      Navigator.pop(context);
                      _showPlaceSearchDialog('start');
                    },
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    setState(() {
                      _mapPickingMode = true;
                      _pickingTarget = 'start';
                    });
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(_t('Tap map untuk memilih titik kumpul.')),
                      ),
                    );
                  },
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.flag, color: Colors.red),
                  title: Text(
                    _t('Destinasi'),
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(
                    _destinasi != null
                        ? '${_destinasi!.latitude.toStringAsFixed(6)}, '
                            '${_destinasi!.longitude.toStringAsFixed(6)}'
                        : _t('Belum ditentukan'),
                  ),
                  trailing: IconButton(
                    tooltip: _t('Cari tempat'),
                    icon: const Icon(Icons.search),
                    onPressed: () {
                      Navigator.pop(context);
                      _showPlaceSearchDialog('destination');
                    },
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    setState(() {
                      _mapPickingMode = true;
                      _pickingTarget = 'destination';
                    });
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(_t('Tap map untuk memilih destinasi.')),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      if (_currentPosition != null) {
                        setState(() {
                          _titikKumpul = LatLng(
                            _currentPosition!.latitude,
                            _currentPosition!.longitude,
                          );
                        });
                        if (_destinasi != null) {
                          _getRoadRoute(fromCurrentLocation: _isTouring);
                        }
                      } else {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Lokasi GPS belum tersedia.'),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.my_location),
                    label: Text(
                      _t('Gunakan Lokasi Saya sebagai Titik Kumpul'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ==========================================================
  // MAP TAP
  // ==========================================================

  void _handleMapTap(TapPosition tapPosition, LatLng point) {
    if (!_mapPickingMode) {
      _selectRouteFromMapTap(point);
      return;
    }

    if (_pickingTarget == 'start') {
      setState(() {
        _titikKumpul = point;
        _mapPickingMode = false;
        _pickingTarget = '';
      });
    } else if (_pickingTarget == 'destination') {
      setState(() {
        _destinasi = point;
        _mapPickingMode = false;
        _pickingTarget = '';
      });
    }

    if (_destinasi != null) {
      _getRoadRoute(fromCurrentLocation: _isTouring);
    }
  }

  void _selectRouteFromMapTap(LatLng tapPoint) {
    if (_routeOptions.isEmpty) return;

    const distance = Distance();
    int? nearestRouteIndex;
    double nearestDistance = double.infinity;

    for (int i = 0; i < _routeOptions.length; i++) {
      final route = _routeOptions[i];

      for (final point in route.points) {
        final meters = distance.as(LengthUnit.Meter, tapPoint, point);

        if (meters < nearestDistance) {
          nearestDistance = meters;
          nearestRouteIndex = i;
        }
      }
    }

    if (nearestRouteIndex == null || nearestDistance > 100) return;

    final selected = _routeOptions[nearestRouteIndex];

    if (mounted) {
      setState(() {
        _selectedRouteIndex = nearestRouteIndex!;
        _routePoints = selected.points;
        _routeDistanceKm = selected.distanceKm;
        _routeDurationMinutes = selected.durationMinutes;
      });
    }
  }

  // ==========================================================
  // CREATE TOURING
  // ==========================================================

  Future _showCreateTouringDialog() async {
    final nameController = TextEditingController();

    await showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(_t('Buat Touring')),
          content: TextField(
            controller: nameController,
            decoration: InputDecoration(
              labelText: _t('Nama Touring'),
              hintText: _t('Contoh: Touring Bogor'),
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_t('Batal')),
            ),
            ElevatedButton(
              onPressed: () async {
                final name = nameController.text.trim();
                if (name.isEmpty) return;

                Navigator.pop(context);
                await _createTouring(name);
              },
              child: Text(_t('Buat')),
            ),
          ],
        );
      },
    );

    nameController.dispose();
  }

  Future _createTouring(String name) async {
  try {
    final user = FirebaseAuth.instance.currentUser;

    if (user == null) {
      throw Exception(
        'Firebase user belum tersedia.',
      );
    }

    final service = TouringService();

    final result = await service.createTouring(
  name: name,
  captainId: user.uid,
  captainName: 'Road Captain',
  startLat:
      _titikKumpul?.latitude ??
      _currentPosition?.latitude ??
      0,
  startLng:
      _titikKumpul?.longitude ??
      _currentPosition?.longitude ??
      0,
  destinationLat:
      _destinasi?.latitude ?? 0,
  destinationLng:
      _destinasi?.longitude ?? 0,
);

final touringId = result['touringId']!;
final code = result['code']!;

    setState(() {
  _activeTouringId = touringId;
  _activeTouringCode = code;
  _activeTouringName = name;
  _isCaptain = true;
  _myName = 'Road Captain';
  _myVehicleType = _isMotorMode ? 'Motor' : 'SUV';
});
    
    // SIMPAN SESI LOKAL
    await _saveTouringSession();

    // SIMPAN MEMBER
    await _saveMyMember(
      status: 'Joined',
    );

    // SUBSCRIBE MEMBER
    _subscribeToTouringMembers(touringId);

    // TAMPILKAN KODE TOURING
    await _showTouringCreatedDialog(
      name,
      code,
    );
  } catch (e) {
    debugPrint(
      'Create touring error: $e',
    );

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Gagal membuat touring: $e',
          ),
        ),
      );
    }
  }
}

  // ==========================================================
  // TOURING CODE DIALOG
  // ==========================================================

  Future _showTouringCreatedDialog(String name, String code) async {
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        return AlertDialog(
          title: Text(_t('Touring Berhasil Dibuat')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 20),
              Text(_t('Kode Touring')),
              const SizedBox(height: 8),
              SelectableText(
                code,
                style: const TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 5,
                ),
              ),
              const SizedBox(height: 15),
              Text(
                _t('Bagikan kode ini kepada anggota touring.'),
                textAlign: TextAlign.center,
              ),
            ],
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: code));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(_t('Kode berhasil disalin.'))),
                  );
                }
              },
              icon: const Icon(Icons.copy),
              label: const Text('Copy'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        );
      },
    );
  }

  // ==========================================================
  // JOIN TOURING
  // ==========================================================

  Future _showJoinTouringDialog() async {
    final codeController = TextEditingController();
    final nameController = TextEditingController();
    String selectedVehicle = 'Motor';

    await showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text(_t('Join Touring')),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: codeController,
                      textCapitalization: TextCapitalization.characters,
                      decoration: InputDecoration(
                        labelText: _t('Kode Touring'),
                        hintText: 'Contoh: A7K9P2',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.confirmation_number),
                      ),
                    ),
                    const SizedBox(height: 15),
                    TextField(
                      controller: nameController,
                      decoration: InputDecoration(
                        labelText: _t('Nama Anggota'),
                        hintText: _t('Masukkan nama'),
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.person),
                      ),
                    ),
                    const SizedBox(height: 15),
                    DropdownButtonFormField(
                      value: selectedVehicle,
                      decoration: InputDecoration(
                        labelText: _t('Jenis Kendaraan'),
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'Motor', child: Text('Motor')),
                        DropdownMenuItem(value: 'Scooter', child: Text('Scooter')),
                        DropdownMenuItem(value: 'Mobil', child: Text('Mobil')),
                        DropdownMenuItem(value: 'SUV', child: Text('SUV')),
                        DropdownMenuItem(value: 'Truck', child: Text('Truck')),
                        DropdownMenuItem(value: 'Van', child: Text('Van')),
                        DropdownMenuItem(value: 'Taxi', child: Text('Taxi')),
                        DropdownMenuItem(value: 'Sepeda', child: Text('Sepeda')),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setDialogState(() {
                            selectedVehicle = value;
                          });
                        }
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(_t('Batal')),
                ),
                ElevatedButton.icon(
                  onPressed: () async {
                    final code = codeController.text.trim().toUpperCase();
                    final name = nameController.text.trim();

                    if (code.isEmpty || name.isEmpty) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(_t('Kode dan nama harus diisi.')),
                        ),
                      );
                      return;
                    }

                    Navigator.pop(context);

                    await _joinTouring(
                      code: code,
                      name: name,
                      vehicleType: selectedVehicle,
                    );
                  },
                  icon: const Icon(Icons.login),
                  label: Text(_t('Join Touring')),
                ),
              ],
            );
          },
        );
      },
    );

    codeController.dispose();
    nameController.dispose();
  }

  
Future _joinTouring({
  required String code,
  required String name,
  required String vehicleType,
}) async {
  try {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception('Firebase user belum tersedia.');
    }

    final normalizedCode = code.trim().toUpperCase();

    final query = await _firestore
        .collection('tourings')
        .where('code', isEqualTo: normalizedCode)
        .get();

    if (query.docs.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Kode touring tidak ditemukan.'),
          ),
        );
      }
      return;
    }

    // Pilih touring yang belum selesai.
    final activeDocs = query.docs.where((doc) {
      return doc.data()['status']?.toString() != 'finished';
    }).toList();

    if (activeDocs.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Touring ini sudah selesai.'),
          ),
        );
      }
      return;
    }

    // Jangan memilih sembarang grup jika kodenya duplikat.
    if (activeDocs.length > 1) {
      debugPrint(
        'PERINGATAN: Kode touring duplikat: $normalizedCode',
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Kode touring ganda terdeteksi. '
              'Road Captain perlu membuat kode baru.',
            ),
          ),
        );
      }
      return;
    }

    final touringDoc = activeDocs.first;
    final data = touringDoc.data();

    // Lanjutkan kode lama mulai dari:
    // final startLat = ...


      if (data['status']?.toString() == 'finished') {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Touring ini sudah selesai.')),
          );
        }
        return;
      }

      final startLat = (data['startLat'] as num?)?.toDouble();
      final startLng = (data['startLng'] as num?)?.toDouble();
      final destinationLat = (data['destinationLat'] as num?)?.toDouble();
      final destinationLng = (data['destinationLng'] as num?)?.toDouble();

      setState(() {
        _activeTouringId = touringDoc.id;
        _activeTouringCode = data['code']?.toString();
        _activeTouringName = data['name']?.toString();
        _isCaptain = false;
        _myName = name;
        _myVehicleType = vehicleType;
        _isMotorMode = vehicleType == 'Motor' || vehicleType == 'Scooter';

        if (startLat != null && startLng != null) {
          _titikKumpul = LatLng(startLat, startLng);
        }

        if (destinationLat != null && destinationLng != null) {
          _destinasi = LatLng(destinationLat, destinationLng);
        }
      });

      await WakelockPlus.enable();
      await _saveTouringSession();
      await _saveMyMember(status: 'Joined');
      _subscribeToTouringMembers(touringDoc.id);

     

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Berhasil join ${data['name'] ?? 'Touring'}'),
          ),
        );
      }
    } catch (e) {
  debugPrint('Create touring error: $e');

  if (mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Gagal membuat touring: $e'),
      ),
    );
  }
}
  }

  // ==========================================================
  // SAVE MEMBER
  // ==========================================================

  Future _saveMyMember({String? status}) async {
    final touringId = _activeTouringId;
    final user = FirebaseAuth.instance.currentUser;

    if (touringId == null || user == null) return;

    try {
      final position = _currentPosition;

      await _firestore
          .collection('tourings')
          .doc(touringId)
          .collection('members')
          .doc(user.uid)
          .set(
        {
          'userId': user.uid,
          'name': _myName,
          'lat': position?.latitude,
          'lng': position?.longitude,
          'heading': _heading,
          'vehicleType': _myVehicleType,
          'status': status ?? (_isTouring ? 'Riding' : 'Joined'),
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    } catch (e) {
      debugPrint('Save member error: $e');
    }
  }

  // ==========================================================
  // UPDATE MEMBER LOCATION
  // ==========================================================

  Future _updateMyMemberLocation(Position position) async {
    final touringId = _activeTouringId;
    final user = FirebaseAuth.instance.currentUser;

    if (touringId == null || user == null) return;

    final now = DateTime.now();
    if (_lastMemberUpload != null &&
        now.difference(_lastMemberUpload!) < const Duration(seconds: 2)) {
      return;
    }

    _lastMemberUpload = now;

    try {
      await _firestore
          .collection('tourings')
          .doc(touringId)
          .collection('members')
          .doc(user.uid)
          .set(
        {
          'userId': user.uid,
          'name': _myName,
          'lat': position.latitude,
          'lng': position.longitude,
          'heading': _heading,
          'vehicleType': _myVehicleType,
          'status': _isTouring ? 'Riding' : 'Joined',
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    } catch (e) {
      debugPrint('Update member location error: $e');
    }
  }

  // ==========================================================
  // MEMBER LISTENER
  // ==========================================================

  void _subscribeToTouringMembers(String touringId) {
    _membersSubscription?.cancel();

    _subscribeToTouringRoute(touringId);

    _membersSubscription = _firestore
        .collection('tourings')
        .doc(touringId)
        .collection('members')
        .snapshots()
        .listen(
      (snapshot) {
        final user = FirebaseAuth.instance.currentUser;
        final members = [];

        for (final doc in snapshot.docs) {
          final data = doc.data();

          if (user != null && doc.id == user.uid) continue;

          final lat = data['lat'];
          final lng = data['lng'];

          if (lat is! num || lng is! num) continue;

          final heading = (data['heading'] as num?)?.toDouble() ?? 0;
          final name = data['name']?.toString() ?? 'Member';
          final status = data['status']?.toString() ?? 'Joined';
          final vehicleType = data['vehicleType']?.toString() ?? 'Motor';

          members.add(
            Member(
              id: doc.id,
              name: name,
              location: LatLng(lat.toDouble(), lng.toDouble()),
              status: status,
              color: _memberColor(doc.id),
              vehicleType: vehicleType,
              heading: heading,
            ),
          );
        }

        if (mounted) {
          setState(() {
            _groupMembers
              ..clear()
              ..addAll(members);
          });
        }
      },
      onError: (error) => debugPrint('Member listener error: $error'),
    );
  }
  
void _subscribeToTouringRoute(String touringId) {
  _touringSubscription?.cancel();

  _touringSubscription = _firestore
      .collection('tourings')
      .doc(touringId)
      .snapshots()
      .listen(
    (snapshot) {
      if (!snapshot.exists) return;

      final data = snapshot.data();
      if (data == null) return;

      final routeData = data['routePoints'];

      if (routeData is! List || routeData.isEmpty) {
        if (mounted) {
          setState(() {
            _routePoints = [];
            _routeOptions = [];
            _routeDistanceKm = 0;
            _routeDurationMinutes = 0;
          });
        }
        return;
      }

      final points = <LatLng>[];

      for (final item in routeData) {
        if (item is GeoPoint) {
          points.add(
            LatLng(
              item.latitude,
              item.longitude,
            ),
          );
        }
      }

      if (points.isEmpty) return;

      final distanceKm =
          (data['routeDistanceKm'] as num?)?.toDouble() ?? 0;

      final durationMinutes =
          (data['routeDurationMinutes'] as num?)?.toDouble() ?? 0;

      if (mounted) {
        setState(() {
          _routePoints = points;
          _routeDistanceKm = distanceKm;
          _routeDurationMinutes = durationMinutes;

          _routeOptions = [
            RouteOption(
              label: _t('Rute Captain'),
              points: points,
              distanceKm: distanceKm,
              durationMinutes: durationMinutes,
            ),
          ];

          _selectedRouteIndex = 0;
        });
      }
    },
    onError: (error) {
      debugPrint('Touring route listener error: $error');
    },
  );
}
  // ==========================================================
  // MEMBER COLOR
  // ==========================================================

  Color _memberColor(String id) {
    const colors = [
      Colors.blue,
      Colors.orange,
      Colors.purple,
      Colors.cyan,
      Colors.pink,
      Colors.amber,
      Colors.teal,
      Colors.indigo,
    ];

    final value = id.codeUnits.fold(
      0,
      (previous, element) => previous + element,
    );

    return colors[value % colors.length];
  }

  // ==========================================================
  // VEHICLE ASSET
  // ==========================================================

  String _vehicleAsset(String vehicleType) {
    final type = vehicleType.toLowerCase();

    if (type == 'motor' || type == 'scooter') {
      return 'assets/metic.png';
    }

    return 'assets/xtrail.png';
  }

  // ==========================================================
  // MEMBER LIST
  // ==========================================================

  void _showMemberList() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.grey[900],
      isScrollControlled: true,
      builder: (context) {
        final ownCount = _activeTouringId != null ? 1 : 0;
        final total = _groupMembers.length + ownCount;

        return SafeArea(
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.65,
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 45,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Colors.grey[600],
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                const SizedBox(height: 15),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
                    children: [
                      const Icon(Icons.groups),
                      const SizedBox(width: 10),
                      Text(
                        '${_t('Anggota Touring')} ($total)',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                if (_activeTouringId == null)
                  Expanded(
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.groups_outlined,
                            size: 70,
                            color: Colors.grey[600],
                          ),
                          const SizedBox(height: 15),
                          Text(_t('Belum Join Touring')),
                          const SizedBox(height: 10),
                          ElevatedButton.icon(
                            onPressed: () {
                              Navigator.pop(context);
                              _showJoinTouringDialog();
                            },
                            icon: const Icon(Icons.login),
                            label: Text(_t('Join Touring')),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: ListView(
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: _isCaptain
                              ? SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.redAccent,
                                      side: const BorderSide(
                                        color: Colors.redAccent,
                                      ),
                                    ),
                                    onPressed: _finishTouring,
                                    icon: const Icon(Icons.flag),
                                    label: Text(_t('Selesaikan Touring')),
                                  ),
                                )
                              : SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.orangeAccent,
                                      side: const BorderSide(
                                        color: Colors.orangeAccent,
                                      ),
                                    ),
                                    onPressed: _leaveTouring,
                                    icon: const Icon(Icons.logout),
                                    label: Text(_t('Keluar dari Touring')),
                                  ),
                                ),
                        ),
                        const Divider(),
                        ListTile(
                          leading: const CircleAvatar(
                            backgroundColor: Colors.green,
                            child: Icon(Icons.person, color: Colors.white),
                          ),
                          title: Text(
                            '$_myName (${_t('Saya')})',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(
                            '$_myVehicleType • ${_isTouring ? 'Riding' : 'Joined'}',
                          ),
                          trailing: _isCaptain
                              ? Chip(label: Text(_t('CAPTAIN')))
                              : null,
                        ),
                        const Divider(),
                        if (_groupMembers.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(30),
                            child: Center(child: Text(_t('Belum ada anggota lain.'))),
                          )
                        else
                          ..._groupMembers.map(
                            (member) {
                              return ListTile(
                                leading: CircleAvatar(
                                  backgroundColor: member.color,
                                  child: const Icon(
                                    Icons.person,
                                    color: Colors.white,
                                  ),
                                ),
                                title: Text(member.name),
                                subtitle: Text(
  '${_t(member.vehicleType)} • ${_t(member.status)}',
),
                                trailing: Transform.rotate(
                                  angle: member.heading * math.pi / 180,
                                  alignment: Alignment.center,
                                  child: Image.asset(
                                    _vehicleAsset(member.vehicleType),
                                    width: 40,
                                    height: 40,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }


// ==========================================================
// TEST PTT
// ==========================================================

Future _joinTestPtt() async {
  if (kIsWeb) return;
  if (_engine == null) return;

  const testChannel = 'test_ptt_mr_ted';

  try {
    setState(() {
      _isTestPttJoined = false;
      _isTestPttTalking = false;
    });

    try {
      await _engine!.leaveChannel();
    } catch (_) {}

    await Future.delayed(
      const Duration(milliseconds: 300),
    );

    await _engine!.joinChannel(
      token: '',
      channelId: testChannel,
      uid: 0,
      options: const ChannelMediaOptions(
        channelProfile:
            ChannelProfileType.channelProfileCommunication,
        clientRoleType:
            ClientRoleType.clientRoleBroadcaster,
        publishMicrophoneTrack: true,
        autoSubscribeAudio: true,
      ),
    );

    await _engine!.muteLocalAudioStream(true);

    await _engine!.muteAllRemoteAudioStreams(false);

    await _engine!.adjustPlaybackSignalVolume(100);

    _agoraChannelName = testChannel;

    if (mounted) {
      setState(() {
        _isTestPttJoined = true;
        _isTestPttTalking = false;
      });
    }

    debugPrint(
      'TEST PTT joined: $testChannel',
    );
  } catch (e) {
    debugPrint(
      'TEST PTT join error: $e',
    );

    if (mounted) {
      setState(() {
        _isTestPttJoined = false;
        _isTestPttTalking = false;
      });
    }
  }
}

  
  Future _startTestPtt() async {
  if (!_isTestPttJoined || _engine == null) {
    return;
  }

  try {
    await _engine!.muteLocalAudioStream(false);

    if (mounted) {
      setState(() {
        _isTestPttTalking = true;
      });
    }

    debugPrint('TEST PTT TALKING');
  } catch (e) {
    debugPrint(
      'TEST PTT start error: $e',
    );
  }
}

Future _stopTestPtt() async {
  if (!_isTestPttJoined || _engine == null) {
    return;
  }

  try {
    await _engine!.muteLocalAudioStream(true);

    if (mounted) {
      setState(() {
        _isTestPttTalking = false;
      });
    }

    debugPrint('TEST PTT STOP');
  } catch (e) {
    debugPrint(
      'TEST PTT stop error: $e',
    );
  }
}
  
  // ==========================================================
  // AGORA
  // ==========================================================

  Future _initAgoraPTT() async {
  try {
    if (kIsWeb) return;

    final micStatus = await Permission.microphone.request();

    if (!micStatus.isGranted) {
      if (mounted) {
        setState(() {
          _microphoneEnabled = false;
          _isPttInitialized = false;
        });
      }
      return;
    }

    final engine = createAgoraRtcEngine();

    await engine.initialize(
  const RtcEngineContext(
    appId: agoraAppId,
  ),
);

// Audio untuk komunikasi PTT / Walkie-Talkie
await engine.setAudioProfile(
  profile: AudioProfileType.audioProfileSpeechStandard,
  scenario: AudioScenarioType.audioScenarioGameStreaming,
);

// Gunakan speaker HP sebagai output utama
await engine.setDefaultAudioRouteToSpeakerphone(true);

await engine.enableAudio();

    await engine.muteLocalAudioStream(true);

    await engine.setChannelProfile(
      ChannelProfileType.channelProfileCommunication,
    );

    await engine.setClientRole(
      role: ClientRoleType.clientRoleBroadcaster,
    );

    engine.registerEventHandler(
      RtcEngineEventHandler(
        onJoinChannelSuccess: (connection, elapsed) {
  debugPrint(
    'Agora joined: ${connection.channelId}',
  );

  if (mounted) {
    setState(() {
      _isPttInitialized = true;
      _microphoneEnabled = true;
      _microphoneConnecting = false;
    });
  }
},
        
onConnectionStateChanged: (connection, state, reason) {
  debugPrint(
    'Agora connection state: '
    'channel=${connection.channelId}, '
    'state=$state, reason=$reason',
  );
},

onAudioSubscribeStateChanged: (
  channel,
  uid,
  oldState,
  newState,
  elapseSinceLastState,
) {
  debugPrint(
    'Agora audio subscribe: '
    'channel=$channel, uid=$uid, '
    'old=$oldState, new=$newState',
  );
},
        

        onUserJoined: (connection, remoteUid, elapsed) {
          debugPrint(
            'Agora remote user joined: $remoteUid',
          );
        },

        onUserOffline: (connection, remoteUid, reason) {
          debugPrint(
            'Agora remote user offline: $remoteUid',
          );
        },

        onError: (err, msg) {
          debugPrint(
            'Agora error: $err $msg',
          );
        },
      ),
    );

    _engine = engine;

    if (mounted) {
      setState(() {
        _microphoneEnabled = false;
        _isPttInitialized = false;
      });
    }

    // Kalau touring sudah diketahui,
    // langsung masuk channel touring tersebut.
    if (_activeTouringId != null) {
      await _joinAgoraTouringChannel(
        _activeTouringId!,
      );
    }
  } catch (e) {
    debugPrint('Agora init error: $e');

    if (mounted) {
      setState(() {
        _isPttInitialized = false;
        _microphoneEnabled = false;
      });
    }
  }
}

  // ==========================================================
  // PENGATURAN VOLUME AUDIO
  // ==========================================================

  // ==========================================================
  // BAHASA APLIKASI (ID / EN)
  // ==========================================================

  String _t(String id) {
    if (_language == 'id') return id;
    const en = <String, String>{
      'Touring Map': 'Touring Map',
      'Buat Touring': 'Create Tour',
      'Atur Rute': 'Set Route',
      'Titik Kumpul': 'Meeting Point',
      'Destinasi': 'Destination',
      'Belum ditentukan': 'Not set',
      'Tap map untuk memilih titik kumpul.': 'Tap the map to select a meeting point.',
      'Tap map untuk memilih titik kumpul': 'Tap the map to select a meeting point.',
      'Tap map untuk memilih destinasi.': 'Tap the map to select a destination.',
      'Tap map untuk memilih destinasi': 'Tap the map to select a destination.',
      'Gunakan Lokasi Saya sebagai Titik Kumpul': 'Use My Location as Meeting Point',
      'Cari Titik Kumpul': 'Search Meeting Point',
      'Cari Destinasi': 'Search Destination',
      'Contoh: Indomaret Cibinong': 'Example: Indomaret Cibinong',
      'Ketik nama tempat lalu tekan cari.': 'Enter a place name, then tap search.',
      'Tutup': 'Close',
      'Rute tercepat': 'Fastest Route',
      'Rute Captain': 'Captain Route',
      'Rute HeiGIT berhasil:': 'HeiGIT route calculated:',
      'Rute HeiGIT gagal:': 'HeiGIT route failed:',
      'menit': 'minutes',
      'Join Touring': 'Join Tour',
      'Nama Touring': 'Tour Name',
      'Contoh: Touring Bogor': 'Example: Bogor Tour',
      'Buat': 'Create',
      'Join': 'Join',
      'Nama Anggota': 'Member Name',
      'Masukkan nama': 'Enter name',
      'Jenis Kendaraan': 'Vehicle Type',
      'Kode Anggota': 'Member Code',
      'Kode dan nama harus diisi.': 'Tour code and name are required.',
      'Bagikan kode ini kepada anggota touring.': 'Share this code with tour members.',
      'Kode berhasil disalin.': 'Tour code copied successfully.',
      'Kode Touring': 'Tour Code',
      'Anggota': 'Members',
      'Anggota Touring': 'Tour Members',
      'Belum Join Touring': 'Not Joined to a Tour',
      'Selesaikan Touring': 'Finish Tour',
      'Keluar dari Touring': 'Leave Tour',
      'Saya': 'Me',
      'CAPTAIN': 'CAPTAIN',
      'Joined': 'Joined',
      'Riding': 'Riding',
      'Ganti Kendaraan': 'Change Vehicle',
      'Pengaturan Audio': 'Audio Settings',
      'Volume Mikrofon': 'Microphone Volume',
      'Volume Speaker': 'Speaker Volume',
      'Pengaturan disimpan otomatis di HP ini.': 'Settings are saved automatically on this device.',
      'Selesai': 'Done',
      'Bahasa / Language': 'Language',
      'Bahasa Indonesia': 'Indonesian',
      'English': 'English',
      'PTT': 'PTT',
      'START TOURING': 'START TOUR',
      'STOP TOURING': 'STOP TOUR',
      'Cari tempat': 'Search places',
      'Map Style': 'Map Style',
      'Refresh GPS': 'Refresh GPS',
      'Refresh Microphone': 'Refresh Microphone',
      'GPS belum aktif': 'GPS is not active',
      'GPS mati': 'GPS is turned off',
      'Izin GPS ditolak': 'GPS permission denied',
      'GPS aktif': 'GPS is active',
      'GPS error': 'GPS error',
      'Menghubungkan GPS...': 'Connecting to GPS...',
      'Menghubungkan Microphone...': 'Connecting microphone...',
      'Microphone Aktif': 'Microphone Active',
      'Microphone Tidak Aktif': 'Microphone Inactive',
      'BICARA': 'TALK',
      'Matikan Intercom': 'Turn Intercom Off',
      'Aktifkan Intercom': 'Turn Intercom On',
      'Mulai Touring': 'Start Tour',
      'Hentikan Touring': 'Stop Tour',
      'Selesaikan Touring?': 'Finish Tour?',
      'Selesaikan': 'Finish',
      'Batal': 'Cancel',
      'Keluar': 'Exit',
      'Keluar dari Touring?': 'Leave Tour?',
      'Keluar dari Sesi': 'Leave Session',
      'Lanjutkan Touring': 'Resume Tour',
      'Touring Sebelumnya Ditemukan': 'Previous Tour Found',
      'Data touring masih tersimpan di perangkat ini.': 'Tour data is still saved on this device.',
      'Buat atau join touring terlebih dahulu.': 'Create or join a tour first.',
      'Masuk ke grup touring dan tunggu audio terhubung terlebih dahulu.': 'Join a tour group and wait for the audio connection before using Intercom.',
      'Intercom aktif: mikrofon terbuka.': 'Intercom is on: microphone is open.',
      'Intercom nonaktif: kembali ke mode PTT.': 'Intercom is off: returned to PTT mode.',
      'Lokasi GPS belum tersedia.': 'GPS location is not available.',
      'Titik kumpul belum ditentukan.': 'Meeting point has not been set.',
      'Touring dimulai': 'Tour started',
      'Touring dihentikan sementara': 'Tour paused',
      'Touring telah diselesaikan.': 'Tour has been completed.',
      'Anda telah keluar dari touring.': 'You have left the tour.',
      'Belum ada anggota lain.': 'There are no other members yet.',
      'Kode touring tidak ditemukan.': 'Tour code not found.',
      'Touring ini sudah selesai.': 'This tour has already ended.',
      'Touring Berhasil Dibuat': 'Tour Created Successfully',
      'Berhasil join': 'Successfully joined',
      'Copy': 'Copy',
      'OK': 'OK',
      'Motor': 'Motorcycle',
      'Mobil': 'Car',
      'Sepeda': 'Bicycle',
      'SUV': 'SUV',
      'Truck': 'Truck',
      'Van': 'Van',
      'Taxi': 'Taxi',
      'Scooter': 'Scooter',
    };
    return en[id] ?? id;
  }

  Future _setAppLanguage(String language) async {
    if (language != 'id' && language != 'en') return;
    if (mounted) setState(() => _language = language);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefLanguage, language);
  }

  Future _loadAudioSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final mic = prefs.getInt(_prefMicVolume) ?? 100;
      final speaker = prefs.getInt(_prefSpeakerVolume) ?? 100;
      final language = prefs.getString(_prefLanguage) ?? 'id';

      if (!mounted) return;
      setState(() {
        _language = language == 'en' ? 'en' : 'id';
        _micVolume = mic.clamp(0, 100).toInt();
        _speakerVolume = speaker.clamp(0, 100).toInt();
      });

      await _applyAgoraAudioVolumes();
    } catch (e) {
      debugPrint('Load audio settings error: $e');
    }
  }

  Future _applyAgoraAudioVolumes() async {
    final engine = _engine;
    if (engine == null) return;

    try {
      await engine.adjustRecordingSignalVolume(_micVolume);
      await engine.adjustPlaybackSignalVolume(_speakerVolume);
      debugPrint(
        'Agora volume applied: mic=$_micVolume speaker=$_speakerVolume',
      );
    } catch (e) {
      debugPrint('Apply Agora volume error: $e');
    }
  }

  Future _setMicVolume(int value) async {
    final volume = value.clamp(0, 100).toInt();
    if (mounted) setState(() => _micVolume = volume);

    try {
      await _engine?.adjustRecordingSignalVolume(volume);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefMicVolume, volume);
    } catch (e) {
      debugPrint('Set microphone volume error: $e');
    }
  }

  Future _setSpeakerVolume(int value) async {
    final volume = value.clamp(0, 100).toInt();
    if (mounted) setState(() => _speakerVolume = volume);

    try {
      await _engine?.adjustPlaybackSignalVolume(volume);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefSpeakerVolume, volume);
    } catch (e) {
      debugPrint('Set speaker volume error: $e');
    }
  }

  Future _showAudioSettings() async {
    int micValue = _micVolume;
    int speakerValue = _speakerVolume;

    await showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Row(
                children: [
                  const Icon(Icons.tune),
                  const SizedBox(width: 10),
                  Text(_t('Pengaturan Audio')),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.language, size: 20),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_t('Bahasa / Language'))),
                      DropdownButton<String>(
                        value: _language,
                        items: const [
                          DropdownMenuItem(value: 'id', child: Text('🇮🇩 Indonesia')),
                          DropdownMenuItem(value: 'en', child: Text('🇬🇧 English')),
                        ],
                        onChanged: (value) async {
                          if (value == null) return;
                          await _setAppLanguage(value);
                          setDialogState(() {});
                        },
                      ),
                    ],
                  ),
                  const Divider(),
                  Row(
                    children: [
                      const Icon(Icons.mic, size: 20),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_t('Volume Mikrofon'))),
                      Text('$micValue%'),
                    ],
                  ),
                  Slider(
                    value: micValue.toDouble(),
                    min: 0,
                    max: 100,
                    divisions: 20,
                    label: '$micValue%',
                    onChanged: (value) {
                      final next = value.round();
                      setDialogState(() => micValue = next);
                      _setMicVolume(next);
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Icon(Icons.volume_up, size: 20),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_t('Volume Speaker'))),
                      Text('$speakerValue%'),
                    ],
                  ),
                  Slider(
                    value: speakerValue.toDouble(),
                    min: 0,
                    max: 100,
                    divisions: 20,
                    label: '$speakerValue%',
                    onChanged: (value) {
                      final next = value.round();
                      setDialogState(() => speakerValue = next);
                      _setSpeakerVolume(next);
                    },
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _t('Pengaturan disimpan otomatis di HP ini.'),
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(_t('Selesai')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<String?> _getAgoraToken(String channel) async {
  try {
    final uri = Uri.parse(
      'https://mytouringmap.vercel.app/api/agora'
      '?channel=${Uri.encodeComponent(channel)}'
      '&uid=0',
    );

    final response = await http.get(uri);

    debugPrint(
      'Agora token server: ${response.statusCode} ${response.body}',
    );

    if (response.statusCode != 200) {
      return null;
    }

    final data = jsonDecode(response.body);

    return data['token'] as String?;
  } catch (e) {
    debugPrint('Get Agora token error: $e');
    return null;
  }
}
  

Future _joinAgoraTouringChannel(String touringId) async {
  if (kIsWeb) return;
  if (_engine == null) return;

  final channel = 'touring_$touringId';

  try {
    if (mounted) {
      setState(() {
        _microphoneConnecting = true;
        _isPttInitialized = false;
        _microphoneEnabled = false;
        _isIntercomEnabled = false;
        _isTalking = false;
      });
    }

    // Keluar dari channel sebelumnya.
    try {
      await _engine!.leaveChannel();
    } catch (e) {
      debugPrint('Agora leave channel: $e');
    }

    await Future.delayed(
      const Duration(milliseconds: 300),
    );

    final token = await _getAgoraToken(channel);

    if (token == null || token.isEmpty) {
      throw Exception(
        'Agora token tidak berhasil didapatkan',
      );
    }

    _agoraChannelName = channel;

    // Status siap akan diperbarui oleh callback
    // onJoinChannelSuccess, bukan di sini.
    await _engine!.joinChannel(
      token: token,
      channelId: channel,
      uid: 0,
      options: const ChannelMediaOptions(
        channelProfile:
            ChannelProfileType.channelProfileCommunication,
        clientRoleType:
            ClientRoleType.clientRoleBroadcaster,
        publishMicrophoneTrack: true,
        autoSubscribeAudio: true,
      ),
    );

    await _engine!.muteAllRemoteAudioStreams(false);
    await _applyAgoraAudioVolumes();

    debugPrint(
      'Agora joinChannel dipanggil: $channel',
    );
  } catch (e) {
    debugPrint(
      'Agora join touring channel error: $e',
    );

    _agoraChannelName = null;

    if (mounted) {
      setState(() {
        _isPttInitialized = false;
        _microphoneEnabled = false;
        _microphoneConnecting = false;
      });
    }
  }
}

  
  
  // ==========================================================
  // REFRESH / RECONNECT PTT
  // ==========================================================

  Future _refreshAgoraPTT() async {
  try {
    if (kIsWeb) return;

    if (mounted) {
      setState(() {
        _microphoneEnabled = false;
        _isPttInitialized = false;
        _isTalking = false;
        _isIntercomEnabled = false;
        _microphoneConnecting = true;
      });
    }

    if (_engine != null) {
      try {
        await _engine!.leaveChannel();
      } catch (_) {}

      try {
        await _engine!.release();
      } catch (_) {}

      _engine = null;
    }

    await Future.delayed(
      const Duration(milliseconds: 500),
    );

    await _initAgoraPTT();


if (mounted) {
  setState(() {
    _microphoneConnecting = false;
  });
}
  } catch (e) {
    debugPrint('Agora refresh error: $e');

    if (mounted) {
      setState(() {
        _microphoneConnecting = false;
        _microphoneEnabled = false;
        _isPttInitialized = false;
      });
    }
  }
}

  // ==========================================================
  // PTT START & STOP
  // ==========================================================

  Future _startTalking() async {
    if (!_isPttInitialized || _engine == null) return;

    try {
      await _engine!.muteLocalAudioStream(false);
      if (mounted) {
        setState(() {
          _isTalking = true;
        });
      }
    } catch (e) {
      debugPrint('PTT start error: $e');
    }
  }

  Future _stopTalking() async {
    if (!_isPttInitialized || _engine == null) return;

    try {
      // Jika Intercom aktif, mikrofon tetap terbuka setelah tombol PTT dilepas.
      if (!_isIntercomEnabled) {
        await _engine!.muteLocalAudioStream(true);
      }
      if (mounted) {
        setState(() {
          _isTalking = false;
        });
      }
    } catch (e) {
      debugPrint('PTT stop error: $e');
    }
  }

  // ==========================================================
  // INTERCOM ON / OFF
  // ==========================================================

  Future _toggleIntercom() async {
    if (!_isPttInitialized || _engine == null || _agoraChannelName == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_t('Masuk ke grup touring dan tunggu audio terhubung terlebih dahulu.')),
          ),
        );
      }
      return;
    }

    final enableIntercom = !_isIntercomEnabled;

    try {
      await _engine!.muteLocalAudioStream(!enableIntercom);

      if (!mounted) return;
      setState(() {
        _isIntercomEnabled = enableIntercom;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            enableIntercom
                ? _t('Intercom aktif: mikrofon terbuka.')
                : _t('Intercom nonaktif: kembali ke mode PTT.'),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      debugPrint('Toggle Intercom error: $e');
    }
  }

  // ==========================================================
  // DISPOSE
  // ==========================================================

  @override
void dispose() {
  WidgetsBinding.instance.addObserver(this);
  _markerAnimController.dispose();
  _positionStream?.cancel();
  _compassSubscription?.cancel();
  _membersSubscription?.cancel();
  _touringSubscription?.cancel();
  _engine?.leaveChannel();
  _engine?.release();

  super.dispose();
}

  // ==========================================================
  // BUILD
  // ==========================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_t('Touring Map')),
        actions: [
  IconButton(
    icon: const Icon(Icons.add_circle_outline),
    tooltip: _t('Buat Touring'),
    onPressed: _showCreateTouringDialog,
  ),

  IconButton(
    icon: const Icon(Icons.route),
    tooltip: _t('Atur Rute'),
    onPressed: _showSetRouteDialog,
  ),

  IconButton(
    icon: const Icon(Icons.login),
    tooltip: _t('Join Touring'),
    onPressed: _showJoinTouringDialog,
  ),

  Stack(
    alignment: Alignment.center,
    children: [
      IconButton(
        icon: const Icon(Icons.groups),
        tooltip: _t('Anggota'),
        onPressed: _showMemberList,
      ),

      if (_activeTouringId != null)
        Positioned(
          right: 4,
          top: 5,
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: const BoxDecoration(
              color: Colors.red,
              shape: BoxShape.circle,
            ),
            child: Text(
              '${_groupMembers.length + 1}',
              style: const TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
    ],
  ),

  IconButton(
    icon: Icon(
      _isMotorMode
          ? Icons.two_wheeler
          : Icons.directions_car,
    ),
    tooltip: _t('Ganti Kendaraan'),
    onPressed: () async {
      setState(() {
        _isMotorMode = !_isMotorMode;
        _myVehicleType =
            _isMotorMode ? 'Motor' : 'SUV';
      });

      if (_activeTouringId != null) {
        await _saveMyMember();
        await _saveTouringSession();
      }
    },
  ),

  PopupMenuButton<String>(
    icon: const Icon(Icons.layers),
    tooltip: _t('Map Style'),
    onSelected: (String key) {
      setState(() {
        _selectedTile = key;
      });
    },
    itemBuilder: (BuildContext context) {
      return _tileProviders.keys.map(
        (key) {
          return PopupMenuItem<String>(
            value: key,
            child: Text(key),
          );
        },
      ).toList();
    },
  ),
],
),
      
      // ======================================================
      // BODY
      // ======================================================

      body: Stack(
        children: [
          // 1. PETA (Hanya elemen peta murni)
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: _currentPosition != null
                  ? LatLng(_currentPosition!.latitude, _currentPosition!.longitude)
                  : (_titikKumpul ?? const LatLng(-6.175392, 106.827153)),
              initialZoom: 15,
              onTap: _handleMapTap,
            ),
            children: [
              TileLayer(
  urlTemplate: _tileProviders[_selectedTile]!,
  userAgentPackageName: 'com.tedapp.touringmap',
  tileProvider: NetworkTileProvider(),
  maxZoom: 19,
  maxNativeZoom: 19,
  keepBuffer: 5,
),

              if (_routeOptions.isNotEmpty)
                PolylineLayer(
                  polylines: [
                    for (int i = 0; i < _routeOptions.length; i++)
                      Polyline(
                        points: _routeOptions[i].points,
                        strokeWidth: i == _selectedRouteIndex ? 6 : 4,
                        color: i == _selectedRouteIndex
                            ? Colors.blue
                            : Colors.grey,
                      ),
                  ],
                ),

              MarkerLayer(
                markers: [
                  // ==========================================================
// MARKER SAYA
// ==========================================================
if (_displayMarkerPosition != null)
  Marker(
    point: _displayMarkerPosition!,
    width: 55,
    height: 65,
    rotate: false,
    child: Transform.rotate(
      angle: _heading * math.pi / 180,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            margin: const EdgeInsets.only(bottom: 1),
            padding: const EdgeInsets.symmetric(
              horizontal: 3,
              vertical: 1,
            ),
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.55),
              borderRadius: BorderRadius.circular(3),
            ),
            child: const Text(
              'Saya',
              style: TextStyle(
                fontSize: 8,
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          Image.asset(
            _isMotorMode
                ? 'assets/metic.png'
                : 'assets/xtrail.png',
            width: 40,
            height: 40,
            fit: BoxFit.contain,
          ),
        ],
      ),
    ),
  ),

                  // START MARKER (Hanya tampil jika ada koordinat)
                  if (_titikKumpul != null)
                    Marker(
                      point: _titikKumpul!,
                      width: 55,
                      height: 65,
                      child: const Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.location_on,
                            color: Colors.green,
                            size: 40,
                          ),
                          Text(
                            'Start',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),

                  // FINISH MARKER (Hanya tampil jika ada koordinat)
                  if (_destinasi != null)
                    Marker(
                      point: _destinasi!,
                      width: 55,
                      height: 65,
                      child: const Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.flag,
                            color: Colors.red,
                            size: 40,
                          ),
                          Text(
                            'Finish',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),

                  // MARKER ANGGOTA
..._groupMembers.map(
  (member) {
    return Marker(
      point: member.location,
      width: 55,
      height: 65,
      rotate: true,
      child: Transform.rotate(
        angle: member.heading * math.pi / 180,
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(bottom: 1),
              padding: const EdgeInsets.symmetric(
                horizontal: 3,
                vertical: 1,
              ),
              decoration: BoxDecoration(
                color: member.color.withOpacity(0.55),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                member.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 8,
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Image.asset(
              _vehicleAsset(member.vehicleType),
              width: 40,
              height: 40,
              fit: BoxFit.contain,
            ),
          ],
        ),
      ),
    );
  },
),
                ],
              ),
            ],
          ),

          // 2. ELEMENT UI / OVERLAY DI LUAR FLUTTERMAP
          Positioned(
            right: 12,
            bottom: 70,
            child: FloatingActionButton.small(
              heroTag: 'center_location',
              backgroundColor: Colors.black87,
              foregroundColor: Colors.white,
              onPressed: _centerMyLocation,
              child: const Icon(
                Icons.my_location,
                size: 18,
              ),
            ),
          ),

          Positioned(
            left: 10,
            right: 10,
            top: 10,
            child: Card(
              color: Colors.black.withOpacity(0.78),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 5,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          _locationReady ? Icons.gps_fixed : Icons.gps_off,
                          color: _locationReady ? Colors.green : Colors.red,
                          size: 16,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _t(_gpsStatus),
                          style: const TextStyle(fontSize: 11),
                        ),
                        IconButton(
                          onPressed: _refreshGPS,
                          icon: const Icon(Icons.refresh, size: 16),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 26,
                            minHeight: 26,
                          ),
                          tooltip: _t('Refresh GPS'),
                        ),
                        const Spacer(),
                        Icon(
  _microphoneConnecting
      ? Icons.sync
      : _microphoneEnabled
          ? Icons.mic
          : Icons.mic_off,
  size: 16,
  color: _microphoneConnecting
      ? Colors.orange
      : _microphoneEnabled
          ? Colors.green
          : Colors.red,
),
                        const SizedBox(width: 4),
                        Text(
  _microphoneConnecting
      ? _t('Menghubungkan Microphone...')
      : _microphoneEnabled
          ? _t('Microphone Aktif')
          : _t('Microphone Tidak Aktif'),
  style: TextStyle(
    fontSize: 11,
    color: _microphoneConnecting
        ? Colors.orange
        : _microphoneEnabled
            ? Colors.green
            : Colors.red,
  ),
),
                        IconButton(
                          onPressed: _refreshAgoraPTT,
                          icon: const Icon(Icons.refresh, size: 16),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 26,
                            minHeight: 26,
                          ),
                          tooltip: _t('Refresh Microphone'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        const Icon(Icons.directions_car, size: 16),
                        const SizedBox(width: 5),
                        Text(
                          _routeDistanceKm > 0
                              ? '${_routeDistanceKm.toStringAsFixed(1)} km'
                              : '${_distanceInKm.toStringAsFixed(1)} km',
                          style: const TextStyle(fontSize: 11),
                        ),
                        const SizedBox(width: 10),
                        const Icon(Icons.access_time, size: 16),
                        const SizedBox(width: 4),
                        Text(
                          _routeDurationMinutes > 0
                              ? '${_routeDurationMinutes.round()} min'
                              : '$_estimatedMinutes min',
                          style: const TextStyle(fontSize: 11),
                        ),
                        const Spacer(),
                        if (_isLoadingRoute)
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                      ],
                    ),
                    if (_activeTouringId != null) ...[
                      const SizedBox(height: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.blue.withOpacity(0.25),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.blue),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.groups,
                              size: 16,
                              color: Colors.blue,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                _activeTouringName ?? 'Touring',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Text(
                              _activeTouringCode ?? '',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),

          if (_mapPickingMode)
            Positioned(
              left: 12,
              right: 12,
              bottom: 68,
              child: Card(
                color: Colors.orange.withOpacity(0.95),
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.touch_app,
                        color: Colors.black,
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _pickingTarget == 'start'
                              ? _t('Tap map untuk memilih titik kumpul')
                              : _t('Tap map untuk memilih destinasi'),
                          style: const TextStyle(
                            color: Colors.black,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () {
                          setState(() {
                            _mapPickingMode = false;
                            _pickingTarget = '';
                          });
                        },
                        icon: const Icon(
                          Icons.close,
                          color: Colors.black,
                          size: 18,
                        ),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 30,
                          minHeight: 30,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          if (_isTalking)
            Positioned(
              left: 12,
              bottom: 68,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: Colors.red,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.mic,
                      color: Colors.white,
                      size: 16,
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Transmisi Suara Aktif...',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          Positioned(
            right: 10,
            bottom: 125,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 7,
                vertical: 3,
              ),
              decoration: BoxDecoration(
                color: Colors.black.withOpacity(0.65),
                borderRadius: BorderRadius.circular(5),
              ),
              child: const Text(
                'Created by Mr. Ted',
                style: TextStyle(
                  fontSize: 10,
                  color: Colors.white,
                ),
              ),
            ),
          ),

          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: Row(
              children: [
                GestureDetector(
                  onLongPressStart: (_) => _startTalking(),
                  onLongPressEnd: (_) => _stopTalking(),
                  onLongPressCancel: () => _stopTalking(),
                  child: Container(
                    width: 90,
                    height: 45,
                    decoration: BoxDecoration(
                      color: _isTalking ? Colors.red : Colors.black87,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _isTalking ? Colors.redAccent : Colors.grey,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.3),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _isTalking ? Icons.mic : Icons.mic_none,
                          color: _isTalking
                              ? Colors.white
                              : Colors.greenAccent,
                          size: 19,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _isTalking ? _t('BICARA') : _t('PTT'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 48,
                  height: 45,
                  child: IconButton(
                    onPressed: _toggleIntercom,
                    tooltip: _isIntercomEnabled
                        ? _t('Matikan Intercom')
                        : _t('Aktifkan Intercom'),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      backgroundColor: _isIntercomEnabled
                          ? Colors.green
                          : Colors.black87,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: _isIntercomEnabled
                              ? Colors.greenAccent
                              : Colors.grey,
                        ),
                      ),
                    ),
                    icon: Icon(
                      _isIntercomEnabled ? Icons.headset_mic : Icons.headset,
                      size: 23,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                SizedBox(
                  width: 40,
                  height: 45,
                  child: IconButton(
                    onPressed: _showAudioSettings,
                    tooltip: _t('Pengaturan Audio'),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.blueGrey.shade800,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: const Icon(Icons.tune, size: 21),
                  ),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor:
                          _isTouring ? Colors.red : Colors.green,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 45),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: _isTouring ? _stopTouring : _startTouring,
                    icon: Icon(
                      _isTouring ? Icons.stop : Icons.play_arrow,
                      size: 20,
                    ),
                    label: Text(
                      _isTouring ? _t('STOP TOURING') : _t('START TOURING'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ==========================================================
// HELPER TWEEN UNTUK LATLNG
// ==========================================================
class LatLngTween extends Tween<LatLng> {
  LatLngTween({LatLng? begin, LatLng? end}) : super(begin: begin, end: end);

  @override
  LatLng transform(double t) {
    if (begin == null || end == null) return end ?? const LatLng(0, 0);

    final lat = begin!.latitude + (end!.latitude - begin!.latitude) * t;
    final lng = begin!.longitude + (end!.longitude - begin!.longitude) * t;

    return LatLng(lat, lng);
  }
}
