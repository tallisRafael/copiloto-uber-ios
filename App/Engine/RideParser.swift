import Foundation

/// Extrai os dados reais do card da Uber a partir do texto lido pelo OCR (Vision).
final class RideParser {

    func parse(_ rawText: String) -> RideData? {
        // 1. Filtra linhas do próprio PiP/banner caso apareçam no OCR
        let sanitizedText = rawText
            .components(separatedBy: .newlines)
            .filter { line in
                let up = line.uppercased()
                if up.contains("R$ / KM") || up.contains("R$ / HORA") || up.contains("LUCRO LÍQ") || up.contains("LUCRO LIQ") { return false }
                if up.contains("PERIGO:") || up.contains("PREJUÍZO") || up.contains("AGUARDANDO CORRIDA") { return false }
                if up.contains("COPILOTO UBER") || up.contains("CUSTO CARRO") { return false }
                return true
            }
            .joined(separator: "\n")

        // 2. Tarifa dinâmica (+R$ X,XX ou 1,5x)
        let dynamicInfo = extractDynamicSurge(in: sanitizedText)

        // 3. Valor total da corrida (ignora "+R$" de bônus e "R$X/km" ou "R$X/h")
        let pricePattern = #"(?<!\+)\bR[\$S]\s*[\r\n]*\s*(\d+[.,]\d{2})(?!\s*\/?\s*(?:km|h))"#
        guard let valorTotal = extractFirstDouble(pattern: pricePattern, in: sanitizedText) else {
            return nil
        }

        // 4. Blocos de deslocamento: 1º = Busca (até o cliente) | 2º = Viagem (cliente até destino)
        // Aceita "(1,2 km)", "• 1,2 km", "- 1,2 km" e não falha se a linha seguinte não tiver endereço
        let legPattern = #"(?:(\d+)\s*h(?:oras?)?\s*)?(\d+)\s*(?:(?:m|rn)in(?:utos?)?\.?)\s*[\r\n]*\s*(?:\(\s*|[•\-–]\s*)(\d+(?:[.,]\d+)?)\s*(k[mr]n?|m)\s*\)?\s*[\r\n]*([^\r\n]*)"#
        let legs = extractRideLegs(pattern: legPattern, in: sanitizedText)

        guard legs.count >= 2 else {
            return nil
        }

        let pickup = legs[0]
        let trip = legs[1]

        // Sanidade contra leituras absurdas do OCR
        if pickup.kilometers > 40.0 || trip.kilometers > 150.0 || pickup.minutes > 120.0 {
            return nil
        }

        // 5. Múltiplas paradas
        let temParada = sanitizedText.range(of: #"\bparadas?\b"#, options: [.regularExpression, .caseInsensitive]) != nil

        // 6. Nota, viagens e verificado
        let ratingInfo = extractPassengerRatingAndTrips(in: sanitizedText)
        let verificado = sanitizedText.range(of: #"\bverificado\b"#, options: [.regularExpression, .caseInsensitive]) != nil

        return RideData(
            valorTotal: valorTotal,
            tempoBuscaMin: pickup.minutes,
            kmBusca: pickup.kilometers,
            enderecoBusca: pickup.address,
            tempoViagemMin: trip.minutes,
            kmViagem: trip.kilometers,
            enderecoDestino: trip.address,
            temParada: temParada,
            notaPassageiro: ratingInfo.rating,
            numeroViagensPassageiro: ratingInfo.tripsCount,
            passageiroVerificado: verificado,
            tarifaDinamicaTexto: dynamicInfo.label,
            valorDinamica: dynamicInfo.bonusAmount
        )
    }

    // MARK: - Helpers de Regex

    private struct RideLeg {
        let minutes: Double
        let kilometers: Double
        let address: String
    }

    private func extractDynamicSurge(in text: String) -> (label: String?, bonusAmount: Double?) {
        let bonusPattern = #"\+\s*R[\$S]\s*(\d+(?:[.,]\d{1,2})?)"#
        if let regex = try? NSRegularExpression(pattern: bonusPattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, options: [], range: nsRange),
               match.numberOfRanges > 1,
               let valRange = Range(match.range(at: 1), in: text) {
                let normalized = text[valRange].replacingOccurrences(of: ",", with: ".")
                if let val = Double(normalized), val > 0 {
                    let formatted = String(format: "%.2f", val).replacingOccurrences(of: ".", with: ",")
                    return ("+R$\(formatted)", val)
                }
            }
        }

        let multPattern = #"\b([1-5][.,]\d)\s*x\b"#
        if let regex = try? NSRegularExpression(pattern: multPattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, options: [], range: nsRange),
               match.numberOfRanges > 1,
               let valRange = Range(match.range(at: 1), in: text) {
                let raw = String(text[valRange]).replacingOccurrences(of: ".", with: ",")
                return ("\(raw)x", nil)
            }
        }

        return (nil, nil)
    }

