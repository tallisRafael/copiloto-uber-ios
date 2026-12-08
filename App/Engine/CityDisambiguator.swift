import Foundation

/// Coordenada geográfica leve (independente de MapKit para permitir testes unitários rápidos em CLI)
struct GeoCoordinate: Equatable {
    let latitude: Double
    let longitude: Double

    /// Distância em linha reta (fórmula de Haversine) em quilômetros
    func distanceKm(to other: GeoCoordinate) -> Double {
        let earthRadiusKm = 6371.0
        let dLat = (other.latitude - latitude) * .pi / 180.0
        let dLon = (other.longitude - longitude) * .pi / 180.0
        let lat1 = latitude * .pi / 180.0
        let lat2 = other.latitude * .pi / 180.0

        let a = sin(dLat / 2) * sin(dLat / 2)
            + sin(dLon / 2) * sin(dLon / 2) * cos(lat1) * cos(lat2)
        let c = 2 * atan2(sqrt(a), sqrt(max(0.0, 1.0 - a)))
        return earthRadiusKm * c
    }
}

/// Candidato geocodificado em uma das cidades (Principal = Maringá, Secundária = Sarandi)
struct CityCandidate<Payload> {
    let coordinate: GeoCoordinate
    let isPrimaryCity: Bool
    let payload: Payload
}

/// Resolve ruas com nomes repetidos entre a Cidade Principal (Maringá) e a Secundária (Sarandi)
/// cruzando o GPS atual do motorista, os KM de busca e os KM de viagem do card da Uber.
enum CityDisambiguator {

    /// Fator médio de conversão de linha reta para malha viária urbana (Maringá / Sarandi ≈ 1.28x)
    private static let roadFactorTrip: Double = 1.28
    private static let roadFactorPickup: Double = 1.25

    /// Vantagem leve (em km equivalentes de erro) para a Cidade Principal (Maringá) em caso de empate
    private static let secondaryCityTieBreakPenaltyKm: Double = 0.45

    /// Verifica se o texto do endereço menciona explicitamente uma cidade específica (ignorando nomes de avenidas como "Av. Maringá" em Sarandi!)
    static func explicitCityMentioned(in address: String, primaryCity: String, secondaryCity: String) -> String? {
        // Remove logradouros que levam nome de cidade (ex: "Av. Maringá", "Avenida Maringá", "Rua Sarandi")
        let streetStripped = address.replacingOccurrences(
            of: #"\b(?:av\.?|avenida|rua|r\.|rod\.?|rodovia|estrada|travessa|praça|praca)\s+(?:maring[aá]|sarandi)\b"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )

        let normText = normalizeCityToken(streetStripped)
        let priBase = extractCityBaseName(primaryCity)
        let secBase = extractCityBaseName(secondaryCity)

        if !secBase.isEmpty && normText.contains(secBase) {
            return secondaryCity
        }
        if !priBase.isEmpty && normText.contains(priBase) {
            return primaryCity
        }
        return nil
    }

    /// Escolhe o melhor par (Embarque, Destino) entre os candidatos de Maringá (principal) e Sarandi (secundária).
    static func selectBestPair<T>(
        pickups: [CityCandidate<T>],
        dropoffs: [CityCandidate<T>],
        driverCoordinate: GeoCoordinate?,
        expectedPickupKm: Double,
        expectedTripKm: Double
    ) -> (pickup: CityCandidate<T>, dropoff: CityCandidate<T>)? {
        guard !pickups.isEmpty, !dropoffs.isEmpty else { return nil }

        var bestPair: (CityCandidate<T>, CityCandidate<T>)?
        var bestScore = Double.greatestFiniteMagnitude

        for p in pickups {
            let pickupError: Double
            if let driver = driverCoordinate {
                let estPickupKm = driver.distanceKm(to: p.coordinate) * roadFactorPickup
                // Peso 1.6x no GPS porque a posição real do carro crava em qual cidade o motorista está
                pickupError = abs(estPickupKm - expectedPickupKm) * 1.6
            } else {
                pickupError = 0.0
            }

            for d in dropoffs {
                let estTripKm = p.coordinate.distanceKm(to: d.coordinate) * roadFactorTrip
                let tripError = abs(estTripKm - expectedTripKm)

                var penalty = 0.0
                if !p.isPrimaryCity { penalty += secondaryCityTieBreakPenaltyKm }
                if !d.isPrimaryCity { penalty += secondaryCityTieBreakPenaltyKm }

                let totalScore = pickupError + tripError + penalty
                if totalScore < bestScore {
                    bestScore = totalScore
                    bestPair = (p, d)
                }
            }
        }

        return bestPair
    }

    private static func extractCityBaseName(_ cityWithState: String) -> String {
        let firstPart = cityWithState.components(separatedBy: ",").first ?? cityWithState
        let cleaned = firstPart.components(separatedBy: "-").first ?? firstPart
        return normalizeCityToken(cleaned)
    }

    private static func normalizeCityToken(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
