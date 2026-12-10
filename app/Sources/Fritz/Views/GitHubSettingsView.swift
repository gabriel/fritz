import SettingsUI
import SwiftUI

struct GitHubSettingsView: View {
    let github: GitHubIntegration
    @State private var token = ""
    @State private var search = ""

    private var visibleRepositories: [GitHubRepository] {
        github.repositories.filter { search.isEmpty || $0.fullName.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        SettingsForm {
            Section {
                if let account = github.account {
                    LabeledContent("Signed in as", value: account.login)
                } else {
                    SecureField("Personal access token", text: $token)
                        .disabled(github.isConfiguring)
                    Button(github.hasCredential ? "Replace Token" : "Connect") {
                        github.connect(token)
                        token = ""
                    }
                    .disabled(token.isEmpty || github.isConfiguring || github.isWriting)
                }

                if github.hasCredential {
                    Button("Disconnect", role: .destructive) { github.disconnect() }
                        .disabled(github.isConfiguring || github.isWriting)
                }
            } header: {
                Text("GitHub Account")
            } footer: {
                if github.account == nil {
                    Link("Create a GitHub personal access token", destination: GitHubClient.webURL("settings/tokens"))
                }
            }

            if github.account != nil {
                if !github.organizations.isEmpty {
                    Section {
                        ForEach(github.organizations, id: \.self) { name in
                            Toggle(name, isOn: Binding(
                                get: { github.includesOrganization(name) },
                                set: { github.selectOrganization(name, include: $0) }
                            ))
                        }
                    } header: {
                        Text("Organizations")
                    } footer: {
                        Text("Selecting an organization includes all its repositories available to this token.")
                    }
                    .disabled(github.isConfiguring || github.isWriting)
                }

                Section {
                    TextField("Filter repositories", text: $search)
                    ForEach(visibleRepositories) { repo in
                        Toggle(repo.fullName, isOn: Binding(
                            get: { github.includes(repo) },
                            set: { github.selectRepository(repo, include: $0) }
                        ))
                        .disabled(github.includesOrganization(repo.owner.login))
                    }
                    Button("Reload Repositories") { github.reloadRepositories() }
                        .disabled(!github.canRefresh)
                } header: {
                    Text("Repositories")
                } footer: {
                    if github.repositories.isEmpty { Text("No repositories available to this token.") }
                    else if visibleRepositories.isEmpty { Text("No matching repositories.") }
                    else { Text("\(github.selectedRepositories.count) selected") }
                }
                .disabled(github.isConfiguring || github.isWriting)
            }

            if github.isConfiguring {
                ProgressView("Connecting to GitHub…").controlSize(.small)
            }
            if let error = github.setupError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
        }
    }
}
