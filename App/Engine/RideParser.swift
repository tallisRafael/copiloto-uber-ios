import Foundation

/// Extrai os dados reais do card da Uber a partir do texto lido pelo OCR (Vision).
/// Compatível tanto com o layout clássico ("4 min (1,2 km)") quanto com o layout novo ("8,5 km • 22 min").
final class RideParser {

    func parse(_ rawText: String) -> RideData? {
        // 1. Remove linhas residuais do próprio PiP ou banner (preservando termos reais da Uber como "Tem parada")
        let cleanedLines = rawText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                if line.contains("⏱") || line.contains("→") { return false }
                let up = line.uppercased()
                let pipTokens = [
                    "R$ / KM", "R$ / HORA", "LUCRO LÍQ", "LUCRO LIQ", "LUCRO LIVRE",
                    "CUSTO / KM", "META VERDE", "HOJE LÍQ", "HOJE LIQ", "META MÍN:",
                    "COMPENSA •", "NÃO COMPENSA", "NAO COMPENSA", "AVALIAR:", "BAIXO:", "LENTO:",
                    "PERIGO:", "ZONA DE RISCO:", "PREJUÍZO:", "PREJUIZO:", "AGUARDANDO CORRIDA",
                    "COPILOTO UBER", "MAPS ON", "MAPS OFF", "BUSCA LONGA (", "RECUSAR: PARADA",
                    "NOTA BAIXA (", "BRUTO:", "LÍQ R$", "LIQ R$", "LÍQ -R$", "LIQ -R$",
                    "SEU VEÍCULO", "SEU VEICULO"
                ]
                if pipTokens.contains(where: { up.contains($0) }) { return false }
                if up.contains("• BUSCA ") && up.contains("KM") { return false }
                return true
            }

        let sanitizedText = cleanedLines.joined(separator: "\n")

        // 2. Tarifa dinâmica (+R$ X,XX ou 1,5x)
        let dynamicInfo = extractDynamicSurge(in: sanitizedText)

        // 3. Valor total da corrida (ignora "+R$" de dinâmica e estimativas por "/km" ou "/hora")
        guard let valorTotal = extractRidePrice(from: cleanedLines) else {
            return nil
        }

        // 4. Extrai trechos de deslocamento (suporta "min -> km" E "km -> min")
        let legs = extractAllRideLegs(from: sanitizedText, lines: cleanedLines)
        guard legs.count >= 2 else {
            return nil
        }

        let pickup = legs[0]
        let trip = legs[1]

        // Sanidade contra erros extremos de leitura
        if pickup.kilometers > 50.0 || trip.kilometers > 250.0 || pickup.minutes > 150.0 || trip.minutes > 360.0 {
            return nil
        }

