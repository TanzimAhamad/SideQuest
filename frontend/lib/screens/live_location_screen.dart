import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../services/api_service.dart';

class LiveLocationScreen extends StatefulWidget {
  final String targetType; // GROUP or DIRECT
  final int targetId;
  final String title;
  final int? sideQuestId;

  const LiveLocationScreen({
    super.key,
    required this.targetType,
    required this.targetId,
    required this.title,
    this.sideQuestId,
  });

  @override
  State<LiveLocationScreen> createState() => _LiveLocationScreenState();
}

class _LiveLocationScreenState extends State<LiveLocationScreen> {
  static const Color _purple = Color(0xFF8B5CF6);
  final Map<MarkerId, Marker> _markers = {};
  GoogleMapController? _mapController;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _socketSubscription;
  StreamSubscription<Position>? _positionSubscription;
  Timer? _heartbeatTimer;
  Timer? _expiryRefreshTimer;
  Position? _myPosition;
  bool _loading = true;
  bool _sharing = false;
  String? _error;
  int _durationMinutes = 60;
  bool _hasCenteredOnLocations = false;

  String get _normalizedType => widget.targetType.toUpperCase();
  String get _locationsPath => _normalizedType == 'GROUP'
      ? '/locations/groups/${widget.targetId}'
      : '/locations/direct/${widget.targetId}';

