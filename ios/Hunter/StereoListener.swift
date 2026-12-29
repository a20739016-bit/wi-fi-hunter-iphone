import AVFoundation
import UIKit

/// A short-lived stereo input. Lifecycle and all AVAudioSession changes are on main.
final class StereoListener {
    private let session = AVAudioSession.sharedInstance()
    private let work = DispatchQueue(label: "org.nearbyhunter.stereo.dsp", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var stream: StereoStream?
    private var observers: [NSObjectProtocol] = []
    private var watch: Timer?
    private var failure: ((String) -> Void)?
    private var generation: UInt64 = 0
    private var activated = false
    private var orientationEnabled = false
    private var tapped = false
    private var inputID = ""
    private var sourceID: NSNumber?
    private var rate = 0.0

    func start(_ consume: @escaping ([Float], [Float], Double, Double) -> Void,
               _ failed: @escaping (String) -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.start(consume, failed) }
            return
        }
        stop()
        failure = failed
        let token = generation
        guard session.recordPermission == .granted else {
            fail("Нет разрешения на микрофон.", token)
            return
        }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        orientationEnabled = true
        prepare(consume, token, 6)
    }

    private var upright: Bool {
        guard UIDevice.current.orientation == .portrait else { return false }
        return UIApplication.shared.connectedScenes.contains { scene in
            scene.activationState == .foregroundActive &&
                (scene as? UIWindowScene)?.interfaceOrientation == .portrait
        }
    }

    private func prepare(_ consume: @escaping ([Float], [Float], Double, Double) -> Void,
                         _ token: UInt64, _ retries: Int) {
        guard token == generation else { return }
        // UIDevice can be unknown briefly after enabling orientation updates.
        if UIDevice.current.orientation == .unknown && retries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.prepare(consume, token, retries - 1)
            }
            return
        }
        guard upright else {
            fail("Держите iPhone вертикально, верхним краем вверх.", token)
            return
        }
        do {
            try session.setCategory(.record, mode: .default, options: [])
            try session.setActive(true)
            activated = true
            guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
                fail("Встроенный микрофон недоступен.", token)
                return
            }
            try session.setPreferredInput(mic)
            guard let source = mic.dataSources?.first(where: {
                $0.orientation == .back && $0.supportedPolarPatterns?.contains(.stereo) == true
            }) else {
                fail("Задний микрофон не поддерживает стерео.", token)
                return
            }
            inputID = mic.uid
            sourceID = source.dataSourceID
            try source.setPreferredPolarPattern(.stereo)
            try mic.setPreferredDataSource(source)
            try session.setPreferredInputOrientation(.portrait)
            if session.inputNumberOfChannels != 2 && session.maximumInputNumberOfChannels >= 2 {
                try session.setPreferredInputNumberOfChannels(2)
            }
        } catch {
            fail("Не удалось включить встроенный стереомикрофон.", token)
            return
        }
        // A preferred route is only a request. Wait for the actual route to settle.
        begin(consume, token, 6)
    }

    private func validRoute() -> Bool {
        let inputs = session.currentRoute.inputs
        guard inputs.count == 1, let mic = inputs.first, mic.portType == .builtInMic,
              mic.uid == inputID, let source = mic.selectedDataSource,
              source.dataSourceID == sourceID, source.orientation == .back,
              source.supportedPolarPatterns?.contains(.stereo) == true,
              source.selectedPolarPattern == .stereo else { return false }
        return session.inputOrientation == .portrait && session.inputNumberOfChannels == 2 &&
            session.sampleRate.isFinite && session.sampleRate > 0
    }

    private func begin(_ consume: @escaping ([Float], [Float], Double, Double) -> Void,
                       _ token: UInt64, _ retries: Int) {
        guard token == generation else { return }
        guard upright else { fail("Верните iPhone в вертикальное положение.", token); return }
        guard validRoute() else {
            guard retries > 0 else {
                fail("iPhone не подтвердил два канала заднего микрофона.", token)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.begin(consume, token, retries - 1)
            }
            return
        }
        rate = session.sampleRate
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        let output = input.outputFormat(forBus: 0)
        guard hardware.channelCount == 2, output.channelCount == 2,
              hardware.sampleRate == rate, output.sampleRate == rate,
              output.commonFormat == .pcmFormatFloat32 else {
            fail("Микрофон не выдал стерео на частоте устройства.", token)
            return
        }
        let pipe = StereoStream(work, rate, consume) { [weak self] in
            self?.fail("Изменился формат звука. Повторите замер.", token)
        }
        stream = pipe
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, time in
            pipe.push(buffer, time)
        }
        tapped = true
        do {
            engine.prepare()
            try engine.start()
        } catch {
            fail("Микрофон занят или недоступен. Повторите замер.", token)
            return
        }
        observe(engine, token)
        check(token)
    }

    private func observe(_ engine: AVAudioEngine, _ token: UInt64) {
        func listen(_ name: Notification.Name, _ object: AnyObject?, _ action: @escaping (Notification) -> Void) {
            let item = NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { note in
                // Avoid tearing down the engine inside an audio configuration notification.
                DispatchQueue.main.async { action(note) }
            }
            observers.append(item)
        }
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereLostNotification,
                     AVAudioSession.mediaServicesWereResetNotification, UIApplication.willResignActiveNotification] {
            listen(name, nil) { [weak self] _ in self?.fail("Захват звука прерван. Повторите замер.", token) }
        }
        listen(AVAudioSession.routeChangeNotification, session) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            if reason == .newDeviceAvailable || reason == .oldDeviceUnavailable || reason == .override {
                self?.fail("Сменилось аудиоустройство. Повторите замер.", token)
            } else {
                self?.check(token)
            }
        }
        listen(.AVAudioEngineConfigurationChange, engine) { [weak self] _ in self?.check(token) }
        listen(UIDevice.orientationDidChangeNotification, nil) { [weak self] _ in self?.check(token) }
        watch = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.check(token) }
    }

    private func check(_ token: UInt64) {
        guard token == generation else { return }
        if !upright {
            fail("Держите iPhone вертикально и повторите замер.", token)
        } else if engine?.isRunning != true || !validRoute() || rate != session.sampleRate {
            fail("Стереовход изменился. Повторите замер.", token)
        } else if stream?.stalled == true {
            fail("Нет свежих данных с микрофона.", token)
        }
    }

    private func fail(_ message: String, _ token: UInt64) {
        guard token == generation, let failed = failure else { return }
        stop()
        failed(message)
    }

    func stop() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.stop() }
            return
        }
        generation &+= 1
        failure = nil
        watch?.invalidate()
        watch = nil
        for item in observers { NotificationCenter.default.removeObserver(item) }
        observers.removeAll()
        stream?.cancel()
        stream = nil
        engine?.stop()
        if tapped { engine?.inputNode.removeTap(onBus: 0) }
        tapped = false
        engine = nil
        if activated {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            activated = false
        }
        if orientationEnabled {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            orientationEnabled = false
        }
    }
}

