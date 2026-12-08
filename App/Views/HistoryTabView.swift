import SwiftUI

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "Todas"
    case accepted = "Aceitas"
    case rejected = "Recusadas"

    var id: String { rawValue }
}

/// Aba 2: Histórico limpo das corridas do turno
struct HistoryTabView: View {
    @ObservedObject var viewModel: RideAssistantViewModel
    @State private var filter: HistoryFilter = .all
    @State private var showClearAlert: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryCard

                Picker("Filtro", selection: $filter) {
                    Text("Todas (\(viewModel.rideHistory.count))").tag(HistoryFilter.all)
                    Text("Aceitas (\(viewModel.acceptedRides.count))").tag(HistoryFilter.accepted)
                    Text("Recusadas (\(viewModel.rideHistory.count - viewModel.acceptedRides.count))").tag(HistoryFilter.rejected)
                }
                .pickerStyle(.segmented)

                let items = filteredItems
                if items.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(items) { item in
                            rideCard(item: item)
                        }
                    }
                }
            }
            .padding(16)
        }
        .alert("Limpar histórico?", isPresented: $showClearAlert) {
            Button("Cancelar", role: .cancel) {}
            Button("Limpar Tudo", role: .destructive) {
                viewModel.clearHistory()
            }
        } message: {
            Text("Isso apagará todas as corridas registradas hoje.")
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("RESUMO DO TURNO (ACEITAS)", systemImage: "chart.bar.fill")
                    .font(.caption.bold())
                    .foregroundColor(.cyan)
                Spacer()
                if !viewModel.rideHistory.isEmpty {
                    Button(role: .destructive) {
                        showClearAlert = true
                    } label: {
                        Label("Limpar", systemImage: "trash")
                            .font(.caption.bold())
                    }
                }
            }

            Divider()

            HStack {
                statBlock(title: "Bruto", value: formatCurrency(viewModel.totalBrutoAceito), color: .white)
                Spacer()
                statBlock(title: "Custo Carro", value: "- " + formatCurrency(viewModel.totalCustoAceito), color: .orange)
                Spacer()
                statBlock(title: "Lucro Líq.", value: formatCurrency(viewModel.totalLucroLiquidoAceito), color: .green)
                Spacer()
                statBlock(title: "KM", value: String(format: "%.1f", viewModel.totalKmAceito).replacingOccurrences(of: ".", with: ","), color: .cyan)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(16)
    }

    private func statBlock(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 14, weight: .black, design: .rounded))
                .foregroundColor(color)
        }
    }

    private var filteredItems: [RideHistoryItem] {
        switch filter {
        case .all: return viewModel.rideHistory
        case .accepted: return viewModel.rideHistory.filter { $0.isAccepted }
        case .rejected: return viewModel.rideHistory.filter { !$0.isAccepted }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("Nenhuma corrida registrada neste filtro.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(16)
    }

    private func rideCard(item: RideHistoryItem) -> some View {
        let custoKm = viewModel.settings.custoPorKm
        let lucro = item.data.lucroLiquido(custoPorKm: custoKm)
        let custo = item.data.custoCorrida(custoPorKm: custoKm)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(item.verdict.backgroundColor)
                    .frame(width: 11, height: 11)
                Text(item.formattedTime)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.cyan)
                Text(item.verdict.title)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Spacer()
                if let badge = item.verdict.passengerBadge {
                    Text(badge)
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(.tertiarySystemBackground))
                        .cornerRadius(4)
                }
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("BRUTO").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Text(formatCurrency(item.data.valorTotal)).font(.system(size: 16, weight: .black, design: .rounded))
                }
                Spacer()
                VStack(alignment: .leading, spacing: 2) {
                    Text("LUCRO LÍQ.").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Text(formatCurrency(lucro))
                        .font(.system(size: 16, weight: .black, design: .rounded))
                        .foregroundColor(lucro > 0 ? .green : .red)
                }
                Spacer()
                VStack(alignment: .leading, spacing: 2) {
                    Text("CUSTO").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Text("- " + formatCurrency(custo))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(.orange)
                }
            }

            HStack(spacing: 12) {
                Label(item.verdict.ganhoPorKmText + "/km", systemImage: "speedometer")
                    .font(.caption.bold())
                    .foregroundColor(.cyan)
                Label(item.verdict.ganhoPorHoraText, systemImage: "clock")
                    .font(.caption.bold())
                    .foregroundColor(.mint)
                Spacer()
                Text(item.verdict.tempoEDistanciaText)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Text(item.data.enderecoDestino)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(2)

            Button {
                viewModel.toggleAccepted(for: item.id)
            } label: {
                HStack {
                    Image(systemName: item.isAccepted ? "checkmark.circle.fill" : "plus.circle")
                    Text(item.isAccepted ? "Corrida Aceita (No Resumo)" : "Marcar como Aceita")
                        .font(.caption.bold())
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(item.isAccepted ? Color.green.opacity(0.2) : Color(.tertiarySystemBackground))
                .foregroundColor(item.isAccepted ? .green : .secondary)
                .cornerRadius(8)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(14)
    }

    private func formatCurrency(_ value: Double) -> String {
        let formatted = String(format: "%.2f", abs(value)).replacingOccurrences(of: ".", with: ",")
        return value < 0 ? "-R$ \(formatted)" : "R$ \(formatted)"
    }
}
