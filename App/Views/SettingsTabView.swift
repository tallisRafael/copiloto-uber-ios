import SwiftUI

/// Aba 3: Calculadora de Custos do Veículo (Padrão GigU) + Metas do Semáforo + Filtros Objetivos
struct SettingsTabView: View {
    @ObservedObject var viewModel: RideAssistantViewModel
    @State private var newDangerZone: String = ""
    @State private var showResetAlert: Bool = false

    var body: some View {
        Form {
            // 1. RESUMO AUTOMÁTICO (ESTILO GIGU)
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SEU CUSTO REAL / KM")
                            .font(.caption2.bold())
                            .foregroundColor(.secondary)
                        Text("R$ \(formatBRL(viewModel.settings.custoPorKm))/km")
                            .font(.title2.bold())
                            .foregroundColor(.orange)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("META SUGERIDA")
                            .font(.caption2.bold())
                            .foregroundColor(.secondary)
                        Text("R$ \(formatBRL(viewModel.settings.metaKmSugerida))/km • R$ \(Int(viewModel.settings.metaHoraSugerida))/h")
                            .font(.subheadline.bold())
                            .foregroundColor(.green)
                    }
                }
                .padding(.vertical, 4)

                Button {
                    viewModel.settings.aplicarMetasSugeridas()
                } label: {
                    Label("Aplicar Metas Sugeridas no Semáforo", systemImage: "wand.and.stars")
                        .font(.subheadline.bold())
                }
            } header: {
                Text("Resumo do Cálculo")
            } footer: {
                Text("Calculado a partir da sua rotina, custos fixos mensais e combustível.")
            }

            // 2. ROTINA DE TRABALHO
            Section("Rotina de Trabalho") {
                Stepper("Dias por semana: \(viewModel.settings.routine.diasPorSemana)", value: $viewModel.settings.routine.diasPorSemana, in: 1...7)
                numberRow("Horas por dia", value: $viewModel.settings.routine.horasPorDia, suffix: "h")
                numberRow("KM médio por dia", value: $viewModel.settings.routine.kmPorDia, suffix: "km")
                numberRow("Meta de lucro semanal", value: $viewModel.settings.routine.metaLucroSemanal, prefix: "R$")
            }

            // 3. CUSTOS DO VEÍCULO
            Section {
                Toggle("Digitar Custo/km Manualmente", isOn: $viewModel.settings.costs.usarCustoManual)

                if viewModel.settings.costs.usarCustoManual {
                    numberRow("Custo manual por km", value: $viewModel.settings.costs.custoManualPorKm, prefix: "R$")
                } else {
                    numberRow("Consumo médio", value: $viewModel.settings.costs.consumoKmL, suffix: "km/L")
                    numberRow("Preço do combustível", value: $viewModel.settings.costs.precoCombustivel, prefix: "R$")
                    numberRow("Parcela / Aluguel (mês)", value: $viewModel.settings.costs.parcelaOuAluguelMensal, prefix: "R$")
                    numberRow("Seguro (mês)", value: $viewModel.settings.costs.seguroMensal, prefix: "R$")
                    numberRow("IPVA / Licenc. (mês)", value: $viewModel.settings.costs.ipvaLicenciamentoMensal, prefix: "R$")
                    numberRow("Manutenção (mês)", value: $viewModel.settings.costs.manutencaoMensal, prefix: "R$")
                    numberRow("Outros custos (mês)", value: $viewModel.settings.costs.outrosCustosMensais, prefix: "R$")
                }
            } header: {
                Text("Custos do Veículo")
            } footer: {
                if !viewModel.settings.costs.usarCustoManual {
                    let comb = formatBRL(viewModel.settings.costs.custoCombustivelPorKm)
                    let fixo = formatBRL(viewModel.settings.costs.custoFixoPorKm(kmPorMes: viewModel.settings.routine.kmPorMes))
                    Text("Combustível: R$ \(comb)/km • Fixos rateados: R$ \(fixo)/km")
                }
            }

            // 4. SEMÁFORO FINANCEIRO
            Section {
                numberRow("🟢 Verde — R$/km mínimo", value: $viewModel.settings.metaKmVerde, prefix: "R$")
                numberRow("🟢 Verde — R$/hora mínimo", value: $viewModel.settings.metaHoraVerde, prefix: "R$")
                numberRow("🟡 Amarelo — R$/km mínimo", value: $viewModel.settings.metaKmAmarelo, prefix: "R$")
                numberRow("🟡 Amarelo — R$/hora mínimo", value: $viewModel.settings.metaHoraAmarelo, prefix: "R$")
            } header: {
                Text("Semáforo de Valores")
            } footer: {
                Text("Abaixo das metas amarelas (ou com prejuízo) a corrida fica 🔴 Vermelha.")
            }

            // 5. FILTROS OBJETIVOS
            Section("Filtros da Corrida") {
                Toggle("Bloquear corridas com parada", isOn: $viewModel.settings.bloquearParadas)
                numberRow("Busca máxima (distância)", value: $viewModel.settings.maxKmBusca, suffix: "km")
                numberRow("Busca máxima (tempo)", value: $viewModel.settings.maxMinBusca, suffix: "min")
                numberRow("Nota mínima do passageiro", value: $viewModel.settings.notaMinima)
                Toggle("Reprovar nota baixa (Vermelho)", isOn: $viewModel.settings.reprovarNotaBaixa)
            }

            // 6. APPLE MAPS (TRÂNSITO REAL — MARINGÁ PRINCIPAL + SARANDI SECUNDÁRIA)
            Section {
                Toggle("Validar tempo real no Apple Maps", isOn: $viewModel.settings.usarAppleMaps)
                HStack {
                    Text("Cidade principal")
                    Spacer()
                    TextField("Maringá, PR", text: $viewModel.settings.cidadePadrao)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text("Cidade secundária")
                    Spacer()
                    TextField("Sarandi, PR", text: $viewModel.settings.cidadeSecundaria)
                        .multilineTextAlignment(.trailing)
                }
            } header: {
                Text("Trânsito Real (Apple Maps)")
            } footer: {
                Text("Para ruas com nome repetido nas duas cidades, o app cruza seu GPS atual e os KM do card da Uber para escolher automaticamente entre Maringá e Sarandi.")
            }

            // 7. ZONAS DE RISCO (LISTA MANUAL)
            Section {
                HStack {
                    TextField("Adicionar bairro ou rua proibida...", text: $newDangerZone)
                    Button("Adicionar") {
                        viewModel.addDangerZone(newDangerZone)
                        newDangerZone = ""
                    }
                    .disabled(newDangerZone.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                ForEach(viewModel.settings.zonasDeRisco, id: \.self) { zone in
                    Label(zone, systemImage: "exclamationmark.octagon.fill")
                        .foregroundColor(.red)
                }
                .onDelete(perform: viewModel.removeDangerZone)
            } header: {
                Text("Zonas de Risco (Bloqueio Imediato)")
            }

            // 8. RESTAURAR PADRÕES
            Section {
                Button("Restaurar Configurações Padrão", role: .destructive) {
                    showResetAlert = true
                }
            }
        }
        .alert("Restaurar padrões?", isPresented: $showResetAlert) {
            Button("Cancelar", role: .cancel) {}
            Button("Restaurar", role: .destructive) {
                viewModel.resetSettingsToDefault()
            }
        }
    }

    private func numberRow(_ title: String, value: Binding<Double>, prefix: String = "", suffix: String = "") -> some View {
        HStack {
            Text(title)
            Spacer()
            if !prefix.isEmpty {
                Text(prefix).foregroundColor(.secondary)
            }
            TextField("0", value: value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 78)
            if !suffix.isEmpty {
                Text(suffix).foregroundColor(.secondary)
            }
        }
    }

    private func formatBRL(_ v: Double) -> String {
        String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",")
    }
}
