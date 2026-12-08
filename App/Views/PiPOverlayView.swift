import SwiftUI
import AVKit
import ReplayKit
import UIKit

/// UIView que avisa o `PiPManager` assim que entra na `UIWindow` do iPhone.
final class LayerContainerUIView: UIView {
    var displayLayer: AVSampleBufferDisplayLayer?
    var onMovedToWindow: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        displayLayer?.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onMovedToWindow?()
        }
    }
}

/// Hospeda a `AVSampleBufferDisplayLayer` para ancorar o Picture-in-Picture.
struct SampleBufferLayerHostView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer
    let onAttached: () -> Void

    func makeUIView(context: Context) -> LayerContainerUIView {
        let view = LayerContainerUIView()
        view.backgroundColor = .clear
        displayLayer.frame = CGRect(x: 0, y: 0, width: 400, height: 200)
        displayLayer.videoGravity = .resizeAspectFill
        view.displayLayer = displayLayer
        view.onMovedToWindow = onAttached
        view.layer.addSublayer(displayLayer)
        return view
    }

    func updateUIView(_ uiView: LayerContainerUIView, context: Context) {
        displayLayer.frame = uiView.bounds
    }
}

/// Visor visual do Semáforo (3 caixas lado a lado no padrão GigU: R$/KM | R$/HORA | LUCRO LÍQ.)
struct PiPOverlayView: View {
    @ObservedObject var viewModel: RideAssistantViewModel

    var body: some View {
        let verdict = viewModel.currentVerdict
        let statusColor = verdict.backgroundColor

        ZStack {
            Color(red: 0.07, green: 0.09, blue: 0.12)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Topo: Semáforo + Título + Badge
                HStack(spacing: 8) {
                    Text(verdict.title)
                        .font(.system(size: 17, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)

                    Spacer(minLength: 4)

                    if let dyn = verdict.dynamicBadge, verdict.status != .waiting {
                        Text("⚡\(dyn)")
                            .font(.system(size: 11, weight: .black, design: .rounded))
                            .foregroundColor(.yellow)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.45))
                            .cornerRadius(6)
                    }

                    if let badge = verdict.passengerBadge {
                        Text(badge)
                            .font(.system(size: 13, weight: .black, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.38))
                            .cornerRadius(6)
                    } else {
                        Text(viewModel.settings.usarAppleMaps ? "🗺️ MAPS ON" : "MAPS OFF")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.35))
                            .cornerRadius(6)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(statusColor)

                // Centro: 3 Caixas Grandes
                if verdict.status == .waiting {
                    HStack(spacing: 10) {
                        metricBox(
                            title: "CUSTO / KM",
                            value: "R$ \(formatBRL(viewModel.settings.custoPorKm))",
                            subtitle: "seu veículo",
                            accentColor: .orange
                        )
                        metricBox(
                            title: "META VERDE",
                            value: "R$ \(formatBRL(viewModel.settings.metaKmVerde))",
                            subtitle: "R$ \(Int(viewModel.settings.metaHoraVerde))/h",
                            accentColor: .cyan
                        )
                        metricBox(
                            title: "HOJE LÍQ.",
                            value: "R$ \(Int(viewModel.totalLucroLiquidoAceito))",
                            subtitle: "Meta R$ \(Int(viewModel.settings.routine.metaLucroDiaria))",
                            accentColor: .green
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(maxHeight: .infinity)
                } else {
                    HStack(spacing: 10) {
                        metricBox(
                            title: "R$ / KM",
                            value: verdict.ganhoPorKmText,
                            subtitle: "Líq \(verdict.lucroPorKmText)",
                            accentColor: statusColor
                        )
                        metricBox(
                            title: "R$ / HORA",
                            value: verdict.ganhoPorHoraText,
                            subtitle: "Líq \(verdict.lucroPorHoraText)",
                            accentColor: statusColor
                        )
                        metricBox(
                            title: "LUCRO LÍQ.",
                            value: verdict.lucroLiquidoText,
                            subtitle: "Bruto \(verdict.valorBrutoText)",
                            accentColor: verdict.lucroLiquidoText.hasPrefix("-") ? .red : statusColor
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(maxHeight: .infinity)
                }

                // Rodapé: Tempo/Distância/Busca + Destino
                HStack(spacing: 8) {
                    Text(verdict.tempoEDistanciaText)
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Spacer(minLength: 4)

                    Text(verdict.destinoText)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(.cyan)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.black.opacity(0.55))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(statusColor, lineWidth: 5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metricBox(title: String, value: String, subtitle: String, accentColor: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .black, design: .rounded))
                .foregroundColor(.white.opacity(0.75))
                .lineLimit(1)

            Text(value)
                .font(.system(size: 22, weight: .black, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            Text(subtitle)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundColor(.white.opacity(0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(accentColor.opacity(0.22))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(accentColor.opacity(0.85), lineWidth: 2)
        )
    }

    private func formatBRL(_ v: Double) -> String {
        String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",")
    }
}

/// Container UIKit que dispara o `RPSystemBroadcastPickerView` usando o Bundle ID dinâmico do Sideloadly.
final class BroadcastButtonContainerView: UIView {
    private let picker = RPSystemBroadcastPickerView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear

        picker.preferredExtension = SharedConstants.broadcastExtensionBundleIdentifier
        picker.showsMicrophoneButton = false
        picker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(picker)

        NSLayoutConstraint.activate([
            picker.centerXAnchor.constraint(equalTo: centerXAnchor),
            picker.centerYAnchor.constraint(equalTo: centerYAnchor),
            picker.widthAnchor.constraint(equalToConstant: 44),
            picker.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func triggerPicker() {
        picker.preferredExtension = SharedConstants.broadcastExtensionBundleIdentifier
        for subview in picker.subviews {
            if let button = subview as? UIButton {
                button.sendActions(for: .touchUpInside)
                button.sendActions(for: .allTouchEvents)
                break
            }
        }
    }
}

struct BroadcastPickerRepresentable: UIViewRepresentable {
    let triggerId: Int

    func makeUIView(context: Context) -> BroadcastButtonContainerView {
        BroadcastButtonContainerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    }

    func updateUIView(_ uiView: BroadcastButtonContainerView, context: Context) {
        if context.coordinator.lastTriggerId != triggerId {
            context.coordinator.lastTriggerId = triggerId
            uiView.triggerPicker()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(lastTriggerId: triggerId)
    }

    final class Coordinator {
        var lastTriggerId: Int
        init(lastTriggerId: Int) {
            self.lastTriggerId = lastTriggerId
        }
    }
}
