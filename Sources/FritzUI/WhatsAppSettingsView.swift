import AppKit
import CoreImage.CIFilterBuiltins
import Fritz
import SettingsUI
import SwiftUI

public struct WhatsAppSettingsView: View {
  @State private var connection: WhatsAppConnection
  @State private var groups: [WhatsAppGroup]
  @State private var search = ""
  @State private var feedback: String?
  @State private var isWorking = false
  @State private var showsRemoveConfirmation = false
  @State private var refreshGeneration = 0
  @State private var operation: Task<Void, Never>?
  private let refreshesOnAppear: Bool
  private let client: IntegrationClient
  private let appName: String
  private let capabilities: String
  private let contentBackground: Color
  private let testNotification: String?
  private let showsPageTitle: Bool

  public init(
    client: IntegrationClient, appName: String, capabilities: String,
    contentBackground: Color = Color(nsColor: .windowBackgroundColor),
    connection: WhatsAppConnection = .init(), groups: [WhatsAppGroup] = [],
    refreshesOnAppear: Bool = true, testNotification: String? = nil,
    showsPageTitle: Bool = true
  ) {
    self.client = client
    self.appName = appName
    self.capabilities = capabilities
    self.contentBackground = contentBackground
    self.testNotification = testNotification
    self.showsPageTitle = showsPageTitle
    _connection = State(initialValue: connection)
    _groups = State(initialValue: groups)
    self.refreshesOnAppear = refreshesOnAppear
  }

  public var body: some View {
    SettingsForm {
      Section {
        Toggle(
          "Enabled",
          isOn: Binding(
            get: { connection.enabled },
            set: { enabled in
              perform {
                let next = try await client.setWhatsAppEnabled(enabled)
                guard !Task.isCancelled else { return }
                connection = next
              }
            }
          )
        )
        .disabled(isWorking)
      } header: {
        if showsPageTitle {
          IntegrationSettingsPageTitle("WhatsApp")
        }
      } footer: {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            if connection.isConnecting {
              ProgressView().controlSize(.small)
              Text(connection.title)
            } else {
              Label(
                connection.title,
                systemImage: connection.isConnected ? "checkmark.circle.fill" : "phone.bubble"
              )
              .foregroundStyle(connection.isConnected ? Color.green : Color.secondary)
            }
            Spacer(minLength: 0)
            connectionActions
          }
          if !connection.enabled {
            Text("WhatsApp is paused. Your linked account and group permissions are kept. Enable it to resume.")
          } else if !connection.saved {
            Text("Connect your WhatsApp account to choose which groups \(appName) can access.")
          }
          if connection.isPairing {
            pairingContent
          }
          if let message = connection.message { Text(message).textSelection(.enabled) }
          if let feedback { Text(feedback).textSelection(.enabled) }
          Text(
            "This connection uses an unofficial WhatsApp client. WhatsApp changes may interrupt the connection or restrict your account."
          )
        }
      }

      if connection.isConnected || !connection.groupAccess.isEmpty {
        groupSettings
      }

