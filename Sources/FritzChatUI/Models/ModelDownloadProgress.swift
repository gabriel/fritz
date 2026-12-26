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

  var fraction: Double? {
    guard case let .downloading(downloaded, total, _) = self, total > 0 else { return nil }
    return Double(min(downloaded, total)) / Double(total)
  }

  public var downloadStatus: String? {
    switch self {
    case .checking: "Preparing download…"
    case .downloading:
      fraction.map { "Downloading \($0.formatted(.percent.precision(.fractionLength(0))))" } ?? "Downloading…"
    default: nil
    }
  }
}

package struct ModelDownloadProgress: View {
    let downloaded: UInt64
    let total: UInt64
    let bytesPerSecond: UInt64?
    var showsTitle = false

    package init(downloaded: UInt64, total: UInt64, bytesPerSecond: UInt64?, showsTitle: Bool = false) {
        self.downloaded = downloaded
        self.total = total
        self.bytesPerSecond = bytesPerSecond
        self.showsTitle = showsTitle
    }

    package var body: some View {
        let state = LocalModelInstallState.downloading(downloaded: downloaded, total: total)
        let byteProgress = total == 0 ? Text("\(byteCount(downloaded)) downloaded")
            : Text("\(byteCount(downloaded)) of \(byteCount(total))")
        let transferEstimate = transferEstimate
        ProgressView(value: state.fraction) {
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
