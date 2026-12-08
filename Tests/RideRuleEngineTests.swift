import XCTest
@testable import UberDriverHelper

final class RideEvaluatorTests: XCTestCase {

    private let parser = RideParser()
    private let evaluator = RideEvaluator()

    func testCustoPorKmPadraoGigU() {
        var settings = DriverSettings()
        settings.routine.diasPorSemana = 5
        settings.routine.horasPorDia = 8
        settings.routine.kmPorDia = 200
        settings.routine.metaLucroSemanal = 1000

        settings.costs.usarCustoManual = false
        settings.costs.consumoKmL = 10.0
        settings.costs.precoCombustivel = 6.00 // R$ 0,60/km
        settings.costs.parcelaOuAluguelMensal = 0
        settings.costs.seguroMensal = 200
        settings.costs.ipvaLicenciamentoMensal = 150
        settings.costs.manutencaoMensal = 400
        settings.costs.outrosCustosMensais = 0

        // 5 * 200 * 4.33 = 4330 km/mês; Fixos = 750 -> ~0.173/km; Total ≈ 0.773/km
        XCTAssertEqual(settings.costs.custoCombustivelPorKm, 0.60, accuracy: 0.001)
        XCTAssertEqual(settings.custoPorKm, 0.773, accuracy: 0.01)
    }

    func testParserSomaEmbarqueEViagem() {
        let ocr = """
        UberX
        R$ 20,00
        4,90 (120)
        5 min (2,0 km)
        Rua A, 100
        15 min (8,0 km)
        Rua B, 200
        """
        let ride = parser.parse(ocr)
        XCTAssertNotNil(ride)
        XCTAssertEqual(ride?.kmTotal ?? 0, 10.0, accuracy: 0.01)
        XCTAssertEqual(ride?.tempoTotalMin ?? 0, 20.0, accuracy: 0.01)
        XCTAssertEqual(ride?.ganhoPorKm ?? 0, 2.00, accuracy: 0.01)
        XCTAssertEqual(ride?.ganhoPorHora() ?? 0, 60.00, accuracy: 0.01)
    }

    func testParserNovoCardUberComKmAntesDeMinETaxasUnitarias() {
        let ocr = """
        UberX Exclusivo
        R$ 24,50
        4 min (1.2 km)
        Av. Paulista, 1000 - Bela Vista
        Aeroporto de Congonhas
        R$ 3,10 / km
        R$ 48,00 / hora
        Viagem: 8.5 km • 22 min estimada
        """
        let ride = parser.parse(ocr)
        XCTAssertNotNil(ride)
        XCTAssertEqual(ride?.valorTotal ?? 0, 24.50, accuracy: 0.01)
        XCTAssertEqual(ride?.kmBusca ?? 0, 1.2, accuracy: 0.01)
        XCTAssertEqual(ride?.kmViagem ?? 0, 8.5, accuracy: 0.01)
        XCTAssertEqual(ride?.tempoBuscaMin ?? 0, 4.0, accuracy: 0.01)
        XCTAssertEqual(ride?.tempoViagemMin ?? 0, 22.0, accuracy: 0.01)
    }

    func testSemaforoVerde() {
        var settings = DriverSettings()
        settings.costs.usarCustoManual = true
        settings.costs.custoManualPorKm = 0.80
        settings.metaKmVerde = 2.00
        settings.metaHoraVerde = 40.00

        let ride = RideData(
            valorTotal: 22.00,
            tempoBuscaMin: 3,
            kmBusca: 1.0,
            enderecoBusca: "Rua A",
            tempoViagemMin: 17,
            kmViagem: 9.0,
            enderecoDestino: "Rua B",
            temParada: false,
            notaPassageiro: 4.95,
            numeroViagensPassageiro: 80,
            passageiroVerificado: true,
            tarifaDinamicaTexto: nil,
            valorDinamica: nil
        )

        let verdict = evaluator.evaluate(ride: ride, settings: settings)
        XCTAssertEqual(verdict.status, .approved)
    }

    func testAppleMapsReprovaQuandoUberSubestimaTempo() {
        var settings = DriverSettings()
        settings.costs.usarCustoManual = true
        settings.costs.custoManualPorKm = 0.80
        settings.metaKmVerde = 2.00
        settings.metaKmAmarelo = 1.60
        settings.metaHoraVerde = 40.00
        settings.metaHoraAmarelo = 30.00
        settings.usarAppleMaps = true

        // Na Uber: R$ 20 / 20 min = R$ 60/h (parece Verde!)
        let ride = RideData(
            valorTotal: 20.00,
            tempoBuscaMin: 4,
            kmBusca: 1.5,
            enderecoBusca: "Rua A",
            tempoViagemMin: 16,
            kmViagem: 8.5,
            enderecoDestino: "Rua B",
            temParada: false,
            notaPassageiro: 4.90,
            numeroViagensPassageiro: 50,
            passageiroVerificado: true,
            tarifaDinamicaTexto: nil,
            valorDinamica: nil
        )

        // Mas o Apple Maps vê trânsito pesado: 45 min no total -> R$ 26,66/h (< R$ 30/h mínimo!)
        let maps = MapTrafficVerification(
            appleMapsTotalMinutes: 45.0,
            appleMapsTotalKm: 10.0,
            minutesDifferenceFromUber: 25.0
        )

        let verdict = evaluator.evaluate(ride: ride, settings: settings, mapVerification: maps)
        XCTAssertEqual(verdict.status, .rejected)
        XCTAssertTrue(verdict.usedAppleMaps)
    }

    func testZonaDeRiscoBloqueiaImediatamente() {
        var settings = DriverSettings()
        settings.zonasDeRisco = ["Bairro X"]

        let ride = RideData(
            valorTotal: 50.00,
            tempoBuscaMin: 2,
            kmBusca: 0.5,
            enderecoBusca: "Centro",
            tempoViagemMin: 10,
            kmViagem: 5.0,
            enderecoDestino: "Rua 1, Bairro X",
            temParada: false,
            notaPassageiro: 5.0,
            numeroViagensPassageiro: 200,
            passageiroVerificado: true,
            tarifaDinamicaTexto: nil,
            valorDinamica: nil
        )

        let verdict = evaluator.evaluate(ride: ride, settings: settings)
        XCTAssertEqual(verdict.status, .rejected)
    }
}
