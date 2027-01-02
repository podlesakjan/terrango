import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/app_providers.dart';

class RecruitmentScreen extends ConsumerStatefulWidget {
  const RecruitmentScreen({super.key});

  @override
  ConsumerState<RecruitmentScreen> createState() => _RecruitmentScreenState();
}

class _RecruitmentScreenState extends ConsumerState<RecruitmentScreen>
    with SingleTickerProviderStateMixin {
  final List<_RecruitFeedEntry> _feed = <_RecruitFeedEntry>[];
  final Set<String> _seenBluetoothIds = <String>{};
  final Map<String, String> _pendingRecruitments = <String, String>{};

  StreamSubscription<List<ScanResult>>? _scanResultsSub;
  StreamSubscription<BluetoothAdapterState>? _adapterStateSub;
  StreamSubscription<Map<String, dynamic>>? _socketEventsSub;
  late final AnimationController _radarController;

  bool _isScanning = false;
  int _sessionRecruitedCount = 0;
  int _sessionRecruitedWarriors = 0;
  int _sessionRecruitedSupports = 0;

  @override
  void initState() {
    super.initState();
    _radarController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    )..repeat();
    _bindSocket();
    _setupBluetoothAndScan();
  }

  @override
  void dispose() {
    _scanResultsSub?.cancel();
    _socketEventsSub?.cancel();
    _adapterStateSub?.cancel();
    _radarController.dispose();
    unawaited(FlutterBluePlus.stopScan());
    super.dispose();
  }

  void _bindSocket() {
    final controller = ref.read(gameSocketEventControllerProvider);
    controller.connect();

    _socketEventsSub = controller.events.listen((envelope) {
      final event = envelope['event'] as String?;
      final payload = envelope['data'];
      if (event == 'recruit_result' && payload is Map<String, dynamic>) {
        final message = (payload['message'] as String?)?.trim();
        final status = (payload['status'] as String?)?.toUpperCase();
        final bluetoothId = (payload['bluetoothId'] as String?)?.trim() ?? 'UNKNOWN';
        final recruitedType = (payload['soldierType'] as String?)?.toUpperCase() ??
            _pendingRecruitments.remove(bluetoothId);

        if (mounted) {
          setState(() {
            if (status == 'SUCCESS') {
              _sessionRecruitedCount += 1;
              if (recruitedType == 'WARRIOR') {
                _sessionRecruitedWarriors += 1;
              } else if (recruitedType == 'SUPPORT') {
                _sessionRecruitedSupports += 1;
              }
            }
            _addFeedEntryWithoutSetState(
              message: message?.isNotEmpty == true
                  ? message!
                  : _fallbackRecruitMessage(
                      status: status,
                      bluetoothId: bluetoothId,
                      recruitedType: recruitedType,
                    ),
              isError: status == 'SKIPPED',
            );
          });
        }
        return;
      }

      if (event == 'army_update' && payload is Map<String, dynamic>) {
        if (mounted) {
          ref.invalidate(armyOverviewProvider);
        }
      }
    });
  }

  Future<void> _setupBluetoothAndScan() async {
    if (await FlutterBluePlus.isSupported == false) {
      setState(() =>
          _addFeedEntryWithoutSetState(message: 'Recruitment hardware not available.', isError: true));
      return;
    }

    _adapterStateSub = FlutterBluePlus.adapterState.listen((state) {
      if (mounted) {
        if (state == BluetoothAdapterState.on) {
          _startScan();
        } else {
          _stopScan(showMessage: false);
          if (state == BluetoothAdapterState.off) {
            setState(() => _addFeedEntryWithoutSetState(
                  message: 'Recruitment hardware is disabled. Please enable Bluetooth.',
                  isError: true,
                ));
          }
        }
      }
    });

    await FlutterBluePlus.turnOn();
  }

  Future<void> _startScan() async {
    if (_isScanning) {
      return;
    }

    try {
      await FlutterBluePlus.stopScan();
      _scanResultsSub?.cancel();
      _scanResultsSub = FlutterBluePlus.scanResults.listen(_onScanResults);
      await FlutterBluePlus.startScan(timeout: const Duration(minutes: 30));
      if (!mounted) {
        return;
      }
      setState(() {
        _isScanning = true;
        _addFeedEntryWithoutSetState(
            message: 'Recruitment scanner is online. Searching for signals.', isError: false);
      });
    } catch (error) {
      setState(
          () => _addFeedEntryWithoutSetState(message: 'Recruitment scanner failed to start.', isError: true));
    }
  }

  Future<void> _stopScan({bool showMessage = true}) async {
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {
      // Ignore stop-scan errors.
    }
    if (!mounted) {
      return;
    }
    final wasScanning = _isScanning;
    setState(() {
      _isScanning = false;
    });
    if (wasScanning && showMessage) {
      setState(() => _addFeedEntryWithoutSetState(message: 'Recruitment scanner is offline.', isError: false));
    }
  }

  void _onScanResults(List<ScanResult> results) {
    if (results.isEmpty || !mounted) {
      return;
    }

    final controller = ref.read(gameSocketEventControllerProvider);
    var changed = false;
    final newEntries = <_RecruitFeedEntry>[];

    for (final result in results) {
      final bluetoothId = result.device.remoteId.str.trim();
      if (bluetoothId.isEmpty || _seenBluetoothIds.contains(bluetoothId)) {
        continue;
      }
      changed = true;

      _seenBluetoothIds.add(bluetoothId);
      final unitType = _determineUnitType(bluetoothId);
      _pendingRecruitments[bluetoothId] = unitType;

      controller.sendRecruitDevice(
        bluetoothId: bluetoothId,
      );

      newEntries.add(_RecruitFeedEntry(
        createdAt: DateTime.now().toUtc(),
        message: 'Signal detected ($bluetoothId) -> Potential recruit: $unitType.',
        isError: false,
      ));
    }

    if (changed) {
      setState(() {
        _feed.insertAll(0, newEntries);
        if (_feed.length > 150) {
          _feed.removeRange(150, _feed.length);
        }
      });
    }
  }

  String _determineUnitType(String bluetoothId) {
    var hash = 0;
    for (var i = 0; i < bluetoothId.length; i++) {
      hash = ((hash << 5) - hash + bluetoothId.codeUnitAt(i)) & 0x7fffffff;
    }
    // Asymmetric 1:5 ratio: 1 in 6 is Support (~16.7%), 5 in 6 is Warrior (~83.3%)
    return (hash % 6) == 0 ? 'Support' : 'Warrior';
  }

  String _fallbackRecruitMessage({
    required String? status,
    required String bluetoothId,
    required String? recruitedType,
  }) {
    if (status == 'SUCCESS') {
      final label = recruitedType ?? 'Soldier';
      return 'Recruited 1 $label from signal $bluetoothId.';
    }
    if (status == 'SKIPPED') {
      return 'Signal already processed. Skipping analysis. 🚫';
    }
    return 'Recruitment signal processed.';
  }

  void _addFeedEntryWithoutSetState({required String message, required bool isError}) {
    if (!mounted) {
      return;
    }
    _feed.insert(
      0,
      _RecruitFeedEntry(
        createdAt: DateTime.now().toUtc(),
        message: message,
        isError: isError,
      ),
    );
    if (_feed.length > 150) {
      _feed.removeRange(150, _feed.length);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('BLE Radar Scanner'),
        actions: [
          IconButton(
            tooltip: _isScanning ? 'Stop radar' : 'Start radar',
            icon: Icon(_isScanning ? Icons.stop_circle : Icons.play_circle_fill),
            onPressed: () {
              if (_isScanning) {
                _stopScan();
              } else {
                _startScan();
              }
            },
          ),
        ],
      ),
      body: Column(
        children: [
          const SizedBox(height: 12),
          _RecruitSummaryCard(
            total: _sessionRecruitedCount,
            warriors: _sessionRecruitedWarriors,
            supports: _sessionRecruitedSupports,
          ),
          const SizedBox(height: 12),
          Center(
            child: SizedBox(
              width: 220,
              height: 220,
              child: AnimatedBuilder(
                animation: _radarController,
                builder: (context, _) {
                  return CustomPaint(
                    painter: _RadarPainter(
                      progress: _radarController.value,
                      isScanning: _isScanning,
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(
                  _isScanning ? Icons.radar : Icons.radar_outlined,
                  size: 16,
                  color: _isScanning ? Colors.greenAccent : Colors.white38,
                ),
                const SizedBox(width: 8),
                Text(
                  _isScanning ? 'Scanning for nearby signals...' : 'Radar idle',
                  style: TextStyle(
                    color: _isScanning ? Colors.greenAccent : Colors.white54,
                    fontSize: 12,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const Divider(height: 1),
          Expanded(
            child: _feed.isEmpty
              ? const Center(
                  child: Text('No signals scanned yet.'),
                )
              : ListView.builder(
                  itemCount: _feed.length,
                  itemBuilder: (context, index) {
                    final item = _feed[index];
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        item.isError ? Icons.cancel_outlined : Icons.check_circle_outline,
                        color: item.isError ? Colors.amberAccent : Colors.greenAccent,
                        size: 18,
                      ),
                      title: Text(item.message),
                      subtitle: Text(
                        item.createdAt.toIso8601String(),
                        style: const TextStyle(fontSize: 11),
                      ),
                    );
                  },
                ),
          ),
        ],
      ),
    );
  }
}

class _RecruitSummaryCard extends StatelessWidget {
  const _RecruitSummaryCard({
    required this.total,
    required this.warriors,
    required this.supports,
  });

  final int total;
  final int warriors;
  final int supports;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _StatItem(label: 'Total', value: '$total', color: Colors.blueAccent),
            _StatItem(label: 'Warriors', value: '$warriors', color: Colors.orangeAccent),
            _StatItem(label: 'Supports', value: '$supports', color: Colors.cyanAccent),
          ],
        ),
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  const _StatItem({required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color)),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.white70)),
      ],
    );
  }
}

