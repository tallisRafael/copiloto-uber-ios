import Foundation

/// Rotina semanal de trabalho usada para ratear custos fixos e sugerir metas (padrão GigU)
struct WorkRoutine: Codable, Equatable {
    var diasPorSemana: Int = 5
    var horasPorDia: Double = 8.0
    var kmPorDia: Double = 200.0
    var metaLucroSemanal: Double = 1000.0

    /// Média de semanas por mês (52 / 12 ≈ 4.33)
    static let semanasPorMes: Double = 4.33

    var kmPorMes: Double {
        max(1.0, Double(max(1, diasPorSemana)) * max(1.0, kmPorDia) * Self.semanasPorMes)
    }

    var horasPorMes: Double {
        max(1.0, Double(max(1, diasPorSemana)) * max(1.0, horasPorDia) * Self.semanasPorMes)
    }

    var metaLucroMensal: Double {
        max(0.0, metaLucroSemanal) * Self.semanasPorMes
    }

    var metaLucroDiaria: Double {
        guard diasPorSemana > 0 else { return 200.0 }
        return metaLucroSemanal / Double(diasPorSemana)
    }
}

/// Custos reais do veículo (combustível + custos fixos mensais)
struct VehicleCosts: Codable, Equatable {
    var consumoKmL: Double = 10.0
    var precoCombustivel: Double = 6.00

    // Custos fixos mensais (rateados pela quilometragem mensal da rotina)
    var parcelaOuAluguelMensal: Double = 0.0
    var seguroMensal: Double = 200.0
    var ipvaLicenciamentoMensal: Double = 150.0
    var manutencaoMensal: Double = 400.0
    var outrosCustosMensais: Double = 0.0

    // Opção para o motorista digitar o custo/km diretamente se preferir
    var usarCustoManual: Bool = false
    var custoManualPorKm: Double = 0.85

    var totalCustosFixosMensais: Double {
        max(0.0, parcelaOuAluguelMensal)
            + max(0.0, seguroMensal)
            + max(0.0, ipvaLicenciamentoMensal)
            + max(0.0, manutencaoMensal)
            + max(0.0, outrosCustosMensais)
    }

    var custoCombustivelPorKm: Double {
        guard consumoKmL > 0.1 else { return 0.0 }
        return max(0.0, precoCombustivel) / consumoKmL
    }

    func custoFixoPorKm(kmPorMes: Double) -> Double {
        guard kmPorMes > 1.0 else { return 0.0 }
        return totalCustosFixosMensais / kmPorMes
    }

    func custoTotalPorKm(kmPorMes: Double) -> Double {
        if usarCustoManual {
            return max(0.0, custoManualPorKm)
        }
        return custoCombustivelPorKm + custoFixoPorKm(kmPorMes: kmPorMes)
    }
}

/// Configurações completas e transparentes do motorista
struct DriverSettings: Codable, Equatable {
    // MARK: - Custos & Rotina
    var routine: WorkRoutine = WorkRoutine()
    var costs: VehicleCosts = VehicleCosts()

    // MARK: - Semáforo Financeiro (Verde / Amarelo / Vermelho)
    var metaKmVerde: Double = 2.00
    var metaKmAmarelo: Double = 1.60
    var metaHoraVerde: Double = 40.00
    var metaHoraAmarelo: Double = 30.00

    // MARK: - Filtros Objetivos
    var bloquearParadas: Bool = true
    var maxKmBusca: Double = 3.0
    var maxMinBusca: Double = 8.0
    var notaMinima: Double = 4.75
    var reprovarNotaBaixa: Bool = true

    /// Lista manual de bairros/ruas proibidos (reprova imediatamente em qualquer distância)
    var zonasDeRisco: [String] = []

    // MARK: - Apple Maps & Comportamento (Maringá Principal + Sarandi Secundária)
    var usarAppleMaps: Bool = true
    var cidadePadrao: String = "Maringá, PR"
    var cidadeSecundaria: String = "Sarandi, PR"
    var modoDiscreto: Bool = false
    var autoResetSegundos: Double = 10.0

    init() {}

