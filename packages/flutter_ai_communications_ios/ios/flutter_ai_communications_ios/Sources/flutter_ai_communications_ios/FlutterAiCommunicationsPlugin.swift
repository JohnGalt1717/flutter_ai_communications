import AVFoundation
import Flutter
import IosRoutePolicy
import UIKit

public class FlutterAiCommunicationsPlugin: NSObject, FlutterPlugin {
  private let methods = "flutter_ai_communications/methods"
  private let captureName = "flutter_ai_communications/capture"
  private let eventsName = "flutter_ai_communications/events"

  private var captureSink: FlutterEventSink?
  private var eventSink: FlutterEventSink?
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var selectedCaptureId: String?
  private var selectedRenderId: String?
  private var paused = false
  private var running = false
  private var generation = 0
  private var noiseCancelling = true
  private var voiceProcessingEnabled = false
  private var queuedPlaybackFrames: AVAudioFramePosition = 0
  private var playbackFormat: AVAudioFormat?
  private var captureTapInstalled = false
  private var textures: FlutterTextureRegistry?
  private let camera = IosCameraGraph()
  private let screen = IosScreenGraph()
  /// Nested begin/end depth for settings + start() observation (issue #88).
  private var catalogObservationDepth = 0
  /// True when beginCatalogObservation activated the AVAudioSession (not a live call).
  private var catalogObservationOwnsSession = false
  private var catalogRouteObserverAdded = false

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = FlutterAiCommunicationsPlugin()
    instance.textures = registrar.textures()
    instance.camera.attach(textures: registrar.textures())
    instance.screen.attach(textures: registrar.textures())
    instance.screen.onCatalog = { [weak instance] sources in
      instance?.eventSink?(["type": "screenCatalog", "payload": sources])
    }
    instance.camera.onFormat = { [weak instance] width, height in
      instance?.eventSink?(
        [
          "type": "cameraFormat",
          "payload": ["width": width, "height": height],
        ]
      )
    }
    instance.screen.onFormat = { [weak instance] width, height in
      instance?.eventSink?(
        [
          "type": "screenFormat",
          "payload": ["width": width, "height": height],
        ]
      )
    }
    instance.camera.onCatalog = { [weak instance] cameras in
      instance?.eventSink?(["type": "cameraCatalog", "payload": cameras])
    }
    instance.camera.startCatalogWatch()
    let messenger = registrar.messenger()
    let methods = FlutterMethodChannel(name: instance.methods, binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: methods)
    FlutterEventChannel(name: instance.captureName, binaryMessenger: messenger)
      .setStreamHandler(CaptureHandler(plugin: instance))
    FlutterEventChannel(name: instance.eventsName, binaryMessenger: messenger)
      .setStreamHandler(EventHandler(plugin: instance))
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    camera.stopCatalogWatch()
    // Engine is gone: force-release observation without matching Dart ends (#93).
    releaseCatalogObservationForDetach()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "enumerateEndpoints":
      result(enumerateEndpoints())
    case "beginCatalogObservation":
      beginCatalogObservation()
      result(nil)
    case "endCatalogObservation":
      endCatalogObservation()
      result(nil)
    case "requestMicrophonePermission":
      requestPermission(result: result)
    case "startNative":
      let args = call.arguments as? [String: Any]
      startNative(
        captureId: args?["captureId"] as? String,
        renderId: args?["renderId"] as? String,
        noiseCancelling: args?["noiseCancelling"] as? Bool ?? true,
        result: result
      )
    case "stopNative":
      stopNative()
      result(nil)
    case "pauseNative":
      paused = true
      engine?.pause()
      result(nil)
    case "resumeNative":
      paused = false
      try? engine?.start()
      result(nil)
    case "play":
      play(call.arguments as? FlutterStandardTypedData)
      result(nil)
    case "selectEndpoints":
      let args = call.arguments as? [String: Any]
      selectEndpoints(
        captureId: args?["captureId"] as? String,
        renderId: args?["renderId"] as? String
      )
      result(startedFormatMap())
    case "openIsolationSettings":
      openIsolationSettings()
      result(nil)
    case "flushPlayback":
      flushPlayback()
      result(nil)
    case "enumerateCameras":
      result(camera.enumerate())
    case "requestCameraPermission":
      camera.requestPermission(result: result)
    case "startCameraNative":
      let args = call.arguments as? [String: Any]
      result(
        camera.start(
          cameraId: args?["cameraId"] as? String,
          width: args?["width"] as? Int ?? 1280,
          height: args?["height"] as? Int ?? 720,
          enabled: args?["enabled"] as? Bool ?? true,
          muted: args?["muted"] as? Bool ?? false
        )
      )
    case "stopCameraNative":
      camera.stop()
      result(nil)
    case "selectCameraNative":
      let args = call.arguments as? [String: Any]
      if let id = args?["cameraId"] as? String {
        camera.select(cameraId: id)
      }
      result(nil)
    case "setCameraEnabledNative":
      camera.setEnabled((call.arguments as? [String: Any])?["enabled"] as? Bool ?? true)
      result(nil)
    case "setMuteVideoNative":
      camera.setMuted((call.arguments as? [String: Any])?["muted"] as? Bool ?? false)
      result(nil)
    case "setVideoProcessorNative":
      var args = call.arguments as? [String: Any] ?? [:]
      if let typed = args["bytes"] as? FlutterStandardTypedData {
        args["bytes"] = typed.data
      }
      result(camera.setProcessor(args))
    case "cameraGraphStats":
      result(camera.stats())
    case "enumerateScreenSources":
      result(screen.enumerate())
    case "requestScreenPermission":
      result(screen.permission())
    case "beginScreenPickNative":
      result(["previews": [:] as [String: Int64]])
    case "endScreenPickNative":
      result(nil)
    case "indicateScreenSourceNative":
      result(nil)
    case "startScreenShareNative":
      let args = call.arguments as? [String: Any]
      screen.start(
        includeSystemAudio: args?["includeSystemAudio"] as? Bool ?? false,
        cursor: args?["cursor"] as? Bool ?? true,
        motion: args?["motion"] as? Bool ?? false,
        result: result
      )
    case "stopScreenShareNative":
      screen.stop()
      result(nil)
    case "setIncludeSystemAudioNative":
      result(screen.setIncludeSystemAudio((call.arguments as? [String: Any])?["enabled"] as? Bool ?? false))
    case "setScreenMotionNative":
      screen.setMotion((call.arguments as? [String: Any])?["motion"] as? Bool ?? false)
      result(nil)
    case "setScreenCursorNative":
      screen.setCursor((call.arguments as? [String: Any])?["cursor"] as? Bool ?? true)
      result(nil)
    case "captureStillNative":
      result(camera.captureStill())
    case "captureScreenStillNative":
      result(screen.captureStill())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  fileprivate func attachCapture(_ sink: FlutterEventSink?) {
    captureSink = sink
  }

