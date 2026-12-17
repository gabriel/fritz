# FritzClaw

FritzClaw comprises two Rust libraries maintained in this repository. The
Cargo workspace builds them from source alongside Fritz.

- `fritzclaw-runtime` drives bounded model turns and dispatches validated tool
  calls in order. Fritz supplies providers, native conversation history,
  permissions, and tools through its host interfaces.
- `fritzclaw-memory` provides editable personal memory and FTS5 keyword
  ranking. It opens the existing `personal-memory/memory/brain.db` store in
  place. The app supplies saved memories separately from the transcript.

The optional [worker tool](protocol.md#worker-orchestration) runs fresh
FritzClaw sessions inside the turn's existing harness. Each worker keeps its
own provider history. Only its final answer returns to the coordinator.
The host reserves model rounds and tool batches against shared limits and
filters the worker's tools before dispatch.

Fritz adapts [ZeroClaw's autonomy levels](https://docs.zeroclaw.com/stable/en/security/autonomy.html)
to its attached-folder tools. The desktop app resolves a chat's saved permission
with the Settings default, then passes it to the harness per request. The Rust
host uses it to select the tools it registers. FritzClaw validates each batch
against that set before dispatch, and the file tools validate paths against the
attached folder before accessing files. On macOS, write access includes sending
individual regular files to the system Trash. Shell access is a separate
capability and runs with the user's OS permissions. See [folder access and
limits](folder-actions.md) for setup.

The following ZeroClaw 0.9.0 sources at commit
[`6c78ba5`](https://github.com/zeroclaw-labs/zeroclaw/tree/6c78ba59bce6a3d5079cf0c0310488770e264ad4)
were adapted under the MIT license.

- [SQLite memory and tests](https://github.com/zeroclaw-labs/zeroclaw/blob/6c78ba59bce6a3d5079cf0c0310488770e264ad4/crates/zeroclaw-memory/src/sqlite.rs)
  supplied the memory queries, FTS5 term escaping and BM25 ranking, and
  the quoted-query and prefix matching cases.
- [SQLite schema](https://github.com/zeroclaw-labs/zeroclaw/blob/6c78ba59bce6a3d5079cf0c0310488770e264ad4/crates/zeroclaw-config/src/schema/v2.rs)
  supplied the persisted table layout and default agent convention.
- [Turn loop](https://github.com/zeroclaw-labs/zeroclaw/blob/6c78ba59bce6a3d5079cf0c0310488770e264ad4/crates/zeroclaw-runtime/src/agent/turn/mod.rs)
  and [tool execution](https://github.com/zeroclaw-labs/zeroclaw/blob/6c78ba59bce6a3d5079cf0c0310488770e264ad4/crates/zeroclaw-runtime/src/agent/tool_execution.rs)
  supplied bounded iteration, per-round tool selection, and sequential
  dispatch. The wrapper cancellation test was adapted to exercise a dropped
  FritzClaw run. Fritz's existing host tests also cover the embedder boundary.

The [ZeroClaw MIT notice](../resources/licenses/ZeroClaw-LICENSE-MIT.txt) ships
with the app.
