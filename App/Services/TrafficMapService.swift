import Foundation
import MapKit
import CoreLocation

/// Resultado da verificação de trânsito e tempo real no Apple Maps (MapKit)
struct MapTrafficVerification: Equatable {
    /// Tempo total estimado pelo Apple Maps em minutos (busca + viagem com trânsito de agora)
    let appleMapsTotalMinutes: Double
    /// Distância total estimada pelo Apple Maps em km
    let appleMapsTotalKm: Double
    /// Diferença em minutos entre o Apple Maps e o tempo informado pela Uber (positivo = Maps diz que demora mais)
    let minutesDifferenceFromUber: Double

    /// Indica se o Apple Maps detectou trânsito significativamente pior do que a Uber informou (+4 min ou mais)
    var hasHiddenTrafficTrap: Bool {
        minutesDifferenceFromUber >= 4.0
    }
}

/// Serviço nativo que consulta o Apple Maps (`MKLocalSearch` + `MKDirections`) em segundo plano.
/// Busca simultaneamente na Cidade Principal (Maringá) e na Cidade Secundária (Sarandi),
/// resolvendo ruas com nomes repetidos pelo GPS do carro + distâncias do card da Uber.
final class TrafficMapService: NSObject, CLLocationManagerDelegate {

    static let shared = TrafficMapService()

    /// Coordenadas centrais de Maringá (principal) e Sarandi (secundária)
    private static let maringaCoordinate = CLLocationCoordinate2D(latitude: -23.420999, longitude: -51.933056)
    private static let sarandiCoordinate = CLLocationCoordinate2D(latitude: -23.444118, longitude: -51.876015)

    private let locationManager = CLLocationManager()
    private var currentLocation: CLLocation?
    private var currentTask: Task<Void, Never>?
    private let mapItemCache = NSCache<NSString, MKMapItem>()

