/// Thin Dart wrapper over the fac_rtc C ABI (A6a phase 2).
///
/// Internal: not exported from the package barrel. It exists so the hook's
/// output can be loaded and smoke-tested; the Peer link API is A6b.
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'fac_rtc_bindings.dart';

/// A failed fac_rtc call. [code] is one of `facRtc*` in the bindings.
final class FacRtcException implements Exception {
  const FacRtcException(this.code);
  final int code;

  @override
  String toString() => 'FacRtcException($code)';
}

/// Whether the `fac_rtc` library was built and bundled for this process.
///
/// False on every platform but Linux, and on Linux unless the hook is enabled
/// (`hooks.user_defines.flutter_ai_communications_webrtc.fac_rtc: true`).
bool get facRtcAvailable {
  try {
    return facRtcAbiVersionNative() == facRtcAbiVersion;
  } on Object {
    // The native asset is missing: an unresolved @Native symbol throws.
    return false;
  }
}

/// The libwebrtc archive version fac_rtc was linked against, e.g.
/// `m150.7871.6-r2`.
String get facRtcLibwebrtcVersion =>
    facRtcLibwebrtcVersionNative().cast<Utf8>().toDartString();

/// Counters of the Library audio device module. See `fac_rtc_audio_stats`.
final class FacRtcAudioStats {
  const FacRtcAudioStats({
    required this.initialized,
    required this.recording,
    required this.playing,
    required this.recordFrames,
    required this.recordUnderrunFrames,
    required this.sendDroppedSamples,
    required this.playoutFrames,
    required this.recvDroppedSamples,
  });

  final bool initialized;
  final bool recording;
  final bool playing;
  final int recordFrames;
  final int recordUnderrunFrames;
  final int sendDroppedSamples;
  final int playoutFrames;
  final int recvDroppedSamples;
}

/// A native PeerConnection factory with the Library audio device module.
///
/// Owns three libwebrtc threads and two rings until [dispose]. Not thread
/// safe: use it from one isolate, which is also the single producer of the send
/// ring and the single consumer of the receive ring.
final class FacRtcFactory {
  FacRtcFactory._(this._handle);

  /// Creates a factory. A zero argument means the native default (48000 Hz,
  /// 1000 ms rings).
  factory FacRtcFactory.create({
    int sampleRateHz = 0,
    int sendRingMs = 0,
    int recvRingMs = 0,
  }) {
    final options = calloc<FacRtcFactoryOptionsStruct>();
    final out = calloc<Pointer<FacRtcFactoryHandle>>();
    try {
      options.ref
        ..structSize = sizeOf<FacRtcFactoryOptionsStruct>()
        ..sampleRateHz = sampleRateHz
        ..sendRingMs = sendRingMs
        ..recvRingMs = recvRingMs;
      final status = facRtcFactoryCreateNative(options, out);
      if (status != facRtcOk) throw FacRtcException(status);
      return FacRtcFactory._(out.value);
    } finally {
      calloc.free(options);
      calloc.free(out);
    }
  }

  Pointer<FacRtcFactoryHandle>? _handle;

  Pointer<FacRtcFactoryHandle> get _live {
    final handle = _handle;
    if (handle == null) throw StateError('FacRtcFactory is disposed');
    return handle;
  }

  /// Appends mono PCM16 to the send ring. Returns how many samples fit.
  int writeSend(Int16List samples) {
    final native = calloc<Int16>(samples.length);
    try {
      native.asTypedList(samples.length).setAll(0, samples);
      return facRtcSendRingWriteNative(_live, native, samples.length);
    } finally {
      calloc.free(native);
    }
  }

  /// Reads up to [maxSamples] mono PCM16 samples from the receive ring.
  Int16List readRecv(int maxSamples) {
    final native = calloc<Int16>(maxSamples);
    try {
      final count = facRtcRecvRingReadNative(_live, native, maxSamples);
      return Int16List.fromList(native.asTypedList(count));
    } finally {
      calloc.free(native);
    }
  }

  FacRtcAudioStats stats() {
    final native = calloc<FacRtcAudioStatsStruct>();
    try {
      native.ref.structSize = sizeOf<FacRtcAudioStatsStruct>();
      final status = facRtcFactoryAudioStatsNative(_live, native);
      if (status != facRtcOk) throw FacRtcException(status);
      final s = native.ref;
      return FacRtcAudioStats(
        initialized: s.initialized != 0,
        recording: s.recording != 0,
        playing: s.playing != 0,
        recordFrames: s.recordFrames,
        recordUnderrunFrames: s.recordUnderrunFrames,
        sendDroppedSamples: s.sendDroppedSamples,
        playoutFrames: s.playoutFrames,
        recvDroppedSamples: s.recvDroppedSamples,
      );
    } finally {
      calloc.free(native);
    }
  }

  /// Releases the factory and joins its threads. Idempotent.
  void dispose() {
    final handle = _handle;
    if (handle == null) return;
    _handle = null;
    facRtcFactoryDestroyNative(handle);
  }
}
