# Model runtime notes for Fritz

## User request

> On the README and bottom of home page of both Hancho and Fritz, list the technical details used the run the models and harness.
>
> - llama.cpp (show version, date of library and any special optimizations we use), anything that is interesting in a technical perspective
> - Freefall for
> - Rig for harness and our customizations
> - Orchestration skill from Orca (for Fritz only)
> - etc etc

> Is there a similar project like Freefall but for BrowserUse? I'd love to use an open source library. Do some deep research

> We have a "page_observation" library... can we borrow ideas from these browser use open source projects instead of using them directly.

## Delegated PR monitoring

> Monitor PR #419 in gabriel/fritz after the README and homepage runtime documentation update. Check the website and catalog job, the Mac mini build and tests, and the aggregate result for the latest head. Use --repo github.com/gabriel/fritz on gh commands. Diagnose and fix any failures introduced by this change, commit and push fixes, then monitor each updated head again. Follow AGENTS.md, leave unrelated changes alone, use runner-ci for tests, and report the final SHA, checks, run link and blockers. Do not merge the PR or launch local apps.
