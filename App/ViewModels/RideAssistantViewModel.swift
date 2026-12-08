import Foundation
import SwiftUI
import Combine

/// ViewModel central limpo:
/// Escuta o OCR (UDP Loopback + Darwin Notification), roda o RideParser + RideEvaluator,
/// consulta o Apple Maps para detectar subestimação de tempo, dispara Voz/Bipe e atualiza o PiP.
final class RideAssistantViewModel: ObservableObject {

    @Published var currentVerdict: RideVerdict = .waiting
    @Published var rideHistory: [RideHistoryItem] = []
    @Published var isBroadcastActive: Bool = false
    @Published var latestMapVerification: MapTrafficVerification?
    @Published var lastOCRDebugText: String = "Nenhum texto recebido ainda."
    @Published var lastParseStatus: String = "Aguardando leitura da tela..."
    @Published var ipcPacketsReceived: Int = 0

    @Published var settings: DriverSettings = DriverSettings.load() {
        didSet {
            settings.save()
            reEvaluateLastText()
        }
    }

    @Published var audioAlertMode: AudioAlertMode = {
        if let saved = UserDefaults.standard.string(forKey: "uber_helper_audio_mode_v2"),
           let mode = AudioAlertMode(rawValue: saved) {
            return mode
        }
        return .voice
    }() {
        didSet {
            UserDefaults.standard.set(audioAlertMode.rawValue, forKey: "uber_helper_audio_mode_v2")
        }
    }

    @Published var driverVoiceType: DriverVoiceType = {
        if let saved = UserDefaults.standard.string(forKey: "uber_helper_voice_type_v2"),
           let type = DriverVoiceType(rawValue: saved) {
            return type
        }
        return .maleFelipe
    }() {
        didSet {
            UserDefaults.standard.set(driverVoiceType.rawValue, forKey: "uber_helper_voice_type_v2")
        }
    }

    let parser = RideParser()
    let evaluator = RideEvaluator()
    let pipManager = PiPManager()

    private var lastRawOCRText: String = ""
    private var lastRecordedFingerprint: String = ""
    private var isShowingActiveRide: Bool = false
    private var autoResetTimer: Timer?

    private var lastDeliveredIPCPayload: String = ""
    private var lastDeliveredIPCTime: CFAbsoluteTime = 0
    private static let historyStorageKey = "uber_helper_clean_history_v1"

    init() {
        rideHistory = Self.loadHistoryFromDisk()
        _ = SpeechManager.shared
        TrafficMapService.shared.requestLocationAnchorIfNeeded()
        pipManager.setup(with: self)
        registerDarwinNotificationObserver()
        startLocalUDPReceiver()
    }

    deinit {
        autoResetTimer?.invalidate()
        TrafficMapService.shared.cancelPendingCheck()
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterRemoveEveryObserver(center, Unmanaged.passUnretained(self).toOpaque())
    }

    // MARK: - Resumo do Turno

    var acceptedRides: [RideHistoryItem] {
        rideHistory.filter { $0.isAccepted }
    }

    var totalBrutoAceito: Double {
        acceptedRides.reduce(0.0) { $0 + $1.data.valorTotal }
    }

    var totalKmAceito: Double {
        acceptedRides.reduce(0.0) { $0 + $1.data.kmTotal }
    }

    var totalCustoAceito: Double {
        acceptedRides.reduce(0.0) { $0 + $1.data.custoCorrida(custoPorKm: settings.custoPorKm) }
    }

    var totalLucroLiquidoAceito: Double {
        acceptedRides.reduce(0.0) { $0 + $1.data.lucroLiquido(custoPorKm: settings.custoPorKm) }
    }

    var isCurrentRideAccepted: Bool {
        guard let first = rideHistory.first,
              first.data.fingerprint == lastRecordedFingerprint else {
            return false
        }
        return first.isAccepted
    }

    // MARK: - Processamento do OCR (1º Instantâneo + 2º Apple Maps)

