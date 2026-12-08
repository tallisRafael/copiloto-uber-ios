import Foundation

/// Extrai os dados reais do card da Uber a partir do texto lido pelo OCR (Vision).
/// Compatível com todos os layouts da Uber Driver no Brasil:
/// - Clássico: "4 min (1,2 km)" / "Viagem de 15 min (7,8 km)"
/// - Novo / Radar: "8,5 km • 22 min" / "4 min até você • 1,2 km"
/// - Separado em blocos ou com centavos espaçados na fonte Uber Move ("R$ 14, 90" / "$ 14,90" / "14,90" isolado).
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
        guard let valorTotal = extractRidePrice(from: cleanedLines, fullText: sanitizedText) else {
            return nil
        }

        // 4. Extrai trechos de deslocamento (suporta "min -> km", "km -> min" e pareamento de linhas separadas)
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

    // MARK: - Extração Segura e Multilinha do Preço da Corrida

    private func extractRidePrice(from lines: [String], fullText: String) -> Double? {
        // 1ª PRIORIDADE (MULTILINHA — IGUAL AO 12c035d QUE FUNCIONAVA NO IPHONE!):
        // No card da Uber, o Vision frequentemente coloca "R$" numa linha e "12,91" na linha de baixo ("R$\n12,91")!
        // Rodar apenas linha-a-linha falhava quando o "R$" vinha separado por quebra de linha.
        let multilinePricePattern = #"(?<![\+\w])(?:R\s*[\$S5]|\$)\s*[\r\n]*\s*(\d{1,4}(?:\s*[.,]\s*\d{2}|\s+\d{2}))(?!\s*(?:\/|por\s+)\s*(?:k[mr]n?|h))"#
        if let multiRegex = try? NSRegularExpression(pattern: multilinePricePattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(fullText.startIndex..<fullText.endIndex, in: fullText)
            for match in multiRegex.matches(in: fullText, options: [], range: nsRange) {
                guard match.numberOfRanges > 1,
                      let fullR = Range(match.range(at: 0), in: fullText),
                      let valR = Range(match.range(at: 1), in: fullText) else { continue }

                // Garante que na mesma linha antes do valor não existe "+" de bônus dinâmico (ex: "+ R$ 3,50" ou "Inclui +R$")
                let lineStart = fullText[..<fullR.lowerBound].lastIndex(of: "\n").map { fullText.index(after: $0) } ?? fullText.startIndex
                let sameLinePrefix = fullText[lineStart..<fullR.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
                if sameLinePrefix.contains("+") || sameLinePrefix.hasSuffix("inclui") {
                    continue
                }

                if let parsed = parseNormalizedPrice(String(fullText[valR])) {
                    return parsed
                }
            }
        }

        // 2ª PRIORIDADE: Caso um badge lateral (ex: "R$\nExclusivo\n12,91") entre entre o "R$" e o número,
        // ou o Vision não leia o "R$" pequeno e sobre o preço decimal isolado ("12,91") antes dos trechos!
        let rateSuffixPattern = #"^\s*(?:\/|por\s+)\s*(?:k[mr]n?|h(?:ora)?)"#
        if let standaloneRegex = try? NSRegularExpression(pattern: #"^\s*(\d{1,3})\s*[.,]\s*(\d{2})\s*$"#) {
            let hasCurrencyOrUberCue = fullText.contains("R$") || fullText.contains("RS") || fullText.contains("$")
                || fullText.lowercased().contains("aceitar") || fullText.lowercased().contains("uber")
                || fullText.lowercased().contains("exclusivo") || fullText.lowercased().contains("verificado")

            if hasCurrencyOrUberCue {
                for (idx, line) in lines.enumerated() {
                    let nextLine = (idx + 1 < lines.count) ? lines[idx + 1] : ""
                    if nextLine.range(of: rateSuffixPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                        continue
                    }
                    let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
                    if let m = standaloneRegex.firstMatch(in: line, options: [], range: nsRange),
                       let r1 = Range(m.range(at: 1), in: line),
                       let r2 = Range(m.range(at: 2), in: line),
                       let val = Double("\(line[r1]).\(line[r2])"),
                       val > 5.05, val <= 1500.0 {
                        return val
                    }
                }
            }
        }

        // 3ª PRIORIDADE: Valor inteiro precedido explicitamente por R$ (ex: "R$ 15")
        if let intPriceRegex = try? NSRegularExpression(pattern: #"(?<!\+)(?:R\s*[\$S5])\s*[\r\n]*\s*(\d{1,4})\b(?!\s*(?:[.,]\d|\/|k[mr]n?|h|min))"# , options: [.caseInsensitive]) {
            let nsRange = NSRange(fullText.startIndex..<fullText.endIndex, in: fullText)
            if let m = intPriceRegex.firstMatch(in: fullText, options: [], range: nsRange),
               let r1 = Range(m.range(at: 1), in: fullText),
               let val = Double(fullText[r1]),
               val >= 5.0, val <= 1500.0 {
                return val
            }
        }

        return nil
    }

    private func parseNormalizedPrice(_ raw: String) -> Double? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.replacingOccurrences(of: #"\s*[.,]\s*"#, with: ".", options: .regularExpression)
        if let spaceRegex = try? NSRegularExpression(pattern: #"^(\d{1,4})\s+(\d{2})$"#) {
            let r = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = spaceRegex.stringByReplacingMatches(in: cleaned, options: [], range: r, withTemplate: "$1.$2")
        }
        guard let val = Double(cleaned), val >= 4.5, val <= 1500.0 else { return nil }
        return val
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

        // Padrão A: Tempo antes de Distância (suporta quebra de linha antes de "(0,4 km)" gerada pelo Vision!)
        // Aceita: "4 min (1,2 km)", "4 min\n(1,2 km)", "4 min até você\n(1,2 km)", "15 min de viagem • 7,8 km", "3 min (850 m)"
        let minFirstPattern = #"(?:(\d+)\s*h(?:oras?)?\s*)?(\d+)\s*(?:(?:m|rn)in(?:utos?)?\.?)(?:[^\d\r\n]{0,28}?)\s*(?:[\(\[•·\-–|]\s*)?(\d+(?:[.,]\d+)?)\s*(k[mr]n?|m)\b\s*[\)\]]?"#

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

        // Padrão B: Distância antes de Tempo (suporta quebra de linha antes de "(22 min)" gerada pelo Vision!)
        // Aceita: "8,5 km • 22 min", "8,5 km\n(22 min)", "1,2 km de distância (4 min)", "8.5 km • Viagem de 22 min"
        let kmFirstPattern = #"(\d+(?:[.,]\d+)?)\s*(k[mr]n?|m)\b(?:[^\d\r\n\/]{0,28}?)\s*(?:[\(\[•·\-–|]\s*)?(?:⏱️?\s*)?(?:(\d+)\s*h(?:oras?)?\s*)?(\d+)\s*(?:(?:m|rn)in(?:utos?)?\.?)\s*[\)\]]?"#

        if let regexB = try? NSRegularExpression(pattern: kmFirstPattern, options: [.caseInsensitive]) {
            let fullNSRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regexB.matches(in: text, options: [], range: fullNSRange) {
                let overlaps = occupiedRanges.contains { NSIntersectionRange($0, match.range).length > 0 }
                if overlaps { continue }

                guard match.numberOfRanges >= 5,
                      let distR = Range(match.range(at: 1), in: text),
                      let unitR = Range(match.range(at: 2), in: text),
                      let minR = Range(match.range(at: 4), in: text) else { continue }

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

        let sorted = foundLegs.sorted { $0.position < $1.position }
        if sorted.count >= 2 {
            return sorted
        }

        // Padrão C (Fallback para quando o OCR quebra tempo e distância em blocos separados ou o embarque só mostra km):
        let paired = extractSeparatedTimeAndDistanceLegs(from: text)
        if paired.count >= 2 {
            return paired
        }

        // Se encontrou 1 trecho completo (viagem) + 1 distância avulsa de embarque ("A 1,2 km de você")
        if sorted.count == 1, let extraKm = extractStandaloneDistanceBeforeOrAfter(in: text, excluding: occupiedRanges) {
            let estimatedMin = max(1.0, (extraKm.km * 2.2).rounded())
            let extraLeg = RideLeg(position: extraKm.position, minutes: estimatedMin, kilometers: extraKm.km, address: "")
            return [sorted[0], extraLeg].sorted { $0.position < $1.position }
        }

        return sorted
    }

    private func extractSeparatedTimeAndDistanceLegs(from text: String) -> [RideLeg] {
        guard let timeRegex = try? NSRegularExpression(pattern: #"(?:(\d+)\s*h(?:oras?)?\s*)?(\d+)\s*(?:(?:m|rn)in(?:utos?)?\.?)\b"#, options: [.caseInsensitive]),
              let distRegex = try? NSRegularExpression(pattern: #"(?<!\/)\b(\d+(?:[.,]\d+)?)\s*(k[mr]n?|m)\b"#, options: [.caseInsensitive]) else {
            return []
        }

        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let timeMatches = timeRegex.matches(in: text, options: [], range: nsRange)
        let distMatches = distRegex.matches(in: text, options: [], range: nsRange).filter { m in
            if m.range.location > 0 {
                let prevStart = max(0, m.range.location - 4)
                let prevNS = NSRange(location: prevStart, length: m.range.location - prevStart)
                if let prevR = Range(prevNS, in: text), text[prevR].contains("/") { return false }
            }
            return true
        }

        guard timeMatches.count >= 2, distMatches.count >= 2 else { return [] }

        var result: [RideLeg] = []
        for i in 0..<2 {
            let tm = timeMatches[i]
            let dm = distMatches[i]
            var hours = 0.0
            if tm.range(at: 1).location != NSNotFound, let hR = Range(tm.range(at: 1), in: text) {
                hours = Double(text[hR]) ?? 0.0
            }
            guard let minR = Range(tm.range(at: 2), in: text),
                  let mins = Double(text[minR]),
                  let dR = Range(dm.range(at: 1), in: text),
                  let uR = Range(dm.range(at: 2), in: text),
                  let rawDist = Double(text[dR].replacingOccurrences(of: ",", with: ".")) else {
                return []
            }
            let unit = text[uR].lowercased()
            let km = (unit == "m") ? (rawDist / 1000.0) : rawDist
            let anchorRange = (dm.range.location > tm.range.location) ? dm.range : tm.range
            let addr = extractFollowingAddress(in: text, after: anchorRange)
            result.append(RideLeg(position: min(tm.range.location, dm.range.location), minutes: (hours * 60.0) + mins, kilometers: km, address: addr))
        }
        return result
    }

    private func extractStandaloneDistanceBeforeOrAfter(in text: String, excluding occupied: [NSRange]) -> (position: Int, km: Double)? {
        guard let distRegex = try? NSRegularExpression(pattern: #"\b(\d+(?:[.,]\d+)?)\s*(k[mr]n?|m)\b"#, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for m in distRegex.matches(in: text, options: [], range: nsRange) {
            if occupied.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
            if m.range.location > 0 {
                let prevStart = max(0, m.range.location - 4)
                let prevNS = NSRange(location: prevStart, length: m.range.location - prevStart)
                if let prevR = Range(prevNS, in: text), text[prevR].contains("/") { continue }
            }
            guard let dR = Range(m.range(at: 1), in: text),
                  let uR = Range(m.range(at: 2), in: text),
                  let rawDist = Double(text[dR].replacingOccurrences(of: ",", with: ".")) else { continue }
            let km = (text[uR].lowercased() == "m") ? (rawDist / 1000.0) : rawDist
            if km > 0.05 && km <= 40.0 {
                return (m.range.location, km)
            }
        }
        return nil
    }

    private func extractFollowingAddress(in text: String, after nsRange: NSRange) -> String {
        guard let endIdx = Range(nsRange, in: text)?.upperBound else { return "" }
        let tail = String(text[endIdx...])
        let lines = tail.components(separatedBy: .newlines)

        if let sameLine = lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: " •·-–:()")) {
            let cleanedSame = sameLine.replacingOccurrences(
                of: #"^(?:de\s+dist[aâ]ncia|de\s+viagem|estimad[ao]s?|at[eé]\s+voc[eê]|at[eé]\s+o\s+local)\b\s*"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if isLikelyAddressLine(cleanedSame) {
                return cleanedSame
            }
        }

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
