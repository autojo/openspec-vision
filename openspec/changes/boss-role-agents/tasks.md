# Tasks

## 1. Config and resolution

- [x] 1.1 Parse `[agents.plan|apply|review.<name>]` and
      `[profiles.<name>]` with validation of unknown roles/agents; verify a
      clear config error and no side effect on an unknown name
- [x] 1.2 Extend the runner resolution to `--profile`/`BOSS_PROFILE` and the
      order explicit `--runner` > bullet > profile agent > `[roles]` >
      `default`; verify each step and that `[roles]` is never modified
- [x] 1.3 Add `--profile` to commands and `boss session`, and show the profile
      and resolved agents in `boss status --json`; verify the JSON fields
- [x] 1.4 Document named agents, profiles and the DeepSeek-only example in
      README and the skill; verify the snippet parses without editing the live
      `boss.toml`

## 2. Tagged identities

- [x] 2.1 Tag plan agent/tab/state with `plan-<tag>-<scope>`; verify two plan
      agents on one scope get distinct tabs and no collision
- [x] 2.2 Tag review agent/tab/sidecar/wake and report paths with the tag;
      verify two reviewers of one change keep separate files and wakes
- [x] 2.3 Keep untagged names and existing state readable; verify the
      compatibility path and the old review file path
- [x] 2.4 Update the shared skill block for profiles and multiple reviewers
      (synchronise vision and boss); verify the drift test

## 3. Verification

- [x] 3.1 Add tests for resolution, profiles, tags, status and compatibility;
      run `./tests/run.sh` and `openspec validate --all --strict`; verify green
- [x] 3.2 Update the release notes/version and verify the runtime manifest
