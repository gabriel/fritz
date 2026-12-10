//! Fixed Linear operations with explicit mutation fields.
use anyhow::{Result, bail};
use serde_json::{Value, json};

use super::field;

const PAGE: &str = "pageInfo { hasNextPage endCursor }";
const ISSUE: &str = "id name:title identifier url";
const ISSUE_ROW: &str =
    "state { name type position } priorityLabel assignee { name:displayName } project { name }";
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
            "query($after:String,$term:String!,$filter:IssueFilter) {{ page:searchIssues(term:$term,filter:$filter,first:50,after:$after) {{ {PAGE} nodes {{ {ISSUE} {ISSUE_ROW} }} }} }}"
        ),
        "linear.issues" => format!(
            "query($after:String,$filter:IssueFilter) {{ page:issues(filter:$filter,first:50,after:$after) {{ {PAGE} nodes {{ {ISSUE} {ISSUE_ROW} }} }} }}"
        ),
        "linear.projects" => format!(
            "query($after:String,$filter:ProjectFilter) {{ page:projects(filter:$filter,first:50,after:$after) {{ {PAGE} nodes {{ {PROJECT} status {{ name }} }} }} }}"
        ),
        "linear.teams" => format!(
            "query($after:String,$filter:TeamFilter) {{ page:teams(filter:$filter,first:50,after:$after) {{ {PAGE} nodes {{ {TEAM} }} }} }}"
        ),
        "linear.issue" => format!(
            "query($id:String!) {{ item:issue(id:$id) {{ {ISSUE} description state {{ name type }} priorityLabel assignee {{ name:displayName }} team {{ {TEAM} }} project {{ {PROJECT} }} }} }}"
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
            "query($id:String!,$after:String) {{ parent:team(id:$id) {{ page:projects(first:50,after:$after) {{ {PAGE} nodes {{ {PROJECT} status {{ name }} }} }} }} }}"
        ),
        _ => bail!("Unknown Linear operation"),
    };
    Ok(result)
}

pub(super) fn mutation(method: &str, fields: &Value) -> Result<Option<(&'static str, Value)>> {
    let (query, variables) = match method {
        "linear.createIssue" => (
            "mutation($input:IssueCreateInput!) { write:issueCreate(input:$input) { success item:issue { id identifier url } } }",
            json!({"input": {
                "id": field(fields, "draftID")?,
                "teamId": field(fields, "teamID")?,
                "title": field(fields, "title")?,
                "description": fields["description"].as_str().unwrap_or_default()
            }}),
        ),
        "linear.updateIssue" => (
            "mutation($id:String!, $input:IssueUpdateInput!) { write:issueUpdate(id:$id, input:$input) { success item:issue { id identifier url } } }",
            {
                let mut updates = serde_json::Map::new();
                if fields.get("title").is_some() {
                    updates.insert("title".into(), json!(field(fields, "title")?));
                }
                if let Some(description) = fields["description"].as_str() {
                    updates.insert("description".into(), json!(description));
                }
                anyhow::ensure!(!updates.is_empty(), "No Linear issue changes supplied");
                json!({"id": field(fields, "id")?, "input": updates})
            },
        ),
        "linear.createComment" => (
            "mutation($input:CommentCreateInput!) { write:commentCreate(input:$input) { success item:comment { id url } } }",
            json!({"input": {
                "id": field(fields, "draftID")?,
                "issueId": field(fields, "id")?,
                "body": field(fields, "body")?
            }}),
        ),
        _ => return Ok(None),
    };
    Ok(Some((query, variables)))
}
