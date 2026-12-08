import Foundation
import AVKit
import AVFoundation
import CoreMedia
import SwiftUI
import UIKit

/// Gerenciador responsável por alimentar a `AVSampleBufferDisplayLayer`,
/// manter a sessão de áudio em background e controlar a janela flutuante do Picture-in-Picture (PiP).
final class PiPManager: NSObject, ObservableObject {

    @Published private(set) var isPiPActive: Bool = false
    @Published private(set) var isPiPReady: Bool = false
    @Published var pipAlertMessage: String? = nil

    let sampleBufferDisplayLayer = AVSampleBufferDisplayLayer()

    private var pipController: AVPictureInPictureController?
    private var refreshTimer: Timer?
    private weak var viewModel: RideAssistantViewModel?
    private var possibleObservation: NSKeyValueObservation?
    private var pendingManualStart: Bool = false
    private var hasConfiguredAudioSession: Bool = false
    private var userRequestedStop: Bool = false
    private var pendingRefreshScheduled: Bool = false

    private var cachedPixelBuffer: CVPixelBuffer?
    private var cachedFormatDescription: CMVideoFormatDescription?
    private var needsImageRedraw: Bool = true

    /// Player de áudio 100% silencioso em loop para impedir que o iOS suspenda o app (e o socket UDP) atrás da Uber
    private var silentKeepAlivePlayer: AVAudioPlayer?