  @override
  void initState() {
    super.initState();
    _connectToLocationStream();
    _loadLocations();
    _expiryRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) => _loadLocations());
  }

  @override
  void dispose() {
    _positionSubscription?.cancel();
    _heartbeatTimer?.cancel();
    _expiryRefreshTimer?.cancel();
    _socketSubscription?.cancel();
    _channel?.sink.close();
    _mapController?.dispose();
    super.dispose();
  }

  Map<String, String> get _headers => {
        'Accept': 'application/json',
        if (ApiService.accessToken != null)
          'Authorization': 'Bearer ${ApiService.accessToken}',
      };

  Future<void> _loadLocations() async {
    try {
      final response = await http.get(
        Uri.parse('${ApiService.baseUrl}$_locationsPath'),
        headers: _headers,
      );
      if (response.statusCode != 200) {
        throw Exception('Could not load shared locations (${response.statusCode}).');
      }
      final decoded = jsonDecode(response.body);
      if (decoded is List) {
        _markers.clear();
        for (final item in decoded) {
          if (item is Map) _upsertMarker(Map<String, dynamic>.from(item));
        }
      }
      if (mounted) {
        setState(() => _loading = false);
        _centerOnAvailableLocations();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _upsertMarker(Map<String, dynamic> data) {
    final userId = (data['user_id'] as num?)?.toInt();
    final lat = (data['latitude'] as num?)?.toDouble();
    final lng = (data['longitude'] as num?)?.toDouble();
    if (userId == null || lat == null || lng == null) return;
    final expiresAt = DateTime.tryParse(data['expires_at']?.toString() ?? '');
    if (data['is_active'] == false ||
        (expiresAt != null && expiresAt.isBefore(DateTime.now().toUtc()))) {
      _markers.remove(MarkerId(userId.toString()));
      if (mounted) setState(() {});
      return;
    }
    final username = data['username']?.toString() ?? 'SideQuest member';
    _markers[MarkerId(userId.toString())] = Marker(
      markerId: MarkerId(userId.toString()),
      position: LatLng(lat, lng),
      infoWindow: InfoWindow(
        title: username,
        snippet: data['place_name']?.toString() ?? 'Live location',
      ),
      // defaultMarker is supported by the Google Maps Flutter web renderer.
      icon: BitmapDescriptor.defaultMarker,
    );
    if (mounted) setState(() {});
  }

  Future<void> _connectToLocationStream() async {
    if (_channel != null) return;

    final token = ApiService.accessToken;
    if (token == null || token.isEmpty) {
      if (mounted) setState(() => _error = 'You are not logged in.');
      return;
    }

    try {
      final apiUri = Uri.parse(ApiService.baseUrl);
      final wsUri = apiUri.replace(
        scheme: apiUri.scheme == 'https' ? 'wss' : 'ws',
        path: '/ws/locations/${_normalizedType}/${widget.targetId}',
        queryParameters: {'token': token},
      );

      final channel = WebSocketChannel.connect(wsUri);
      await channel.ready;
      _channel = channel;

      _socketSubscription = channel.stream.listen(
        (event) {
          try {
            final decoded = jsonDecode(event.toString());
            if (decoded is! Map) return;
            final data = Map<String, dynamic>.from(decoded);
            if (data['type'] == 'live_location_updated') {
              _upsertMarker(data);
              _centerOnAvailableLocations();
            } else if (data['type'] == 'live_location_stopped') {
              final userId = data['user_id']?.toString();
              if (userId != null) _markers.remove(MarkerId(userId));
              if (mounted) setState(() {});
            } else if (data['error'] != null && mounted) {
              setState(() => _error = data['error'].toString());
            }
          } catch (_) {}
        },
        onError: (Object error) {
          if (mounted) {
            setState(() => _error = 'Location connection interrupted: $error');
          }
          _channel = null;
        },
        onDone: () {
          _channel = null;
          if (mounted && _sharing) {
            setState(() => _error = 'Location connection closed.');
          }
        },
      );
      if (mounted) setState(() => _error = null);
    } catch (e) {
      _channel = null;
      if (mounted) {
        setState(() => _error = 'Could not connect to live locations: $e');
      }
    }
  }

  void _centerOnAvailableLocations() {
    if (_hasCenteredOnLocations || _mapController == null || _markers.isEmpty) {
      return;
    }

    final positions = _markers.values.map((marker) => marker.position).toList();
    if (positions.length == 1) {
      _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(positions.first, 15),
      );
    } else {
      var south = positions.first.latitude;
      var north = positions.first.latitude;
      var west = positions.first.longitude;
      var east = positions.first.longitude;

      for (final position in positions.skip(1)) {
        if (position.latitude < south) south = position.latitude;
        if (position.latitude > north) north = position.latitude;
        if (position.longitude < west) west = position.longitude;
        if (position.longitude > east) east = position.longitude;
      }

      _mapController!.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(south, west),
            northeast: LatLng(north, east),
          ),
          60,
        ),
      );
    }
    _hasCenteredOnLocations = true;
  }

  Future<void> _startSharing() async {
    setState(() => _error = null);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw Exception('Enable location access in your browser and try again.');
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        throw Exception('Location permission was not granted. Allow location access for this site in Chrome.');
      }

      await _connectToLocationStream();
      if (_channel == null) {
        throw Exception(_error ?? 'Could not connect to live location service.');
      }

      final first = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      );
      _myPosition = first;
      _sendPosition(first);
      _heartbeatTimer?.cancel();
      _heartbeatTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        final latest = _myPosition;
        if (latest != null && _sharing) _sendPosition(latest);
      });
      _positionSubscription = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
        ),
      ).listen(_sendPosition, onError: (Object error) {
        if (mounted) setState(() => _error = 'Could not read browser location: $error');
      });
      if (mounted) setState(() => _sharing = true);
      await _mapController?.animateCamera(
        CameraUpdate.newLatLngZoom(LatLng(first.latitude, first.longitude), 16),
      );
    } catch (e) {
      await _stopSharing(silent: true);
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  void _sendPosition(Position position) {
    _myPosition = position;
    _channel?.sink.add(jsonEncode({
      'latitude': position.latitude,
      'longitude': position.longitude,
      'duration_minutes': _durationMinutes,
      if (widget.sideQuestId != null) 'sidequest_id': widget.sideQuestId,
    }));
  }

  Future<void> _stopSharing({bool silent = false}) async {
    await _positionSubscription?.cancel();
    _positionSubscription = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    final channel = _channel;
    if (channel != null && _sharing) {
      try {
        channel.sink.add(jsonEncode({'action': 'stop'}));
      } catch (_) {}
    } else if (channel == null && ApiService.accessToken != null) {
      try {
        await http.post(
          Uri.parse('${ApiService.baseUrl}/locations/stop'),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode(_normalizedType == 'GROUP'
              ? {'group_id': widget.targetId}
              : {'conversation_id': widget.targetId}),
        );
      } catch (_) {}
    }
    await _socketSubscription?.cancel();
    _socketSubscription = null;
    if (mounted) {
      setState(() {
        _sharing = false;
      });
    }
    if (!silent && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Live location sharing stopped.')),
      );
    }
  }

  Future<void> _chooseDuration() async {
    final selected = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Share location for')),
            for (final minutes in [15, 30, 60, 120, 240, 480])
              ListTile(
                title: Text(minutes < 60 ? '$minutes minutes' : '${minutes ~/ 60} hours'),
                trailing: _durationMinutes == minutes ? const Icon(Icons.check, color: _purple) : null,
                onTap: () => Navigator.pop(context, minutes),
              ),
          ],
        ),
      ),
    );
    if (selected != null && mounted) setState(() => _durationMinutes = selected);
  }

  @override
  Widget build(BuildContext context) {
    final initial = _myPosition == null
        ? const LatLng(23.8103, 90.4125) // Dhaka fallback; user's GPS replaces it after permission.
        : LatLng(_myPosition!.latitude, _myPosition!.longitude);
    return Scaffold(
      appBar: AppBar(
        title: Text('Live location · ${widget.title}'),
        actions: [
          IconButton(onPressed: _chooseDuration, tooltip: 'Sharing duration', icon: const Icon(Icons.timer_outlined)),
          IconButton(onPressed: _loadLocations, tooltip: 'Refresh locations', icon: const Icon(Icons.refresh)),
        ],
      ),
      body: Stack(
        children: [
          GoogleMap(
            initialCameraPosition: CameraPosition(target: initial, zoom: 12),
            markers: Set<Marker>.of(_markers.values),
            myLocationEnabled: false,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: true,
            onMapCreated: (controller) {
              _mapController = controller;
              _centerOnAvailableLocations();
            },
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Positioned(
              left: 12, right: 12, top: 12,
              child: PointerInterceptor(
                child: Material(
                  color: Colors.red.shade900,
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(_error!, style: const TextStyle(color: Colors.white)),
                  ),
                ),
              ),
            ),
          Positioned(
            left: 16, right: 16, bottom: 18,
            child: PointerInterceptor(
              child: SafeArea(
                child: Row(
                  children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _sharing ? Colors.redAccent : _purple,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: _sharing ? _stopSharing : _startSharing,
                      icon: Icon(_sharing ? Icons.location_off : Icons.my_location),
                      label: Text(_sharing ? 'Stop sharing' : 'Share live location'),
                    ),
                  ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
