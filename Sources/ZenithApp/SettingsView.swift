import AppKit
import SwiftUI
import ZenithCore

/// Planning defaults, sources, gear.
struct SettingsView: View {
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            section("Pianificazione") {
                HStack {
                    Text("Altezza minima per gli oggetti").foregroundStyle(Color.soft)
                    Spacer()
                    MattePopup(selection: $model.state.minAltitude, options: [10.0, 15, 20, 25, 30, 40].map { ($0, "\(Int($0))°") })
                }
                Text("Un oggetto conta come visibile sopra questa altezza, con il Sole sotto -18° (-12° nelle notti estive senza buio astronomico).")
                    .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            section("Meteo") {
                HStack {
                    Text("Nubi per strati e rugiada da Open-Meteo").foregroundStyle(Color.soft)
                    Spacer()
                    Toggle("", isOn: $model.state.openMeteo).toggleStyle(MatteSwitchStyle())
                }
                Text("Le previsioni vengono da ilMeteo (comune scelto in Luoghi). Open-Meteo aggiunge la copertura nuvolosa bassa, media e alta e il punto di rugiada, che ilMeteo non pubblica; è indicato come fonte separata.")
                    .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            section("Attrezzatura") {
                HStack {
                    Text(model.lenses.isEmpty ? "Nessun obiettivo da Darkroom" : "\(model.cameras.count) \(model.cameras.count == 1 ? "corpo" : "corpi") e \(model.lenses.count) \(model.lenses.count == 1 ? "obiettivo" : "obiettivi") da Darkroom")
                        .foregroundStyle(Color.soft)
                    Spacer()
                    Button("Rileggi") { model.loadGear() }.buttonStyle(.secondary)
                }
                Text("Zenith legge la libreria di Darkroom in sola lettura per i calcoli di esposizione e l'inquadratura nel cielo.")
                    .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            section("Dati") {
                HStack(spacing: 10) {
                    Text(model.dataFolder.path).font(.system(size: TypeScale.small)).foregroundStyle(Color.soft).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Mostra nel Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.dataFolder.appendingPathComponent("state.json")]) }
                        .buttonStyle(.textual)
                }
                Text("Stelle: HYG 4.1 · Cielo profondo: OpenNGC · Costellazioni: Stellarium (cultura moderna) · Inquinamento luminoso: Light Pollution Atlas 2025 di David Lorenz, da dati VIIRS (EOG, Colorado School of Mines). Foto del cielo profondo: Digitized Sky Survey (DSS2, STScI/Palomar/UK Schmidt), tramite CDS hips2fits, uso non commerciale. Calcoli astronomici: algoritmi di Meeus.")
                    .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: TypeScale.body))
        .padding(28)
        .frame(width: 520)
        .background(Color.page)
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel(text: title)
            content()
        }
    }
}
