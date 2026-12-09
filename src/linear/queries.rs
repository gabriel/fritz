//! Fixed public API reads. Client parameters are GraphQL variables only.
use anyhow::{Result, bail};
use serde_json::Value;

const PAGE: &str = "pageInfo { hasNextPage endCursor }";
const ISSUE: &str = "id name:title identifier url";
const PROJECT: &str = "id name url";
const TEAM: &str = "id name key";
const COMMENT: &str = "id body url createdAt user { name:displayName }";

pub(super) fn operation(method: &str, params: &Value) -> Result<String> {
    let search = params["variables"]["term"]
        .as_str()
        .is_some_and(|term| !term.is_empty());
    let result = match method {
        "linear.inbox" => format!(
            "query($after:String) {{ page:inboxNotifications(first:50, after:$after) {{ {PAGE} nodes {{ id type createdAt updatedAt readAt actor {{ name:displayName }} ... on IssueNotification {{ issue {{ {ISSUE} }} comment {{ {COMMENT} }} }} ... on ProjectNotification {{ project {{ {PROJECT} }} comment {{ {COMMENT} }} }} }} }} }}"
        ),
        "linear.issues" if search => format!(
            "query($after:String,$term:String!,$filter:IssueFilter) {{ page:searchIssues(term:$term,filter:$filter,first:50,after:$after) {{ {PAGE} nodes {{ {ISSUE} }} }} }}"
        ),
        "linear.issues" => format!(
            "query($after:String,$filter:IssueFilter) {{ page:issues(filter:$filter,first:50,after:$after) {{ {PAGE} nodes {{ {ISSUE} }} }} }}"
        ),
        "linear.projects" => format!(
            "query($after:String,$filter:ProjectFilter) {{ page:projects(filter:$filter,first:50,after:$after) {{ {PAGE} nodes {{ {PROJECT} }} }} }}"
        ),
        "linear.teams" => format!(
            "query($after:String,$filter:TeamFilter) {{ page:teams(filter:$filter,first:50,after:$after) {{ {PAGE} nodes {{ {TEAM} }} }} }}"
        ),
        "linear.issue" => format!(
            "query($id:String!) {{ item:issue(id:$id) {{ {ISSUE} description state {{ name }} priorityLabel assignee {{ name:displayName }} team {{ {TEAM} }} project {{ {PROJECT} }} }} }}"
        ),
        "linear.project" => format!(
            "query($id:String!) {{ item:project(id:$id) {{ {PROJECT} description status {{ name }} lead {{ name:displayName }} startDate targetDate }} }}"
        ),
        "linear.team" => {
            format!("query($id:String!) {{ item:team(id:$id) {{ {TEAM} description }} }}")
        }
        "linear.comments" => format!(
            "query($id:String!,$after:String) {{ parent:issue(id:$id) {{ page:comments(first:50,after:$after) {{ {PAGE} nodes {{ {COMMENT} }} }} }} }}"
        ),
        "linear.projectTeams" => format!(
            "query($id:String!,$after:String) {{ parent:project(id:$id) {{ page:teams(first:50,after:$after) {{ {PAGE} nodes {{ {TEAM} }} }} }} }}"
        ),
        "linear.teamProjects" => format!(
            "query($id:String!,$after:String) {{ parent:team(id:$id) {{ page:projects(first:50,after:$after) {{ {PAGE} nodes {{ {PROJECT} }} }} }} }}"
        ),
        _ => bail!("Unknown Linear operation"),
    };
    Ok(result)
}