/// A single reusable slot. The tap never waits for the DSP or passes borrowed
/// audio memory to another queue. AVAudioEngine may ignore the requested size.
private final class StereoStream {
    private let queue: DispatchQueue
    private let rate: Double
    private let consume: ([Float], [Float], Double, Double) -> Void
    private let invalid: () -> Void
    private let free = DispatchSemaphore(value: 1)
    private let state = NSLock()
    private var running = true
    private var last = ProcessInfo.processInfo.systemUptime
    private var left = [Float](repeating: 0, count: 16384)
    private var right = [Float](repeating: 0, count: 16384)
    private var tailL = [Float]()
    private var tailR = [Float]()
    private var nextTime = -1.0

    init(_ queue: DispatchQueue, _ rate: Double,
         _ consume: @escaping ([Float], [Float], Double, Double) -> Void,
         _ invalid: @escaping () -> Void) {
        self.queue = queue
        self.rate = rate
        self.consume = consume
        self.invalid = invalid
    }

    var stalled: Bool {
        state.lock()
        defer { state.unlock() }
        return ProcessInfo.processInfo.systemUptime - last > 1.5
    }

    func cancel() {
        state.lock()
        running = false
        state.unlock()
    }

    func push(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) {
        guard free.wait(timeout: .now()) == .success else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { free.signal(); return }
        guard count <= left.count, buffer.format.channelCount == 2,
              buffer.format.sampleRate == rate, let data = buffer.floatChannelData,
              buffer.stride == 1 || buffer.stride == 2 else {
            DispatchQueue.main.async(execute: invalid)
            free.signal()
            return
        }
        if buffer.stride == 1 {
            left.withUnsafeMutableBufferPointer { $0.baseAddress?.update(from: data[0], count: count) }
            right.withUnsafeMutableBufferPointer { $0.baseAddress?.update(from: data[1], count: count) }
        } else {
            for i in 0..<count {
                left[i] = data[0][2*i]
                right[i] = data[1][2*i]
            }
        }
        let start = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime)
            : ProcessInfo.processInfo.systemUptime - Double(count) / rate
        queue.async { [self] in
            defer { free.signal() }
            deliver(count, start)
        }
    }

    private func deliver(_ count: Int, _ start: Double) {
        if abs(start - nextTime) > 0.002 {
            // Do not stitch two separate observations across a dropped buffer.
            tailL.removeAll(keepingCapacity: true)
            tailR.removeAll(keepingCapacity: true)
        }
        nextTime = start + Double(count) / rate
        var offset = 0
        while offset < count {
            let end = min(count, offset + 1024 - tailL.count)
            tailL.append(contentsOf: left[offset..<end])
            tailR.append(contentsOf: right[offset..<end])
            offset = end
            if tailL.count != 1024 { continue }
            let now = ProcessInfo.processInfo.systemUptime
            let stamp = start + Double(end - 1) / rate
            let fresh = (-0.08...0.30).contains(now - stamp)
            state.lock()
            let active = running
            if active && fresh { last = now }
            state.unlock()
            guard active else { return }
            if fresh { consume(tailL, tailR, rate, min(now, stamp)) }
            tailL.removeAll(keepingCapacity: true)
            tailR.removeAll(keepingCapacity: true)
        }
    }
}