  fileprivate func attachEvents(_ sink: FlutterEventSink?) {
    eventSink = sink
  }

  private func requestPermission(result: @escaping FlutterResult) {
    if #available(iOS 17.0, *) {
      AVAudioApplication.requestRecordPermission { granted in
        result(granted ? "granted" : "denied")
      }
      return
    }
    AVAudioSession.sharedInstance().requestRecordPermission { granted in
      result(granted ? "granted" : "denied")
    }
  }

  private func startNative(
    captureId: String?,
    renderId: String?,
    noiseCancelling: Bool,
    result: @escaping FlutterResult
  ) {
    selectedCaptureId = captureId
    selectedRenderId = renderId
    self.noiseCancelling = noiseCancelling
    generation += 1
    do {
      try configureSession()
      try startEngine()
      running = true
      // Call session owns the category now; observation must not deactivate it.
      catalogObservationOwnsSession = false
      paused = false
      emitCatalog()
      emitIsolation()
      emitRoute()
      result(startedFormatMap())
    } catch {
      result("failed")
    }
  }

  private func stopNative() {
    running = false
    // Settings may still be observing — restore playAndRecord and reclaim ownership (#88).
    let keepForObservation = catalogObservationDepth > 0
    teardownEngine(keepSessionActive: keepForObservation)
    if keepForObservation {
      do {
        try activateCatalogObservationSession()
        catalogObservationOwnsSession = true
        emitCatalog()
      } catch {
        catalogObservationOwnsSession = false
        try? AVAudioSession.sharedInstance().setActive(
          false,
          options: .notifyOthersOnDeactivation
        )
      }
    }
  }

  /// Activates a playAndRecord observation session when idle so AirPods/CarPlay
  /// appear in the catalog. No-ops category changes while a Session is running.
  private func beginCatalogObservation() {
    catalogObservationDepth += 1
    if running {
      return
    }
    if catalogObservationOwnsSession {
      emitCatalog()
      return
    }
    do {
      try activateCatalogObservationSession()
      catalogObservationOwnsSession = true
      emitCatalog()
    } catch {
      // Leave depth incremented so a matching end is balanced; catalog stays builtin-only.
    }
  }

  private func endCatalogObservation() {
    if catalogObservationDepth > 0 {
      catalogObservationDepth -= 1
    }
    if catalogObservationDepth > 0 || running {
      return
    }
    guard catalogObservationOwnsSession else { return }
    catalogObservationOwnsSession = false
    removeCatalogRouteObserver()
    try? AVAudioSession.sharedInstance().setActive(
      false,
      options: .notifyOthersOnDeactivation
    )
  }

  /// Drop observation bookkeeping on engine detach. Does not deactivate a
  /// live Session's call session (`running`); `stopNative` still owns that.
  private func releaseCatalogObservationForDetach() {
    let plan = IosCatalogObservationPolicy.releaseForDetach(
      ownsSession: catalogObservationOwnsSession,
      running: running
    )
    catalogObservationDepth = plan.depth
    catalogObservationOwnsSession = plan.ownsSession
    // The engine is gone, so nothing can receive a session event: release every
    // observer even when a Session is still running (no leak past detach).
    NotificationCenter.default.removeObserver(self)
    catalogRouteObserverAdded = false
    if plan.deactivate {
      try? AVAudioSession.sharedInstance().setActive(
        false,
        options: .notifyOthersOnDeactivation
      )
    }
  }

  private func activateCatalogObservationSession() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(
      .playAndRecord,
      mode: .voiceChat,
      options: [.allowBluetooth, .allowBluetoothA2DP]
    )
    try session.setPreferredSampleRate(24_000)
    try session.setActive(true)
    addCatalogRouteObserver(session)
  }

  private func addCatalogRouteObserver(_ session: AVAudioSession) {
    guard !catalogRouteObserverAdded else { return }
    observeRouteEvents(session)
    catalogRouteObserverAdded = true
  }

  /// The three session events that move the catalog or the route: a route
  /// change, a change of the available inputs (iOS 26+; earlier systems post
  /// no event for an input that becomes available without a route change) and
  /// a media-services reset.
  private func observeRouteEvents(_ session: AVAudioSession) {
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleRouteChange),
      name: AVAudioSession.routeChangeNotification,
      object: session
    )
    center.addObserver(
      self,
      selector: #selector(handleMediaServicesReset),
      name: AVAudioSession.mediaServicesWereResetNotification,
      object: session
    )
    // The symbol is in the iOS 26 SDK (Swift 6.2, Xcode 26); an older Xcode
    // builds the plugin without it and earlier systems never post it.
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) {
      center.addObserver(
        self,
        selector: #selector(handleAvailableInputsChange),
        name: AVAudioSession.availableInputsChangeNotification,
        object: session
      )
    }
    #endif
  }

  private func removeRouteEventObservers() {
    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()
    center.removeObserver(
      self,
      name: AVAudioSession.routeChangeNotification,
      object: session
    )
    center.removeObserver(
      self,
      name: AVAudioSession.mediaServicesWereResetNotification,
      object: session
    )
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) {
      center.removeObserver(
        self,
        name: AVAudioSession.availableInputsChangeNotification,
        object: session
      )
    }
    #endif
    catalogRouteObserverAdded = false
  }

  private func removeCatalogRouteObserver() {
    guard catalogRouteObserverAdded else { return }
    // Only remove when a live Session is not using the same observer.
    if running { return }
    removeRouteEventObservers()
  }

  private func configureSession() throws {
    let session = AVAudioSession.sharedInstance()
    if !IosGraphPolicy.wantsCapture(
      captureId: selectedCaptureId,
      renderId: selectedRenderId
    ) {
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setPreferredSampleRate(24_000)
      try session.setActive(true)
      observeSessionEvents(session)
      return
    }
    var options: AVAudioSession.CategoryOptions = [.allowBluetooth, .allowBluetoothA2DP]
    if IosVoiceProcessingPolicy.sessionCategoryIncludesDefaultToSpeaker {
      options.insert(.defaultToSpeaker)
    }
    try session.setCategory(
      .playAndRecord,
      mode: .voiceChat,
      options: options
    )
    try session.setPreferredSampleRate(24_000)
    try session.setActive(true)
    let voiceProcessing = IosVoiceProcessingPolicy.shouldEnableVoiceProcessing(
      noiseCancelling: noiseCancelling,
      routeClass: selectedRouteClass()
    )
    try? session.setPreferredInputNumberOfChannels(
      IosVoiceProcessingPolicy.preferredInputChannelCount(voiceProcessing: voiceProcessing)
    )
    try? session.setPreferredOutputNumberOfChannels(
      IosVoiceProcessingPolicy.preferredOutputChannelCount(voiceProcessing: voiceProcessing)
    )
    applyRoute()
    observeSessionEvents(session)
    observeMicrophoneMode()
  }

  /// Route, media-services-reset, available-inputs and interruption events for
  /// a Session. Every earlier registration is dropped first, so repeated
  /// configuration never registers a handler twice.
  private func observeSessionEvents(_ session: AVAudioSession) {
    NotificationCenter.default.removeObserver(self)
    observeRouteEvents(session)
    catalogRouteObserverAdded = true
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleInterruption),
      name: AVAudioSession.interruptionNotification,
      object: session
    )
  }

  private func startEngine() throws {
    let wantCapture = IosGraphPolicy.wantsCapture(
      captureId: selectedCaptureId,
      renderId: selectedRenderId
    )
    let wantPlayback = IosGraphPolicy.wantsPlayback(
      captureId: selectedCaptureId,
      renderId: selectedRenderId
    )
    if wantCapture {
      emitSilenceFrame()
    }
    teardownEngine(keepSessionActive: true)
    let next = AVAudioEngine()
    let mixerFormat = next.mainMixerNode.outputFormat(forBus: 0)
    let inputFormat = next.inputNode.outputFormat(forBus: 0)
    var playerNode: AVAudioPlayerNode?
    var playerFormat: AVAudioFormat?
    if wantPlayback {
      let node = AVAudioPlayerNode()
      next.attach(node)
      let format = try Self.makePlaybackFormat(
        inputFormat: inputFormat,
        mixerFormat: mixerFormat
      )
      next.connect(node, to: next.mainMixerNode, format: format)
      playerNode = node
      playerFormat = format
    }
    if IosVoiceProcessingPolicy.mixerMustConnectToOutputOnSameEngine {
      next.connect(next.mainMixerNode, to: next.outputNode, format: nil)
    }

    if wantCapture {
      let enableVoiceProcessing = IosVoiceProcessingPolicy.shouldEnableVoiceProcessing(
        noiseCancelling: noiseCancelling,
        routeClass: selectedRouteClass()
      )
      if enableVoiceProcessing {
        do {
          try next.inputNode.setVoiceProcessingEnabled(true)
          if next.inputNode.isVoiceProcessingBypassed {
            next.inputNode.isVoiceProcessingBypassed = false
          }
          voiceProcessingEnabled = next.inputNode.isVoiceProcessingEnabled
        } catch {
          voiceProcessingEnabled = false
        }
      } else if next.inputNode.isVoiceProcessingEnabled {
        try? next.inputNode.setVoiceProcessingEnabled(false)
        voiceProcessingEnabled = false
      } else {
        voiceProcessingEnabled = false
      }
      if IosVoiceProcessingPolicy.mustReapplyRouteAfterVoiceProcessing {
        applyRoute()
      }

      let processedInput = next.inputNode.outputFormat(forBus: 0)
      let tapChannels = IosVoiceProcessingPolicy.captureTapChannelCount(
        voiceProcessingEnabled: voiceProcessingEnabled,
        inputNodeChannels: Int(processedInput.channelCount)
      )
      let tapFormat = captureTapFormat(
        inputFormat: processedInput,
        channels: tapChannels
      )
      next.inputNode.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { [weak self] buffer, _ in
        self?.emitCapture(buffer)
      }
      captureTapInstalled = true
    }

    try next.start()
    if wantCapture, IosVoiceProcessingPolicy.mustReapplyRouteAfterVoiceProcessing {
      applyRoute()
    }
    engine = next
    player = playerNode
    playbackFormat = playerFormat
    queuedPlaybackFrames = 0
    playerNode?.play()
  }

  private func teardownEngine(keepSessionActive: Bool) {
    if let engine {
      if IosVoiceProcessingPolicy.mustDisableVoiceProcessingBeforeEngineStop,
         engine.inputNode.isVoiceProcessingEnabled
      {
        try? engine.inputNode.setVoiceProcessingEnabled(false)
      }
      if captureTapInstalled {
        engine.inputNode.removeTap(onBus: 0)
      }
      player?.stop()
      engine.stop()
    }
    engine = nil
    player = nil
    playbackFormat = nil
    captureTapInstalled = false
    voiceProcessingEnabled = false
    if !keepSessionActive {
      try? AVAudioSession.sharedInstance().setActive(
        false,
        options: .notifyOthersOnDeactivation
      )
    }
  }

  private func captureTapFormat(inputFormat: AVAudioFormat, channels: Int) -> AVAudioFormat? {
    guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else { return nil }
    if inputFormat.channelCount == AVAudioChannelCount(channels) {
      return inputFormat
    }
    return AVAudioFormat(
      commonFormat: inputFormat.commonFormat,
      sampleRate: inputFormat.sampleRate,
      channels: AVAudioChannelCount(channels),
      interleaved: inputFormat.isInterleaved
    )
  }

  private static func makePlaybackFormat(
    inputFormat: AVAudioFormat,
    mixerFormat: AVAudioFormat
  ) throws -> AVAudioFormat {
    let channels = AVAudioChannelCount(
      IosGraphPolicy.playerConnectionChannelCount(
        mixerOutputChannels: Int(mixerFormat.channelCount)
      )
    )
    let sampleRate = mixerFormat.sampleRate > 0 ? mixerFormat.sampleRate : inputFormat.sampleRate
    let common = mixerFormat.sampleRate > 0 ? mixerFormat.commonFormat : inputFormat.commonFormat
    guard let format = AVAudioFormat(
      commonFormat: common,
      sampleRate: sampleRate,
      channels: channels,
      interleaved: false
    ) else {
      throw AVError(.fileFormatNotRecognized)
    }
    return format
  }

  private func emitCapture(_ buffer: AVAudioPCMBuffer) {
    if paused || !running { return }
    guard let channel = buffer.int16ChannelData?[0] else {
      if let floats = buffer.floatChannelData?[0] {
        let count = Int(buffer.frameLength)
        var bytes = [UInt8](repeating: 0, count: count * 2)
        for i in 0..<count {
          let sample = Int16((floats[i] * 32767).rounded())
          bytes[i * 2] = UInt8(truncatingIfNeeded: sample)
          bytes[i * 2 + 1] = UInt8(truncatingIfNeeded: sample >> 8)
        }
        emitCaptureBytes(FlutterStandardTypedData(bytes: Data(bytes)))
      }
      return
    }
    let count = Int(buffer.frameLength)
    let data = Data(bytes: channel, count: count * 2)
    emitCaptureBytes(FlutterStandardTypedData(bytes: data))
  }

  private func emitSilenceFrame() {
    emitCaptureBytes(FlutterStandardTypedData(bytes: Data(repeating: 0, count: 480)))
  }

  private func emitCaptureBytes(_ data: FlutterStandardTypedData) {
    guard IosGraphPolicy.captureEventsRequirePlatformThread else {
      captureSink?(data)
      return
    }
    if Thread.isMainThread {
      captureSink?(data)
      return
    }
    DispatchQueue.main.async { [weak self] in
      self?.captureSink?(data)
    }
  }

  private func play(_ data: FlutterStandardTypedData?) {
    guard let data, let engine, let player, running, !paused else { return }
    guard let format = playbackBufferFormat(engine: engine, player: player) else { return }
    let frames = UInt32(data.data.count / 2)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
    buffer.frameLength = frames
    if let dest = buffer.int16ChannelData?[0] {
      data.data.copyBytes(to: UnsafeMutableBufferPointer(start: dest, count: Int(frames)))
    } else if let dest = buffer.floatChannelData?[0] {
      let samples = data.data.withUnsafeBytes { raw -> [Int16] in
        Array(raw.bindMemory(to: Int16.self))
      }
      for i in 0..<Int(frames) {
        dest[i] = Float(samples[i]) / 32768.0
      }
    }
    let at: AVAudioTime?
    if let last = player.lastRenderTime {
      at = AVAudioTime(
        sampleTime: last.sampleTime + queuedPlaybackFrames,
        atRate: format.sampleRate
      )
    } else {
      at = nil
    }
    player.scheduleBuffer(buffer, at: at, options: [], completionHandler: nil)
    queuedPlaybackFrames += AVAudioFramePosition(frames)
  }

  private func playbackBufferFormat(
    engine: AVAudioEngine,
    player: AVAudioPlayerNode
  ) -> AVAudioFormat? {
    let mixerFormat = engine.mainMixerNode.outputFormat(forBus: 0)
    let connected = playbackFormat ?? player.outputFormat(forBus: 0)
    let channels = AVAudioChannelCount(
      IosGraphPolicy.playbackBufferChannelCount(
        playerConnectionChannels: Int(connected.channelCount),
        mixerOutputChannels: Int(mixerFormat.channelCount)
      )
    )
    if connected.channelCount == channels, connected.sampleRate > 0 {
      return connected
    }
    return AVAudioFormat(
      commonFormat: connected.commonFormat,
      sampleRate: connected.sampleRate > 0 ? connected.sampleRate : mixerFormat.sampleRate,
      channels: channels,
      interleaved: connected.isInterleaved
    )
  }

  private func flushPlayback() {
    player?.stop()
    queuedPlaybackFrames = 0
    if running, !paused {
      player?.play()
    }
  }

  private func selectEndpoints(captureId: String?, renderId: String?) {
    let previousCapture = selectedCaptureId
    let previousRender = selectedRenderId
    if let captureId { selectedCaptureId = captureId }
    if let renderId { selectedRenderId = renderId }
    applyRoute()
    let rebuild = IosVoiceProcessingPolicy.shouldRebuildGraph(
      previousCaptureId: previousCapture,
      previousRenderId: previousRender,
      nextCaptureId: selectedCaptureId,
      nextRenderId: selectedRenderId
    )
    if rebuild || engine == nil {
      do {
        try startEngine()
      } catch {
        emitPath(alive: false)
        return
      }
    }
    emitRoute()
    emitIsolation()
  }

  private func startedFormatMap() -> [String: Any] {
    var map: [String: Any] = ["status": "started"]
    let wantCapture = IosGraphPolicy.wantsCapture(
      captureId: selectedCaptureId,
      renderId: selectedRenderId
    )
    let wantPlayback = IosGraphPolicy.wantsPlayback(
      captureId: selectedCaptureId,
      renderId: selectedRenderId
    )
    if wantCapture {
      let captureRate = engine?.inputNode.outputFormat(forBus: 0).sampleRate ?? 24_000
      map["nativeCaptureFormat"] = IosGraphPolicy.nativeFormatMap(sampleRate: captureRate)
    }
    if wantPlayback {
      let playRate = playbackFormat?.sampleRate
        ?? engine?.inputNode.outputFormat(forBus: 0).sampleRate
        ?? 24_000
      map["nativePlaybackFormat"] = IosGraphPolicy.nativeFormatMap(sampleRate: playRate)
    }
    return map
  }

  private func applyRoute() {
    let session = AVAudioSession.sharedInstance()
    let wantsSpeaker = desiresSpeaker()
    // Do not clear .speaker first: VPIO races that flash to the receiver and
    // latches Observed as handset even when Desired remains speakerphone.
    if wantsSpeaker {
      try? session.overrideOutputAudioPort(.speaker)
    } else {
      try? session.overrideOutputAudioPort(.none)
    }
    if let preferred = preferredInput() {
      try? session.setPreferredInput(preferred)
    }
    // Speaker override after preferredInput: VPIO/input selection can flip
    // output back to the receiver if we stop here.
    if wantsSpeaker {
      try? session.overrideOutputAudioPort(.speaker)
    }
  }

  private func desiresSpeaker() -> Bool {
    IosRouteEventPolicy.wantsSpeaker(renderId: selectedRenderId)
  }

  private func preferredInput() -> AVAudioSessionPortDescription? {
    let session = AVAudioSession.sharedInstance()
    let inputs = session.availableInputs ?? []
    if IosVoiceProcessingPolicy.shouldPreferBuiltInMic(selectedCaptureId: selectedCaptureId),
       let mic = inputs.first(where: { $0.portType == .builtInMic })
    {
      return mic
    }
    if let selectedCaptureId {
      let wanted = pairKey(selectedCaptureId)
      if let match = inputs.first(where: { pairId(for: $0) == wanted }) {
        return match
      }
      if let match = inputs.first(where: { $0.uid == selectedCaptureId }) {
        return match
      }
    }
    return session.preferredInput
  }

  /// The catalog is decided by `IosRoutePolicy.catalog` from what the OS
  /// reports now; this only reads the session and shapes the wire map.
  private func enumerateEndpoints() -> [[String: Any]] {
    let session = AVAudioSession.sharedInstance()
    let snapshot = IosRouteSnapshot(
      currentInputs: session.currentRoute.inputs.map(Self.describe),
      currentOutputs: session.currentRoute.outputs.map(Self.describe),
      availableInputs: (session.availableInputs ?? []).map(Self.describe),
      idiomIsPhone: UIDevice.current.userInterfaceIdiom == .phone
    )
    return IosRoutePolicy.catalog(snapshot).map(Self.endpointMap)
  }

  private static func describe(_ port: AVAudioSessionPortDescription) -> IosPortDescription {
    IosPortDescription(portType: port.portType.rawValue, name: port.portName, uid: port.uid)
  }

  private static func endpointMap(_ endpoint: IosCatalogEndpoint) -> [String: Any] {
    [
      "id": endpoint.id,
      "name": endpoint.name,
      "routeClass": endpoint.routeClass,
      "isCapture": endpoint.isCapture,
      "pairId": endpoint.pairId,
      "osDefault": endpoint.osDefault,
      "capabilities": [
        "formFactor": endpoint.formFactor,
        "aec": false,
        "ns": false,
        "agc": false,
        "carConnected": false,
      ],
    ]
  }

  private func pairKey(_ endpointId: String) -> String {
    if endpointId.hasSuffix("-in") {
      return String(endpointId.dropLast(3))
    }
    if endpointId.hasSuffix("-out") {
      return String(endpointId.dropLast(4))
    }
    return endpointId
  }

  private func pairId(for port: AVAudioSessionPortDescription) -> String {
    IosRoutePolicy.pairId(routeClass: routeClass(for: port.portType), uid: port.uid)
  }

  private func routeClass(for port: AVAudioSession.Port) -> String {
    IosRoutePolicy.routeClass(portType: port.rawValue)
  }

  private func emitCatalog() {
    eventSink?(["type": "catalog", "payload": enumerateEndpoints()])
  }

  private func emitIsolation() {
    eventSink?(["type": "isolation", "payload": isolationState()])
  }

  private func isolationState() -> String {
    if #available(iOS 15.0, *) {
      return IosVoiceProcessingPolicy.isolationState(
        noiseCancelling: noiseCancelling,
        isolationApiAvailable: true,
        preferredMode: Self.microphoneMode(AVCaptureDevice.preferredMicrophoneMode),
        activeMode: activeMicrophoneMode(),
        voiceProcessingEnabled: voiceProcessingEnabled,
        routeClass: selectedRouteClass()
      )
    }
    return IosVoiceProcessingPolicy.isolationState(
      noiseCancelling: noiseCancelling,
      isolationApiAvailable: false,
      preferredMode: .unknown,
      activeMode: nil,
      voiceProcessingEnabled: voiceProcessingEnabled,
      routeClass: selectedRouteClass()
    )
  }

  private func activeMicrophoneMode() -> IosVoiceProcessingPolicy.MicrophoneMode? {
    if #available(iOS 18.0, *) {
      return Self.microphoneMode(AVCaptureDevice.activeMicrophoneMode)
    }
    return nil
  }

  @available(iOS 15.0, *)
  private static func microphoneMode(
    _ mode: AVCaptureDevice.MicrophoneMode
  ) -> IosVoiceProcessingPolicy.MicrophoneMode {
    switch mode {
    case .standard:
      return .standard
    case .wideSpectrum:
      return .wideSpectrum
    case .voiceIsolation:
      return .voiceIsolation
    default:
      // iOS 18 Automatic Mic Mode. Matched by raw value so older SDKs compile.
      if mode.rawValue == 3 {
        return .automatic
      }
      return .unknown
    }
  }

  private func observeMicrophoneMode() {
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleMicrophoneModeChange),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
  }

  @objc private func handleMicrophoneModeChange() {
    emitIsolation()
  }

  private func selectedRouteClass() -> String {
    if let selectedRenderId {
      if selectedRenderId == "speaker-out" || selectedRenderId == "speakerphone-out" {
        return "speakerphone"
      }
      if selectedRenderId == "handset-out" {
        return "handset"
      }
    }
    if let output = AVAudioSession.sharedInstance().currentRoute.outputs.first {
      return routeClass(for: output.portType)
    }
    if let selectedCaptureId {
      if selectedCaptureId == "speaker-in" {
        return "speakerphone"
      }
      if selectedCaptureId == "handset-in" {
        return "handset"
      }
    }
    return "speakerphone"
  }

  private func openIsolationSettings() {
    if #available(iOS 15.0, *) {
      let hold = running && !paused
      if hold {
        engine?.pause()
        try? AVAudioSession.sharedInstance().setActive(
          false,
          options: .notifyOthersOnDeactivation
        )
      }
      AVCaptureDevice.showSystemUserInterface(.microphoneModes)
      if hold {
        try? AVAudioSession.sharedInstance().setActive(true)
        applyRoute()
        try? engine?.start()
        player?.play()
      }
      emitIsolation()
      return
    }
    emitIsolation()
  }

  private func emitPath(alive: Bool) {
    var payload: [String: Any] = ["alive": alive]
    if !alive {
      payload["reason"] = "pathDead"
    }
    eventSink?(["type": "path", "payload": payload])
  }

  /// AVAudioSession posts these on a thread of its choosing; the plugin state
  /// and the event sink belong to the platform thread.
  private func onPlatformThread(_ work: @escaping () -> Void) {
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  @objc private func handleRouteChange(_ notification: Notification) {
    let reason = IosRouteChangeReason(
      avRawValue: notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
    )
    onPlatformThread { [weak self] in self?.routeDidChange(reason: reason) }
  }

  /// VPIO, setPreferredInput and a headset leaving can restore the receiver on
  /// their own. Each is a route-change event, so the speaker override is
  /// re-applied here, once per event, when the policy says the event moved the
  /// route off the speaker. The override's own event (`.override`) never
  /// re-asserts and a matching route never does, so there is no loop and no timer.
  private func routeDidChange(reason: IosRouteChangeReason) {
    if IosRouteEventPolicy.shouldReassertSpeaker(
      reason: reason,
      running: running,
      desiredRenderId: selectedRenderId,
      observedRenderId: catalogIds(from: AVAudioSession.sharedInstance()).render
    ) {
      applyRoute()
    }
    emitCatalog()
    emitRoute()
    emitIsolation()
    emitPath(alive: !AVAudioSession.sharedInstance().currentRoute.outputs.isEmpty)
  }

  /// An input became available or went away without a route change (iOS 26+).
  @objc private func handleAvailableInputsChange(_ notification: Notification) {
    onPlatformThread { [weak self] in self?.emitCatalog() }
  }

  /// The audio daemon restarted: the session category, the active state and the
  /// engine are all stale. Rebuild what the plugin held, as `selectEndpoints`
  /// does for a graph rebuild, then push what the OS reports now.
  @objc private func handleMediaServicesReset(_ notification: Notification) {
    onPlatformThread { [weak self] in self?.recoverFromMediaServicesReset() }
  }

  private func recoverFromMediaServicesReset() {
    switch IosRouteEventPolicy.mediaServicesRecovery(
      running: running,
      observationOwnsSession: catalogObservationOwnsSession
    ) {
    case .rebuildGraph:
      do {
        try configureSession()
        try startEngine()
        if paused { engine?.pause() }
      } catch {
        emitPath(alive: false)
        return
      }
    case .reactivateObservationSession:
      do {
        try activateCatalogObservationSession()
      } catch {
        catalogObservationOwnsSession = false
      }
    case .none:
      return
    }
    emitCatalog()
    emitRoute()
    emitIsolation()
  }

  private func emitRoute() {
    let session = AVAudioSession.sharedInstance()
    let ids = catalogIds(from: session)
    eventSink?(
      [
        "type": "route",
        "payload": [
          "captureId": ids.capture as Any,
          "renderId": ids.render as Any,
          "generation": generation,
        ],
      ]
    )
  }

  private func catalogIds(from session: AVAudioSession) -> (capture: String?, render: String?) {
    let output = session.currentRoute.outputs.first.map { port in
      IosObservedPort(
        routeClass: routeClass(for: port.portType),
        pairId: pairId(for: port),
        portType: port.portType.rawValue
      )
    }
    let input = session.currentRoute.inputs.first.map { port in
      IosObservedPort(
        routeClass: routeClass(for: port.portType),
        pairId: pairId(for: port),
        portType: port.portType.rawValue
      )
    }
    return IosRoutePolicy.catalogIds(output: output, input: input)
  }

  @objc private func handleInterruption(_ notification: Notification) {
    let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
    let focus =
      type == AVAudioSession.InterruptionType.began.rawValue ? "interrupted" : "active"
    onPlatformThread { [weak self] in
      self?.eventSink?(["type": "focus", "payload": focus])
    }
  }
}

private final class CaptureHandler: NSObject, FlutterStreamHandler {
  weak var plugin: FlutterAiCommunicationsPlugin?
  init(plugin: FlutterAiCommunicationsPlugin) { self.plugin = plugin }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    plugin?.attachCapture(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    plugin?.attachCapture(nil)
    return nil
  }
}

private final class EventHandler: NSObject, FlutterStreamHandler {
  weak var plugin: FlutterAiCommunicationsPlugin?
  init(plugin: FlutterAiCommunicationsPlugin) { self.plugin = plugin }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    plugin?.attachEvents(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    plugin?.attachEvents(nil)
    return nil
  }
}
