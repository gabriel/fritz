import FritzChatCore
import SwiftUI

public struct LocalModelStatus: Identifiable, Sendable {
    public enum Phase: Int, Sendable {
        case loaded, running, stopping, starting

        public var title: String {
            switch self {
            case .loaded: "Loaded"
            case .starting: "Starting"
            case .running: "Running"
            case .stopping: "Stopping"
            }
        }
    }

    public let id: String
    public let name: String
    public var phase: Phase
    public var loadProgress: Double?
    public var memory: LocalModelMemory?
    public var lastUsage: LocalModelUsage?
    public var lastTiming: LocalModelTiming?

    public init(id: String, name: String, phase: Phase, loadProgress: Double? = nil) {
        self.id = id
        self.name = name
        self.phase = phase
        self.loadProgress = loadProgress
    }

    public var title: String {
        guard phase == .starting else { return phase.title }
        return Self.startupTitle(loadProgress: loadProgress)
    }

    public var toolbarName: String {
        name.prefix { $0 != "(" }.split(whereSeparator: \.isWhitespace).prefix(2).joined(separator: " ")
    }

    public static func startupTitle(loadProgress: Double?) -> String {
        guard let loadProgress else { return "Starting…" }
        if loadProgress >= 1 { return "Preparing context…" }
        let percent = loadProgress.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
        return "Loading weights \(percent)"
    }

    /// System-wide physical memory in use, including wired and compressed pages.
    public static var usedMemoryBytes: UInt64? {
        guard let (stats, pageSize) = memoryStatistics() else { return nil }
        let occupied = Int64(stats.internal_page_count) + Int64(stats.wire_count)
            + Int64(stats.compressor_page_count) - Int64(stats.purgeable_count)
        return min(UInt64(max(0, occupied)) * pageSize, ProcessInfo.processInfo.physicalMemory)
    }

    private static func memoryStatistics() -> (vm_statistics64, UInt64)? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var pageSize: vm_size_t = 0
        guard result == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        return (stats, UInt64(pageSize))
    }
}

public struct ModelStatusButton: View {
    @State private var showingDetails = false
    let models: [LocalModelStatus]
    let chatModel: LocalModelStatus?
    let modelWeights: UInt64?
    private let statusName: (LocalModelStatus) -> String
    private let shortcuts: [Shortcut]
    private let selectModel: (LocalModelStatus) -> Void

    public struct Shortcut {
        let title: LocalizedStringKey
        let systemImage: String
        let hint: String
        let action: () -> Void

        public init(_ title: LocalizedStringKey, systemImage: String, hint: String = "", action: @escaping () -> Void) {
            self.title = title
            self.systemImage = systemImage
            self.hint = hint
            self.action = action
        }
    }

    public init(models: [LocalModelStatus], chatModel: LocalModelStatus?, modelWeights: UInt64? = nil,
                statusName: @escaping (LocalModelStatus) -> String = { $0.name },
                openLocalModels: @escaping () -> Void,
                additionalActions: [Shortcut] = [], selectModel: @escaping (LocalModelStatus) -> Void) {
        self.models = models
        self.chatModel = chatModel
        self.modelWeights = modelWeights
        self.statusName = statusName
        self.shortcuts = [Shortcut("Local Models", systemImage: "cpu", action: openLocalModels)] + additionalActions
        self.selectModel = selectModel
    }

    @State private var freeMemory: UInt64?
    private let totalMemory = ProcessInfo.processInfo.physicalMemory

