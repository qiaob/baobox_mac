import AppKit
import SwiftUI

/// 路由页：输入目标 → 系统 traceroute 一跳一跳列出来，每跳带主机名与归属（docs/netcheck/TRACEROUTE.md §4）。
struct NetCheckTraceView: View {
    @ObservedObject private var session = NetTraceSession.shared
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            inputRow
            if let error = session.inputError {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Toggle(isOn: $session.lookupOwner) {
                Text("netcheck.trace.lookupOwner")
                    .font(.callout)
            }
            .toggleStyle(.checkbox)
            status
            if !session.running, let sendError = session.sendError {
                Text(L("netcheck.trace.sendError \(sendError)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if session.behindTunnel {
                Label {
                    Text("netcheck.trace.tunnelNote")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            hopList
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 8) {
            Text("netcheck.trace.title")
                .font(.headline)
            Spacer()
            if !session.hops.isEmpty, !session.running {
                Button(copied ? "netcheck.window.copied" : "netcheck.window.copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.reportText(), forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        MainActor.assumeIsolated { copied = false }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField("netcheck.trace.placeholder", text: $session.targetInput)
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())
                .onSubmit { session.start() }
            Picker(selection: $session.proto) {
                Text(verbatim: "ICMP").tag(NetTraceProtocol.icmp)
                Text(verbatim: "UDP").tag(NetTraceProtocol.udp)
            } label: {
                EmptyView()
            }
            .labelsHidden()
            .fixedSize()
            .disabled(session.running)
            .help(Text("netcheck.trace.protocolHelp"))
            if session.running {
                Button("netcheck.trace.stop") { session.stop() }
            } else {
                Button("netcheck.trace.start") { session.start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.targetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if session.running {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: runningText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else if let ending = session.ending {
            HStack(spacing: 6) {
                Image(systemName: endingSymbol(ending))
                    .foregroundStyle(endingColor(ending))
                Text(verbatim: endingText(ending))
                    .font(.callout)
                    .foregroundStyle(isFailure(ending) ? Color.red : Color.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("netcheck.trace.hint")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var runningText: String {
        let host = session.host ?? ""
        guard let ip = session.targetIP else { return L("netcheck.trace.resolving \(host)") }
        let next = min((session.hops.last?.index ?? 0) + 1, NetTracePlan.maxHops)
        return L("netcheck.trace.running \(NetCheckText.traceHeadline(host: host, ip: ip)) \(next)")
    }

    private func endingText(_ ending: NetTraceEnding) -> String {
        var parts: [String] = []
        if let host = session.host {
            parts.append(NetCheckText.traceHeadline(host: host, ip: session.targetIP))
        }
        parts.append(NetCheckText.traceEnding(ending, hops: session.hops.last?.index ?? 0))
        if let start = session.startedAt, let end = session.finishedAt, ending != .stopped {
            parts.append(NetCheckText.traceElapsed(from: start, to: end))
        }
        return parts.joined(separator: " · ")
    }

    private func isFailure(_ ending: NetTraceEnding) -> Bool {
        if case .failed = ending { return true }
        return false
    }

    private func endingSymbol(_ ending: NetTraceEnding) -> String {
        switch ending {
        case .reached: return "checkmark.circle.fill"
        case .notReached, .silent: return "exclamationmark.circle.fill"
        case .stopped: return "stop.circle"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func endingColor(_ ending: NetTraceEnding) -> Color {
        switch ending {
        case .reached: return .green
        case .notReached, .silent: return .orange
        case .stopped: return .secondary
        case .failed: return .red
        }
    }

    // MARK: - 每一跳

    private var hopList: some View {
        VStack(spacing: 0) {
            if !session.hops.isEmpty {
                columnHeader
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(session.hops.enumerated()), id: \.element.index) { offset, hop in
                            hopRow(hop)
                                .background(offset.isMultiple(of: 2) ? Color.clear : Color.secondary.opacity(0.05))
                                .id(hop.index)
                        }
                    }
                }
                .onChange(of: session.hops.count) { _, _ in
                    guard session.running, let last = session.hops.last?.index else { return }
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var columnHeader: some View {
        HStack(spacing: 10) {
            Text("netcheck.trace.column.hop")
                .frame(width: 26, alignment: .trailing)
            Text("netcheck.trace.column.address")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("netcheck.trace.column.probes")
                .frame(width: 150, alignment: .trailing)
            Text("netcheck.trace.column.average")
                .frame(width: 64, alignment: .trailing)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func hopRow(_ hop: NetTraceHop) -> some View {
        let isTarget = session.targetIP.map { ip in hop.addresses.contains { NetCheckLogic.sameAddress($0, ip) } } ?? false
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(hop.index)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(isTarget ? Color.green : Color.secondary)
                .frame(width: 26, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                if hop.addresses.isEmpty {
                    Text("netcheck.trace.noReply")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(hop.addresses, id: \.self) { address in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: address)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        let detail = session.detail(for: address)
                        if !detail.isEmpty {
                            Text(verbatim: detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: NetTraceLogic.probesText(hop))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 150, alignment: .trailing)
            Text(verbatim: hop.average.map { NetCheckText.milliseconds($0) } ?? "—")
                .font(.callout.monospacedDigit())
                .foregroundStyle(hop.average == nil ? Color.secondary : Color.primary)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }
}
