import Foundation
import SwiftUI

/// Dados brutos extraídos do card da Uber via OCR
struct RideData: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    let valorTotal: Double
    let tempoBuscaMin: Double
    let kmBusca: Double
    let enderecoBusca: String
    let tempoViagemMin: Double
    let kmViagem: Double
    let enderecoDestino: String
    let temParada: Bool
    let notaPassageiro: Double?
    let numeroViagensPassageiro: Int?
    let passageiroVerificado: Bool
    let tarifaDinamicaTexto: String?
    let valorDinamica: Double?

    // MARK: - Totais Reais (Ir Buscar + Viagem)

    var kmTotal: Double {
        kmBusca + kmViagem
    }

    var tempoTotalMin: Double {
        tempoBuscaMin + tempoViagemMin
    }

    var ganhoPorKm: Double {
        guard kmTotal > 0 else { return 0.0 }
        return valorTotal / kmTotal
    }

    func ganhoPorHora(minutosEfetivos: Double? = nil) -> Double {
        let mins = max(1.0, minutosEfetivos ?? tempoTotalMin)
        return (valorTotal / mins) * 60.0
    }

    func custoCorrida(custoPorKm: Double) -> Double {
        kmTotal * max(0.0, custoPorKm)
    }

    func lucroLiquido(custoPorKm: Double) -> Double {
        valorTotal - custoCorrida(custoPorKm: custoPorKm)
    }

    func lucroPorKm(custoPorKm: Double) -> Double {
        guard kmTotal > 0 else { return 0.0 }
        return lucroLiquido(custoPorKm: custoPorKm) / kmTotal
    }

    func lucroPorHora(custoPorKm: Double, minutosEfetivos: Double? = nil) -> Double {
        let mins = max(1.0, minutosEfetivos ?? tempoTotalMin)
        return (lucroLiquido(custoPorKm: custoPorKm) / mins) * 60.0
    }

    func margemPercentual(custoPorKm: Double) -> Double {
        guard valorTotal > 0 else { return 0.0 }
        return (lucroLiquido(custoPorKm: custoPorKm) / valorTotal) * 100.0
    }

    /// Assinatura tolerante a pequenas oscilações do OCR na mesma chamada
    var fingerprint: String {
        let roundedKm = Int(round(kmTotal))
        let roundedMinBucket = Int(round(tempoTotalMin / 2.0) * 2.0)
        return String(format: "%.2f_%dkm_%dm", valorTotal, roundedKm, roundedMinBucket)
    }
}

/// Semáforo simples e claro de 3 cores (+ estado de espera)
enum VerdictStatus: String, Codable, Equatable {
    case waiting   // Aguardando corrida
    case approved  // Verde: bateu as metas
    case warning   // Amarelo: faixa intermediária / atenção
    case rejected  // Vermelho: prejuízo, filtro bloqueado ou abaixo do mínimo
}

/// Resultado final exibido no PiP, na tela principal e no áudio
struct RideVerdict: Codable, Equatable {
    let status: VerdictStatus
    let title: String
    let subtitle: String
    let passengerBadge: String?
    let dynamicBadge: String?
    let speechText: String?

    let ganhoPorKmText: String
    let ganhoPorHoraText: String
    let lucroLiquidoText: String
    let lucroPorKmText: String
    let lucroPorHoraText: String
    let margemText: String
    let valorBrutoText: String
    let tempoEDistanciaText: String
    let destinoText: String
    let ridePrice: Double
    let usedAppleMaps: Bool

    var backgroundColor: Color {
        switch status {
        case .approved:
            return Color(red: 0.06, green: 0.68, blue: 0.28)
        case .warning:
            return Color(red: 0.88, green: 0.52, blue: 0.04)
        case .rejected:
            return Color(red: 0.86, green: 0.14, blue: 0.16)
        case .waiting:
            return Color(red: 0.14, green: 0.18, blue: 0.24)
        }
    }

    static let waiting = RideVerdict(
        status: .waiting,
        title: "AGUARDANDO CORRIDA...",
        subtitle: "Abra a Uber com a captura e o PiP ativos",
        passengerBadge: nil,
        dynamicBadge: nil,
        speechText: nil,
        ganhoPorKmText: "--",
        ganhoPorHoraText: "--",
        lucroLiquidoText: "--",
        lucroPorKmText: "--",
        lucroPorHoraText: "--",
        margemText: "--",
        valorBrutoText: "PRONTO",
        tempoEDistanciaText: "Monitorando tela da Uber",
        destinoText: "Semáforo pronto",
        ridePrice: 0.0,
        usedAppleMaps: false
    )

    static func systemStatus(_ title: String, subtitle: String = "Verifique a captura de tela") -> RideVerdict {
        RideVerdict(
            status: .waiting,
            title: title,
            subtitle: subtitle,
            passengerBadge: nil,
            dynamicBadge: nil,
            speechText: nil,
            ganhoPorKmText: "--",
            ganhoPorHoraText: "--",
            lucroLiquidoText: "--",
            lucroPorKmText: "--",
            lucroPorHoraText: "--",
            margemText: "--",
            valorBrutoText: "STATUS",
            tempoEDistanciaText: subtitle,
            destinoText: "",
            ridePrice: 0.0,
            usedAppleMaps: false
        )
    }
}

/// Item salvo no histórico do turno
struct RideHistoryItem: Identifiable, Codable, Equatable {
    let id: UUID
    let timestamp: Date
    let data: RideData
    var verdict: RideVerdict
    var isAccepted: Bool

    init(data: RideData, verdict: RideVerdict, isAccepted: Bool = false, timestamp: Date = Date()) {
        self.id = data.id
        self.timestamp = timestamp
        self.data = data
        self.verdict = verdict
        self.isAccepted = isAccepted
    }

    var formattedTime: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: timestamp)
    }
}
