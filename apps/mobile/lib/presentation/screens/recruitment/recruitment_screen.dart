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
    return hash.isEven ? 'Warrior' : 'Support';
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

  String _timeAgo(DateTime createdAt) {
    final seconds = DateTime.now().toUtc().difference(createdAt).inSeconds;
    if (seconds < 60) {
      return '${seconds}s ago';
    }
    final minutes = seconds ~/ 60;
    if (minutes < 60) {
      return '${minutes}m ago';
    }
    final hours = minutes ~/ 60;
    return '${hours}h ago';
  }

  @override
  Widget build(BuildContext context) {
    final armyOverview = ref.watch(armyOverviewProvider).valueOrNull;
    final reserveCount = armyOverview?.reserveCount ?? 0;
    final warriorCount = armyOverview?.warriorCount ?? 0;
    final supportCount = armyOverview?.supportCount ?? 0;
    final radarSize = MediaQuery.of(context).size.width / 3;

    return Scaffold(
      appBar: AppBar(title: const Text('Recruitment Radar')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: SizedBox(
                  width: radarSize,
                  height: radarSize,
                  child: AnimatedBuilder(
                    animation: _radarController,
                    builder: (context, _) {
                      return CustomPaint(
                        painter: _RadarPainter(
                          sweepAngle: _radarController.value * math.pi * 2,
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 16),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xAA0B0F16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_isScanning ? 'Automatic recruitment is active' : 'Automatic recruitment is paused'),
                      const SizedBox(height: 6),
                      Text('Scanned devices this session: ${_seenBluetoothIds.length}'),
                      Text('Recruited this session: $_sessionRecruitedCount ($_sessionRecruitedWarriors Warriors, $_sessionRecruitedSupports Support)'),
                      Text('Reserve overview: $reserveCount soldiers ($warriorCount Warriors, $supportCount Support)'),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Recruitment feed',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _feed.isEmpty
                    ? const Center(
                        child: Text('No recruitment events yet. Keep scanning nearby devices.'),
                      )
                    : ListView.separated(
                        itemCount: _feed.length,
                        separatorBuilder: (context, index) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final item = _feed[index];
                          return ListTile(
                            dense: true,
                            leading: Icon(
                              item.isError ? Icons.error_outline : Icons.radar,
                              color: item.isError
                                  ? Theme.of(context).colorScheme.error
                                  : Theme.of(context).colorScheme.primary,
                            ),
                            title: Text(item.message),
                            subtitle: Text(_timeAgo(item.createdAt)),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecruitFeedEntry {
  const _RecruitFeedEntry({
    required this.createdAt,
    required this.message,
    required this.isError,
  });

  final DateTime createdAt;
  final String message;
  final bool isError;
}

class _RadarPainter extends CustomPainter {
  const _RadarPainter({required this.sweepAngle});

  final double sweepAngle;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    final backgroundPaint = Paint()
      ..color = const Color(0x332196F3)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, radius, backgroundPaint);

    final circlePaint = Paint()
      ..color = const Color(0x662196F3)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    canvas.drawCircle(center, radius * 0.33, circlePaint);
    canvas.drawCircle(center, radius * 0.66, circlePaint);
    canvas.drawCircle(center, radius, circlePaint);

    final linePaint = Paint()
      ..color = const Color(0x442196F3)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(center.dx, 0), Offset(center.dx, size.height), linePaint);
    canvas.drawLine(Offset(0, center.dy), Offset(size.width, center.dy), linePaint);

    final sweepPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi * 2,
        colors: const [
          Color(0x002196F3),
          Color(0x222196F3),
          Color(0xAA2196F3),
        ],
        stops: const [0.0, 0.75, 1.0],
        transform: GradientRotation(sweepAngle),
      ).createShader(Rect.fromCircle(center: center, radius: radius))
      ..style = PaintingStyle.fill;

    canvas.drawCircle(center, radius, sweepPaint);
  }

  @override
  bool shouldRepaint(covariant _RadarPainter oldDelegate) {
    return oldDelegate.sweepAngle != sweepAngle;
  }
}
