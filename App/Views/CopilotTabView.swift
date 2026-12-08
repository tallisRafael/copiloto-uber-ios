import SwiftUI

/// Aba 1: Cockpit limpo de operação na rua
struct CopilotTabView: View {
    @ObservedObject var viewModel: RideAssistantViewModel
    @State private var broadcastTriggerCount: Int = 0

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                headerSection
                liveVisorSection
                mainActionButtons
                pipAlertBanner
                quickTogglesSection
                audioSelectorSection
                quickTestSection
                ocrDiagnosticSection
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Cabeçalho

    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("COPILOTO UBER")
                    .font(.system(size: 20, weight: .black, design: .rounded))
                    .foregroundColor(.white)

                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.isBroadcastActive ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(
                        viewModel.isBroadcastActive
                            ? "Leitor Ativo • \(viewModel.ipcPacketsReceived) leituras"
                            : "Passo 1: Iniciar Captura de Tela"
                    )
                        .font(.caption2.bold())
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text("LUCRO HOJE")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .foregroundColor(.secondary)
                Text(formatCurrency(viewModel.totalLucroLiquidoAceito))
                    .font(.system(size: 14, weight: .black, design: .rounded))
                    .foregroundColor(.green)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(12)
        }
        .padding(.top, 8)
    }

    // MARK: - Visor PiP Ao Vivo

    private var liveVisorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("SEMÁFORO AO VIVO (PiP)", systemImage: "viewfinder")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundColor(.secondary)

                Spacer()

                if viewModel.currentVerdict.status != .waiting {
                    Button {
                        viewModel.toggleAcceptCurrentRide()
                    } label: {
                        Label(
                            viewModel.isCurrentRideAccepted ? "Aceita" : "Somar Aceita",
                            systemImage: viewModel.isCurrentRideAccepted ? "checkmark.circle.fill" : "plus.circle.fill"
                        )
                        .font(.caption2.bold())
                        .foregroundColor(viewModel.isCurrentRideAccepted ? .green : .cyan)
                    }

                    Text("•")
                        .foregroundColor(.secondary)

                    Button("Limpar") {
                        viewModel.clearCurrentVerdict()
                    }
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                }
            }

            ZStack {
                SampleBufferLayerHostView(
                    displayLayer: viewModel.pipManager.sampleBufferDisplayLayer,
                    onAttached: {
                        viewModel.pipManager.notifyLayerMovedToWindow()
                    }
                )
                .frame(maxWidth: .infinity)
                .frame(height: 205)
                .cornerRadius(16)

                PiPOverlayView(viewModel: viewModel)
                    .frame(maxWidth: .infinity)
                    .frame(height: 205)
                    .cornerRadius(16)
                    .allowsHitTesting(false)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(viewModel.currentVerdict.backgroundColor.opacity(0.85), lineWidth: 2)
            )
            .shadow(color: viewModel.currentVerdict.backgroundColor.opacity(0.3), radius: 8, x: 0, y: 4)
        }
    }

    // MARK: - Botões de Partida (Passo 1 e Passo 2)

    private var mainActionButtons: some View {
        HStack(spacing: 12) {
            Button {
                broadcastTriggerCount += 1
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color.red.opacity(0.22))
                            .frame(width: 40, height: 40)
                        Image(systemName: viewModel.isBroadcastActive ? "record.circle.fill" : "dot.radiowaves.left.and.right")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(.red)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PASSO 1")
                            .font(.system(size: 10, weight: .black, design: .rounded))
                            .foregroundColor(.red)
                        Text(viewModel.isBroadcastActive ? "Captura Ativa" : "Iniciar Captura")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 68)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(14)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.red.opacity(0.55), lineWidth: 1.5))
            }
            .background(
                BroadcastPickerRepresentable(triggerId: broadcastTriggerCount)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
            )

            Button {
                viewModel.pipManager.togglePiP()
            } label: {
                let active = viewModel.pipManager.isPiPActive
                let accent: Color = active ? .green : .cyan
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(accent.opacity(0.22))
                            .frame(width: 40, height: 40)
                        Image(systemName: active ? "pip.exit" : "pip.enter")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PASSO 2")
                            .font(.system(size: 10, weight: .black, design: .rounded))
                            .foregroundColor(accent)
                        Text(active ? "PiP Ativo" : "Ativar PiP")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 68)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(14)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(accent.opacity(0.65), lineWidth: 1.5))
            }
        }
    }

    // MARK: - Alerta PiP

    @ViewBuilder
    private var pipAlertBanner: some View {
        if let alert = viewModel.pipManager.pipAlertMessage {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.yellow)
                Text(alert)
                    .font(.caption.bold())
                    .foregroundColor(.white)
                Spacer()
                Button {
                    viewModel.pipManager.pipAlertMessage = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
            }
            .padding(10)
            .background(Color.orange.opacity(0.22))
            .cornerRadius(12)
        }
    }

    // MARK: - Toggles Rápidos

    private var quickTogglesSection: some View {
        HStack(spacing: 10) {
            quickToggleCard(
                title: "Apple Maps",
                subtitle: "Valida tempo real",
                icon: "map.fill",
                color: .green,
                isOn: $viewModel.settings.usarAppleMaps
            )

            quickToggleCard(
                title: "Modo Discreto",
                subtitle: "Passageiro a bordo",
                icon: "eye.slash.fill",
                color: .purple,
                isOn: $viewModel.settings.modoDiscreto
            )
        }
    }

    private func quickToggleCard(
        title: String,
        subtitle: String,
        icon: String,
        color: Color,
        isOn: Binding<Bool>
    ) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(isOn.wrappedValue ? color : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(isOn.wrappedValue ? color.opacity(0.18) : Color(.secondarySystemBackground))
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isOn.wrappedValue ? color.opacity(0.75) : Color.clear, lineWidth: 1.5)
            )
        }
    }

    // MARK: - Alerta Sonoro

    private var audioSelectorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AVISO SONORO")
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                ForEach(AudioAlertMode.allCases) { mode in
                    let isSelected = (viewModel.audioAlertMode == mode)
                    Button {
                        viewModel.audioAlertMode = mode
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: mode.iconName)
                                .font(.system(size: 13, weight: .bold))
                            Text(mode.rawValue)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(isSelected ? Color.cyan.opacity(0.22) : Color(.secondarySystemBackground))
                        .foregroundColor(isSelected ? .cyan : .secondary)
                        .cornerRadius(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(isSelected ? Color.cyan : Color.clear, lineWidth: 1.5)
                        )
                    }
                }
            }

            if viewModel.audioAlertMode == .voice {
                HStack(spacing: 8) {
                    ForEach(DriverVoiceType.allCases) { vType in
                        let selected = (viewModel.driverVoiceType == vType)
                        Button {
                            viewModel.driverVoiceType = vType
                        } label: {
                            Text(vType.rawValue)
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(selected ? Color.green.opacity(0.22) : Color(.tertiarySystemBackground))
                                .foregroundColor(selected ? .green : .secondary)
                                .cornerRadius(8)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Teste Rápido

    private var quickTestSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("TESTE RÁPIDO DO CARD E ÁUDIO")
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .foregroundColor(.secondary)

            HStack(spacing: 10) {
                Button {
                    viewModel.runQuickSimulation(goodRide: true)
                } label: {
                    Label("Simular Verde", systemImage: "checkmark.circle.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.green.opacity(0.18))
                        .foregroundColor(.green)
                        .cornerRadius(10)
                }

                Button {
                    viewModel.runQuickSimulation(goodRide: false)
                } label: {
                    Label("Simular Vermelha", systemImage: "xmark.circle.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.red.opacity(0.18))
                        .foregroundColor(.red)
                        .cornerRadius(10)
                }
            }
        }
    }

    // MARK: - Diagnóstico do Leitor (OCR)

    private var ocrDiagnosticSection: some View {
        DisclosureGroup("Diagnóstico do Leitor (OCR)") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Status: \(viewModel.lastParseStatus)")
                    .font(.caption.bold())
                    .foregroundColor(.cyan)
                Text(viewModel.lastOCRDebugText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.black.opacity(0.35))
                    .cornerRadius(8)
            }
            .padding(.top, 6)
        }
        .font(.caption.bold())
        .foregroundColor(.secondary)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private func formatCurrency(_ value: Double) -> String {
        let formatted = String(format: "%.2f", abs(value)).replacingOccurrences(of: ".", with: ",")
        return value < 0 ? "-R$ \(formatted)" : "R$ \(formatted)"
    }
}
