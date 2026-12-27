import Fritz
import Foundation
import FritzModelsRuntime
import FritzUI

typealias ProviderStore = ModelsStore

extension ModelsStore {
    convenience init(agent: AgentClient, database: AppDatabase, modelCatalog: RemoteModelCatalog? = nil) {
        self.init(agent: agent, preferences: database, keychainService:
            LegacyProfiles.shared.current.keychainService, modelCatalog: modelCatalog)
    }
}
