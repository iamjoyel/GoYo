import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'services/offline_store.dart';
import 'services/secure_http.dart' as http;
import 'services/tile_cache.dart';

const String _tileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

/// Download a map area (tiles + spots) for offline use, and manage what's saved.
class OfflineMapsPage extends StatefulWidget {
  const OfflineMapsPage({super.key});

  @override
  State<OfflineMapsPage> createState() => _OfflineMapsPageState();
}

class _OfflineMapsPageState extends State<OfflineMapsPage> {
  final _map = MapController();
  List<OfflineArea> _areas = [];
  int _cacheBytes = 0;
  bool _downloading = false;
  double _progress = 0;
  bool _cancel = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final areas = await OfflineStore.instance.getAreas();
    final size = await TileCache.instance.cacheSizeBytes();
    if (mounted) {
      setState(() {
        _areas = areas;
        _cacheBytes = size;
      });
    }
  }

  String _fmtSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _downloadVisible() async {
    final b = _map.camera.visibleBounds;
    final z = _map.camera.zoom.round();
    // Cache the currently-framed area plus a few zoom levels of detail.
    final minZoom = z.clamp(3, 16);
    final maxZoom = (z + 3).clamp(minZoom, 16);
    final est = TileCache.instance.estimateTiles(
        b.south, b.north, b.west, b.east, minZoom, maxZoom);

    final nameCtrl = TextEditingController(text: 'Offline area');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GoYo.card,
        title: Text('Download this area?',
            style: TextStyle(color: GoYo.ink, fontWeight: FontWeight.w800)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: nameCtrl,
              style: TextStyle(color: GoYo.ink),
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 12),
            Text('~$est map tiles (${_fmtSize(est * 20000)}) + spots in view',
                style: TextStyle(fontSize: 12.5, color: GoYo.textMuted)),
            if (est > 1800)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                    'That\'s a large area — zoom in a bit for a faster, smaller download.',
                    style: TextStyle(
                        fontSize: 12, color: GoYo.amber, fontWeight: FontWeight.w600)),
              ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: GoYo.teal, foregroundColor: GoYo.navy),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Download'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() {
      _downloading = true;
      _progress = 0;
      _cancel = false;
    });

    // 1) Fetch the spots inside the box first (small + fast).
    List<Map<String, dynamic>> places = [];
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/app/places/in-bounds'
          '?south=${b.south}&north=${b.north}&west=${b.west}&east=${b.east}'));
      if (res.statusCode == 200) {
        places = (jsonDecode(res.body) as List)
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}

    // 2) Download the map tiles with progress.
    final result = await TileCache.instance.downloadRegion(
      urlTemplate: _tileUrl,
      south: b.south,
      north: b.north,
      west: b.west,
      east: b.east,
      minZoom: minZoom,
      maxZoom: maxZoom,
      isCancelled: () => _cancel,
      onProgress: (done, total) {
        if (mounted) setState(() => _progress = total == 0 ? 1 : done / total);
      },
    );

    // 3) Record the area.
    final id = OfflineArea.idFor(b.south, b.north, b.west, b.east);
    await OfflineStore.instance.saveArea(
      OfflineArea(
        id: id,
        name: nameCtrl.text.trim().isEmpty ? 'Offline area' : nameCtrl.text.trim(),
        south: b.south,
        north: b.north,
        west: b.west,
        east: b.east,
        minZoom: minZoom,
        maxZoom: maxZoom,
        tileCount: result.tiles,
        placeCount: places.length,
        sizeBytes: result.bytes,
        createdAt: DateTime.now().toIso8601String(),
      ),
      places,
    );

    if (!mounted) return;
    setState(() => _downloading = false);
    await _refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_cancel
              ? 'Download stopped'
              : 'Saved ${result.tiles} tiles + ${places.length} spots for offline use')));
    }
  }

  Future<void> _deleteArea(OfflineArea a) async {
    await OfflineStore.instance.deleteArea(a.id);
    await _refresh();
  }

  Future<void> _clearTiles() async {
    await TileCache.instance.clearAll();
    await _refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Cached map tiles cleared')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.card,
        title: const Text('Offline maps'),
      ),
      body: Column(
        children: [
          // Framing map — pan/zoom to the area you want to save.
          SizedBox(
            height: 300,
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _map,
                  options: const MapOptions(
                    initialCenter: LatLng(54.5, -2.0),
                    initialZoom: 6,
                    minZoom: 3,
                    maxZoom: 18,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: _tileUrl,
                      userAgentPackageName: 'com.goyoapp.app',
                      tileProvider: DiskCacheTileProvider(),
                    ),
                  ],
                ),
                // Frame overlay hint.
                IgnorePointer(
                  child: Center(
                    child: Container(
                      margin: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        border: Border.all(color: GoYo.teal, width: 2),
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
                if (_downloading)
                  Positioned.fill(
                    child: Container(
                      color: Colors.black54,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 46,
                              height: 46,
                              child: CircularProgressIndicator(
                                  value: _progress == 0 ? null : _progress,
                                  color: GoYo.teal),
                            ),
                            const SizedBox(height: 12),
                            Text('Downloading ${(_progress * 100).round()}%',
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700)),
                            TextButton(
                              onPressed: () => setState(() => _cancel = true),
                              child: const Text('Stop'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Pan & zoom to your destination, then save it for offline use.',
                    style: TextStyle(fontSize: 12.5, color: GoYo.textMuted),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: _downloading ? null : _downloadVisible,
                  style: FilledButton.styleFrom(
                      backgroundColor: GoYo.teal, foregroundColor: GoYo.navy),
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Save area'),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _areas.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.cloud_download_outlined,
                            size: 44, color: GoYo.textMuted),
                        const SizedBox(height: 10),
                        Text('No areas saved yet',
                            style: TextStyle(
                                color: GoYo.textMuted,
                                fontWeight: FontWeight.w600)),
                      ],
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: _areas.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final a = _areas[i];
                      return Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: GoYo.card,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: GoYo.line),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.map_rounded, color: GoYo.tealDark),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(a.name,
                                      style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          color: GoYo.ink)),
                                  const SizedBox(height: 2),
                                  Text(
                                      '${a.placeCount} spots · ${a.tileCount} tiles · ${_fmtSize(a.sizeBytes)}',
                                      style: TextStyle(
                                          fontSize: 12, color: GoYo.textMuted)),
                                ],
                              ),
                            ),
                            IconButton(
                              onPressed: () => _deleteArea(a),
                              icon: Icon(Icons.delete_outline_rounded,
                                  color: GoYo.danger),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          if (_cacheBytes > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Map cache: ${_fmtSize(_cacheBytes)}',
                        style: TextStyle(fontSize: 12, color: GoYo.textMuted)),
                  ),
                  TextButton(
                    onPressed: _clearTiles,
                    child: Text('Clear map cache',
                        style: TextStyle(color: GoYo.danger)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
