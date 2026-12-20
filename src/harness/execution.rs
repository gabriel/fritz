//! Validated execution contract. A plan has no IO, provider credentials or tool relay.
use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::atomic::{AtomicUsize, Ordering},
};

pub(super) const MAX_TASKS: usize = 4;
pub(super) const WORKER_LIMIT: usize = 4;
pub(super) const TOOL_LIMIT: usize = 64;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ExecutionPlan {
    pub tasks: Vec<Task>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Task {
    pub id: String,
    pub task: String,
    pub source: String,
    pub depends_on: Vec<String>,
}

impl ExecutionPlan {
    // Validation guarantees dependencies are earlier in the plan. Propagate even
    // through analysis tasks with no direct source of their own.
    pub fn restricted_tasks(
        &self,
        sources: &BTreeSet<String>,
        remote_chat: bool,
        remote_router: bool,
    ) -> Result<BTreeSet<String>> {
        ensure!(
            sources.iter().all(|s| matches!(
                s.as_str(),
                "folder" | "mail" | "calendar" | "reminders" | "history"
            )),
            "Unsupported local-only worker source. Review Project Settings → Advanced."
        );
        let mut restricted = BTreeSet::new();
        for task in &self.tasks {
            if sources.contains(&task.source)
                || task.depends_on.iter().any(|id| restricted.contains(id))
            {
                ensure!(
                    !remote_chat,
                    "Local-only worker sources require a Fritz local chat."
                );
                ensure!(
                    !remote_router,
                    "Local-only worker sources require local routing or fixed workers."
                );
                ensure!(
                    task.source != "web",
                    "Web workers cannot receive local-only reports."
                );
                restricted.insert(task.id.clone());
            }
        }
        Ok(restricted)
    }

    pub fn parse(arguments: &str, available: impl Fn(&str) -> bool) -> Result<Self> {
        let plan: Self = serde_json::from_str(arguments)
            .context("Include id, task, source and depends_on for each worker.")?;
        ensure!(
            (1..=MAX_TASKS).contains(&plan.tasks.len()),
            "Provide one to four tasks."
        );
        let mut previous = BTreeSet::new();
        for task in &plan.tasks {
            ensure!(
                (1..=40).contains(&task.id.len())
                    && task
                        .id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-')
                    && !task.task.trim().is_empty()
                    && task.task.len() <= 4096,
                "Provide a short worker ID and a nonempty assignment up to 4096 bytes."
            );
            ensure!(
                task.source == "none" || available(&task.source),
                "Choose an available read-only source or none."
            );
            let mut seen = BTreeSet::new();
            ensure!(
                task.depends_on
                    .iter()
                    .all(|id| previous.contains(id) && seen.insert(id)),
                "Dependencies must be unique IDs of earlier tasks."
            );
            ensure!(previous.insert(&task.id), "Use distinct worker IDs.");
        }
        Ok(plan)
    }
}

#[derive(Clone, Debug, Serialize)]
pub(super) struct Evidence {
    pub source: String,
    pub successful: usize,
    pub failed: usize,
    pub corrected: bool,
}

#[derive(Clone, Debug, Serialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub(super) enum TaskResult {
    Completed {
        report: String,
        evidence: Evidence,
    },
    Partial {
        report: String,
        evidence: Evidence,
        limitation: &'static str,
    },
    InsufficientEvidence {
        evidence: Evidence,
        missing: &'static str,
    },
    Failed {
        error: String,
    },
    Blocked,
}

impl TaskResult {
    pub fn verify(report: String, evidence: Evidence) -> Self {
        if evidence.source != "none" && evidence.successful == 0 {
            // Discard unsupported claims instead of circulating them as findings.
            Self::InsufficientEvidence {
                evidence,
                missing: "No successful read from the assigned source.",
            }
        } else if evidence.failed > 0 {
            Self::Partial {
                report,
                evidence,
                limitation: "At least one source read failed.",
            }
        } else {
            Self::Completed { report, evidence }
        }
    }

    pub fn status(&self) -> &'static str {
        match self {
            Self::Completed { .. } => "completed",
            Self::Partial { .. } => "partial",
            Self::InsufficientEvidence { .. } => "insufficient_evidence",
            Self::Blocked => "blocked",
            Self::Failed { .. } => "failed",
        }
    }

    pub fn completed(&self) -> bool {
        matches!(self, Self::Completed { .. })
    }
}