      if connection.saved
        && (connection.remoteEnabled == true || connection.groupAccess.contains { $0.read && $0.write })
      {
        Section {
          Toggle(
            "Remote control",
            isOn: Binding(
              get: { connection.remoteEnabled == true },
              set: { enabled in
                perform { connection = try await client.setWhatsAppRemoteEnabled(enabled) }
              }
            )
          )
          .disabled(isWorking || !connection.enabled)
        } header: {
          Text("Use \(appName) remotely")
        } footer: {
          Text(capabilities)
        }
      }
    }
    .background(contentBackground)
    .confirmationDialog("Remove WhatsApp connection?", isPresented: $showsRemoveConfirmation) {
      Button("Remove Connection", role: .destructive) {
        perform {
          connection = try await client.removeWhatsAppConnection()
          groups = []
          search = ""
          feedback =
            "Connection removed from \(appName). You can also remove \(appName) in WhatsApp’s Linked Devices."
        }
      }
    } message: {
      Text("\(appName) will stop connecting and remove the saved account and group permissions from this Mac.")
    }
    .task {
      guard refreshesOnAppear else { return }
      while !Task.isCancelled {
        if !isWorking { await refresh() }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
      }
    }
    .onDisappear {
      refreshGeneration += 1
      operation?.cancel()
    }
  }

  private var connectionActions: some View {
    HStack {
      if connection.hasConnection {
        FritzButton("Remove Connection…", role: .destructive) { showsRemoveConfirmation = true }
      }
      if connection.enabled && (!connection.hasConnection ||
        (!connection.isConnected && !connection.isConnecting && !connection.isPairing))
      {
        FritzButton(connection.phase == "expired" ? "New QR Code" : "Connect WhatsApp", isPrimary: true) {
          perform { connection = try await client.connectWhatsApp() }
        }
      }
    }
    .font(.body)
    .foregroundStyle(.primary)
    .disabled(isWorking)
  }

  @ViewBuilder private var pairingContent: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      if let expires = connection.expiresAt, expires > context.date.timeIntervalSince1970,
        let code = connection.qr, let path = qrPath(code)
      {
        VStack(alignment: .leading, spacing: 8) {
          path
            .fill(Color.black)
            .frame(width: 200, height: 200)
            .padding(12)
            .background(.white, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("WhatsApp pairing QR code. Scan with your phone.")
          Text(
            "On your phone, open WhatsApp → Settings → Linked Devices → Link a Device, then scan this code."
          )
          Text("Keep this panel open while pairing. The code refreshes automatically.")
            .foregroundStyle(.secondary)
        }
      } else {
        Text("Waiting for a fresh QR code…")
      }
    }
  }

  private func qrPath(_ value: String) -> Path? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(value.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let width = Int(output.extent.width)
    let height = Int(output.extent.height)
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    CIContext(options: [.useSoftwareRenderer: true]).render(
      output, toBitmap: &pixels, rowBytes: width * 4,
      bounds: output.extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()
    )
    let unit = 200.0 / Double(width)
    return Path { path in
      for y in 0..<height {
        for x in 0..<width where pixels[(y * width + x) * 4] < 128 {
          path.addRect(CGRect(x: Double(x) * unit, y: Double(y) * unit, width: unit, height: unit))
        }
      }
    }
  }

  private var groupSettings: some View {
    let listed = Set(groups.map(\.id))
    let saved = connection.groupAccess
    let available = groups + saved.filter { !listed.contains($0.id) }.map {
      WhatsAppGroup(id: $0.id, name: $0.name)
    }
    let byName = Dictionary(grouping: available, by: \.name)
    let matches = available.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    let writable = saved.filter(\.write)

    return Section {
      TextField("Search groups", text: $search)
        .textFieldStyle(.roundedBorder)
      ForEach(matches) { group in
        let access = saved.first { $0.id == group.id }
        let label = byName[group.name]?.count == 1 ? group.name : "\(group.name) (\(group.id))"
        let canGrant = listed.contains(group.id) && connection.isConnected
        HStack(spacing: 16) {
          Text(label)
          Spacer()
          Toggle("Read", isOn: Binding(
            get: { access?.read == true },
            set: { saveAccess(group.id, read: $0, write: access?.write == true) }
          ))
          .accessibilityLabel("Read in \(label)")
          .disabled(!canGrant && access?.read != true)
          Toggle("Write", isOn: Binding(
            get: { access?.write == true },
            set: { saveAccess(group.id, read: access?.read == true, write: $0) }
          ))
          .accessibilityLabel("Write in \(label)")
          .disabled(!canGrant && access?.write != true)
        }
        .toggleStyle(.checkbox)
        .disabled(isWorking || !connection.saved)
      }
    } header: {
      HStack {
        Text("Group access")
        Spacer()
        FritzIconButton("Refresh groups", systemImage: "arrow.clockwise") {
          perform { try await refreshGroups() }
        }
        .help("Refresh groups")
        .disabled(isWorking || !connection.isConnected)
      }
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        if connection.isConnected && groups.isEmpty {
          Text(isWorking ? "Loading groups…" : "No groups loaded. Refresh to find your WhatsApp groups.")
        } else if matches.isEmpty && !search.isEmpty {
          Text("No matching groups.")
        }
        Text("Read lets your chat model see recent texts received after you grant access. Write allows messages to be sent to the group.")
      }
      if let testNotification, connection.isConnected, !writable.isEmpty {
        Menu("Send Test Notification") {
          ForEach(writable) { group in
            Button("\(group.name) (\(group.id))") {
              perform {
                try await client.sendWhatsApp(
                  text: testNotification, expectedDestinationID: group.id,
                  expectedEpoch: connection.remoteEpoch)
                feedback = "Test notification sent to \(group.name)."
              }
            }
          }
        }
        .modifier(FritzActionStyle(isPrimary: false, shape: .capsule))
        .font(.body)
        .foregroundStyle(.primary)
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .trailing)
        .disabled(isWorking)
      }
    }
  }

  private func saveAccess(_ id: String, read: Bool, write: Bool) {
    guard let epoch = connection.remoteEpoch else { return }
    perform {
      connection = try await client.setWhatsAppGroupAccess(
        id, read: read, write: write, expectedEpoch: epoch)
    }
  }

  private func perform(_ action: @escaping @MainActor () async throws -> Void) {
    guard !isWorking else { return }
    isWorking = true
    refreshGeneration += 1
    feedback = nil
    operation = Task { @MainActor in
      defer {
        isWorking = false
        operation = nil
      }
      do { try await action() } catch is CancellationError {} catch {
        if !Task.isCancelled { feedback = error.localizedDescription }
      }
    }
  }

  private func refresh() async {
    let generation = refreshGeneration
    do {
      let next = try await client.whatsAppConnection()
      guard !Task.isCancelled, !isWorking, generation == refreshGeneration else { return }
      let becameConnected = next.isConnected && !connection.isConnected
      connection = next
      if becameConnected {
        groups = []
        isWorking = true
        defer { isWorking = false }
        do { try await refreshGroups() } catch {
          if !Task.isCancelled { feedback = error.localizedDescription }
        }
      }
    } catch {
      guard !Task.isCancelled, !isWorking, generation == refreshGeneration else { return }
      connection.phase = "error"
      connection.qr = nil
      feedback = error.localizedDescription
    }
  }

  private func refreshGroups() async throws {
    let next = try await client.whatsAppGroups()
    guard !Task.isCancelled else { return }
    groups = next
  }
}
