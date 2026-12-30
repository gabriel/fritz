# Update Hancho libraries

## User request

Update out of date libraries:
```
Built /Users/local/projects/hancho/dist/Hancho.app
Library                    Version  Commit        Out of date   Date (UTC)  Commit title
fritz                      -        7f1ec4b24a79                2026-12-29  Use the shared memory Overview and Details tabs (#433)
llama.cpp                  -        6a72ead8115d  2bbde6cd123c  2026-12-20  model : add Quark (QuarkForCausalLM) (#34041)
                                                  Latest        2026-12-29  mtmd : use direct depthwise conv in mobilenetv5 (#36115)
model-catalog              -        47fb4c3ef0d6                2026-12-29  Centralize model scores and publish both websites and signed app catalogs on merge (#18)
sparkle                    2.11.1   7653e0fd5fed                2026-12-22  Update Package management files for version 2.11.1
swift-component-catalog    -        5fcb610755b9                2026-12-29  Merge pull request #18 from gabriel/codex/simplify-memory-popover
swift-concurrency-extras   1.4.3    8a4260f73734                2026-10-14  Fix Task.never() trap when cancelled before suspending. (#78)
swift-forms-ui             -        5e31d464141e  5381551fcaef  2026-12-22  feat(forms): add native inline search for macOS and iOS (#3)
                                                  Latest        2026-12-24  Add an interactive Forms Gallery, new inputs and layout examples (#5)
swift-settings-ui          0.1.8    a5306765dc11  0.1.9         2026-12-16  Add searchable settings navigation and descriptive form rows (#4)
swiftui-math               0.1.0    0b5c2cfaaec8                2026-01-11  Merge pull request #2 from gonzalezreal/prepare-for-release
textual                    0.5.0    01b51875a540                2026-06-15  Enable link interaction in table (#48)
Cargo (crates.io)  anyhow 1.0.105, futures-util 0.3.34, getrandom 0.2.17, getrandom 0.3.4, getrandom 0.4.4, hex 0.4.3, http-body-util 0.1.5, hyper 1.13.1, hyper-util 0.1.22, jsonschema 0.46.10, serde 1.0.230, serde_json 1.0.157, sha2 0.11.3, subtle 2.6.1, tempfile 3.27.0, time 0.3.55, tokio 1.55.0, tokio-util 0.7.20, toml_edit 0.25.22+spec-1.1.0
```

## Delegated PR checks

> Monitor all automatic checks on gabriel/fritz branch codex/update-forms-settings in /Users/local/projects/hancho-libs-fritz with GitHub CLI. Diagnose failures, coordinate before edits, fix related failures, commit, push and recheck any updated head. Do not merge, deploy, launch apps or run GUI tests locally. Clean up monitoring processes and report the tested SHA and run links. This prompt is logged.

## User follow-up

> Merge all three PRs in order and update the pins to the merged commits.

## Delegated verification before merge

> Monitor the updated head of gabriel/fritz #438 in /Users/local/projects/hancho-libs-fritz using GitHub CLI. Follow all automatic PR checks to completion before merge. Diagnose failures, coordinate before edits, fix related failures, commit, push and recheck any updated head. Do not merge, deploy, launch apps or run GUI tests locally. Clean up monitors and report the tested SHA and run link. This prompt is logged.