    deinit {
        silentKeepAlivePlayer?.stop()
        refreshTimer?.invalidate()
        possibleObservation?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func setup(with viewModel: RideAssistantViewModel) {
        self.viewModel = viewModel
        configureAudioSessionForPiP(force: true)
        startSilentAudioKeepAliveIfNeeded()
        registerAudioInterruptionObserver()

        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.enqueueRenderedFrame(forceRedraw: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func notifyLayerMovedToWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.configureAudioSessionForPiP(force: false)
            self.enqueueRenderedFrame(forceRedraw: true)
            self.initializePiPControllerIfNeeded()
        }
    }

    private func registerAudioInterruptionObserver() {
        let nc = NotificationCenter.default
        nc.removeObserver(self)
        nc.addObserver(self, selector: #selector(handleAudioInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleAudioRouteOrReset(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleAudioRouteOrReset(_:)), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleEnsureKeepAlive(_:)), name: Notification.Name("CopilotEnsureKeepAlive"), object: nil)
        nc.addObserver(self, selector: #selector(handleEnsureKeepAlive(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleEnsureKeepAlive(_:)), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @objc private func handleAudioRouteOrReset(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.configureAudioSessionForPiP(force: true)
            self.silentKeepAlivePlayer = nil
            self.startSilentAudioKeepAliveIfNeeded()
            self.refreshNow()
        }
    }

    @objc private func handleEnsureKeepAlive(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.configureAudioSessionForPiP(force: true)
            self.startSilentAudioKeepAliveIfNeeded()
            self.enqueueRenderedFrame(forceRedraw: false)
        }
    }

    @objc private func handleAudioInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if type == .ended {
                self.configureAudioSessionForPiP(force: true)
                self.startSilentAudioKeepAliveIfNeeded()
                self.refreshNow()
            }
        }
    }

    private func initializePiPControllerIfNeeded() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            pipAlertMessage = "Picture-in-Picture não é suportado neste dispositivo."
            return
        }

        if pipController == nil {
            let contentSource = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: sampleBufferDisplayLayer,
                playbackDelegate: self
            )
            let controller = AVPictureInPictureController(contentSource: contentSource)
            controller.delegate = self
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            controller.requiresLinearPlayback = true
            self.pipController = controller

            possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isPiPReady = ctrl.isPictureInPicturePossible
                    if ctrl.isPictureInPicturePossible && self.pendingManualStart {
                        self.pendingManualStart = false
                        ctrl.startPictureInPicture()
                    }
                }
            }
        }

        pipController?.invalidatePlaybackState()
    }

    func togglePiP() {
        pipAlertMessage = nil
        configureAudioSessionForPiP(force: true)
        startSilentAudioKeepAliveIfNeeded()
        enqueueRenderedFrame(forceRedraw: true)
        initializePiPControllerIfNeeded()

        guard let pipController = pipController else { return }

        if pipController.isPictureInPictureActive {
            userRequestedStop = true
            pendingManualStart = false
            pipController.stopPictureInPicture()
        } else if pipController.isPictureInPicturePossible {
            userRequestedStop = false
            pendingManualStart = false
            pipController.startPictureInPicture()
        } else {
            userRequestedStop = false
            pendingManualStart = true
            pipController.invalidatePlaybackState()
            for delay in [0.15, 0.35, 0.65] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self, let ctrl = self.pipController else { return }
                    self.enqueueRenderedFrame(forceRedraw: true)
                    ctrl.invalidatePlaybackState()
                    if self.pendingManualStart && ctrl.isPictureInPicturePossible {
                        self.pendingManualStart = false
                        ctrl.startPictureInPicture()
                    }
                }
            }
        }
    }

    func refreshNow() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.needsImageRedraw = true
            guard !self.pendingRefreshScheduled else { return }
            self.pendingRefreshScheduled = true

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self = self else { return }
                self.pendingRefreshScheduled = false
                self.enqueueRenderedFrame(forceRedraw: true)
                self.pipController?.invalidatePlaybackState()
            }
        }
    }

    func configureAudioSessionForPiP(force: Bool) {
        guard force || !hasConfiguredAudioSession else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            hasConfiguredAudioSession = true
        } catch {
            print("[PiPManager] Falha ao configurar AVAudioSession: \(error)")
        }
    }

    /// Mantém uma trilha WAV silenciosa em loop para que o iOS nunca congele o processo do app enquanto estiver atrás da Uber.
    func startSilentAudioKeepAliveIfNeeded() {
        if let player = silentKeepAlivePlayer, player.isPlaying {
            return
        }
        let wavData = Self.makeSilentWAVData()
        do {
            let player = try AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue)
            player.numberOfLoops = -1
            player.volume = 0.01
            player.prepareToPlay()
            player.play()
            silentKeepAlivePlayer = player
        } catch {
            print("[PiPManager] Falha ao iniciar silent keep-alive: \(error)")
        }
    }

    private static func makeSilentWAVData() -> Data {
        let sampleRate: UInt32 = 8000
        let numSamples: UInt32 = 8000 // 1 segundo mono 16-bit PCM = 16 KB
        let bytesPerSample: UInt16 = 2
        let numChannels: UInt16 = 1
        let dataSize: UInt32 = numSamples * UInt32(bytesPerSample)
        let chunkSize: UInt32 = 36 + dataSize
        let byteRate: UInt32 = sampleRate * UInt32(numChannels) * UInt32(bytesPerSample)
        let blockAlign: UInt16 = numChannels * bytesPerSample
        let bitsPerSample: UInt16 = 16

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        withUnsafeBytes(of: chunkSize.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        let subchunk1Size: UInt32 = 16
        withUnsafeBytes(of: subchunk1Size.littleEndian) { data.append(contentsOf: $0) }
        let audioFormat: UInt16 = 1 // PCM
        withUnsafeBytes(of: audioFormat.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: numChannels.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: sampleRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: byteRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: blockAlign.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: bitsPerSample.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "data".utf8)
        withUnsafeBytes(of: dataSize.littleEndian) { data.append(contentsOf: $0) }
        // Sinal PCM sub-audível (±1 LSB = -90 dBFS): 100% inaudível, mas impede o daemon audiomxd do iOS
        // de detectar "digital zero" e suspender o processo do app atrás da Uber!
        var pcmBytes = [UInt8](repeating: 0, count: Int(dataSize))
        for i in stride(from: 0, to: Int(dataSize), by: 4) {
            pcmBytes[i] = 1
            pcmBytes[i + 1] = 0
            if i + 3 < Int(dataSize) {
                pcmBytes[i + 2] = 0xFF
                pcmBytes[i + 3] = 0xFF
            }
        }
        data.append(contentsOf: pcmBytes)
        return data
    }

    private func enqueueRenderedFrame(forceRedraw: Bool) {
        let shouldRedraw = forceRedraw || needsImageRedraw || cachedPixelBuffer == nil || cachedFormatDescription == nil
        if shouldRedraw {
            guard let viewModel = viewModel else { return }
            let rendered = PiPCardRenderer.render(PiPCardRenderer.Input(
                verdict: viewModel.currentVerdict,
                custoPorKm: viewModel.settings.custoPorKm,
                metaKmVerde: viewModel.settings.metaKmVerde,
                metaHoraVerde: viewModel.settings.metaHoraVerde,
                lucroHoje: viewModel.totalLucroLiquidoAceito,
                metaDiaria: viewModel.settings.routine.metaLucroDiaria,
                usarAppleMaps: viewModel.settings.usarAppleMaps
            ))
            if let (buffer, formatDesc) = buildPixelBuffer(from: rendered) {
                cachedPixelBuffer = buffer
                cachedFormatDescription = formatDesc
            }
            needsImageRedraw = false
        }

        if sampleBufferDisplayLayer.status == .failed {
            sampleBufferDisplayLayer.flush()
        }

        // CRÍTICO: Quando a cor/estado do card muda (shouldRedraw) ou a fila encheu em background,
        // limpamos os frames cinzas antigos com flush() para que a janela PiP pinte a nova cor NA HORA!
        if shouldRedraw || !sampleBufferDisplayLayer.isReadyForMoreMediaData {
            sampleBufferDisplayLayer.flush()
        }

        guard let buffer = cachedPixelBuffer,
              let formatDesc = cachedFormatDescription,
              let sampleBuffer = wrapInSampleBuffer(buffer: buffer, formatDesc: formatDesc) else {
            return
        }

        sampleBufferDisplayLayer.enqueue(sampleBuffer)
    }

    private func buildPixelBuffer(from image: UIImage) -> (CVPixelBuffer, CMVideoFormatDescription)? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height

        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]

        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32ARGB,
            attrs as CFDictionary,
            &pixelBuffer
        )

        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else { return nil }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var formatDescription: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescriptionOut: &formatDescription
        )
        guard let formatDesc = formatDescription else { return nil }
        return (buffer, formatDesc)
    }

    private func wrapInSampleBuffer(buffer: CVPixelBuffer, formatDesc: CMVideoFormatDescription) -> CMSampleBuffer? {
        var timingInfo = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBuffer
        )

        if let sb = sampleBuffer,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately] = kCFBooleanTrue
        }

        return sampleBuffer
    }
}

extension PiPManager: AVPictureInPictureControllerDelegate {

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            self?.isPiPActive = true
            self?.pipAlertMessage = nil
            self?.refreshNow()
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.isPiPActive = false
            self?.pendingManualStart = false
            self?.pipAlertMessage = "Falha ao abrir janela PiP: \(error.localizedDescription)."
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isPiPActive = false
            if !self.userRequestedStop {
                self.pipAlertMessage = "Janela PiP foi fechada pelo iOS. Toque em Ativar PiP para retomar."
                SpeechManager.shared.postSystemWarningBanner(
                    title: "⚠️ Janela PiP fechada",
                    body: "Volte ao Copiloto Uber para reativar a janela flutuante."
                )
            }
            self.userRequestedStop = false
        }
    }
}

extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        // Toque no Play/Pause do PiP limpa o card atual para "Aguardando corrida"
        DispatchQueue.main.async { [weak self] in
            self?.viewModel?.clearCurrentVerdict()
        }
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