class _RadarPainter extends CustomPainter {
  _RadarPainter({required this.progress, required this.isScanning});

  final double progress;
  final bool isScanning;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2;

    final gridPaint = Paint()
      ..color = const Color(0x332196F3)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (var i = 1; i <= 3; i++) {
      canvas.drawCircle(center, radius * (i / 3), gridPaint);
    }
    canvas.drawLine(Offset(center.dx - radius, center.dy), Offset(center.dx + radius, center.dy), gridPaint);
    canvas.drawLine(Offset(center.dx, center.dy - radius), Offset(center.dx, center.dy + radius), gridPaint);

    if (isScanning) {
      final sweepAngle = math.pi / 3;
      final startAngle = progress * 2 * math.pi;

      final sweepPaint = Paint()
        ..shader = SweepGradient(
          center: Alignment.center,
          startAngle: 0,
          endAngle: sweepAngle,
          colors: const [Color(0x002196F3), Color(0x882196F3)],
          transform: GradientRotation(startAngle),
        ).createShader(Rect.fromCircle(center: center, radius: radius))
        ..style = PaintingStyle.fill;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        true,
        sweepPaint,
      );

      final linePaint = Paint()
        ..color = const Color(0xFF64B5F6)
        ..strokeWidth = 2;
      final endLineAngle = startAngle + sweepAngle;
      final lineEnd = Offset(
        center.dx + radius * math.cos(endLineAngle),
        center.dy + radius * math.sin(endLineAngle),
      );
      canvas.drawLine(center, lineEnd, linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _RadarPainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.isScanning != isScanning;
  }
}

class _RecruitFeedEntry {
  _RecruitFeedEntry({
    required this.createdAt,
    required this.message,
    required this.isError,
  });

  final DateTime createdAt;
  final String message;
  final bool isError;
}
