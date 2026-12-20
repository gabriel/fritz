//! Eligibility snapshot for explicitly authorized targets. Only workload data reaches the classifier.
use super::{ContextSettings, Input, execution::Task, routing::WorkerModel};
use crate::{config::ProviderKind, provider::model_context};
use anyhow::{Result, ensure};
use std::collections::{BTreeMap, BTreeSet};

pub(super) struct Assignment {
    pub role: String,
    pub reason: String,
}

pub(super) struct Capabilities {
    resident: bool,
    text: bool,
    tools: Option<bool>,
    pub input: u64,
    pub input_rate: Option<f64>,
}

impl Capabilities {
    pub fn resolve(model: &WorkerModel, parent: &Input, mut context: ContextSettings) -> Self {
        let connection = &model.connection;
        let id = &model.model;
        if parent.connection.id != connection.id || parent.request.model != *id {
            context.reported_context = None;
        }
        let info = model_context::worker_metadata(connection, id);
        Self {
            resident: connection.provider == ProviderKind::Fritz,
            text: info["modalities"]["output"]
                .as_array()
                .is_none_or(|items| items.iter().any(|m| m == "text")),
            tools: info["tool_call"]
                .as_bool()
                .map(|native| native || model_context::emulates_tools(connection, id)),
            input: context.budget(connection, id, None).input,
            input_rate: info["cost"]["input"].as_f64(),
        }
    }
}

pub(super) struct Candidates {
    eligible: BTreeSet<String>,
    configured: usize,
}

impl Candidates {
    pub fn resolve(
        registry: &BTreeMap<String, Capabilities>,
        task: &Task,
        local: bool,
        tokens: u64,
    ) -> Result<Self> {
        let eligible: BTreeSet<_> = registry
            .iter()
            .filter(|(_, c)| {
                c.text
                    && (task.source == "none" || c.tools != Some(false))
                    && (!local || c.resident)
                    && tokens <= c.input
            })
            .map(|(role, _)| role.clone())
            .collect();
        ensure!(
            eligible.contains("default"),
            "The default worker cannot handle this task's source, location, text output or input size. Review Project Settings → Advanced."
        );
        Ok(Self {
            eligible,
            configured: registry.len(),
        })
    }

    pub fn route(&self) -> bool {
        self.eligible.len() > 1
    }

    pub fn select(&self, role: &str, reason: &str) -> Assignment {
        let (role, reason) = if self.configured == 1 {
            ("default", "Fixed model")
        } else if !self.route() || !self.eligible.contains(role) {
            ("default", "Specialist ineligible")
        } else {
            (role, reason)
        };
        Assignment {
            role: role.into(),
            reason: reason.into(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn location_tools_and_context_constrain_the_classification() {
        let model = |resident, tools| Capabilities {
            resident,
            tools,
            text: true,
            input: 1000,
            input_rate: None,
        };
        let registry = BTreeMap::from([
            ("default".into(), model(true, Some(true))),
            ("fast".into(), model(false, Some(false))),
            ("reasoning".into(), model(false, None)),
        ]);
        let mut task = Task {
            id: "a".into(),
            task: "lookup".into(),
            source: "mail".into(),
            depends_on: vec![],
        };
        let resolve =
            |task: &Task, local, tokens| Candidates::resolve(&registry, task, local, tokens);
        assert!(!resolve(&task, true, 1000).unwrap().route());
        assert!(resolve(&task, false, 1001).is_err());
        let candidates = resolve(&task, false, 900).unwrap();
        assert_eq!(candidates.select("fast", "match").role, "default");
        assert_eq!(candidates.select("reasoning", "match").role, "reasoning");
        task.source = "none".into();
        assert_eq!(
            resolve(&task, false, 900)
                .unwrap()
                .select("fast", "match")
                .role,
            "fast"
        );
    }
}