    func handleNewOCRText(_ text: String, simulatedMapOverride: MapTrafficVerification? = nil, isSimulated: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            if let systemStatus = self.extractSystemStatus(from: text) {
                self.handleSystemStatus(systemStatus)
                return
            }

            self.lastRawOCRText = text
            self.lastOCRDebugText = text

            guard let ride = self.parser.parse(text) else {
                self.lastParseStatus = "Texto recebido, mas não correspondeu ao formato de corrida (preço + 2 trechos)."
                self.pipManager.refreshNow()
                return
            }
            self.lastParseStatus = String(format: "OK: R$ %.2f | %.1f km | %.0f min", ride.valorTotal, ride.kmTotal, ride.tempoTotalMin)

            let isNewRide = (ride.fingerprint != self.lastRecordedFingerprint)
            if isNewRide || simulatedMapOverride != nil {
                self.latestMapVerification = simulatedMapOverride
            }

            let verdict = self.evaluator.evaluate(
                ride: ride,
                settings: self.settings,
                mapVerification: self.latestMapVerification
            )

            self.isShowingActiveRide = true
            self.currentVerdict = verdict
            self.scheduleAutoResetTimer()
            self.recordHistoryIfNeeded(data: ride, verdict: verdict)

            SpeechManager.shared.triggerAlertIfNeeded(
                mode: self.audioAlertMode,
                verdict: verdict,
                fingerprint: ride.fingerprint,
                isSimulated: isSimulated,
                voiceType: self.driverVoiceType
            )

            // Validação assíncrona no Apple Maps (apenas em corridas reais da Uber, ou quando houver override de simulação)
            if !isSimulated && isNewRide && self.settings.usarAppleMaps && simulatedMapOverride == nil {
                let expectedFingerprint = ride.fingerprint
                TrafficMapService.shared.verifyRouteTraffic(
                    for: ride,
                    primaryCity: self.settings.cidadePadrao,
                    secondaryCity: self.settings.cidadeSecundaria
                ) { [weak self] verification in
                    guard let self = self,
                          let verification = verification,
                          self.isShowingActiveRide,
                          self.lastRecordedFingerprint == expectedFingerprint else { return }
                    self.latestMapVerification = verification
                    self.reEvaluateLastText()
                }
            }

            self.pipManager.refreshNow()
        }
    }

    func clearCurrentVerdict() {
        autoResetTimer?.invalidate()
        TrafficMapService.shared.cancelPendingCheck()
        latestMapVerification = nil
        isShowingActiveRide = false
        lastRawOCRText = ""
        currentVerdict = .waiting
        SpeechManager.shared.resetLastSpoken()
        pipManager.refreshNow()
    }

    /// Simula rapidamente um exemplo de corrida para testar o visual e o áudio no PiP
    func runQuickSimulation(goodRide: Bool) {
        if goodRide {
            let sample = """
            UberX
            R$ 24,50
            4,92 (180)
            Verificado
            3 min (1,2 km)
            Av. Brasil, 1200
            15 min (7,8 km)
            Rua das Flores, 450
            """
            handleNewOCRText(sample, isSimulated: true)
        } else {
            let sample = """
            UberX
            R$ 13,50
            4,85 (42)
            10 min (4,8 km)
            Av. Colombo, 3100
            14 min (5,2 km)
            Rua Pioneiro, 210
            """
            let fakeMapsTrap = MapTrafficVerification(
                appleMapsTotalMinutes: 32.0,
                appleMapsTotalKm: 10.0,
                minutesDifferenceFromUber: 8.0
            )
            handleNewOCRText(sample, simulatedMapOverride: fakeMapsTrap, isSimulated: true)
        }
    }

    // MARK: - Histórico e Ações

    func toggleAccepted(for itemID: UUID) {
        guard let index = rideHistory.firstIndex(where: { $0.id == itemID }) else { return }
        rideHistory[index].isAccepted.toggle()
        saveHistoryToDisk()
        pipManager.refreshNow()
    }

    func toggleAcceptCurrentRide() {
        guard !rideHistory.isEmpty,
              rideHistory[0].data.fingerprint == lastRecordedFingerprint else {
            return
        }
        toggleAccepted(for: rideHistory[0].id)
    }

    func clearHistory() {
        rideHistory.removeAll()
        lastRecordedFingerprint = ""
        saveHistoryToDisk()
        pipManager.refreshNow()
    }

    func addDangerZone(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !settings.zonasDeRisco.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return
        }
        settings.zonasDeRisco.append(trimmed)
    }

    func removeDangerZone(at offsets: IndexSet) {
        settings.zonasDeRisco.remove(atOffsets: offsets)
    }

    func resetSettingsToDefault() {
        settings = DriverSettings()
    }

    // MARK: - Internos

    private func reEvaluateLastText() {
        guard isShowingActiveRide,
              !lastRawOCRText.isEmpty,
              let ride = parser.parse(lastRawOCRText) else {
            pipManager.refreshNow()
            return
        }

        let previousStatus = currentVerdict.status
        let verdict = evaluator.evaluate(
            ride: ride,
            settings: settings,
            mapVerification: latestMapVerification
        )
        currentVerdict = verdict

        if let index = rideHistory.firstIndex(where: { $0.data.fingerprint == ride.fingerprint }) {
            rideHistory[index].verdict = verdict
            saveHistoryToDisk()
        }

        // Se o Apple Maps mudou a cor do semáforo (ex: era Verde e virou Amarelo/Vermelho), avisa no áudio!
        if previousStatus != .waiting && previousStatus != verdict.status {
            SpeechManager.shared.triggerAlertIfNeeded(
                mode: audioAlertMode,
                verdict: verdict,
                fingerprint: ride.fingerprint,
                isSimulated: false,
                voiceType: driverVoiceType
            )
        }

        pipManager.refreshNow()
    }

    private func recordHistoryIfNeeded(data: RideData, verdict: RideVerdict) {
        guard data.fingerprint != lastRecordedFingerprint else { return }
        lastRecordedFingerprint = data.fingerprint
        let item = RideHistoryItem(data: data, verdict: verdict, isAccepted: false, timestamp: Date())
        rideHistory.insert(item, at: 0)
        if rideHistory.count > 100 {
            rideHistory.removeLast()
        }
        saveHistoryToDisk()
    }

    private func scheduleAutoResetTimer() {
        autoResetTimer?.invalidate()
        let timeout = max(3.0, settings.autoResetSegundos)
        autoResetTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            self?.clearCurrentVerdict()
        }
    }

    private func extractSystemStatus(from text: String) -> String? {
        if text.hasPrefix(SharedConstants.systemStatusPrefix) {
            return String(text.dropFirst(SharedConstants.systemStatusPrefix.count))
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "AGUARDANDO CORRIDA..." || trimmed == "CAPTURA PAUSADA" || trimmed == "CAPTURA ENCERRADA" {
            return trimmed
        }
        return nil
    }

    private func handleSystemStatus(_ status: String) {
        if status == "HEARTBEAT" {
            isBroadcastActive = true
            pipManager.startSilentAudioKeepAliveIfNeeded()
            return
        }
        clearCurrentVerdict()
        if status == "AUTO_ACCEPTED_LAST_RIDE" {
            if !rideHistory.isEmpty && !rideHistory[0].isAccepted {
                toggleAccepted(for: rideHistory[0].id)
            }
            currentVerdict = .waiting
        } else if status == "AGUARDANDO CORRIDA..." {
            isBroadcastActive = true
            pipManager.startSilentAudioKeepAliveIfNeeded()
            currentVerdict = .waiting
        } else if status == "CAPTURA ENCERRADA" {
            isBroadcastActive = false
            currentVerdict = .systemStatus(status)
        } else {
            currentVerdict = .systemStatus(status)
        }
        pipManager.refreshNow()
    }

    private func saveHistoryToDisk() {
        if let data = try? JSONEncoder().encode(rideHistory) {
            UserDefaults.standard.set(data, forKey: Self.historyStorageKey)
        }
    }

    private static func loadHistoryFromDisk() -> [RideHistoryItem] {
        guard let data = UserDefaults.standard.data(forKey: historyStorageKey),
              let items = try? JSONDecoder().decode([RideHistoryItem].self, from: data) else {
            return []
        }
        return items
    }

    // MARK: - IPC (UDP Loopback + Darwin Notification)

    private func startLocalUDPReceiver() {
        LocalOCRReceiver.shared.onTextReceived = { [weak self] text in
            guard let self = self else { return }
            self.isBroadcastActive = true
            self.handleIncomingIPCPayload(text)
        }
        LocalOCRReceiver.shared.startListening()
    }

    private func handleIncomingIPCPayload(_ text: String) {
        let now = CFAbsoluteTimeGetCurrent()
        if text == lastDeliveredIPCPayload && (now - lastDeliveredIPCTime) < 0.30 {
            return
        }
        lastDeliveredIPCPayload = text
        lastDeliveredIPCTime = now
        ipcPacketsReceived += 1
        handleNewOCRText(text, isSimulated: false)
    }

    private func registerDarwinNotificationObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        let name = CFNotificationName(SharedConstants.darwinNotificationName as CFString)

        let callback: CFNotificationCallback = { _, observer, _, _, _ in
            guard let observer = observer else { return }
            let vm = Unmanaged<RideAssistantViewModel>.fromOpaque(observer).takeUnretainedValue()
            vm.readLatestTextFromAppGroup()
        }

        CFNotificationCenterAddObserver(center, observer, callback, name.rawValue, nil, .deliverImmediately)
    }

    private func readLatestTextFromAppGroup() {
        guard let latestText = SharedConstants.readSharedOCRText() else { return }
        DispatchQueue.main.async { [weak self] in
            self?.handleIncomingIPCPayload(latestText)
        }
    }
}
