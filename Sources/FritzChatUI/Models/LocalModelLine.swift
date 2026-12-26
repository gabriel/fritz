import FritzChatCore
import SwiftUI

extension LocalModelHardware {
    func formattedBudget(requiresMetal: Bool) -> String {
        let gib = Double(memoryBudget(requiresMetal: requiresMetal)) / 1_073_741_824
        return gib.formatted(.number.precision(.fractionLength(1))) + " GiB"
    }
}

/// Share the column layout between the sort buttons and the single-line
/// summaries. The selected model's controls span the full list width below it.
struct LocalModelLine: View {
    var row: LocalModelRow?
    let hardware: LocalModelHardware
    let sortedBy: LocalModelSort?
    var sort: ((LocalModelSort.Column) -> Void)?
    var expanded = false
    var toggle: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            column(.name) { row in
                HStack(spacing: 6) {
                    Button {
                        toggle?()
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(width: 16, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "Collapse \(row.name)" : "Expand \(row.name)")
                    Text(row.name).help([row.name, row.help].joined(separator: "\n"))
                    if !row.isChat { Text(row.kind).font(.caption).foregroundStyle(.secondary) }
                    if row.descriptor?.runtimeVerified == false {
                        Image(systemName: "exclamationmark.triangle").help("Unverified chat")
                            .accessibilityLabel("Unverified chat")
                    }
                    Spacer(minLength: 0)
                    // The full capability list is in the expanded row.
                    if row.capabilities.contains("Verified tools") {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                            .accessibilityLabel("Verified tools").help("Verified tools")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let row { fit(row) }
                else { Text("This Mac").font(.caption.weight(.medium)).foregroundStyle(.secondary) }
            }
            .frame(width: 104, alignment: .leading)
            column(.released) { row in
                Text(row.releaseDate ?? "—").monospacedDigit().foregroundStyle(.secondary)
            }.frame(width: 86, alignment: .leading)
            column(.memory) { row in
                if let descriptor = row.descriptor {
                    let estimate = localMemory(for: descriptor, quantized: row.quantized)
                    Text(estimate.title).help(estimate.details).accessibilityLabel(estimate.details)
                        .monospacedDigit()
                } else if let memory = row.reference?.memory {
                    Text(memory.title).help(memory.details).accessibilityLabel(memory.details)
                        .monospacedDigit()
                } else {
                    Text("—").help("RAM estimate unavailable.")
                }
            }.frame(width: 68, alignment: .leading)
            column(.context) { row in
                if let context = row.reference?.context {
                    Text(context.title).help(context.details)
                } else {
                    let context = localContext(for: row)
                    HStack(spacing: 5) {
                        Text(context.title).help(context.details).accessibilityLabel(context.details)
                        if let title = row.cache?.title {
                            Text(title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .help(row.kvCacheDetails)
                                .accessibilityLabel("KV cache: \(title)")
                        }
                    }
                }
            }.frame(width: 118, alignment: .leading)
            column(sortedBy?.column == .status ? .status : .download) { row in
                download(row)
            }.frame(width: 114, alignment: .leading)
        }
        .font(.callout)
        .lineLimit(1)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func column<Cell: View>(
        _ column: LocalModelSort.Column, @ViewBuilder cell: (LocalModelRow) -> Cell
    ) -> some View {
        if let row { cell(row) }
        else {
            Button {
                sort?(column)
            } label: {
                HStack(spacing: 3) {
                    Text(column.title)
                    if let sortedBy, sortedBy.column == column {
                        Image(systemName: sortedBy.order == .reverse ? "chevron.down" : "chevron.up")
                            .imageScale(.small)
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(sortedBy?.column == column ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sort by \(column.title)")
            .accessibilityValue(sortedBy?.column != column ? "" : sortedBy?.order == .reverse ? "Descending" : "Ascending")
        }
    }

    @ViewBuilder private func download(_ row: LocalModelRow) -> some View {
        if let download = row.download, download.isBusy {
            if expanded {
                Text(download == .checking ? "Preparing…" : download.downloadStatus ?? "")
                    .foregroundStyle(.secondary)
                    .help(download.downloadStatus ?? "")
            } else {
                HStack(spacing: 6) {
                    ProgressView(value: download.fraction).progressViewStyle(.linear).controlSize(.small)
                    if let fraction = download.fraction {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(.caption).monospacedDigit().fixedSize()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(row.name) download")
                .accessibilityValue(download.downloadStatus ?? "")
                .help(download.downloadStatus ?? "")
            }
        } else if case .failed(let message) = row.download {
            Label("Failed", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red).help(message)
        } else if let download = row.reference?.download {
            Text(download.title).monospacedDigit().help(download.details)
        } else if let activity = row.activity {
            Text(activity).foregroundStyle(row.isRunning ? .green : .secondary).help(activity)
        } else if let model = row.descriptor {
            let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: model.size), countStyle: .file)
            let details = "\(row.status) · \(size)"
            Label(size, systemImage: row.installed == true ? "checkmark.circle.fill" : "arrow.down.circle")
                .labelStyle(.titleAndIcon).monospacedDigit()
                .foregroundStyle(row.installed == true ? .primary : .secondary)
                .help(details).accessibilityLabel(details)
        }
    }

    @ViewBuilder private func fit(_ row: LocalModelRow) -> some View {
        if let model = row.descriptor {
            let amount = hardware.formattedBudget(requiresMetal: model.requiresMetal)
            let budget = "About \(amount) available for model buffers after accounting for other apps and memory reserves."
            switch hardware.fit(for: model, quantized: row.quantized) {
            case .needsMetal:
                Text("Needs Metal").foregroundStyle(.orange)
            case .belowRecommendation:
                Text("\(model.memoryGB) GB rec.").foregroundStyle(.orange)
                    .help("\(model.memoryGB) GB recommended. This Mac has \(hardware.memoryGB) GB.")
            case .insufficientMemory:
                Text("Low memory").foregroundStyle(.orange)
                    .help("The weights alone could use the entire memory budget. \(budget)")
            case .reducedContext:
                Text("Less context").foregroundStyle(.orange)
                    .help("The reference window would use up the memory budget. Chat can try a shorter window. \(budget)")
            case .likely:
                if let run = hardware.matchingRun(for: model),
                   let low = run.minimumAvailableGiB, let summary = run.summary {
                    Text("Test · \(low.formatted(.number.precision(.fractionLength(2)))) GiB left")
                        .font(.caption)
                        .help("Lowest estimated memory available during a test on \(summary)")
                        .accessibilityLabel("Verified on \(summary)")
                } else {
                    Text("Likely fits").foregroundStyle(.secondary)
                        .help("\(budget) The runtime checks the full allocation at load time.")
                }
            }
        } else {
            Text("—").help("No hardware recommendation available.")
        }
    }

    private func localMemory(for model: any LocalModelMetadata, quantized: Bool) -> (title: String, details: String) {
        let gibibyte = 1_073_741_824.0
        let weights = Double(model.residentWeightBytes) / gibibyte
        let weightsTitle = compactRAM(weights)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
        guard let cache = model.kvCacheEstimate else {
            return (weightsTitle, "About \(weights.formatted(format)) GiB for model weights. Cache and compute memory estimates are unavailable.")
        }

        let context = "\(cache.tokens.formatted()) tokens"
        func details(for cacheBytes: UInt64, mode: String) -> String {
            let cacheSize = Double(cacheBytes) / gibibyte
            let total = (weights + cacheSize).formatted(format)
            return "\(mode) uses about \(total) GiB (\(cacheSize.formatted(format)) GiB for the KV cache)."
        }

        let standard = details(for: cache.standardBytes, mode: "Standard")
        let overhead = "Compute buffers and other runtime allocations add memory."
        let estimate = "At \(context), \(standard)"
        if let quantizedBytes = cache.quantizedBytes {
            let title = compactRAM(model.estimatedMemoryBytes(quantized: quantized) / gibibyte)
            return ((quantized ? "≅" : "") + title,
                    "\(estimate) \(details(for: quantizedBytes, mode: "8-bit")) \(overhead)")
        }
        if quantized {
            return (weightsTitle, "8-bit KV cache estimate unavailable. The displayed value covers model weights. \(estimate) \(overhead)")
        }
        return (compactRAM(model.estimatedMemoryBytes(quantized: false) / gibibyte), "\(estimate) \(overhead)")
    }

    private func localContext(for row: LocalModelRow) -> (title: String, details: String) {
        let context = row.context
        guard let maximum = row.maximumContext, let available = row.contextTokens else {
            return ("Unknown", "Context limit unknown")
        }
        guard row.isChat else {
            return (ModelContext.compactTokenCount(UInt64(maximum)), context?.summary ?? "Context limit unknown")
        }
        let maximumTitle = ModelContext.compactTokenCount(UInt64(maximum))
        let availableTitle = ModelContext.compactTokenCount(UInt64(available))
        let title = available == maximum ? maximumTitle : "\(availableTitle)/\(maximumTitle)"
        let maximumDetails = "Model maximum: \(maximum.formatted()) tokens."
        if let active = row.cache?.active {
            return (title, "Current chat window uses \(active.contextTokens.formatted()) tokens. \(maximumDetails)")
        }
        if let fit = row.automaticContextFit {
            return (title,
                    "Last window on this Mac: \(fit.formatted()) tokens. \(maximumDetails) Available memory can change between chats.")
        }
        return (title, "\(maximumDetails) Chat fits the window to available memory when the model loads.")
    }
}