    public var body: some View {
        let percentFree = freeMemory.map {
            (Double($0) / Double(totalMemory)).formatted(.percent.precision(.fractionLength(0)))
        }
        let free = freeMemory.map(memorySize) ?? "—"
        let total = memorySize(totalMemory)
        let weights = modelWeights.flatMap { $0 > 0 ? memorySize($0) : nil }
        let spokenFree = percentFree.map { "\($0) free (\(free))" } ?? "Free memory unavailable"
        let spokenMemory = "\(spokenFree), \(total) total" + (weights.map { ", \($0) estimated model weights" } ?? "")
        let active = models.contains { $0.phase == .loaded || $0.phase == .running }
        let status = models.map { model in
            let buffers = model.memory.map { ", \(memorySize($0.bufferBytes)) model buffers" } ?? ""
            return "\(statusName(model)) · \(model.title)\(buffers)"
        }.joined(separator: "\n")
        let summary = models.isEmpty ? "No local model running" : status

        Button {
            showingDetails.toggle()
        } label: {
            HStack(spacing: 6) {
                if let model = chatModel ?? models.first {
                    Image(systemName: active ? "circle.fill" : "clock.fill")
                        .font(.caption)
                        .foregroundStyle(active ? Color.green : Color.orange)
                    Text(model.toolbarName)
                        .lineLimit(1)
                        .frame(maxWidth: 110)
                    if models.count > 1 { Text("+\(models.count - 1)") }
                    Text("·")
                } else {
                    Image(systemName: "memorychip")
                }
                Text(percentFree.map { "\($0) free" } ?? "—")
            }
            .font(.callout.monospacedDigit())
            .fixedSize()
            .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model Status")
        .accessibilityValue("\(summary), \(spokenMemory)")
        .help("\(summary)\n\(spokenMemory)")
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                if models.isEmpty {
                    Text(summary).foregroundStyle(.secondary)
                } else {
                    ForEach(models) { model in
                        Button {
                            showingDetails = false
                            selectModel(model)
                        } label: {
                            HStack {
                                Text(statusName(model))
                                Spacer()
                                Text(model.title).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens Model Status")
                        if let memory = model.memory {
                            ModelMemoryDetails(memory: memory, usage: model.lastUsage)
                        }
                    }
                }
                Divider()
                if let weights {
                    let label = models.contains { $0.memory != nil } ? "Other weights (est.)" : "Model weights (est.)"
                    MemoryRow(label, weights)
                }
                MemoryRow("Free memory", "\(free) / \(total)")
                Divider()
                VStack(spacing: 4) {
                    ForEach(shortcuts, id: \.systemImage) { item in
                        shortcut(item.title, systemImage: item.systemImage, action: item.action)
                            .accessibilityHint(item.hint)
                    }
                }
            }
            .monospacedDigit()
            .frame(minWidth: 270, idealWidth: 320, maxWidth: 380)
            .padding()
        }
        .task {
            while !Task.isCancelled {
                freeMemory = LocalModelStatus.usedMemoryBytes.map { totalMemory - $0 }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func shortcut(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            showingDetails = false
            action()
        } label: {
            Label(title, systemImage: systemImage)
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(FritzButtonStyle(.panel))
    }
}

private func memorySize(_ bytes: UInt64) -> String {
    let units: [(String, UInt64)] = [("GiB", 1 << 30), ("MiB", 1 << 20), ("KiB", 1 << 10)]
    let unit = units.first { bytes >= $0.1 } ?? ("B", 1)
    let value = Double(bytes) / Double(unit.1)
    return "\(value.formatted(.number.precision(.fractionLength(0...2)))) \(unit.0)"
}

private struct MemoryRow: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack {
            Text(label)
            Spacer(minLength: 12)
            Text(value).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ModelMemoryDetails: View {
    let memory: LocalModelMemory
    let usage: LocalModelUsage?

    var body: some View {
        VStack(spacing: 7) {
            MemoryRow("Model buffers", memorySize(memory.bufferBytes))
                .fontWeight(.medium)
                .help("Weights, context and compute buffers allocated at load. Excludes weights read on demand.")
            Group {
                MemoryRow("Model weights", memorySize(memory.weightBytes))
                MemoryRow(memory.quantized ? "KV cache & state (8-bit KV)" : "KV cache & state", memorySize(memory.contextBytes))
                    .help("Memory reserved for the context window, including recurrent state on hybrid models.")
                MemoryRow("Compute buffers", memorySize(memory.computeBytes))
                    .help("Working space for processing prompts and generating tokens.")
            }
            .foregroundStyle(.secondary)
            if memory.mappedBytes > 0 {
                MemoryRow("Disk-backed weights", memorySize(memory.mappedBytes))
                    .help("Read on demand from the model file. Excluded from model buffers.")
            }
            Divider()
            if let usage {
                let used = usage.inputTokens + usage.outputTokens
                MemoryRow("Last context", "\(used.formatted()) / \(memory.contextTokens.formatted()) tokens")
                    .help("Prompt and output tokens from the last model call, out of the loaded context window.")
                MemoryRow("Prompt reuse", "\(usage.cachedInputTokens.formatted()) / \(usage.inputTokens.formatted()) tokens")
                    .help("Prompt tokens reused from the cache on the last model call.")
            } else {
                MemoryRow("Context window", "\(memory.contextTokens.formatted()) tokens")
            }
        }
    }
}

public struct ChatLocalModelButton: View {
    public enum Status { case starting, running, stopping, stopped }
    public init(status: Status, modelName: String, action: @escaping () -> Void) {
        self.status = status
        self.modelName = modelName
        self.action = action
    }

    let status: Status
    let modelName: String
    let action: () -> Void

    private var title: LocalizedStringKey {
        switch status {
        case .starting: "Cancel Start of \(modelName)"
        case .running: "Stop \(modelName)"
        case .stopping: "Stopping \(modelName)"
        case .stopped: "Start \(modelName)"
        }
    }

    public var body: some View {
        FritzIconButton(title, action: action) {
            Image(systemName: status == .stopped ? "play.fill" : "xmark")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .contentShape(Circle())
        }
        .controlSize(.small)
    }
}
