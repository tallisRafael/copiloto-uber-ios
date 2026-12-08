import Foundation
import CoreGraphics
import Vision
import CoreMedia
import CoreVideo

/// Gerenciador responsável por executar o OCR (Reconhecimento de Texto) em tempo real usando o Vision Framework.
/// Também detecta automaticamente na tela da Uber se o motorista ACEITOU ou RECUSOU a última corrida para treinar a IA!
final class OCRManager {
    
    static let shared = OCRManager()
    
    /// Fila dedicada para processamento do Vision sem travar a thread de captura de vídeo
    private let visionQueue = DispatchQueue(label: "com.seuapp.uberhelper.visionQueue", qos: .userInteractive)
    
    /// Lock para sincronizar acesso concorrente entre a thread do ReplayKit e a visionQueue
    private let stateLock = NSLock()
    
    /// Controle de concorrência para descartar frames enquanto um frame já está sendo processado
    private var isProcessingFrame = false
    
    /// Controle de throttling adaptativo:
    /// - 0.35s quando há card ativo na tela (resposta instantânea)
    /// - 0.55s quando está apenas monitorando o mapa vazio (economiza bateria e reduz aquecimento no painel)
    private var lastProcessedTime: CFAbsoluteTime = 0
    private let activeCardInterval: CFAbsoluteTime = 0.35
    private let idleMonitoringInterval: CFAbsoluteTime = 0.55
    
    /// Deduplicação de IPC: guarda o último texto/assinatura enviado e quando foi enviado
    private var lastPublishedText: String = ""
    private var lastPublishedSignature: String = ""
    private var lastPublishedTime: CFAbsoluteTime = 0
    private var lastHeartbeatTime: CFAbsoluteTime = 0
    private let duplicateHeartbeatInterval: CFAbsoluteTime = 2.50
    private let idleHeartbeatInterval: CFAbsoluteTime = 3.00
    
    /// Contador de frames consecutivos sem card na tela para notificar limpeza rápida e detectar Aceite/Recusa
    private var consecutiveEmptyFrames: Int = 0
    private var hadActiveCardOnScreen: Bool = false
    
    /// Callback acionado sempre que um texto válido é extraído do frame
    var onTextRecognized: ((String) -> Void)?
    
    private init() {}
    
    /// Reseta o estado interno de deduplicação (chamado ao iniciar/retomar o broadcast)
    func resetState() {
        stateLock.lock()
        defer { stateLock.unlock() }
        isProcessingFrame = false
        lastProcessedTime = 0
        lastPublishedText = ""
        lastPublishedSignature = ""
        lastPublishedTime = 0
        consecutiveEmptyFrames = 0
        hadActiveCardOnScreen = false
    }
    
    /// Processa o `CMSampleBuffer` vindo do ReplayKit e extrai o texto via `VNRecognizeTextRequest`.
    func processSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        let currentTime = CFAbsoluteTimeGetCurrent()
        
