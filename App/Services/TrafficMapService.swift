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
/// para validar se a Uber está subestimando o tempo real da corrida no trânsito atual.
/// Não exige chave de API externa: usa o MapKit oficial embutido no iOS.
final class TrafficMapService: NSObject, CLLocationManagerDelegate {

    static let shared = TrafficMapService()

    private let locationManager = CLLocationManager()
    private var currentLocation: CLLocation?
    private var currentTask: Task<Void, Never>?
    private let mapItemCache = NSCache<NSString, MKMapItem>()

    private override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        mapItemCache.countLimit = 120
    }

    func requestLocationAnchorIfNeeded() {
        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            locationManager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        currentLocation = locations.last
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Sem GPS ativo, usa o texto da cidade padrão configurada pelo motorista (se preenchida)
    }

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

        let pickupQuery = enrichAddress(ride.enderecoBusca, withCity: cityContext)
        let dropoffQuery = enrichAddress(ride.enderecoDestino, withCity: cityContext)

        guard !pickupQuery.isEmpty, !dropoffQuery.isEmpty else {
            completion(nil)
            return
        }

        currentTask = Task {
            do {
                async let pickupTask = searchMapItem(query: pickupQuery)
                async let dropoffTask = searchMapItem(query: dropoffQuery)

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

        if trimmedAddress.localizedCaseInsensitiveContains(trimmedCity) {
            return trimmedAddress
        }
        return "\(trimmedAddress), \(trimmedCity)"
    }

    private func searchMapItem(query: String) async throws -> MKMapItem? {
        let cacheKey = query.lowercased() as NSString
        if let cachedItem = mapItemCache.object(forKey: cacheKey) {
            return cachedItem
        }

        let searchRequest = MKLocalSearch.Request()
        searchRequest.naturalLanguageQuery = query

        if let anchor = currentLocation?.coordinate {
            searchRequest.region = MKCoordinateRegion(
                center: anchor,
                latitudinalMeters: 50_000,
                longitudinalMeters: 50_000
            )
        }

        let search = MKLocalSearch(request: searchRequest)
        let response = try await search.start()
        if let firstItem = response.mapItems.first {
            mapItemCache.setObject(firstItem, forKey: cacheKey)
            return firstItem
        }
        return nil
    }
}