pub(super) type Reports = BTreeMap<String, TaskResult>;

enum State {
    Queued,
    Running,
    Finished(TaskResult),
}

pub(super) struct Execution<'a> {
    plan: &'a ExecutionPlan,
    states: BTreeMap<&'a str, State>,
}

impl<'a> Execution<'a> {
    pub fn new(plan: &'a ExecutionPlan) -> Self {
        Self {
            plan,
            states: plan
                .tasks
                .iter()
                .map(|t| (t.id.as_str(), State::Queued))
                .collect(),
        }
    }

    // Return owned reports so independent futures never borrow mutable scheduler state.
    pub fn start_ready(&mut self) -> Option<(&'a Task, Reports)> {
        for task in &self.plan.tasks {
            if !matches!(self.states[task.id.as_str()], State::Queued) {
                continue;
            }
            let reports = task
                .depends_on
                .iter()
                .map(|id| match &self.states[id.as_str()] {
                    State::Finished(result) => Some((id.clone(), result.clone())),
                    _ => None,
                })
                .collect::<Option<Reports>>();
            if let Some(reports) = reports {
                self.states.insert(&task.id, State::Running);
                return Some((task, reports));
            }
        }
        None
    }

    pub fn finish(&mut self, id: &str, result: TaskResult) -> Result<()> {
        let state = self.states.get_mut(id).context("Unknown worker ID.")?;
        ensure!(matches!(state, State::Running), "Worker is not running.");
        *state = State::Finished(result);
        Ok(())
    }

    pub fn into_reports(self) -> Result<Reports> {
        self.states
            .into_iter()
            .map(|(id, state)| match state {
                State::Finished(result) => Ok((id.to_owned(), result)),
                _ => anyhow::bail!("Worker dependencies could not be resolved."),
            })
            .collect()
    }
}

/// Per-turn ceilings. A caller can lower the runtime limits, never raise them.
#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", default, deny_unknown_fields)]
pub(super) struct ExecutionLimits {
    max_concurrency: usize,
    max_tool_calls: usize,
}

impl Default for ExecutionLimits {
    fn default() -> Self {
        Self {
            max_concurrency: 2,
            max_tool_calls: TOOL_LIMIT,
        }
    }
}

impl ExecutionLimits {
    pub fn validate(self) -> Result<()> {
        ensure!(
            (1..=2).contains(&self.max_concurrency)
                && (1..=TOOL_LIMIT).contains(&self.max_tool_calls),
            "Worker limits require 1–2 concurrent tasks and 1–64 shared tool calls."
        );
        Ok(())
    }
}

pub(super) struct ExecutionBudget {
    turns: AtomicUsize,
    calls: AtomicUsize,
    pub concurrency: usize,
}

impl ExecutionBudget {
    pub fn new(rounds: usize, resident: bool, limits: ExecutionLimits) -> Self {
        Self {
            turns: AtomicUsize::new(rounds),
            calls: AtomicUsize::new(limits.max_tool_calls),
            concurrency: if resident { 1 } else { limits.max_concurrency },
        }
    }

    pub fn can_correct(&self) -> bool {
        // One round to request the missing read, one to report, one for chat.
        self.turns.load(Ordering::Relaxed) >= 3 && self.calls.load(Ordering::Relaxed) > 0
    }