        stateLock.lock()
        let requiredInterval = hadActiveCardOnScreen ? activeCardInterval : idleMonitoringInterval
        guard !isProcessingFrame, (currentTime - lastProcessedTime) >= requiredInterval else {
            stateLock.unlock()
            return
        }
        isProcessingFrame = true
        lastProcessedTime = currentTime
        stateLock.unlock()
        
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            stateLock.lock()
            isProcessingFrame = false
            stateLock.unlock()
            return
        }
        
        visionQueue.async { [weak self] in
            autoreleasepool {
                guard let self = self else { return }
                defer {
                    self.stateLock.lock()
                    self.isProcessingFrame = false
                    self.stateLock.unlock()
                }
                
                let request = VNRecognizeTextRequest { [weak self] request, error in
                    guard let self = self, error == nil else {
                        return
                    }
                    
                    let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                    
                    // CAMADA 1 (BLOQUEIO ESPACIAL DO PIP):
                    // Detecta as observações que pertencem à nossa janela PiP (em qualquer lugar da tela
                    // onde o motorista a tenha arrastado) e calcula o retângulo (CGRect) ocupado pelo PiP
                    // para descartar TODOS os textos e números soltos que estejam dentro dele!
                    let pipAnchorBoxes: [CGRect] = observations.compactMap { obs in
                        guard let str = obs.topCandidates(1).first?.string else { return nil }
                        return self.isPiPAnchorText(str) ? obs.boundingBox : nil
                    }
                    
                    let pipExclusionRect: CGRect? = {
                        guard let seedBox = pipAnchorBoxes.first else { return nil }
                        let seedY = seedBox.midY
                        var unionRect = seedBox
                        // Agrupa apenas âncoras dentro da mesma janela PiP (evita esticar até o card da Uber)
                        for box in pipAnchorBoxes.dropFirst() where abs(box.midY - seedY) <= 0.22 {
                            unionRect = unionRect.union(box)
                        }
                        let expandedX = max(0.0, unionRect.minX - 0.08)
                        let expandedMaxX = min(1.0, unionRect.maxX + 0.08)
                        let rawMinY = max(0.0, unionRect.minY - 0.11)
                        let rawMaxY = min(1.0, unionRect.maxY + 0.09)
                        // Trava de segurança: a janela PiP nunca ultrapassa 30% da altura da tela
                        let maxAllowedHeight: CGFloat = 0.30
                        let clampedHeight = min(maxAllowedHeight, max(0.0, rawMaxY - rawMinY))
                        let centerY = (rawMinY + rawMaxY) / 2.0
                        let finalMinY = max(0.0, min(1.0 - clampedHeight, centerY - clampedHeight / 2.0))
                        return CGRect(
                            x: expandedX,
                            y: finalMinY,
                            width: max(0.0, expandedMaxX - expandedX),
                            height: clampedHeight
                        )
                    }()
                    
                    // Filtra qualquer observação cujo centro caia dentro da área ocupada pelo nosso PiP
                    let nonPiPObservations = observations.filter { obs in
                        if let exclusion = pipExclusionRect {
                            let center = CGPoint(x: obs.boundingBox.midX, y: obs.boundingBox.midY)
                            if exclusion.contains(center) {
                                return false
                            }
                        }
                        return true
                    }
                    
                    // ORDENAÇÃO TOP-TO-BOTTOM, LEFT-TO-RIGHT (CRÍTICO):
                    // O Vision não garante ordem visual. No sistema normalizado do Vision, Y=1 é topo e Y=0 é base.
                    // Ordenar garante que a 1ª perna seja sempre Busca (embarque) e a 2ª seja sempre Viagem (destino).
                    let sortedObservations = nonPiPObservations.sorted { lhs, rhs in
                        let yDiff = lhs.boundingBox.midY - rhs.boundingBox.midY
                        if abs(yDiff) > 0.018 {
                            return lhs.boundingBox.midY > rhs.boundingBox.midY
                        }
                        return lhs.boundingBox.minX < rhs.boundingBox.minX
                    }
                    
                    let recognizedLines = sortedObservations.compactMap { observation in
                        observation.topCandidates(1).first?.string
                    }
                    
                    // CAMADA 2 (FILTRO TEXTUAL ANTI-FEEDBACK LOOP):
                    // Remove qualquer linha residual do próprio PiP ou Banner de Notificação.
                    let filteredLines = recognizedLines.filter { line in
                        !self.isPiPResidualLine(line)
                    }
                    
                    let fullText = filteredLines.joined(separator: "\n")
                    let lowerText = fullText.lowercased()
                    
                    // Verifica de forma ampla se há um possível card de corrida na tela
                    let hasPrice = fullText.contains("R$") || fullText.contains("RS") || fullText.contains("R5") || fullText.contains("$")
                    let hasUberCue = lowerText.contains("aceitar") || lowerText.contains("uber") || lowerText.contains("exclusivo") || lowerText.contains("viagem") || lowerText.contains("radar")
                    let hasMetrics = lowerText.contains("km") || lowerText.contains("krn") || lowerText.contains("min") || lowerText.contains("rnin")
                    let looksLikeRideCard = (hasPrice || hasUberCue) && hasMetrics

                    if looksLikeRideCard {
                        self.handleRecognizedCardText(fullText)
                    } else {
                        self.handlePostCardScreen(lowerText: lowerText)
                    }
                }

                // .accurate garante leitura fiel de vírgulas, R$, parênteses e fontes pequenas da Uber
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                request.minimumTextHeight = 0.012
                request.recognitionLanguages = ["pt-BR", "en-US"]
                // Cobre 88% inferiores da tela (ignora apenas barra de status/notificações no extremo topo)
                request.regionOfInterest = CGRect(x: 0.0, y: 0.0, width: 1.0, height: 0.88)
                
                let requestHandler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
                do {
                    try requestHandler.perform([request])
                } catch {
                    print("[OCRManager] Erro ao executar VNRecognizeTextRequest: \(error.localizedDescription)")
                }
            }
        }
    }
    
    // MARK: - Detecção de Âncoras e Linhas do Próprio PiP (Anti-Feedback Loop)
    
    /// Rótulos estruturais exclusivos das 3 caixas internas do nosso PiP (jamais aparecem no card da Uber nem em ruas)
    private func isPiPAnchorText(_ line: String) -> Bool {
        let up = line.uppercased()
        let anchors = [
            "R$ / KM", "R$ / HORA",
            "LUCRO LÍQ", "LUCRO LIQ", "LUCRO LIVRE",
            "CUSTO / KM", "META VERDE", "HOJE LÍQ", "HOJE LIQ",
            "MAPS ON", "MAPS OFF", "COPILOTO UBER",
            "AGUARDANDO CORRIDA", "SEU VEÍCULO", "SEU VEICULO",
            "BRUTO:", "LÍQ R$", "LIQ R$", "LÍQ -R$", "LIQ -R$"
        ]
        return anchors.contains { up.contains($0) }
    }
    
    /// Filtro textual secundário para qualquer linha residual do PiP ou Banner de Notificação (sem apagar "parada" da Uber)
    private func isPiPResidualLine(_ line: String) -> Bool {
        if isPiPAnchorText(line) { return true }
        let up = line.uppercased()
        if line.contains("⏱") || line.contains("→") { return true }
        let exactPrefixes = [
            "COMPENSA •", "NÃO COMPENSA", "NAO COMPENSA",
            "PREJUÍZO:", "PREJUIZO:", "AVALIAR:", "BAIXO:", "LENTO:",
            "ZONA DE RISCO:", "BUSCA LONGA (", "RECUSAR: PARADA",
            "NOTA BAIXA (", "GANHO / KM", "GANHO / HORA", "META MÍN:"
        ]
        if exactPrefixes.contains(where: { up.contains($0) }) { return true }
        if up.contains("• BUSCA ") && up.contains("KM") { return true }
        return false
    }
    
    // MARK: - Deduplicação e Detecção Automática de Aceite vs. Recusa na Tela da Uber
    
    /// Extrai uma assinatura numérica (valores em R$, minutos e distâncias) para ignorar oscilações de 1 letra nos endereços
    private func numericSignature(of text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?"#, options: []) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: range)
        return matches.compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            return text[r].replacingOccurrences(of: ",", with: ".")
        }.prefix(8).joined(separator: "|")
    }
    
    private func handleRecognizedCardText(_ fullText: String) {
        let now = CFAbsoluteTimeGetCurrent()
        let signature = numericSignature(of: fullText)
        
        stateLock.lock()
        consecutiveEmptyFrames = 0
        hadActiveCardOnScreen = true
        
        let isSameCard = (fullText == lastPublishedText) || (!signature.isEmpty && signature == lastPublishedSignature)
        let timeSinceLastPublish = now - lastPublishedTime
        
        if isSameCard && timeSinceLastPublish < duplicateHeartbeatInterval {
            stateLock.unlock()
            return
        }
        
        lastPublishedText = fullText
        lastPublishedSignature = signature
        lastPublishedTime = now
        stateLock.unlock()
        
        onTextRecognized?(fullText)
        publishToAppGroup(text: fullText)
    }
    
    /// Analisa o que aparece na tela da Uber logo após o card sumir:
    /// - Usa frases específicas da navegação de embarque (evita falsos positivos com "encontrando viagens" da tela ociosa!).
    private func handlePostCardScreen(lowerText: String) {
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        guard hadActiveCardOnScreen else {
            let shouldSendHeartbeat = (now - lastHeartbeatTime) >= idleHeartbeatInterval
            if shouldSendHeartbeat {
                lastHeartbeatTime = now
            }
            stateLock.unlock()
            if shouldSendHeartbeat {
                publishToAppGroup(text: "\(SharedConstants.systemStatusPrefix)HEARTBEAT")
            }
            return
        }
        
        // Se voltou para a tela ociosa da Uber, não marca como aceita
        let idlePatterns = ["você está online", "voce esta online", "procurando viagens", "encontrando viagens"]
        let isIdleScreen = idlePatterns.contains { lowerText.contains($0) }
        
        // Frases específicas de quando o motorista REALMENTE aceitou a corrida e entrou na rota de embarque
        let acceptedPatterns = [
            "iniciar viagem",
            "deslize para iniciar",
            "a caminho do embarque",
            "embarque em",
            "cheguei ao embarque",
            "navegar até"
        ]
        let didAcceptRide = !isIdleScreen && acceptedPatterns.contains { lowerText.contains($0) }
        
        if didAcceptRide {
            hadActiveCardOnScreen = false
            consecutiveEmptyFrames = 0
            lastPublishedText = ""
            lastPublishedSignature = ""
            stateLock.unlock()
            publishToAppGroup(text: "\(SharedConstants.systemStatusPrefix)AUTO_ACCEPTED_LAST_RIDE")
            return
        }
        
        consecutiveEmptyFrames += 1
        if consecutiveEmptyFrames >= 4 {
            hadActiveCardOnScreen = false
            consecutiveEmptyFrames = 0
            lastPublishedText = ""
            lastPublishedSignature = ""
            stateLock.unlock()
            publishToAppGroup(text: "\(SharedConstants.systemStatusPrefix)AGUARDANDO CORRIDA...")
        } else {
            stateLock.unlock()
        }
    }
    
    /// Publica o texto extraído no container compartilhado (App Group) e avisa o App Principal via Darwin Notification.
    private func publishToAppGroup(text: String) {
        SharedConstants.saveSharedOCRText(text)
        
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let notificationName = CFNotificationName(SharedConstants.darwinNotificationName as CFString)
        CFNotificationCenterPostNotification(center, notificationName, nil, nil, true)
    }
}