    private func extractFirstDouble(pattern: String, in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Double(text[valueRange].replacingOccurrences(of: ",", with: "."))
    }

    private func extractPassengerRatingAndTrips(in text: String) -> (rating: Double?, tripsCount: Int?) {
        let lines = text.components(separatedBy: .newlines)
        let ratingPattern = #"\b([34][.,]\d{2}|5[.,]00)\b(?:\s*\(\s*(\d+)\s*\))?"#
        guard let regex = try? NSRegularExpression(pattern: ratingPattern, options: []) else {
            return (nil, nil)
        }

        for line in lines {
            let upper = line.uppercased()
            if upper.contains("R$") || upper.contains("RS") || upper.contains("/KM")
                || upper.contains("KM") || upper.contains("KRN") || upper.contains("MIN")
                || upper.contains(" M)") {
                continue
            }
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            if let match = regex.firstMatch(in: line, options: [], range: nsRange),
               match.numberOfRanges > 1,
               let ratingRange = Range(match.range(at: 1), in: line) {
                let normalized = line[ratingRange].replacingOccurrences(of: ",", with: ".")
                if let ratingValue = Double(normalized), (3.0...5.0).contains(ratingValue) {
                    var tripsCount: Int? = nil
                    if match.numberOfRanges > 2 {
                        let tripsNSRange = match.range(at: 2)
                        if tripsNSRange.location != NSNotFound, let tripsRange = Range(tripsNSRange, in: line) {
                            tripsCount = Int(line[tripsRange])
                        }
                    }
                    return (ratingValue, tripsCount)
                }
            }
        }
        return (nil, nil)
    }

    private func extractRideLegs(pattern: String, in text: String) -> [RideLeg] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: nsRange)

        return matches.compactMap { match in
            guard match.numberOfRanges >= 6,
                  let minRange = Range(match.range(at: 2), in: text),
                  let distRange = Range(match.range(at: 3), in: text),
                  let unitRange = Range(match.range(at: 4), in: text),
                  let addrRange = Range(match.range(at: 5), in: text) else {
                return nil
            }

            var hours: Double = 0.0
            let hourNSRange = match.range(at: 1)
            if hourNSRange.location != NSNotFound, let hourRange = Range(hourNSRange, in: text) {
                hours = Double(text[hourRange]) ?? 0.0
            }

            let minStr = text[minRange].replacingOccurrences(of: ",", with: ".")
            let distStr = text[distRange].replacingOccurrences(of: ",", with: ".")
            let unitStr = text[unitRange].lowercased()
            let address = String(text[addrRange]).trimmingCharacters(in: .whitespacesAndNewlines)

            guard let minutesPart = Double(minStr), let rawDistance = Double(distStr) else {
                return nil
            }

            let kilometers = (unitStr == "m") ? (rawDistance / 1000.0) : rawDistance
            let totalMinutes = (hours * 60.0) + minutesPart
            return RideLeg(minutes: totalMinutes, kilometers: kilometers, address: address)
        }
    }
}
