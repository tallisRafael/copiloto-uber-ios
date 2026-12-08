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

    func testParserIgnoraCardDoProprioPiP() {
        // Simula o OCR lendo APENAS a janela do PiP na tela (sem card da Uber)
        let pipOnlyText = """
        COMPENSA • 74% LÍQ.
        ★ 4,97 (254) ✓
        R$ / KM
        R$ 3,49/km
        Líq R$ 2,64/km
        R$ / HORA
        R$ 70/h
        Líq R$ 53/h
        LUCRO LÍQ.
        Líq R$ 9,76
        Bruto: 12,91
        ⏱ 11 min (3,7 km) • Busca 0,4 km
        → Av. Brasil, Centro
        """
        XCTAssertNil(parser.parse(pipOnlyText), "O parser nunca deve interpretar o próprio card do PiP como corrida!")
    }

    func testParserIgnoraPiPMisturadoComCardUber() {
        // Simula o PiP no topo + card real da Uber embaixo no mesmo frame do OCR
        let mixedText = """
        COMPENSA • 74% LÍQ.
        R$ / KM
        R$ 3,49/km
        LUCRO LÍQ.
        Líq R$ 9,76
        Bruto: 12,91
        ⏱ 11 min (3,7 km) • Busca 0,4 km
        → Av. Brasil, Centro
        R$ 12,91
        4,97 (254) Verificado
        2 min (0.4 km) Av. Maringá, Jardim Verão
        9 minutos (3.3 km) Av. Brasil, Centro
        """
        guard let data = parser.parse(mixedText) else {
            XCTFail("Devia ignorar o PiP e ler apenas o card real da Uber.")
            return
        }
        XCTAssertEqual(data.valorTotal, 12.91, accuracy: 0.01)
        XCTAssertEqual(data.kmBusca, 0.4, accuracy: 0.01)
        XCTAssertEqual(data.kmViagem, 3.3, accuracy: 0.01)
        XCTAssertEqual(data.tempoTotalMin, 11.0, accuracy: 0.01)
    }

    func testParserPreservaDeteccaoDeParadaDaUberComPiPNaTela() {
        let mixedWithStop = """
        COMPENSA • 74% LÍQ.
        R$ / KM
        R$ 3,49/km
        LUCRO LÍQ.
        Líq R$ 9,76
        Bruto: 12,91
        ⏱ 11 min (3,7 km) • Busca 0,4 km
        → Av. Brasil, Centro
        R$ 18,50
        Tem parada
        4,95 (120) Verificado
        3 min (1.0 km) Rua da Recompensa, 100
        12 minutos (5.0 km) Av. Brasil, Centro
        """
        guard let data = parser.parse(mixedWithStop) else {
            XCTFail("Devia ler a corrida da Uber com parada normalmente.")
            return
        }
        XCTAssertEqual(data.valorTotal, 18.50, accuracy: 0.01)
        XCTAssertTrue(data.temParada, "O filtro do PiP nunca deve apagar a indicação de parada da Uber!")
        XCTAssertTrue(data.enderecoBusca.contains("Recompensa"))
    }

    func testParserSuportaLayoutsReaisVariadosDaUberBrasil() {
        // Caso 1: "$ 14, 90" sem R (onde \b antigo falhava) + "até você" + "de viagem"
        let layoutNovo = """
        UberX Exclusivo
        $ 14, 90
        4,94 (112)
        3 min até você (1,1 km)
        Av. Colombo, 2500
        14 min de viagem • 6,4 km
        Av. Brasil, 1200
        Aceitar
        """
        let d1 = try! XCTUnwrap(parser.parse(layoutNovo))
        XCTAssertEqual(d1.valorTotal, 14.90, accuracy: 0.01)
        XCTAssertEqual(d1.kmBusca, 1.1, accuracy: 0.01)
        XCTAssertEqual(d1.kmViagem, 6.4, accuracy: 0.01)

        // Caso 2: Preço sem R$ lido pelo Vision ("18,40" isolado) + blocos separados
        let layoutSemCifrao = """
        UberX
        18,40
        4,89
        4 min
        1,5 km
        Zona 7, Maringá
        16 min
        8,5 km
        Centro, Maringá
        Aceitar
        """
        let d2 = try! XCTUnwrap(parser.parse(layoutSemCifrao))
        XCTAssertEqual(d2.valorTotal, 18.40, accuracy: 0.01)
        XCTAssertEqual(d2.kmTotal, 10.0, accuracy: 0.01)
        XCTAssertEqual(d2.tempoTotalMin, 20.0, accuracy: 0.01)

        // Caso 3 (CRÍTICO DO VISION NO IPHONE): "R$" em linha separada de "12,91" E "2 min" em linha separada de "(0,4 km)"
        let visionMultiline = """
        UberX
        R$
        12,91
        4,97 (254)
        Verificado
        2 min
        (0,4 km)
        Av. Maringá, Jardim Verão
        9 minutos
        (3,3 km)
        Avenida João de Barro
        """
        let d3 = try! XCTUnwrap(parser.parse(visionMultiline))
        XCTAssertEqual(d3.valorTotal, 12.91, accuracy: 0.01)
        XCTAssertEqual(d3.kmBusca, 0.4, accuracy: 0.01)
        XCTAssertEqual(d3.kmViagem, 3.3, accuracy: 0.01)
        XCTAssertEqual(d3.tempoTotalMin, 11.0, accuracy: 0.01)
    }
}
