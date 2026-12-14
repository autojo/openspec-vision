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

## 4. Independent review findings

- [x] 4.1 P2: validate `--profile`/config before claims, journal writes or early
      returns on dispatch, retrigger, resume and mission next; decide whether
      `--profile` overrides the recorded runner or is refused there; add
      `--profile` to those usage errors; test unknown profiles and
      profile-versus-recorded runner on all paths
- [x] 4.2 P2: make the `agent` override work for apply, Claude and review, or
      narrow the schema/docs/status to what is supported; state the review
      profile rule explicitly; test apply, Claude and review overrides
- [x] 4.3 P2: make tagged/untagged plan/review identities unambiguous (separator
      or tuple hash), validate usable unique tags, and test `foo-bar`/`bar foo`
      collisions, case/punctuation tags and empty-normalizing tags
- [x] 4.4 P2: make the DeepSeek README/skill example self-contained with the
      runners it references (or use defined ones) and verify the published
      block passes `model_config_validate`, not only `tomllib`
- [x] 4.5 P3: make aggregate `boss status --json` report the profile and
      resolved agents when there are no applies; test an empty profiled state
- [x] 4.6 P3: test `BOSS_PROFILE` resolution, explicit-over-env precedence,
      unknown profiles and unset it in the test helpers; cover retrigger/resume/
      mission next and the agent override outside plan

## 5. Second DeepSeek review findings

- [x] 5.1 P2: the published DeepSeek-only example uses a native OpenCode apply
      runner that cannot pin the model. Use the ACP DeepSeek apply runner (or a
      pinned form), update README/skill snippets, and verify the published
      apply runner resolves with `.model.status` not `unpinned` through the real
      dispatch path
- [x] 5.2 P3: a partial review-tab close failure keeps every sidecar. Handle
      each reviewer sidecar independently (close or mark dead), keep only the
      unclosed one, and test a partial close failure
- [x] 5.3 P3: update the stale README/skill/design paragraphs that omit the
      profile agents, tagged identities and multiple-reviewer files; verify the
      new resolution order and file names
- [x] 5.4 P3: reject `--profile` on non-next `boss mission` actions (or use it
      consistently); add a usage test
- [x] 5.5 P3: text status prints the resolved agent name/tag (and runner), not
      only the runner under "resolved agents"; update the test
- [x] 5.6 P3: canonicalize/validate explicit `--runner` tags and check
      uniqueness against role agents; add a case/punctuation collision test
- [x] 5.7 P3: clear/set `BOSS_PROFILE` on the inline mission-next test at
      tests/run.sh:1484 and audit remaining direct env invocations; verify the
      suite passes with an exported profile
