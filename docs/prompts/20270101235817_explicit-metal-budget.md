# Explicit Metal budget

## User requests

> [5/135] Muse Glimmer 1.5 30B UD-IQ4_XS · 14.60 GiB · gguf-99ffe674d68fe1fa
>   Using installed weights
>   Checking size and SHA-256 of Muse-Glimmer-1.5-30B-UD-IQ4_XS.gguf
>   Starting memory monitor · 14.65 GiB free and cached · normal pressure
>   Loading verified weights into a fresh Hancho host
> Warning: NFS locking unavailable (ENOLCK). Keep model files unchanged during evaluation.
> The model and chat exceed the current 14.08 GiB Metal budget by about 66 MiB. Close other apps or choose a smaller model.
>   Saved gguf-99ffe674d68fe1fa · memory · peak pressure normal · 83.7s total
>
> 66MB seems awfully close to be dismissed... is that really a hard cutoff?

> Why not just try and let it load and then if it runs out of memory let that be the failure mode?

> that error said there was a 14GB budget on a 24GB mac mini.. is that really the threshold? Why can't we do better

> Let's do that. Use the full recommended Metal working set for explicit loads and evals, keep the memory pressure safeguards.
>
> Can we test it on this machine as if it were only 24GB total?

## Delegated prompt

Monitor gabriel/fritz branch codex/full-metal-explicit PR through all checks, including the Mac mini and aggregate. Fix change-related failures in /tmp/hancho-metal-fritz, commit and push fixes and recheck each new head. Notify me before editing so I can update the Hancho pin. Do not merge, deploy, launch apps or run tests locally. Report final SHA, checks and blockers. This prompt is logged.
