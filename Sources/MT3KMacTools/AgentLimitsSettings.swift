import SwiftUI

struct AgentLimitsSettings: View {
    @AppStorage("agentLimitsAccounts") private var data = Data()
    @State private var kind = AgentKind.claude
    @State private var name = ""
    @State private var path = ""

    private var cleanPath: String { path.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var accounts: [AgentAccount] { AgentAccount.extras(data) }

    var body: some View {
        Section("Cuentas adicionales") {
            ForEach(accounts) { account in
                HStack {
                    Text(account.name).lineLimit(1).help(account.path)
                    Spacer()
                    Text(account.kind.title).foregroundStyle(.secondary)
                    Button("Quitar") { save(accounts.filter { $0.id != account.id }) }
                }
            }
            Picker("Agente", selection: $kind) {
                ForEach(AgentKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: kind) { path = "" }
            TextField("Nombre", text: $name)
            TextField(kind.periodic ? "Carpeta de configuración" : "Ruta del programa", text: $path)
            Text("Usa una ruta absoluta o ~/ y solo programas de confianza. Al abrir el panel, Antigravity puede iniciar servidores MCP.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Añadir cuenta") {
                save(accounts + [AgentAccount(kind: kind, name: name.trimmingCharacters(in: .whitespaces), path: cleanPath)])
                name = ""
                path = ""
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty ||
                      !(cleanPath.hasPrefix("/") || cleanPath.hasPrefix("~/")))
        }
    }

    private func save(_ accounts: [AgentAccount]) {
        if let encoded = try? JSONEncoder().encode(accounts) { data = encoded }
    }
}