    /// Decodificação resiliente para não perder configurações já salvas no iPhone ao adicionar novos campos
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DriverSettings()
        routine = try c.decodeIfPresent(WorkRoutine.self, forKey: .routine) ?? d.routine
        costs = try c.decodeIfPresent(VehicleCosts.self, forKey: .costs) ?? d.costs
        metaKmVerde = try c.decodeIfPresent(Double.self, forKey: .metaKmVerde) ?? d.metaKmVerde
        metaKmAmarelo = try c.decodeIfPresent(Double.self, forKey: .metaKmAmarelo) ?? d.metaKmAmarelo
        metaHoraVerde = try c.decodeIfPresent(Double.self, forKey: .metaHoraVerde) ?? d.metaHoraVerde
        metaHoraAmarelo = try c.decodeIfPresent(Double.self, forKey: .metaHoraAmarelo) ?? d.metaHoraAmarelo
        bloquearParadas = try c.decodeIfPresent(Bool.self, forKey: .bloquearParadas) ?? d.bloquearParadas
        maxKmBusca = try c.decodeIfPresent(Double.self, forKey: .maxKmBusca) ?? d.maxKmBusca
        maxMinBusca = try c.decodeIfPresent(Double.self, forKey: .maxMinBusca) ?? d.maxMinBusca
        notaMinima = try c.decodeIfPresent(Double.self, forKey: .notaMinima) ?? d.notaMinima
        reprovarNotaBaixa = try c.decodeIfPresent(Bool.self, forKey: .reprovarNotaBaixa) ?? d.reprovarNotaBaixa
        zonasDeRisco = try c.decodeIfPresent([String].self, forKey: .zonasDeRisco) ?? d.zonasDeRisco
        usarAppleMaps = try c.decodeIfPresent(Bool.self, forKey: .usarAppleMaps) ?? d.usarAppleMaps
        let savedPri = try c.decodeIfPresent(String.self, forKey: .cidadePadrao) ?? d.cidadePadrao
        cidadePadrao = savedPri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Maringá, PR" : savedPri
        let savedSec = try c.decodeIfPresent(String.self, forKey: .cidadeSecundaria) ?? d.cidadeSecundaria
        cidadeSecundaria = savedSec
        modoDiscreto = try c.decodeIfPresent(Bool.self, forKey: .modoDiscreto) ?? d.modoDiscreto
        autoResetSegundos = try c.decodeIfPresent(Double.self, forKey: .autoResetSegundos) ?? d.autoResetSegundos
    }

    // MARK: - Cálculos Derivados (Padrão GigU)

    var custoPorKm: Double {
        costs.custoTotalPorKm(kmPorMes: routine.kmPorMes)
    }

    var custoMensalTotalEstimado: Double {
        custoPorKm * routine.kmPorMes
    }

    var faturamentoMensalNecessario: Double {
        routine.metaLucroMensal + custoMensalTotalEstimado
    }

    /// Meta de R$/km sugerida para atingir a meta de lucro semanal cobrindo todos os custos
    var metaKmSugerida: Double {
        let raw = faturamentoMensalNecessario / routine.kmPorMes
        return (raw * 20.0).rounded() / 20.0 // arredonda em múltiplos de R$ 0,05
    }

    /// Meta de R$/hora sugerida para atingir a meta de lucro semanal cobrindo todos os custos
    var metaHoraSugerida: Double {
        let raw = faturamentoMensalNecessario / routine.horasPorMes
        return raw.rounded()
    }

    /// Aplica as metas calculadas pela rotina diretamente no semáforo
    mutating func aplicarMetasSugeridas() {
        let kmVerde = max(custoPorKm + 0.50, metaKmSugerida)
        let kmAmarelo = max(custoPorKm + 0.20, (kmVerde * 0.80 * 20.0).rounded() / 20.0)

        let horaVerde = max(25.0, metaHoraSugerida)
        let horaAmarelo = max(18.0, (horaVerde * 0.80).rounded())

        metaKmVerde = kmVerde
        metaKmAmarelo = min(kmAmarelo, kmVerde)
        metaHoraVerde = horaVerde
        metaHoraAmarelo = min(horaAmarelo, horaVerde)
    }

    // MARK: - Persistência

    private static let storageKey = "uber_helper_clean_settings_v1"

    static func load() -> DriverSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              var decoded = try? JSONDecoder().decode(DriverSettings.self, from: data) else {
            return DriverSettings()
        }
        if decoded.cidadePadrao.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            decoded.cidadePadrao = "Maringá, PR"
        }
        return decoded
    }

    func save() {
        if let encoded = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(encoded, forKey: Self.storageKey)
        }
    }
}
