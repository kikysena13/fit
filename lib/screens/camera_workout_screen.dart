import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import '../main.dart';
import '../services/squat_rep_counter.dart';

class CameraWorkoutResult {
  final int durationSeconds;
  final int repetitions;

  const CameraWorkoutResult({
    required this.durationSeconds,
    required this.repetitions,
  });
}

class CameraWorkoutScreen extends StatefulWidget {
  const CameraWorkoutScreen({super.key});

  @override
  State<CameraWorkoutScreen> createState() => _CameraWorkoutScreenState();
}

class _CameraWorkoutScreenState extends State<CameraWorkoutScreen> {
  final PoseDetector _poseDetector = PoseDetector(
    options: PoseDetectorOptions(
      model: PoseDetectionModel.base,
      mode: PoseDetectionMode.stream,
    ),
  );
  final SquatRepCounter _repCounter = SquatRepCounter();
  final Stopwatch _stopwatch = Stopwatch();

  CameraController? _cameraController;
  Timer? _timer;
  String? _cameraError;
  bool _cameraReady = false;
  bool _isProcessingFrame = false;
  bool _workoutStarted = false;
  bool _isPaused = false;
  bool _poseVisible = false;

  @override
  void initState() {
    super.initState();
    _initializeCamera();
  }

  Future<void> _initializeCamera() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      setState(() {
        _cameraError = 'Deteksi gerakan tersedia di aplikasi Android dan iOS.';
      });
      return;
    }

    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw StateError('Perangkat ini tidak memiliki kamera.');
      }
      final camera = cameras.firstWhere(
        (item) => item.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        camera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: defaultTargetPlatform == TargetPlatform.android
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }

      _cameraController = controller;
      setState(() => _cameraReady = true);
      await controller.startImageStream(_processCameraImage);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _cameraError = 'Kamera tidak dapat dibuka: $error';
      });
    }
  }

  void _startWorkout() {
    setState(() {
      _workoutStarted = true;
      _isPaused = false;
    });
    _stopwatch.start();
    _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _togglePause() {
    setState(() => _isPaused = !_isPaused);
    if (_isPaused) {
      _stopwatch.stop();
    } else {
      _stopwatch.start();
    }
  }

  Future<void> _finishWorkout() async {
    _stopwatch.stop();
    _timer?.cancel();
    final controller = _cameraController;
    if (controller != null && controller.value.isStreamingImages) {
      await controller.stopImageStream();
    }
    if (!mounted) return;
    Navigator.of(context).pop(
      CameraWorkoutResult(
        durationSeconds: math.max(1, _stopwatch.elapsed.inSeconds),
        repetitions: _repCounter.repetitions,
      ),
    );
  }

  void _processCameraImage(CameraImage image) {
    if (_isProcessingFrame) return;
    final inputImage = _inputImageFromCameraImage(image);
    if (inputImage == null) return;
    _analyzeImage(inputImage);
  }

  Future<void> _analyzeImage(InputImage inputImage) async {
    _isProcessingFrame = true;
    try {
      final poses = await _poseDetector.processImage(inputImage);
      if (!mounted) return;
      final kneeAngle = poses.isEmpty ? null : _kneeAngle(poses.first);
      final visible = kneeAngle != null;
      if (_poseVisible != visible) {
        setState(() => _poseVisible = visible);
      }
      if (kneeAngle != null && _workoutStarted && !_isPaused) {
        if (_repCounter.registerKneeAngle(kneeAngle)) {
          setState(() {});
        }
      }
    } catch (error) {
      if (mounted && _cameraError == null) {
        setState(() {
          _cameraError = 'Deteksi gerakan gagal: $error';
        });
      }
    } finally {
      _isProcessingFrame = false;
    }
  }

  double? _kneeAngle(Pose pose) {
    final angles = <double>[];
    for (final side in [
      (
        PoseLandmarkType.leftHip,
        PoseLandmarkType.leftKnee,
        PoseLandmarkType.leftAnkle,
      ),
      (
        PoseLandmarkType.rightHip,
        PoseLandmarkType.rightKnee,
        PoseLandmarkType.rightAnkle,
      ),
    ]) {
      final hip = pose.landmarks[side.$1];
      final knee = pose.landmarks[side.$2];
      final ankle = pose.landmarks[side.$3];
      if (hip == null ||
          knee == null ||
          ankle == null ||
          hip.likelihood < 0.5 ||
          knee.likelihood < 0.5 ||
          ankle.likelihood < 0.5) {
        continue;
      }

      final first = math.atan2(hip.y - knee.y, hip.x - knee.x);
      final second = math.atan2(ankle.y - knee.y, ankle.x - knee.x);
      var angle = (first - second).abs() * 180 / math.pi;
      if (angle > 180) angle = 360 - angle;
      angles.add(angle);
    }

    if (angles.isEmpty) return null;
    return angles.reduce((a, b) => a + b) / angles.length;
  }

  final Map<DeviceOrientation, int> _deviceOrientations = const {
    DeviceOrientation.portraitUp: 0,
    DeviceOrientation.landscapeLeft: 90,
    DeviceOrientation.portraitDown: 180,
    DeviceOrientation.landscapeRight: 270,
  };

  InputImage? _inputImageFromCameraImage(CameraImage image) {
    final controller = _cameraController;
    if (controller == null) return null;

    final camera = controller.description;
    final sensorOrientation = camera.sensorOrientation;
    InputImageRotation? rotation;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      var compensation =
          _deviceOrientations[controller.value.deviceOrientation];
      if (compensation == null) return null;
      compensation = camera.lensDirection == CameraLensDirection.front
          ? (sensorOrientation + compensation) % 360
          : (sensorOrientation - compensation + 360) % 360;
      rotation = InputImageRotationValue.fromRawValue(compensation);
    }
    if (rotation == null) return null;

    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null) return null;
    const androidFormats = {
      InputImageFormat.nv21,
      InputImageFormat.yv12,
      InputImageFormat.yuv_420_888,
    };
    if ((defaultTargetPlatform == TargetPlatform.android &&
            !androidFormats.contains(format)) ||
        (defaultTargetPlatform == TargetPlatform.iOS &&
            format != InputImageFormat.bgra8888)) {
      return null;
    }

    var resolvedFormat = format;
    final Uint8List bytes;
    if (image.planes.length == 1) {
      bytes = image.planes.first.bytes;
    } else if (defaultTargetPlatform == TargetPlatform.android &&
        (format == InputImageFormat.yuv_420_888 ||
            format == InputImageFormat.yv12) &&
        image.planes.length == 3) {
      bytes = _convertYuv420ToNv21(image);
      resolvedFormat = InputImageFormat.nv21;
    } else {
      bytes = _concatenatePlanes(image);
    }

    return InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: resolvedFormat,
        bytesPerRow: image.planes.first.bytesPerRow,
      ),
    );
  }

  Uint8List _concatenatePlanes(CameraImage image) {
    final bytes = BytesBuilder(copy: false);
    for (final plane in image.planes) {
      bytes.add(plane.bytes);
    }
    return bytes.takeBytes();
  }

  Uint8List _convertYuv420ToNv21(CameraImage image) {
    final width = image.width;
    final height = image.height;
    final ySize = width * height;
    final nv21 = Uint8List(ySize + ySize ~/ 2);
    final yPlane = image.planes[0];
    var destination = 0;
    for (var row = 0; row < height; row++) {
      final source = row * yPlane.bytesPerRow;
      nv21.setRange(destination, destination + width, yPlane.bytes, source);
      destination += width;
    }

    final uPlane = image.planes[1];
    final vPlane = image.planes[2];
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;
    var chromaIndex = ySize;
    for (var row = 0; row < height ~/ 2; row++) {
      final uRow = row * uPlane.bytesPerRow;
      final vRow = row * vPlane.bytesPerRow;
      for (var column = 0; column < width ~/ 2; column++) {
        nv21[chromaIndex++] = vPlane.bytes[vRow + column * vPixelStride];
        nv21[chromaIndex++] = uPlane.bytes[uRow + column * uPixelStride];
      }
    }
    return nv21;
  }

  Future<void> _disposeResources() async {
    final controller = _cameraController;
    if (controller != null) {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
      await controller.dispose();
    }
    await _poseDetector.close();
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_disposeResources());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = _stopwatch.elapsed;
    final minutes = elapsed.inMinutes.toString().padLeft(2, '0');
    final seconds = (elapsed.inSeconds % 60).toString().padLeft(2, '0');

    return Scaffold(
      backgroundColor: const Color(0xFF101116),
      appBar: AppBar(
        backgroundColor: const Color(0xFF101116),
        foregroundColor: Colors.white,
        title: const Text('Latihan Squat'),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Container(
                margin: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                width: double.infinity,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF24262E),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: _cameraError != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            _cameraError!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white),
                          ),
                        ),
                      )
                    : !_cameraReady
                        ? const Center(
                            child: CircularProgressIndicator(
                              color: AppColors.secondary,
                            ),
                          )
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              CameraPreview(_cameraController!),
                              Align(
                                alignment: Alignment.topCenter,
                                child: Container(
                                  margin: const EdgeInsets.all(16),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 9,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.6),
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    _poseVisible
                                        ? 'Tubuh terdeteksi'
                                        : 'Berdirilah hingga tubuh terlihat penuh',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _WorkoutMetric(
                        label: 'REPETISI',
                        value: '${_repCounter.repetitions}',
                      ),
                      _WorkoutMetric(
                        label: 'DURASI',
                        value: '$minutes:$seconds',
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Letakkan ponsel stabil, pastikan tubuh dan kaki terlihat, '
                    'lalu lakukan squat dengan posisi menyamping ke kamera.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.75),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      if (_workoutStarted)
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _togglePause,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: const BorderSide(color: Colors.white54),
                              padding: const EdgeInsets.symmetric(vertical: 15),
                            ),
                            icon: Icon(
                              _isPaused ? Icons.play_arrow : Icons.pause,
                            ),
                            label: Text(_isPaused ? 'Lanjutkan' : 'Jeda'),
                          ),
                        )
                      else
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: _cameraReady ? _startWorkout : null,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.secondary,
                              foregroundColor: AppColors.textPrimary,
                              padding: const EdgeInsets.symmetric(vertical: 15),
                            ),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: const Text('Mulai'),
                          ),
                        ),
                      if (_workoutStarted) ...[
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: _finishWorkout,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 15),
                            ),
                            icon: const Icon(Icons.stop_rounded),
                            label: const Text('Selesai'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkoutMetric extends StatelessWidget {
  final String label;
  final String value;

  const _WorkoutMetric({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 34,
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.65),
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.8,
          ),
        ),
      ],
    );
  }
}
