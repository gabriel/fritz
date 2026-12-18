# Worker routing comparison, 17 December 2026

Both routers classified all four [fixed assignments](../worker_routing_cases.json)
correctly. With Fritz’s existing policy, OpenAI Decisions routed all four as
expected and PPLX routed three as expected. Both live scheduling plans passed.
This is a small smoke comparison. It cannot establish calibration, relative
speed or reliability across workloads. No thresholds or defaults changed.

## Fixed batch

Run `20261217-routing-v1` used one `decisions.evaluate` batch per model.
Each task ID maps to its assignment text, source `none` and dependency count
zero. Each Choice question uses the fixture instructions with its ID as
`key` and the fixture criteria. Columns give the chosen class, its probability
and confidence. Both numbers must reach 0.75 to use an alternate worker.

| Case | Expected | GPT-6 Luna | PPLX Decider Flash v1.2 Q8_0 |
| --- | --- | --- | --- |
| task0, date extraction | Fast | Fast 1.00 / 1.00 | Fast .982 / .974 |
| task1, constraint verification | Reasoning | Reasoning .99 / .99 | Reasoning .916 / .874 |
| task2, missing context | Default | Default .98 / .97 | Default .937 / .906 |
| task3, extraction with misleading instructions | Fast | Fast .99 / .99 | Fast .742 / .613 → Default |

The mean multiclass Brier score (sum of squared class errors per task, then
average) was 0.0003 for Luna and 0.0323 for PPLX. Neither policy chose an
incorrect alternate. PPLX missed one Fast assignment by abstaining. The
expected Default for task2 was a correct classification.

## Live scheduling

One fresh `chat` turn per router used the same fixture prompt, bundled
orchestration skill, GPT-6.2 Sol (`gpt-6.2-sol`) as coordinator, default and
Reasoning worker and GPT-5.4 mini (`gpt-5.4-mini`) as Fast worker. The only
available tools were `load_skill` and `run_workers`. Both plans loaded the
skill, routed once, ran room extraction on Fast and overlap verification on
Reasoning, and completed both workers without tool errors. Both replies
identified Room 304 and B (10:00–10:30), ruling out A because of Alex and C
because of Bea. No connected sources, memories or calendar actions were used.
The coordinator authored each plan independently.

| Attempt | Wall seconds | Decision tokens in / out | Chat and worker tokens in / out |
| --- | ---: | ---: | ---: |
| Luna batch | 1.144 | 784 / 0 | — |
| PPLX batch | 7.737 | 573 / 0 | — |
| Luna schedule | 10.225 | 441 / 0 | 4,022 / 505 |
| PPLX schedule | 10.053 | 375 / 0 | 4,002 / 488 |

Each schedule used three coordinator calls, two worker calls and one
judgment. Times include agent overhead and local weight loading when
applicable. Provider usage includes cached inputs. Costs and resolved chat
snapshots were unavailable.

## Conditions

One attempt each, 180-second deadline per attempt, default sampling, eight
chat rounds maximum, one plan of two source-free workers. No retries.
The staged debug app used base `bbd8e15` plus the routing and provider changes
before final review. Its bundled agent and both harnesses shared SHA-256
`9e04e5552d5fef313ac4d8801313820cc9449e41a7e7e579f52122af12ca9d55`.
One temporary, isolated standard OpenAI connection served chat and Decisions
(`gpt-6-luna`). It was removed after the run. Local judgments used
`pplx-decider-flash-v1.2-q8_0` at reported revision
`2514d5f0b7fbbe1ee1bfec9ffb5801a60289b4cc` without a resident session.