    private override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.distanceFilter = 250
        mapItemCache.countLimit = 160
    }

    func requestLocationAnchorIfNeeded() {
        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            locationManager.startUpdatingLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        currentLocation = locations.last
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    func cancelPendingCheck() {
        currentTask?.cancel()
        currentTask = nil
    }

    /// Consulta no Apple Maps o tempo real de deslocamento com trânsito (`departureDate = Date()`)
    /// testando tanto a Cidade Principal (Maringá) quanto a Secundária (Sarandi) para ruas homônimas.
    func verifyRouteTraffic(
        for ride: RideData,
        primaryCity: String,
        secondaryCity: String = "Sarandi, PR",
        completion: @escaping (MapTrafficVerification?) -> Void
    ) {
        cancelPendingCheck()
        requestLocationAnchorIfNeeded()

        let rawPickup = ride.enderecoBusca.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDropoff = ride.enderecoDestino.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPickup.isEmpty, !rawDropoff.isEmpty else {
            completion(nil)
            return
        }

        let priCity = primaryCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Maringá, PR" : primaryCity.trimmingCharacters(in: .whitespacesAndNewlines)
        let secCity = secondaryCity.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDistinctSecondary = !secCity.isEmpty && (secCity.caseInsensitiveCompare(priCity) != .orderedSame)

        let driverGeo: GeoCoordinate? = currentLocation.map {
            GeoCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
        }
        let primaryAnchor = currentLocation?.coordinate ?? Self.maringaCoordinate
        let secondaryAnchor = secCity.lowercased().contains("sarandi") ? Self.sarandiCoordinate : primaryAnchor

        currentTask = Task {
            do {
                // Dispara as buscas de Embarque e Destino nas duas cidades EM PARALELO (~0,35s total)
                async let pickupCandidatesTask = resolveCandidates(
                    for: rawPickup,
                    primaryCity: priCity,
                    secondaryCity: hasDistinctSecondary ? secCity : nil,
                    primaryAnchor: primaryAnchor,
                    secondaryAnchor: secondaryAnchor
                )
                async let dropoffCandidatesTask = resolveCandidates(
                    for: rawDropoff,
                    primaryCity: priCity,
                    secondaryCity: hasDistinctSecondary ? secCity : nil,
                    primaryAnchor: primaryAnchor,
                    secondaryAnchor: secondaryAnchor
                )

                let (pickupCandidates, dropoffCandidates) = await (pickupCandidatesTask, dropoffCandidatesTask)

                guard !Task.isCancelled,
                      let bestPair = CityDisambiguator.selectBestPair(
                          pickups: pickupCandidates,
                          dropoffs: dropoffCandidates,
                          driverCoordinate: driverGeo,
                          expectedPickupKm: ride.kmBusca,
                          expectedTripKm: ride.kmViagem
                      ) else {
                    await MainActor.run { completion(nil) }
                    return
                }

                let request = MKDirections.Request()
                request.source = bestPair.pickup.payload
                request.destination = bestPair.dropoff.payload
                request.transportType = .automobile
                request.departureDate = Date()

                let directions = MKDirections(request: request)
                let response = try await directions.calculate()

                guard !Task.isCancelled, let primaryRoute = response.routes.first else {
                    await MainActor.run { completion(nil) }
                    return
                }

                let mapsTripMinutes = primaryRoute.expectedTravelTime / 60.0
                let mapsTripKm = primaryRoute.distance / 1000.0

                // Trava de sanidade: descarta se a distância devolvida pelo Maps não condiz com a viagem do card
                let maxPlausibleKm = max(ride.kmViagem * 2.2, ride.kmViagem + 8.0)
                let minPlausibleKm = ride.kmViagem * 0.35
                guard mapsTripKm <= maxPlausibleKm, mapsTripKm >= minPlausibleKm else {
                    await MainActor.run { completion(nil) }
                    return
                }

                let totalMapsMinutes = max(1.0, ride.tempoBuscaMin + mapsTripMinutes)
                let totalMapsKm = ride.kmBusca + mapsTripKm
                let diffMinutes = totalMapsMinutes - ride.tempoTotalMin

                let verification = MapTrafficVerification(
                    appleMapsTotalMinutes: totalMapsMinutes,
                    appleMapsTotalKm: totalMapsKm,
                    minutesDifferenceFromUber: diffMinutes
                )

                await MainActor.run {
                    completion(verification)
                }
            } catch {
                await MainActor.run {
                    completion(nil)
                }
            }
        }
    }

    // MARK: - Busca Paralela em Cidade Principal + Secundária

    private func resolveCandidates(
        for rawAddress: String,
        primaryCity: String,
        secondaryCity: String?,
        primaryAnchor: CLLocationCoordinate2D,
        secondaryAnchor: CLLocationCoordinate2D
    ) async -> [CityCandidate<MKMapItem>] {
        // Se o card da Uber já trouxe o nome explícito da cidade (sem ser "Av. Maringá"), busca apenas nela
        if let secCity = secondaryCity,
           let explicitCity = CityDisambiguator.explicitCityMentioned(in: rawAddress, primaryCity: primaryCity, secondaryCity: secCity) {
            let isPri = (explicitCity == primaryCity)
            let anchor = isPri ? primaryAnchor : secondaryAnchor
            let query = enrichAddress(rawAddress, targetCity: explicitCity)
            if let item = try? await searchMapItem(query: query, anchor: anchor),
               let loc = item.placemark.location {
                return [CityCandidate(
                    coordinate: GeoCoordinate(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude),
                    isPrimaryCity: isPri,
                    payload: item
                )]
            }
        }

        // Caso contrário (rua sem cidade explícita, potencialmente repetida em Maringá e Sarandi), busca nas DUAS em paralelo!
        let priQuery = enrichAddress(rawAddress, targetCity: primaryCity)
        async let priItemTask: MKMapItem? = try? searchMapItem(query: priQuery, anchor: primaryAnchor)

        var secItem: MKMapItem? = nil
        if let secCity = secondaryCity {
            let secQuery = enrichAddress(rawAddress, targetCity: secCity)
            async let secItemTask: MKMapItem? = try? searchMapItem(query: secQuery, anchor: secondaryAnchor)
            let (pRes, sRes) = await (priItemTask, secItemTask)
            return buildCandidateList(primaryItem: pRes, secondaryItem: sRes)
        } else {
            let pRes = await priItemTask
            return buildCandidateList(primaryItem: pRes, secondaryItem: secItem)
        }
    }

    private func buildCandidateList(primaryItem: MKMapItem?, secondaryItem: MKMapItem?) -> [CityCandidate<MKMapItem>] {
        var list: [CityCandidate<MKMapItem>] = []
        if let pItem = primaryItem, let pLoc = pItem.placemark.location {
            list.append(CityCandidate(
                coordinate: GeoCoordinate(latitude: pLoc.coordinate.latitude, longitude: pLoc.coordinate.longitude),
                isPrimaryCity: true,
                payload: pItem
            ))
        }
        if let sItem = secondaryItem, let sLoc = sItem.placemark.location {
            let sCoord = GeoCoordinate(latitude: sLoc.coordinate.latitude, longitude: sLoc.coordinate.longitude)
            // Evita duplicar se o Apple Maps devolveu exatamente o mesmo ponto físico nas duas buscas
            let isDuplicatePoint = list.contains { $0.coordinate.distanceKm(to: sCoord) < 0.15 }
            if !isDuplicatePoint {
                list.append(CityCandidate(
                    coordinate: sCoord,
                    isPrimaryCity: false,
                    payload: sItem
                ))
            }
        }
        return list
    }

    private func enrichAddress(_ address: String, targetCity: String) -> String {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCity = targetCity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else { return "" }
        guard !trimmedCity.isEmpty else { return trimmedAddress }
        return "\(trimmedAddress), \(trimmedCity)"
    }

    private func searchMapItem(query: String, anchor: CLLocationCoordinate2D) async throws -> MKMapItem? {
        let cacheKey = query.lowercased() as NSString
        if let cachedItem = mapItemCache.object(forKey: cacheKey) {
            return cachedItem
        }

        let searchRequest = MKLocalSearch.Request()
        searchRequest.naturalLanguageQuery = query
        searchRequest.region = MKCoordinateRegion(
            center: anchor,
            latitudinalMeters: 25_000,
            longitudinalMeters: 25_000
        )

        let search = MKLocalSearch(request: searchRequest)
        let response = try await search.start()
        let anchorLoc = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)

        // Só aceita resultados dentro de um raio máximo de 45 km da região de Maringá / Sarandi
        if let nearbyItem = response.mapItems.first(where: { item in
            guard let loc = item.placemark.location else { return false }
            return loc.distance(from: anchorLoc) <= 45_000
        }) {
            mapItemCache.setObject(nearbyItem, forKey: cacheKey)
            return nearbyItem
        }
        return nil
    }
}