    pub(super) fn reserve_turn(&self, worker: bool) -> Result<()> {
        // Leave the coordinator a final round to report even if workers exhaust their share.
        self.turns
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |left| {
                left.checked_sub(1)
                    .filter(|remaining| !worker || *remaining > 0)
            })
            .map_err(|_| {
                anyhow::anyhow!("The chat and its workers reached the shared model turn limit.")
            })?;
        Ok(())
    }

    pub(super) fn reserve_calls(&self, count: usize, worker: bool) -> Result<()> {
        ensure!(
            self.turns.load(Ordering::Relaxed) > usize::from(worker),
            "The shared model turn limit leaves no round for these tool results."
        );
        self.calls
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |left| {
                left.checked_sub(count)
            })
            .map_err(|_| {
                anyhow::anyhow!("The chat and its workers reached the shared tool limit.")
            })?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn local_policy_follows_analysis_across_multiple_edges() {
        let mut plan = ExecutionPlan::parse(
            r#"{"tasks":[
          {"id":"a","task":"lookup","source":"calendar","depends_on":[]},
          {"id":"b","task":"derive","source":"none","depends_on":["a"]},
          {"id":"c","task":"review","source":"none","depends_on":["b"]},
          {"id":"d","task":"independent","source":"web","depends_on":[]}
        ]}"#,
            |_| true,
        )
        .unwrap();
        let sources = BTreeSet::from(["calendar".to_string()]);
        assert!(plan.restricted_tasks(&sources, true, false).is_err());
        assert!(plan.restricted_tasks(&sources, false, true).is_err());
        assert_eq!(
            plan.restricted_tasks(&sources, false, false).unwrap(),
            BTreeSet::from(["a".into(), "b".into(), "c".into()])
        );
        plan.tasks[2].source = "web".into();
        assert!(plan.restricted_tasks(&sources, false, false).is_err());
        assert!(
            plan.restricted_tasks(&BTreeSet::new(), true, true)
                .unwrap()
                .is_empty()
        );
    }

    use super::*;

    #[test]
    fn shared_reservations_are_atomic_and_leave_one_final_turn() -> Result<()> {
        let limits = ExecutionLimits {
            max_tool_calls: 3,
            ..Default::default()
        };
        let budget = ExecutionBudget::new(3, true, limits);
        assert_eq!(budget.concurrency, 1);
        budget.reserve_turn(false)?;
        budget.reserve_calls(1, false)?;
        assert!(budget.reserve_calls(3, true).is_err());
        budget.reserve_calls(2, true)?;
        budget.reserve_turn(true)?;
        assert!(budget.reserve_turn(true).is_err());
        budget.reserve_turn(false)?;
        assert!(budget.reserve_turn(false).is_err());
        Ok(())
    }

    #[test]
    fn synthetic_verification_cases() {
        let cases: serde_json::Value =
            serde_json::from_str(include_str!("../../evals/worker_verification_cases.json"))
                .unwrap();
        for case in cases.as_array().unwrap() {
            let result = TaskResult::verify(
                "claim".into(),
                Evidence {
                    source: case["source"].as_str().unwrap().to_string(),
                    successful: case["successful"].as_u64().unwrap() as usize,
                    failed: case["failed"].as_u64().unwrap() as usize,
                    corrected: false,
                },
            );
            let receipt = serde_json::to_value(&result).unwrap();
            assert_eq!(case["expected"], result.status());
            assert_eq!(receipt["status"], case["expected"]);
            assert_eq!(result.completed(), case["canDelegate"].as_bool().unwrap());
            if result.status() == "insufficient_evidence" {
                assert!(receipt.get("report").is_none());
            }
        }
    }

    #[test]
    fn fan_in_waits_for_both_results_and_rejects_duplicate_completion() -> Result<()> {
        let plan = ExecutionPlan::parse(
            r#"{"tasks":[
          {"id":"a","source":"none","task":"A","depends_on":[]},
          {"id":"b","source":"none","task":"B","depends_on":[]},
          {"id":"c","source":"none","task":"C","depends_on":["a","b"]}
        ]}"#,
            |_| false,
        )?;
        let mut run = Execution::new(&plan);
        assert_eq!(run.start_ready().unwrap().0.id, "a");
        assert_eq!(run.start_ready().unwrap().0.id, "b");
        run.finish(
            "b",
            TaskResult::Failed {
                error: "missing".into(),
            },
        )?;
        assert!(run.finish("b", TaskResult::Blocked).is_err());
        assert!(run.start_ready().is_none());
        run.finish(
            "a",
            TaskResult::Completed {
                report: "ok".into(),
                evidence: Evidence {
                    source: "none".into(),
                    successful: 0,
                    failed: 0,
                    corrected: false,
                },
            },
        )?;
        let (task, reports) = run.start_ready().unwrap();
        assert_eq!(task.id, "c");
        assert!(reports["a"].completed() && !reports["b"].completed());
        run.finish("c", TaskResult::Blocked)?;
        assert!(matches!(run.into_reports()?["c"], TaskResult::Blocked));
        Ok(())
    }
}
