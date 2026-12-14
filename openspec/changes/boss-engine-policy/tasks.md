# Tasks

## 1. Engine policy

- [ ] 1.1 Add `engines` lookup on `[models]` entries with model-key and
      `expect` matching, and the engine derivation (native kind, ACP command);
      verify unit tests for both engine kinds and an absent list
- [ ] 1.2 Call the check in `model_gate_dispatch`, plan start, review start and
      `boss session` before any side effect; verify `engine_not_allowed` and
      zero tabs/worktrees created
- [ ] 1.3 Document the DeepSeek-only/OpenCode rule and the native runners in
      README; verify the snippet parses and no live config is edited

## 2. Skill and tests

- [ ] 2.1 Add the no-replacement-runner rule to "Model errors" in the shared
      block and synchronise both skills; verify the drift test and the new text
- [ ] 2.2 Add tests for the engine rule and the skill text; run
      `./tests/run.sh` and `openspec validate --all --strict`; verify green
