# Fritz architecture review · 17 December 2026

Design snapshot at [f05e749](https://github.com/gabriel/fritz/tree/f05e749).
For current behavior see [architecture and storage](architecture.md) and
[the private protocol](protocol.md). The proposals below record design intent.
They do not grant additional access to tools or providers.

## What I would keep

I would keep roughly 80% of the architecture in a new design. Native SwiftUI
owns desktop permissions and interaction. Rust owns provider adapters, local
inference and bounded execution. The app supervises children over private pipes.
Local inference retains expensive weights across turns. Decision Models answer
typed questions independently of conversational models. Each workspace has
SQLite storage and a Keychain namespace. Users explicitly select worker models.
Read-only workers and on-demand skills limit authority and prompt size.

The model proposes work, Fritz authorizes it and the runtime executes it.
Keep these responsibilities distinct.

## Logical design

```mermaid
flowchart TD
    UI[SwiftUI application] <--> WS[Workspace runtime]
    WS --> Policy[Permissions and policy]
    WS --> Context[Context and memory]
    WS --> Orch[Orchestration engine]
    Orch --> Router[Decision engine]
    Orch --> Scheduler[Task scheduler]
    Scheduler --> Models[Model runtime]
    Scheduler --> Tools[Tool registry]
    Policy --> Scheduler
    Context --> Models
    Orch --> Events[Execution events]
    Models --> Events
    Tools --> Events
    Events --> DB[(Workspace storage)]
    Events --> UI
```

These components can share existing processes. Avoid a process per worker,
a desktop HTTP control plane, microservices, speculative vector storage,
recursive delegation, model-granted permissions and unreviewed policy learning.

## Five implementation slices

1. **Execution contracts.** Extract validated plans, tasks, dependencies,
   assignments, outcomes and lifecycle from the chat tool. Centralize shared
   budgets. At review time one plan admits four tasks, two concurrent remote
   workers or one resident worker, four rounds and four calls per worker,
   64 calls per turn and 600 seconds. Preserve a synthesis round. Track actual
   usage separately because compaction, retries and decisions can make more
   provider requests than model rounds. Longer term, consider monetary and
   token ceilings, pausing, resumability and scheduled work.
2. **Execution events.** Replace dependence on parsing human-facing activity
   with versioned, durable, correlated events for plan acceptance, routing,
   model selection, reads and task outcomes. Record timing, usage, routing
   reasons and known cost. Keep prompts, evidence and reports out of the log.
   Support timeline reconstruction and diagnosis after interruption.
3. **Data governance.** A local calendar worker can pass a report to a remote
   analysis worker with no calendar tools. Propagate source provenance across
   the graph and check destinations before classification, inference, web
   disclosure and returning results. A local-only preference must survive
   intermediate tasks. Treat derived reports as sensitive too.
4. **Model registry and routing.** Resolve authorized targets against one
   capability contract. Consider execution location, tools, context, residency,
   pricing, latency and model availability. Apply deterministic eligibility
   before scoring. Map a workload class only to explicit choices. The current
   0.75 confidence and probability thresholds are policy choices. In the
   [small comparison](../evals/results/2026-12-17-worker-routing.md), both
   routers classified four tasks correctly and PPLX deferred one. This cannot
   calibrate a production threshold. Measure performance by workload before
   changing defaults.
5. **Verification and evaluation.** A returned string can describe a failed
   read. Track evidence, findings, missing information and limitations
   separately from transport success. Distinguish complete, partial,
   insufficient, failed, blocked and cancelled work. Bound corrective attempts
   by the original authority and budget. Benchmark routing and verification
   against labeled, synthetic tasks before enabling adaptive behavior.

## Further work

Resolve credentials lazily. Avoid full inventory scans for exact decisions.
Share preview and execution preparation. Separate desktop dispatch from
ChatStore. Measure contention before multiplexing the single host-tool relay
or adding per-source concurrency. Prioritize local decisions when routing,
memory and explicit judgments contend for the same slot. Longer-lived work
needs explicit retention, revocation and recovery rules before it can resume.
