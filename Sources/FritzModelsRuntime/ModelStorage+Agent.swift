import Fritz
import FritzUI

extension ModelStorage {
    public convenience init(agent: AgentClient) {
        self.init(events: { agent.stream(method: $0, params: $1, id: $2) }, cancel: { agent.cancel($0) })
    }
}
