import AppKit
import Combine
import SwiftUI

struct AIGuideSettingsView: View {
    @ObservedObject private var server = AIGuideServer.shared
    @ObservedObject private var service = AIGuideService.shared
    @State private var hasAccessibility = Permissions.hasAccessibility
    @State private var hasScreenRecording = Permissions.hasScreenRecording
    /// 这台机器上装了的客户端 → 接没接。
    @State private var clients: [MCPClientRegistration.Client: Bool] = [:]
    /// 「其他 AI」的配置复制出去过，令牌还有效。
    @State private var otherConnected = false
    @State private var problem: String?
    @State private var copied = false

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                Toggle("aiguide.settings.enabled", isOn: Binding(get: { server.isRunning }, set: { server.setEnabled($0) }))
                caption("aiguide.settings.enabledHelp")
                if server.failedToStart {
                    Text(verbatim: L("aiguide.settings.portBusy \(String(AIGuideEnv.port))")).font(.caption).foregroundStyle(.red)
                }
            }

            Section("aiguide.settings.clients") {
                ForEach(MCPClientRegistration.Client.allCases.filter { clients[$0] != nil }) { client in
                    LabeledContent {
                        if clients[client] == true {
                            Text("aiguide.settings.connected").foregroundStyle(.secondary)
                            Button("aiguide.settings.disconnect") { disconnect(client) }
                        } else {
                            Button("aiguide.settings.connect") { connect(client) }
                        }
                    } label: { Text(verbatim: client.title) }
                }
                LabeledContent("aiguide.client.other") {
                    Button(copied ? "aiguide.settings.copied" : "aiguide.settings.copyConfig") { copyConfig() }
                    if otherConnected {
                        Button("aiguide.settings.disconnect") {
                            service.forget(client: AIGuideClient.other)
                            otherConnected = false
                        }
                    }
                }
                if let problem { Text(verbatim: problem).font(.caption).foregroundStyle(.red) }
                caption("aiguide.settings.clientsHelp")
            }

            Section("aiguide.settings.apps") {
                if service.grants.saved.isEmpty, service.grants.temporary.isEmpty { caption("aiguide.settings.appsEmpty") }
                ForEach(service.grants.temporary) { grant in
                    LabeledContent {
                        Text(verbatim: L("aiguide.settings.allowedUntil \(grant.until.formatted(date: .omitted, time: .shortened))"))
                            .foregroundStyle(.secondary)
                        Button("aiguide.settings.remove") { service.removeGrant(id: grant.id) }
                    } label: {
                        Text(verbatim: grant.entry.appName)
                        Text(verbatim: AIGuideClient.title(grant.entry.client))
                    }
                }
                ForEach(service.grants.saved) { entry in
                    LabeledContent {
                        Text(entry.allowed ? "aiguide.settings.allowed" : "aiguide.settings.denied")
                            .foregroundStyle(entry.allowed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                        Button("aiguide.settings.remove") { service.removeGrant(id: entry.id) }
                    } label: {
                        Text(verbatim: entry.appName)
                        Text(verbatim: AIGuideClient.title(entry.client))
                    }
                }
            }

            Section("settings.general.permissionSection") {
                permissionRow(Permissions.accessibilityName, "aiguide.settings.axHelp", granted: hasAccessibility) {
                    Permissions.requestAccessibility(.buttonOpeningSettings)
                }
                permissionRow(Permissions.screenRecordingName, "aiguide.settings.screenHelp", granted: hasScreenRecording) {
                    Permissions.requestScreenRecording()
                    Permissions.openSystemSettings(pane: .screenRecording)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { refresh() }
        .onReceive(timer) { _ in
            hasAccessibility = Permissions.hasAccessibility
            hasScreenRecording = Permissions.hasScreenRecording
            service.dropExpiredGrants()
        }
    }

    private func caption(_ key: LocalizedStringKey) -> some View {
        Text(key).font(.caption).foregroundStyle(.secondary)
    }

    private func permissionRow(_ title: String, _ help: LocalizedStringKey, granted: Bool, request: @escaping () -> Void) -> some View {
        LabeledContent {
            if granted {
                Text("aiguide.settings.granted").foregroundStyle(.secondary)
            } else {
                Button("common.goEnable", action: request)
            }
        } label: {
            Text(verbatim: title)
            Text(help)
        }
    }

    // MARK: - 接入（读写配置文件在后台）

    private func connect(_ client: MCPClientRegistration.Client) {
        guard let token = AIGuideTokens.shared.ensure(client.rawValue) else {
            problem = L("aiguide.settings.tokenFailed")
            return
        }
        turnOn()
        run { try AIGuideServer.registration(token: token).register(in: client) }
    }

    private func disconnect(_ client: MCPClientRegistration.Client) {
        // 先作废令牌：配置文件改不动时，它也连不上了。
        service.forget(client: client.rawValue)
        run { try AIGuideServer.registration(token: "").unregister(from: client) }
    }

    private func copyConfig() {
        guard let token = AIGuideTokens.shared.ensure(AIGuideClient.other) else {
            problem = L("aiguide.settings.tokenFailed")
            return
        }
        turnOn()
        otherConnected = true
        NSPasteboard.general.clearContents()
        // 里面有令牌：标成敏感内容，不进剪贴板历史。
        NSPasteboard.general.setString(AIGuideServer.configJSON(token: token), forType: .string)
        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
    }

    /// 接入就是要用：没打开的话一起打开，免得 AI 连不上又看不出为什么。
    private func turnOn() {
        if !server.isRunning { server.setEnabled(true) }
    }

    private func run(_ work: @escaping () throws -> Void) {
        problem = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let message: String?
            do {
                try work()
                message = nil
            } catch { message = error.localizedDescription }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    problem = message
                    refresh()
                }
            }
        }
    }

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            AIGuideTokens.shared.load()
            let other = AIGuideTokens.shared.has(AIGuideClient.other)
            let registration = AIGuideServer.registration(token: "")
            var found: [MCPClientRegistration.Client: Bool] = [:]
            for client in MCPClientRegistration.Client.allCases where client.isInstalled {
                found[client] = registration.isRegistered(in: client)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                clients = found
                otherConnected = other
            } }
        }
    }
}
