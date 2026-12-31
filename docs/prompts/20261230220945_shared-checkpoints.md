## Follow-up request

move the MLX and Safetensors models into the shared model catalog too so they can be updated without releasing a new version of Hancho

## Delegated prompt for GPT-6 Luna

Monitor the PR for branch codex/hancho-catalog-checkpoints in gabriel/fritz from /tmp/hancho-fritz-84. Follow AGENTS.md, rely on runner-ci for tests, fix failures, commit and push necessary changes and monitor again. Notify me immediately if the commit changes for downstream pins. Do not merge.

## Follow-up for GPT-6 Luna

I found that swift-component-catalog also pins model-catalog. I am updating the component pin in Fritz directly. Please monitor the new push as well, no changes needed on your side for dependency resolution.
