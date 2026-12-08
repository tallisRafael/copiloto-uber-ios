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

/// Serviço nativo que consulta o Apple Maps (`MKLocalSearch` + `MKDirections`) em segundo plano
/// com âncora regional padrão em Maringá - PR e trava contra ruas homônimas em outras cidades.
final class TrafficMapService: NSObject, CLLocationManagerDelegate {

    static let shared = TrafficMapService()

    /// Coordenada central de Maringá - PR (usada como âncora padrão quando o GPS não está ativo)
    private static let maringaCoordinate = CLLocationCoordinate2D(latitude: -23.420999, longitude: -51.933056)

    private let locationManager = CLLocationManager()
    private var currentLocation: CLLocation?
    private var currentTask: Task<Void, Never>?
    private let mapItemCache = NSCache<NSString, MKMapItem>()

    private override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
        locationManager.distanceFilter = 500
        mapItemCache.countLimit = 120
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
    /// entre o endereço de embarque e o endereço de destino extraídos pelo OCR.
    func verifyRouteTraffic(
        for ride: RideData,
        cityContext: String,
        completion: @escaping (MapTrafficVerification?) -> Void
    ) {
        cancelPendingCheck()
        requestLocationAnchorIfNeeded()

        let effectiveCity = cityContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Maringá, PR"
            : cityContext

        let pickupQuery = enrichAddress(ride.enderecoBusca, withCity: effectiveCity)
        let dropoffQuery = enrichAddress(ride.enderecoDestino, withCity: effectiveCity)

        guard !pickupQuery.isEmpty, !dropoffQuery.isEmpty else {
            completion(nil)
            return
        }

        let anchorCoord = currentLocation?.coordinate ?? Self.maringaCoordinate

        currentTask = Task {
            do {
                async let pickupTask = searchMapItem(query: pickupQuery, anchor: anchorCoord)
                async let dropoffTask = searchMapItem(query: dropoffQuery, anchor: anchorCoord)

                let (pickupItem, dropoffItem) = try await (pickupTask, dropoffTask)

                guard let validPickup = pickupItem,
                      let validDropoff = dropoffItem,
                      !Task.isCancelled else {
                    await MainActor.run { completion(nil) }
                    return
                }

                let request = MKDirections.Request()
                request.source = validPickup
                request.destination = validDropoff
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

                // TRAVA DE SANIDADE: Se a distância devolvida pelo Maps for completamente incompatível
                // com a distância do card da Uber (ex: achou uma rua com o mesmo nome em outra cidade), descarta!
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

    private func enrichAddress(_ address: String, withCity city: String) -> String {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else { return "" }
        guard !trimmedCity.isEmpty else { return trimmedAddress }

        // Se o endereço já menciona Maringá, Sarandi, Marialva, Paiçandu, Iguatemi ou Floriano, não duplica cidade
        let knownCities = ["maringá", "maringa", "sarandi", "marialva", "paiçandu", "paicandu", "iguatemi", "floriano"]
        let lowerAddr = trimmedAddress.lowercased()
        if knownCities.contains(where: { lowerAddr.contains($0) }) || trimmedAddress.localizedCaseInsensitiveContains(trimmedCity) {
            return trimmedAddress
        }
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
            latitudinalMeters: 35_000,
            longitudinalMeters: 35_000
        )

        let search = MKLocalSearch(request: searchRequest)
        let response = try await search.start()
        let anchorLoc = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)

        // Só aceita resultados dentro de um raio máximo de 65 km da região de Maringá / motorista
        if let nearbyItem = response.mapItems.first(where: { item in
            guard let loc = item.placemark.location else { return false }
            return loc.distance(from: anchorLoc) <= 65_000
        }) {
            mapItemCache.setObject(nearbyItem, forKey: cacheKey)
            return nearbyItem
        }
        return nil
    }
}
