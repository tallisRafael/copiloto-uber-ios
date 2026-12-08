import Foundation

// Runner de Testes Unitários Reais compilado diretamente contra os arquivos Swift de produção no CI (macOS)
// Comando no CI:
// swiftc Tests/VerifyEngineCLI.swift App/Models/DriverSettings.swift App/Models/RideModels.swift App/Engine/RideParser.swift App/Engine/RideEvaluator.swift -o /tmp/verify_engine && /tmp/verify_engine

// Stub leve de MapTrafficVerification para compilar o motor puro sem precisar de CLLocationManager ativo em CLI headless
struct MapTrafficVerification: Equatable {
    let appleMapsTotalMinutes: Double
    let appleMapsTotalKm: Double
    let minutesDifferenceFromUber: Double
    var hasHiddenTrafficTrap: Bool { minutesDifferenceFromUber >= 4.0 }
}

private var passedTests = 0
private var failedTests = 0

func check(_ condition: Bool, _ name: String, detail: String = "") {
    if condition {
        print("[PASS] \(name)")
        passedTests += 1
    } else {
        print("[FAIL] \(name) \(detail)")
        failedTests += 1
    }
}

func approx(_ a: Double, _ b: Double, eps: Double = 0.02) -> Bool {
    abs(a - b) <= eps
}

@main
struct VerifyEngineCLI {
    static func main() {
        let parser = RideParser()
        let evaluator = RideEvaluator()
        let defaultSettings = DriverSettings()

        print("=== EXECUTANDO TESTES UNITÁRIOS REAIS EM SWIFT (MOTOR DE PRODUÇÃO) ===")

        // 1. Cidade padrão Maringá, PR
        check(defaultSettings.cidadePadrao == "Maringá, PR", "1. Cidade padrão é Maringá, PR")

        // 2. CRÍTICO: Vision quebrando linha entre "R$" e "12,91" E entre "2 min" e "(0,4 km)"
        let visionMultilineOCR = """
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
        Aceitar
        """
        if let d = parser.parse(visionMultilineOCR) {
            check(
                approx(d.valorTotal, 12.91) && approx(d.kmBusca, 0.4) && approx(d.kmViagem, 3.3) && approx(d.tempoTotalMin, 11.0),
                "2. Vision multilinha real (R$\\n12,91 e 2 min\\n(0,4 km))",
                detail: "Obtido: \(d)"
            )
            let v = evaluator.evaluate(ride: d, settings: defaultSettings)
            check(v.status == .approved, "3. Corrida boa multilinha avaliada como VERDE (.approved)")
        } else {
            check(false, "2. Vision multilinha real (R$\\n12,91 e 2 min\\n(0,4 km))", detail: "parse retornou nil!")
        }

        // 4. Badge intercalado entre "R$" e "18,50" ("R$\nExclusivo\n18,50")
        let badgeIntercaladoOCR = """
        R$
        Exclusivo
        18,50
        4,95 (180)
        3 min
        (1,0 km)
        Zona 7, Maringá
        11 min
        (5,0 km)
        Centro, Maringá
        """
        if let d = parser.parse(badgeIntercaladoOCR) {
            check(approx(d.valorTotal, 18.50) && approx(d.kmTotal, 6.0), "4. Badge intercalado entre R$ e valor (R$\\nExclusivo\\n18,50)")
        } else {
            check(false, "4. Badge intercalado entre R$ e valor", detail: "parse retornou nil!")
        }

        // 5. Layout novo km antes de min com quebra de linha ("1,2 km\n(4 min)" e "8,5 km • 22 min")
        let kmFirstMultiline = """
        UberX
        R$ 24,50
        4,91 (88)
        1,2 km
        (4 min)
        Av. Colombo, 2100
        8,5 km • 22 min
        Av. Brasil, 500
        """
        if let d = parser.parse(kmFirstMultiline) {
            check(approx(d.valorTotal, 24.50) && approx(d.kmTotal, 9.7) && approx(d.tempoTotalMin, 26.0), "5. Layout novo km -> min com quebra de linha")
        } else {
            check(false, "5. Layout novo km -> min com quebra de linha", detail: "parse retornou nil!")
        }

        // 6. Tarifa dinâmica (+R$ 4,50) + metros (850 m)
        let surgeAndMeters = """
        +R$ 4,50 dinâmico
        R$ 16,90
        4,96 (180) Verificado
        3 min (850 m) Av. Brasil, Centro
        8 minutos (3,4 km) Zona 7, Maringá
        """
        if let d = parser.parse(surgeAndMeters) {
            check(approx(d.valorTotal, 16.90) && approx(d.kmBusca, 0.85) && d.tarifaDinamicaTexto == "+R$4,50", "6. Dinâmica +R$ 4,50 não rouba preço principal + metros 850m = 0.85km")
        } else {
            check(false, "6. Dinâmica + metros", detail: "parse retornou nil!")
        }

        // 7. Anti-loop: Card do próprio PiP sozinho na tela NUNCA deve ser lido como corrida
        let pipOnly = """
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
        check(parser.parse(pipOnly) == nil, "7. Anti-loop: Card do PiP sozinho retorna nil")

        // 8. Anti-loop: PiP misturado com card real da Uber com parada -> ignora PiP e detecta parada da Uber
        let pipMixedWithStop = pipOnly + "\nR$\n18,50\nTem parada\n4,95 (120)\n3 min\n(1,0 km)\nRua da Recompensa, 100\n12 min\n(5,0 km)\nCentro, Maringá"
        if let d = parser.parse(pipMixedWithStop) {
            check(approx(d.valorTotal, 18.50) && d.temParada && approx(d.kmTotal, 6.0), "8. Anti-loop: PiP + Card Uber com parada lê apenas Uber e preserva parada")
            let v = evaluator.evaluate(ride: d, settings: defaultSettings)
            check(v.status == .rejected, "9. Corrida com parada bloqueada como VERMELHA (.rejected)")
        } else {
            check(false, "8. Anti-loop: PiP + Card Uber", detail: "parse retornou nil!")
        }

        // 10. Prejuízo real (valor menor que o custo do carro) -> VERMELHO
        var palioSettings = DriverSettings()
        palioSettings.costs.usarCustoManual = true
        palioSettings.costs.custoManualPorKm = 0.85
        if let d = parser.parse("R$ 6,50\n4,90 (50)\n4 min (2,2 km) Zona 7\n12 min (6,0 km) Sarandi") {
            let v = evaluator.evaluate(ride: d, settings: palioSettings)
            check(v.status == .rejected && v.title.contains("PREJUÍZO"), "10. Prejuízo real detectado como VERMELHO")
        } else {
            check(false, "10. Prejuízo real", detail: "parse retornou nil!")
        }

        // 11. Apple Maps detectando trânsito escondido -> VERMELHO
        if let d = parser.parse("R$ 13,50\n4,92 (100)\n3 min (1,0 km) Zona 7\n10 min (4,5 km) Centro") {
            let trap = MapTrafficVerification(appleMapsTotalMinutes: 34.0, appleMapsTotalKm: 5.5, minutesDifferenceFromUber: 21.0)
            let v = evaluator.evaluate(ride: d, settings: palioSettings, mapVerification: trap)
            check(v.status == .rejected && v.usedAppleMaps, "11. Apple Maps detecta trânsito escondido e reprova corrida lenta")
        } else {
            check(false, "11. Apple Maps trânsito", detail: "parse retornou nil!")
        }

        print("=== RESULTADO: \(passedTests) APROVADOS | \(failedTests) FALHAS ===")
        if failedTests > 0 {
            exit(1)
        }
    }
}
