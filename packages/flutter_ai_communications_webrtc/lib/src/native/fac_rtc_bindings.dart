/// Raw `@Native` bindings of the fac_rtc C ABI (`src/fac_rtc.h`).
///
/// Internal and not exported from the package barrel (A6a phase 2). The asset
/// id of these bindings is `package:flutter_ai_communications_webrtc/src/native/
/// fac_rtc_bindings.dart`, the `assetName` that `hook/build.dart` registers.
/// Hand-written: the surface is eight functions, and A6b will grow it.
///
/// Keep every signature and struct in step with `src/fac_rtc.h`.
library;

import 'dart:ffi';

/// `FAC_RTC_ABI_VERSION` of the header these bindings match.
const facRtcAbiVersion = 1;

const facRtcOk = 0;
const facRtcErrInvalidArgument = 1;
const facRtcErrFactoryFailed = 2;

/// `fac_rtc_factory`: opaque.
final class FacRtcFactoryHandle extends Opaque {}

/// `fac_rtc_factory_options`.
final class FacRtcFactoryOptionsStruct extends Struct {
  @Uint32()
  external int structSize;
  @Uint32()
  external int sampleRateHz;
  @Uint32()
  external int sendRingMs;
  @Uint32()
  external int recvRingMs;
}

/// `fac_rtc_audio_stats`.
final class FacRtcAudioStatsStruct extends Struct {
  @Uint32()
  external int structSize;
  @Uint32()
  external int initialized;
  @Uint32()
  external int recording;
  @Uint32()
  external int playing;
  @Uint64()
  external int recordFrames;
  @Uint64()
  external int recordUnderrunFrames;
  @Uint64()
  external int sendDroppedSamples;
  @Uint64()
  external int playoutFrames;
  @Uint64()
  external int recvDroppedSamples;
}

@Native<Int32 Function()>(symbol: 'fac_rtc_abi_version')
external int facRtcAbiVersionNative();

@Native<Pointer<Char> Function()>(symbol: 'fac_rtc_libwebrtc_version')
external Pointer<Char> facRtcLibwebrtcVersionNative();

@Native<
  Int32 Function(
    Pointer<FacRtcFactoryOptionsStruct>,
    Pointer<Pointer<FacRtcFactoryHandle>>,
  )
>(symbol: 'fac_rtc_factory_create')
external int facRtcFactoryCreateNative(
  Pointer<FacRtcFactoryOptionsStruct> options,
  Pointer<Pointer<FacRtcFactoryHandle>> outFactory,
);

@Native<Void Function(Pointer<FacRtcFactoryHandle>)>(
  symbol: 'fac_rtc_factory_destroy',
)
external void facRtcFactoryDestroyNative(Pointer<FacRtcFactoryHandle> factory);

@Native<Size Function(Pointer<FacRtcFactoryHandle>, Pointer<Int16>, Size)>(
  symbol: 'fac_rtc_send_ring_write',
)
external int facRtcSendRingWriteNative(
  Pointer<FacRtcFactoryHandle> factory,
  Pointer<Int16> samples,
  int sampleCount,
);

@Native<Size Function(Pointer<FacRtcFactoryHandle>, Pointer<Int16>, Size)>(
  symbol: 'fac_rtc_recv_ring_read',
)
external int facRtcRecvRingReadNative(
  Pointer<FacRtcFactoryHandle> factory,
  Pointer<Int16> outSamples,
  int maxSamples,
);

@Native<
  Int32 Function(Pointer<FacRtcFactoryHandle>, Pointer<FacRtcAudioStatsStruct>)
>(symbol: 'fac_rtc_factory_audio_stats')
external int facRtcFactoryAudioStatsNative(
  Pointer<FacRtcFactoryHandle> factory,
  Pointer<FacRtcAudioStatsStruct> out,
);
