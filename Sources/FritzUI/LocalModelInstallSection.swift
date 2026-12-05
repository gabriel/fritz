import SwiftUI

public enum LocalModelInstallState: Equatable, Sendable {
  case available
  case checking
  case downloading(downloaded: UInt64, total: UInt64, bytesPerSecond: UInt64? = nil)
  case installed
  case failed(String)

  public var isBusy: Bool {
    switch self {
    case .checking, .downloading: true
    case .available, .installed, .failed: false
    }
  }
}

public struct LocalModelInstallItem: Identifiable, Sendable {
  public let id: String
  public let name: String
  public let downloadSummary: String
  public let memoryGB: Int

  public init(id: String, name: String, downloadSummary: String, memoryGB: Int) {
    self.id = id
    self.name = name
    self.downloadSummary = downloadSummary
    self.memoryGB = memoryGB
  }
}

/// A model catalog and installation feedback. Hosts own downloads and cancellation.
public struct LocalModelInstallSection<ErrorContent: View>: View {
  @Binding var modelID: String
  let models: [LocalModelInstallItem]
  let state: LocalModelInstallState
  let memoryGB: Int
  let appleSilicon: Bool
  let error: (String) -> ErrorContent

  public init(
    modelID: Binding<String>, models: [LocalModelInstallItem], state: LocalModelInstallState,
    memoryGB: Int, appleSilicon: Bool, @ViewBuilder error: @escaping (String) -> ErrorContent
  ) {
    _modelID = modelID
    self.models = models
    self.state = state
    self.memoryGB = memoryGB
    self.appleSilicon = appleSilicon
    self.error = error
  }

  private var model: LocalModelInstallItem? { models.first { $0.id == modelID } }

  public var body: some View {
    Section {
      ModelPickerField("Model", models: models.map { model in
        .init(id: model.id, value: model.id, displayName: model.name,
              modelID: model.id, provider: .init(.fritz))
      }, selectedModelID: modelID, showsFilters: false) {
        modelID = $0
      }
      .disabled(state.isBusy)
    } footer: {
      VStack(alignment: .leading, spacing: 6) {
        if let model { Text(model.downloadSummary) }
        if let model, memoryGB < model.memoryGB {
          Text("This Mac has \(memoryGB) GB memory. A smaller model is recommended.")
        }
        if !appleSilicon {
          Text("Slower on Intel Macs.")
        }
        switch state {
        case .available:
          EmptyView()
        case .checking:
          ProgressView("Verifying model…").controlSize(.small)
        case .installed:
          Label("Installed", systemImage: "checkmark.circle")
        case let .downloading(downloaded, total, bytesPerSecond):
          ModelDownloadProgress(downloaded: downloaded, total: total, bytesPerSecond: bytesPerSecond)
        case .failed(let message):
          error(message)
        }
      }
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct ModelDownloadProgress: View {
    let downloaded: UInt64
    let total: UInt64
    let bytesPerSecond: UInt64?
    var showsTitle = false

    var body: some View {
        let byteProgress = Text("\(byteCount(downloaded)) of \(byteCount(total))")
        let transferEstimate = transferEstimate
        ProgressView(value: Double(downloaded), total: Double(total)) {
            if showsTitle { Text("Downloading…") }
        } currentValueLabel: {
            VStack(alignment: .leading, spacing: 3) {
                byteProgress
                if let transferEstimate { transferEstimate }
            }
            .monospacedDigit()
        }
        .progressViewStyle(.linear)
        .accessibilityLabel("Downloading local model")
        .accessibilityValue(transferEstimate.map { Text("\(byteProgress), \($0)") } ?? byteProgress)
    }

    private var transferEstimate: Text? {
        guard let bytesPerSecond else { return nil }
        if bytesPerSecond == 0 {
            return Text("0 B/s")
        }
        let speed = byteCount(bytesPerSecond)
        if total > downloaded {
            return Text("\(speed)/s · \(remainingTime(at: bytesPerSecond)) remaining")
        }
        return Text("\(speed)/s")
    }

    private func byteCount(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }

    private func remainingTime(at speed: UInt64) -> String {
        let remaining = total - downloaded
        let seconds = remaining / speed + (remaining % speed == 0 ? 0 : 1)
        return Duration.seconds(Int64(clamping: seconds)).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
        )
    }
}
