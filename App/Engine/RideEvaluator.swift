import Foundation

/// Motor de Cálculo e Semáforo (Padrão GigU + Validação de Trânsito Real no Apple Maps).
/// Regras 100% objetivas, sem chutes de tempo de portão ou volta vazia.
final class RideEvaluator {

    func evaluate(
        ride: RideData,
        settings: DriverSettings,
        mapVerification: MapTrafficVerification? = nil
    ) -> RideVerdict {
        let custoKm = settings.custoPorKm
        let discreet = settings.modoDiscreto

        // 1. Tempo efetivo: usa o Apple Maps quando ativo e disponível para corrigir subestimação da Uber
        let usedAppleMaps: Bool
        let effectiveMinutes: Double
        if settings.usarAppleMaps, let map = mapVerification {
            effectiveMinutes = max(1.0, map.appleMapsTotalMinutes)
            usedAppleMaps = abs(map.minutesDifferenceFromUber) >= 3.0
        } else {
            effectiveMinutes = max(1.0, ride.tempoTotalMin)
            usedAppleMaps = false
        }

        // 2. Fórmulas principais (sempre Embarque + Viagem)
        let ganhoKm = ride.ganhoPorKm
        let ganhoHora = ride.ganhoPorHora(minutosEfetivos: effectiveMinutes)
        let lucroLiquido = ride.lucroLiquido(custoPorKm: custoKm)
        let lucroKm = ride.lucroPorKm(custoPorKm: custoKm)
        let lucroHora = ride.lucroPorHora(custoPorKm: custoKm, minutosEfetivos: effectiveMinutes)
        let margem = ride.margemPercentual(custoPorKm: custoKm)

        // Formatação para o card
        let ganhoKmStr = formatBRL(ganhoKm)
        let ganhoHoraCurto = String(format: "%.0f", ganhoHora)
        let lucroLiqStr = formatSignedBRL(lucroLiquido)
        let lucroKmStr = formatSignedBRL(lucroKm)
        let lucroHoraCurto = String(format: "%.0f", lucroHora)
        let margemStr = String(format: "%.0f%%", margem)
        let valorBrutoStr = "R$ " + formatBRL(ride.valorTotal)

        let timeLabel: String = {
            if let map = mapVerification, settings.usarAppleMaps, map.hasHiddenTrafficTrap {
                let extra = Int(round(map.minutesDifferenceFromUber))
                return "\(Int(round(effectiveMinutes)))m (Maps +\(extra)m)"
            }
            if usedAppleMaps {
                return "\(Int(round(effectiveMinutes)))m Maps"
            }
            return "\(Int(round(effectiveMinutes))) min"
        }()

        let kmTotalStr = formatKm(ride.kmTotal)
        let kmBuscaStr = formatKm(ride.kmBusca)
        let tempoEDistancia = "⏱ \(timeLabel) (\(kmTotalStr)) • Busca \(kmBuscaStr)"
        let destinoText = "→ \(ride.enderecoDestino)"

        let passengerBadge: String? = {
            guard let nota = ride.notaPassageiro else { return nil }
            let notaStr = formatBRL(nota)
            let tripsStr = ride.numeroViagensPassageiro.map { " (\($0))" } ?? ""
            let checkStr = ride.passageiroVerificado ? " ✓" : ""
            return "★ \(notaStr)\(tripsStr)\(checkStr)"
        }()

        let spokenLucro: String = {
            let rounded = Int(round(lucroLiquido))
            return rounded < 0 ? "prejuízo de \(abs(rounded)) reais" : "líquido \(rounded) reais"
        }()
        let spokenKm = spokenKmRate(ganhoKm)
        let spokenHora = "\(Int(round(ganhoHora))) por hora"

        func buildVerdict(status: VerdictStatus, title: String, subtitle: String, speech: String) -> RideVerdict {
            RideVerdict(
                status: status,
                title: title,
                subtitle: subtitle,
                passengerBadge: passengerBadge,
                dynamicBadge: ride.tarifaDinamicaTexto,
                speechText: speech,
                ganhoPorKmText: "R$ \(ganhoKmStr)",
                ganhoPorHoraText: "R$ \(ganhoHoraCurto)/h",
                lucroLiquidoText: lucroLiqStr,
                lucroPorKmText: "\(lucroKmStr)/km",
                lucroPorHoraText: "R$ \(lucroHoraCurto)/h",
                margemText: margemStr,
                valorBrutoText: valorBrutoStr,
                tempoEDistanciaText: tempoEDistancia,
                destinoText: destinoText,
                ridePrice: ride.valorTotal,
                usedAppleMaps: usedAppleMaps
            )
        }

        // =====================================================================
        // REGRAS DE BLOQUEIO OBJETIVAS (VERMELHO IMEDIATO)
        // =====================================================================

        // 1. Zona de Risco (Lista manual do motorista)
        if let matchedDanger = findMatchingKeyword(
            in: "\(ride.enderecoBusca) \(ride.enderecoDestino)",
            keywords: settings.zonasDeRisco
        ) {
            return buildVerdict(
                status: .rejected,
                title: discreet ? "FORA DE ROTA" : "ZONA DE RISCO: \(matchedDanger.uppercased())",
                subtitle: "Região bloqueada na sua lista",
                speech: discreet ? "Vermelha. Fora de rota." : "Vermelha! Zona de risco \(matchedDanger)."
            )
        }

        // 2. Corrida com Parada
        if settings.bloquearParadas && ride.temParada {
            return buildVerdict(
                status: .rejected,
                title: discreet ? "RECUSAR: PARADA" : "TEM PARADA",
                subtitle: "Filtro de múltiplas paradas ativo",
                speech: "Vermelha. Corrida com parada."
            )
        }

        // 3. Prejuízo Real (não paga nem o custo do veículo)
        if lucroLiquido <= 0.0 {
            return buildVerdict(
                status: .rejected,
                title: discreet ? "NÃO COMPENSA" : "PREJUÍZO: \(lucroLiqStr)",
                subtitle: "Custo R$ \(formatBRL(custoKm))/km • \(kmTotalStr)",
                speech: discreet ? "Vermelha. Não compensa." : "Vermelha! \(spokenLucro)."
            )
        }

        // 4. Nota do passageiro abaixo do mínimo (quando configurado para reprovar)
        if let nota = ride.notaPassageiro, nota < settings.notaMinima, settings.reprovarNotaBaixa {
            let notaStr = formatBRL(nota)
            return buildVerdict(
                status: .rejected,
                title: discreet ? "CRITÉRIO: \(notaStr)" : "NOTA BAIXA (\(notaStr))",
                subtitle: "Mínimo configurado: \(formatBRL(settings.notaMinima))",
                speech: discreet ? "Vermelha. Critério de nota." : "Vermelha! Nota \(notaStr)."
            )
        }

        // 5. Busca muito longa (km ou minutos até o passageiro)
        if ride.kmBusca > settings.maxKmBusca || ride.tempoBuscaMin > settings.maxMinBusca {
            return buildVerdict(
                status: .rejected,
                title: "BUSCA LONGA (\(kmBuscaStr))",
                subtitle: "Limite: \(formatKm(settings.maxKmBusca)) / \(Int(settings.maxMinBusca)) min",
                speech: "Vermelha. Busca longa, \(Int(round(ride.tempoBuscaMin))) minutos."
            )
        }

        // =====================================================================
        // SEMÁFORO FINANCEIRO (VERDE / AMARELO / VERMELHO)
        // =====================================================================

        let mapsTrafficAlert = (settings.usarAppleMaps && mapVerification?.hasHiddenTrafficTrap == true)
        let lowRatingWarning = (ride.notaPassageiro != nil && ride.notaPassageiro! < settings.notaMinima && !settings.reprovarNotaBaixa)

        // VERDE: bateu a meta boa de R$/km E R$/hora
        if ganhoKm >= settings.metaKmVerde && ganhoHora >= settings.metaHoraVerde {
            if lowRatingWarning, let nota = ride.notaPassageiro {
                let notaStr = formatBRL(nota)
                return buildVerdict(
                    status: .warning,
                    title: "ATENÇÃO: NOTA \(notaStr)",
                    subtitle: "Boa no valor (R$ \(ganhoKmStr)/km), mas nota baixa",
                    speech: "Amarela. Nota \(notaStr), \(spokenLucro)."
                )
            }

            let title = mapsTrafficAlert
                ? "BOA (MAPS +\(Int(round(mapVerification?.minutesDifferenceFromUber ?? 0)))m)"
                : "COMPENSA • \(margemStr) LÍQ."
            return buildVerdict(
                status: .approved,
                title: title,
                subtitle: "R$ \(ganhoKmStr)/km • R$ \(ganhoHoraCurto)/h • Líq \(lucroLiqStr)",
                speech: "Verde! \(spokenKm), \(spokenHora), \(spokenLucro)."
            )
        }

        // AMARELO: ficou na faixa intermediária
        if ganhoKm >= settings.metaKmAmarelo && ganhoHora >= settings.metaHoraAmarelo {
            let title: String = {
                if mapsTrafficAlert {
                    return "🗺️ MAPS: TRÂNSITO (R$ \(ganhoHoraCurto)/h)"
                }
                if ganhoKm < settings.metaKmVerde {
                    return "AVALIAR: R$ \(ganhoKmStr)/km"
                }
                return "AVALIAR: R$ \(ganhoHoraCurto)/h"
            }()

            let speech = mapsTrafficAlert
                ? "Amarela. Trânsito no Maps, \(spokenHora), \(spokenLucro)."
                : "Amarela. \(spokenKm), \(spokenHora)."

            return buildVerdict(
                status: .warning,
                title: title,
                subtitle: "Líq \(lucroLiqStr) (\(margemStr))",
                speech: speech
            )
        }

        // VERMELHO: abaixo do mínimo aceitável
        let redTitle: String = {
            if mapsTrafficAlert && ganhoHora < settings.metaHoraAmarelo {
                return "🗺️ MAPS TRÂNSITO: R$ \(ganhoHoraCurto)/h"
            }
            if ganhoKm < settings.metaKmAmarelo {
                return "BAIXO: R$ \(ganhoKmStr)/km"
            }
            return "LENTO: R$ \(ganhoHoraCurto)/h"
        }()

        let redSpeech = mapsTrafficAlert
            ? "Vermelha! Trânsito no Maps, só \(spokenHora)."
            : "Vermelha. Só \(spokenKm) e \(spokenHora)."

        return buildVerdict(
            status: .rejected,
            title: redTitle,
            subtitle: "Meta mín: R$ \(formatBRL(settings.metaKmAmarelo))/km • R$ \(Int(settings.metaHoraAmarelo))/h",
            speech: redSpeech
        )
    }

    // MARK: - Helpers

    private func findMatchingKeyword(in text: String, keywords: [String]) -> String? {
        let normalizedText = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        for keyword in keywords {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normalizedKeyword = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            if normalizedText.contains(normalizedKeyword) {
                return trimmed
            }
        }
        return nil
    }

    private func formatBRL(_ value: Double) -> String {
        String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",")
    }

    private func formatSignedBRL(_ value: Double) -> String {
        if value < 0 {
            return "-R$ " + formatBRL(abs(value))
        }
        return "R$ " + formatBRL(value)
    }

    private func formatKm(_ value: Double) -> String {
        String(format: "%.1f km", value).replacingOccurrences(of: ".", with: ",")
    }

    private func spokenKmRate(_ value: Double) -> String {
        let reais = Int(value)
        let centavos = Int(round((value - Double(reais)) * 100.0))
        if centavos <= 0 {
            return "\(reais) reais o K M"
        } else if centavos < 10 {
            return "\(reais) e zero \(centavos) o K M"
        }
        return "\(reais) e \(centavos) o K M"
    }
}