        // 5. Múltiplas paradas
        let temParada = sanitizedText.range(of: #"\bparadas?\b"#, options: [.regularExpression, .caseInsensitive]) != nil

        // 6. Nota, viagens e verificado
        let ratingInfo = extractPassengerRatingAndTrips(from: cleanedLines)
        let verificado = sanitizedText.range(of: #"\bverificado\b"#, options: [.regularExpression, .caseInsensitive]) != nil

        // 7. Endereços (caso não venham colados logo abaixo de cada perna, busca linhas de endereço do card)
        let fallbackAddresses = extractCandidateAddresses(from: cleanedLines)
        let pickupAddress = !pickup.address.isEmpty ? pickup.address : (fallbackAddresses.first ?? "Embarque")
        let dropoffAddress = !trip.address.isEmpty ? trip.address : (fallbackAddresses.count > 1 ? fallbackAddresses[1] : (fallbackAddresses.first ?? "Destino"))

        return RideData(
            valorTotal: valorTotal,
            tempoBuscaMin: pickup.minutes,
            kmBusca: pickup.kilometers,
            enderecoBusca: pickupAddress,
            tempoViagemMin: trip.minutes,
            kmViagem: trip.kilometers,
            enderecoDestino: dropoffAddress,
            temParada: temParada,
            notaPassageiro: ratingInfo.rating,
            numeroViagensPassageiro: ratingInfo.tripsCount,
            passageiroVerificado: verificado,
            tarifaDinamicaTexto: dynamicInfo.label,
            valorDinamica: dynamicInfo.bonusAmount
        )
    }

    // MARK: - Extração Segura do Preço da Corrida

    private func extractRidePrice(from lines: [String]) -> Double? {
        // Ignora qualquer valor seguido por /km, /krn, /h, /hora, por km, por hora ou precedido por "+"
        let rateSuffixPattern = #"^\s*(?:\/|por\s+)\s*(?:k[mr]n?|h(?:ora)?)"#
        let priceRegex = try? NSRegularExpression(
            pattern: #"(?<!\+)\bR?[\$S]\s*(\d{1,4}(?:[.,]\d{2}|\s+\d{2}))\b"#,
            options: [.caseInsensitive]
        )
        guard let regex = priceRegex else { return nil }

        var candidates: [Double] = []

        for (idx, line) in lines.enumerated() {
            let lowerLine = line.lowercased()
            // Se a linha inteira é claramente de taxa por km/hora ("R$ 2,10/km", "Est. R$ 40/hora") ou bônus ("+R$ 3,00"), pula
            if lowerLine.contains("/km") || lowerLine.contains("/krn") || lowerLine.contains("/ km")
                || lowerLine.contains("/hora") || lowerLine.contains("/ hora") || lowerLine.contains("/h")
                || lowerLine.contains("por km") || lowerLine.contains("por hora") {
                continue
            }

            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            let matches = regex.matches(in: line, options: [], range: nsRange)

            for match in matches {
                guard match.numberOfRanges > 1,
                      let fullRange = Range(match.range(at: 0), in: line),
                      let valRange = Range(match.range(at: 1), in: line) else { continue }

                // Checa se antes do match tem "+" na mesma linha (ex: "+ R$ 3,50")
                let prefixText = line[..<fullRange.lowerBound].trimmingCharacters(in: .whitespaces)
                if prefixText.hasSuffix("+") || lowerLine.contains("inclui +") {
                    continue
                }

                // Checa o que vem imediatamente depois do valor (na mesma linha ou início da próxima)
                let afterInLine = String(line[fullRange.upperBound...])
                let nextLine = (idx + 1 < lines.count) ? lines[idx + 1] : ""
                let trailingContext = afterInLine.isEmpty ? nextLine : afterInLine
                if trailingContext.range(of: rateSuffixPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                    continue
                }

                var rawNumber = String(line[valRange]).trimmingCharacters(in: .whitespaces)
                // Converte "24 50" (centavos sobrescritos lidos com espaço) ou "24,50" em "24.50"
                if let spaceRegex = try? NSRegularExpression(pattern: #"^(\d{1,4})\s+(\d{2})$"#) {
                    let r = NSRange(rawNumber.startIndex..<rawNumber.endIndex, in: rawNumber)
                    rawNumber = spaceRegex.stringByReplacingMatches(in: rawNumber, options: [], range: r, withTemplate: "$1.$2")
                }
                rawNumber = rawNumber.replacingOccurrences(of: ",", with: ".")

                if let val = Double(rawNumber), val >= 4.0, val <= 1500.0 {
                    candidates.append(val)
                }
            }
        }

        return candidates.first
    }

    // MARK: - Extração Universal dos Trechos (Busca + Viagem)

    private struct RideLeg {
        let position: Int
        let minutes: Double
        let kilometers: Double
        let address: String
    }

    private func extractAllRideLegs(from text: String, lines: [String]) -> [RideLeg] {
        var foundLegs: [RideLeg] = []
        var occupiedRanges: [NSRange] = []

        // Padrão A: Tempo antes de Distância -> ex: "4 min (1,2 km)", "1 h 5 min • 42 km", "3 min (850 m)"
        let minFirstPattern = #"(?:(\d+)\s*h(?:oras?)?\s*)?(\d+)\s*(?:(?:m|rn)in(?:utos?)?\.?)\s*(?:de\s+\w+\s*)?(?:\(\s*|[•·\-–|]\s*|\s+)(\d+(?:[.,]\d+)?)\s*(k[mr]n?|m)\b\s*\)?"#

        if let regexA = try? NSRegularExpression(pattern: minFirstPattern, options: [.caseInsensitive]) {
            let fullNSRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regexA.matches(in: text, options: [], range: fullNSRange) {
                guard match.numberOfRanges >= 5,
                      let minR = Range(match.range(at: 2), in: text),
                      let distR = Range(match.range(at: 3), in: text),
                      let unitR = Range(match.range(at: 4), in: text) else { continue }

                var hours = 0.0
                if match.range(at: 1).location != NSNotFound, let hR = Range(match.range(at: 1), in: text) {
                    hours = Double(text[hR]) ?? 0.0
                }
                guard let minsPart = Double(text[minR]),
                      let rawDist = Double(text[distR].replacingOccurrences(of: ",", with: ".")) else { continue }

                let unit = text[unitR].lowercased()
                let km = (unit == "m") ? (rawDist / 1000.0) : rawDist
                let totalMin = (hours * 60.0) + minsPart
                let addr = extractFollowingAddress(in: text, after: match.range)

                occupiedRanges.append(match.range)
                foundLegs.append(RideLeg(position: match.range.location, minutes: totalMin, kilometers: km, address: addr))
            }
        }

        // Padrão B: Distância antes de Tempo -> ex: "8,5 km • 22 min", "8.5 km (22 min)", "Viagem: 8,5 km - 22 min"
        let kmFirstPattern = #"(\d+(?:[.,]\d+)?)\s*(k[mr]n?|m)\b\s*(?:\(\s*|[•·\-–|]\s*|\s+)(?:⏱️?\s*)?(?:(\d+)\s*h(?:oras?)?\s*)?(\d+)\s*(?:(?:m|rn)in(?:utos?)?\.?)\s*\)?"#

        if let regexB = try? NSRegularExpression(pattern: kmFirstPattern, options: [.caseInsensitive]) {
            let fullNSRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regexB.matches(in: text, options: [], range: fullNSRange) {
                // Evita duplicar trecho que já casou com o Padrão A
                let overlaps = occupiedRanges.contains { NSIntersectionRange($0, match.range).length > 0 }
                if overlaps { continue }

                guard match.numberOfRanges >= 5,
                      let distR = Range(match.range(at: 1), in: text),
                      let unitR = Range(match.range(at: 2), in: text),
                      let minR = Range(match.range(at: 4), in: text) else { continue }

                // Garante que não é "R$ 2,10/km"
                if match.range.location > 0 {
                    let prevStart = max(0, match.range.location - 4)
                    let prevNS = NSRange(location: prevStart, length: match.range.location - prevStart)
                    if let prevR = Range(prevNS, in: text), text[prevR].contains("/") {
                        continue
                    }
                }

                var hours = 0.0
                if match.range(at: 3).location != NSNotFound, let hR = Range(match.range(at: 3), in: text) {
                    hours = Double(text[hR]) ?? 0.0
                }
                guard let rawDist = Double(text[distR].replacingOccurrences(of: ",", with: ".")),
                      let minsPart = Double(text[minR]) else { continue }

                let unit = text[unitR].lowercased()
                let km = (unit == "m") ? (rawDist / 1000.0) : rawDist
                let totalMin = (hours * 60.0) + minsPart
                let addr = extractFollowingAddress(in: text, after: match.range)

                occupiedRanges.append(match.range)
                foundLegs.append(RideLeg(position: match.range.location, minutes: totalMin, kilometers: km, address: addr))
            }
        }

        return foundLegs.sorted { $0.position < $1.position }
    }

    private func extractFollowingAddress(in text: String, after nsRange: NSRange) -> String {
        guard let endIdx = Range(nsRange, in: text)?.upperBound else { return "" }
        let tail = String(text[endIdx...])
        let lines = tail.components(separatedBy: .newlines)

        // Se na própria linha houver texto útil após o trecho (que não seja apenas "de distância" / "de viagem" / "estimada")
        if let sameLine = lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: " •·-–:()")) {
            let cleanedSame = sameLine.replacingOccurrences(
                of: #"^(?:de\s+dist[aâ]ncia|de\s+viagem|estimad[ao]s?)\b\s*"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if isLikelyAddressLine(cleanedSame) {
                return cleanedSame
            }
        }

        // Senão olha a próxima linha não vazia
        for nextLine in lines.dropFirst().prefix(2) {
            let trimmed = nextLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if isLikelyAddressLine(trimmed) {
                return trimmed
            }
        }
        return ""
    }

    private func extractCandidateAddresses(from lines: [String]) -> [String] {
        lines.filter { isLikelyAddressLine($0) }
    }

    private func isLikelyAddressLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 5 else { return false }
        let lower = trimmed.lowercased()
        if lower.contains("r$") || lower.contains("/km") || lower.contains("/hora") { return false }
        if lower == "aceitar" || lower == "uberx" || lower == "comfort" || lower == "black" || lower == "flash" { return false }
        if lower == "exclusivo" || lower == "verificado" || lower.hasPrefix("inclui") { return false }
        if lower.range(of: #"\b\d+\s*min\b"#, options: .regularExpression) != nil { return false }
        return true
    }

    // MARK: - Dinâmica e Nota do Passageiro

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

    private func extractPassengerRatingAndTrips(from lines: [String]) -> (rating: Double?, tripsCount: Int?) {
        let ratingPattern = #"\b([34][.,]\d{1,2}|5[.,]0{1,2})\b(?:\s*\(\s*(\d+)\s*\))?"#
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
}
