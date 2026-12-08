import Foundation
import AVFoundation
import AudioToolbox
import UserNotifications

/// Tipos de voz selecionáveis para os alertas
enum DriverVoiceType: String, CaseIterable, Codable, Identifiable {
    case femaleNatural = "Feminina"
    case maleFelipe = "Masculina"
    case systemAuto = "Automática"

    var id: String { rawValue }
}

/// Modos de alerta sonoro disponíveis para o motorista
enum AudioAlertMode: String, CaseIterable, Codable, Identifiable {
    case off = "Mudo"
    case beep = "Bipe"
    case voice = "Voz"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .off: return "speaker.slash.fill"
        case .beep: return "bell.badge.fill"
        case .voice: return "speaker.wave.2.fill"
        }
    }
}

/// Gerenciador de Voz, Bipes e Banners de Topo.
/// Protegido contra repetição durante múltiplos frames do OCR e restaura a AVAudioSession
/// ao terminar de falar para não abafar Waze/Spotify nem derrubar o Picture-in-Picture.
final class SpeechManager: NSObject, UNUserNotificationCenterDelegate, AVSpeechSynthesizerDelegate {

    static let shared = SpeechManager()

    private let synthesizer = AVSpeechSynthesizer()
    private var lastAlertedFingerprint: String = ""
    private var lastAlertedPrice: Double = -1.0
    private var lastAlertedTime: CFAbsoluteTime = 0
    private var lastAlertedStatus: VerdictStatus = .waiting
    private let samePriceCooldownSeconds: CFAbsoluteTime = 12.0

    private override init() {
        super.init()
        synthesizer.delegate = self
        configureNotificationBannerPermission()
    }

    private func configureNotificationBannerPermission() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .badge]) { _, _ in }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    func triggerAlertIfNeeded(
        mode: AudioAlertMode,
        verdict: RideVerdict,
        fingerprint: String,
        isSimulated: Bool = false,
        voiceType: DriverVoiceType = .maleFelipe
    ) {
        let status = verdict.status
        guard status != .waiting else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let isSamePriceWithinCooldown = !isSimulated
            && (verdict.ridePrice > 0)
            && (abs(verdict.ridePrice - lastAlertedPrice) < 0.05)
            && ((now - lastAlertedTime) < samePriceCooldownSeconds)

        let isSameFingerprint = (fingerprint == lastAlertedFingerprint)
        let didStatusFlip = (isSameFingerprint || isSamePriceWithinCooldown)
            && (status != lastAlertedStatus)
            && (lastAlertedStatus != .waiting)

        if !isSimulated && (isSameFingerprint || isSamePriceWithinCooldown) && !didStatusFlip {
            return
        }

        if didStatusFlip {
            synthesizer.stopSpeaking(at: .immediate)
        } else if !isSimulated && synthesizer.isSpeaking && isSamePriceWithinCooldown {
            return
        }

        lastAlertedFingerprint = fingerprint
        lastAlertedPrice = verdict.ridePrice
        lastAlertedTime = now
        lastAlertedStatus = status

        if !isSimulated {
            postTopBanner(for: verdict)
        }

        guard mode != .off else { return }

        switch mode {
        case .off:
            break
        case .beep:
            playSystemBeep(for: status)
        case .voice:
            if let text = verdict.speechText, !text.isEmpty {
                speak(text, voiceType: voiceType)
            }
        }
    }

    private func playSystemBeep(for status: VerdictStatus) {
        switch status {
        case .approved:
            AudioServicesPlaySystemSound(1057)
        case .warning:
            AudioServicesPlaySystemSound(1106)
        case .rejected:
            AudioServicesPlaySystemSound(1073)
        case .waiting:
            break
        }
    }

    private func selectConfiguredVoice(preferredType: DriverVoiceType) -> AVSpeechSynthesisVoice? {
        let ptVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == "pt-BR" || $0.language.hasPrefix("pt") }

        switch preferredType {
        case .maleFelipe:
            if let male = ptVoices.first(where: {
                $0.name.localizedCaseInsensitiveContains("felipe")
                    || $0.name.localizedCaseInsensitiveContains("daniel")
                    || $0.gender == .male
            }) {
                return male
            }
        case .femaleNatural:
            if let female = ptVoices.first(where: {
                ($0.quality == .premium || $0.quality == .enhanced) && $0.gender == .female
            }) {
                return female
            }
        case .systemAuto:
            break
        }

        if let enhanced = ptVoices.first(where: { $0.quality == .premium || $0.quality == .enhanced }) {
            return enhanced
        }
        return AVSpeechSynthesisVoice(language: "pt-BR") ?? ptVoices.first
    }

    private func speak(_ text: String, voiceType: DriverVoiceType) {
        do {
            let session = AVAudioSession.sharedInstance()
            // Mantém mode: .default para NUNCA pausar o silentKeepAlivePlayer do PiPManager!
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true)
        } catch {
            print("[SpeechManager] Erro AVAudioSession: \(error)")
        }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = selectConfiguredVoice(preferredType: voiceType)
        utterance.rate = 0.50
        utterance.pitchMultiplier = 0.96
        utterance.volume = 1.0
        synthesizer.speak(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        restoreAudioSessionAfterSpeech()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        restoreAudioSessionAfterSpeech()
    }

    private func restoreAudioSessionAfterSpeech() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            print("[SpeechManager] Erro ao restaurar AVAudioSession: \(error)")
        }
        NotificationCenter.default.post(name: Notification.Name("CopilotEnsureKeepAlive"), object: nil)
    }

    func postSystemWarningBanner(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "copilot_system_warning_latest", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func postTopBanner(for verdict: RideVerdict) {
        let emoji: String = {
            switch verdict.status {
            case .approved: return "🟢"
            case .warning: return "🟡"
            case .rejected: return "🔴"
            case .waiting: return "⚪️"
            }
        }()

        let content = UNMutableNotificationContent()
        content.title = "\(emoji) \(verdict.ganhoPorKmText)/km • \(verdict.ganhoPorHoraText) • Líq \(verdict.lucroLiquidoText)"
        content.subtitle = verdict.title
        content.body = "\(verdict.tempoEDistanciaText) \(verdict.destinoText)"
        content.sound = nil

        let request = UNNotificationRequest(identifier: "copilot_ride_banner_latest", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func resetLastSpoken() {
        let now = CFAbsoluteTimeGetCurrent()
        if (now - lastAlertedTime) > 6.0 {
            lastAlertedFingerprint = ""
            lastAlertedPrice = -1.0
            lastAlertedStatus = .waiting
        }
    }
}
