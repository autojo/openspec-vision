#!/usr/bin/env bash
# Regression case: release-limits
# shellcheck source=../lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)/lib.sh"

# 16. Version, manifest, generated wrappers and installer in a temporary HOME.
new_stub_state install
version_out="$(run_boss --version)"
check_contains "version: names 2.11.0" "2.11.0" "$version_out"
manifest_out="$("$ROOT/scripts/runtime-manifest.sh" --verify 2>&1)"; rc=$?
check_eq "manifest: verify passes" "0" "$rc"
check_contains "manifest: verify output" "runtime matches the manifest" "$manifest_out"
wrap_out="$("$ROOT/scripts/gen-commands.sh" --check 2>&1)"; rc=$?
check_eq "wrappers: generated check passes" "0" "$rc"
check_contains "wrappers: current" "command wrappers are current" "$wrap_out"
check_contains "docs: README project-local config" "no global \`boss.toml\` is created or read" "$(cat "$ROOT/README.md")"
check_contains "docs: CHANGELOG 2.0.0" "## 2.0.0" "$(cat "$ROOT/CHANGELOG.md")"
# installer in a temporary HOME
IHOME="$TMP/install-home"
mkdir -p "$IHOME"
inst_out="$(env PATH="$BIN:$PATH" HOME="$IHOME" "$REAL_SHELL" "$ROOT/install.sh" 2>&1)"; rc=$?
check_eq "installer: succeeds" "0" "$rc"
check_contains "installer: installed boss skill" "installed $IHOME/.config/opencode/skills/boss" "$inst_out"
check_eq "installer: boss skill installed" "present" "$([ -f "$IHOME/.config/opencode/skills/boss/SKILL.md" ] && echo present || echo absent)"
check_eq "installer: Codex boss skill installed" "present" "$([ -f "$IHOME/.agents/skills/boss/SKILL.md" ] && echo present || echo absent)"
check_eq "installer: no vision skill" "absent" "$([ -e "$IHOME/.config/opencode/skills/vision" ] && echo present || echo absent)"
check_eq "installer: runtime installed" "present" "$([ -x "$IHOME/.local/bin/boss" ] && echo present || echo absent)"
check_eq "installer: no global config created" "absent" "$([ -e "$IHOME/.config/openspec-boss/boss.toml" ] && echo present || echo absent)"
check_eq "installer: no retired ACP binary" "absent" "$([ -e "$IHOME/.local/bin/boss-acp" ] && echo present || echo absent)"
installed_version="$(env HOME="$IHOME" "$IHOME/.local/bin/boss" --version 2>&1)"
check_contains "installer: installed version" "2.11.0" "$installed_version"
check_eq "installer: request runtime installed" "present" "$([ -f "$IHOME/.local/bin/boss-request.sh" ] && echo present || echo absent)"
uninst_out="$(env PATH="$BIN:$PATH" HOME="$IHOME" "$REAL_SHELL" "$ROOT/install.sh" --uninstall 2>&1)"; rc=$?
check_eq "installer: uninstall succeeds" "0" "$rc"
check_contains "installer: uninstall reports wrappers removed" "removed the boss command wrappers" "$uninst_out"
check_eq "installer: skill removed" "absent" "$([ -e "$IHOME/.config/opencode/skills/boss" ] && echo present || echo absent)"
check_eq "installer: runtime removed" "absent" "$([ -e "$IHOME/.local/bin/boss" ] && echo present || echo absent)"

# 17. Prompt delivery failure keeps worker-turn ownership consistent and
# apply/fix prompts leave the acceptance suite to the runtime.
new_stub_state prompt-cleanup
locked_apply="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; compose_apply_prompt "/p" "c" "{\"kind\":\"opencode\",\"apply\":\"/opsx-apply {change}\"}" "branch" "TMPDIR=/x npm test"' _ "$ROOT")"
check_contains "prompt suite: apply runtime owns acceptance" "boss runtime owns the acceptance test gate" "$locked_apply"
check_contains "prompt suite: apply allows focused diagnostics" "focused diagnostics" "$locked_apply"
check_not_contains "prompt suite: apply omits full suite command" "TMPDIR=/x npm test" "$locked_apply"
check_not_contains "prompt suite: apply omits run-locked" "boss run-locked" "$locked_apply"
locked_fix="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; compose_test_fix_prompt "/p" "c" "fail" "2" "tail" "npm test"' _ "$ROOT")"
check_contains "prompt suite: test fix runtime owns acceptance" "boss runtime owns the acceptance test gate" "$locked_fix"
check_contains "prompt suite: test fix allows focused diagnostics" "focused diagnostics" "$locked_fix"
check_not_contains "prompt suite: test fix omits run-locked" "boss run-locked" "$locked_fix"
check_not_contains "prompt suite: test fix omits configured suite" "Configured test command" "$locked_fix"
locked_review="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; compose_review_fix_prompt "/p" "c" "finding" "npm test"' _ "$ROOT")"
check_contains "prompt suite: review fix runtime owns acceptance" "boss runtime owns the acceptance test gate" "$locked_review"
check_contains "prompt suite: review fix allows focused diagnostics" "focused diagnostics" "$locked_review"
check_not_contains "prompt suite: review fix omits run-locked" "boss run-locked" "$locked_review"
P_PCF="$TMP/proj-prompt-cleanup"
make_project "$P_PCF" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_PCF/boss.toml"
seed_change "$P_PCF" "pcf"
git -C "$P_PCF" add openspec/changes/pcf
git -C "$P_PCF" commit -qm "seed pcf"
err="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled HERDR_STUB_PROMPT_ERROR_FILE="$P_PCF/partial.txt" \
  BOSS_AGENT_PROMPT_GRACE_MS=50 run_boss_fail dispatch pcf --project "$P_PCF" --runner opencode 2>&1)"; rc=$?
check_eq "prompt failure: dispatch exits nonzero" "1" "$rc"
check_contains "prompt failure: error token" "prompt_failed" "$err"
check_eq "prompt failure: baseline finished" "null" "$(jq -r '.active.turn_baseline // "null"' "$P_PCF/.boss/state.json")"
check_contains "prompt failure: worker edit owned" "partial.txt" "$(jq -r '.active.owned_paths // [] | join(",")' "$P_PCF/.boss/state.json")"
out="$(run_boss run --project "$P_PCF" --once --json)"
check_eq "prompt failure: resume finishes change" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "prompt failure: resume archived change" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"

# 18. Optional [limits] project config, validation, environment overrides and
# resolved reporting.
new_stub_state limits-config
P_LIM="$TMP/proj-limits"
make_project "$P_LIM"
out="$(run_boss config-json --project "$P_LIM")"
check_eq "limits config: default apply fix rounds" "3" "$(printf '%s' "$out" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "limits config: default review rounds" "5" "$(printf '%s' "$out" | jq -r '.limits.max_review_rounds')"
P_LIM2="$TMP/proj-limits-values"
make_project "$P_LIM2" $'[limits]\nmax_apply_fix_rounds = 6\nmax_review_rounds = 20'
out="$(run_boss config-json --project "$P_LIM2")"
check_eq "limits config: project apply fix rounds" "6" "$(printf '%s' "$out" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "limits config: project review rounds" "20" "$(printf '%s' "$out" | jq -r '.limits.max_review_rounds')"
out="$(BOSS_MAX_APPLY_FIX_ROUNDS=7 BOSS_MAX_REVIEW_ROUNDS=9 run_boss config-json --project "$P_LIM2")"
check_eq "limits config: env override apply fix rounds" "7" "$(printf '%s' "$out" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "limits config: env override review rounds" "9" "$(printf '%s' "$out" | jq -r '.limits.max_review_rounds')"
P_INIT="$TMP/proj-limits-init"
mkdir -p "$P_INIT/openspec"
run_boss init --project "$P_INIT" >/dev/null 2>&1
check_contains "limits init: template has limits comment" "# max_review_rounds = 5" "$(cat "$P_INIT/boss.toml")"
P_BADLIM="$TMP/proj-limits-bad"
make_project "$P_BADLIM"
for lim_case in \
  $'max_apply_fix_rounds = 0' \
  $'max_review_rounds = "5"' \
  $'max_review_rounds = 1.5' \
  $'unknown_limit = 2'; do
  cat >"$P_BADLIM/boss.toml" <<EOF
[roles]
apply = "opencode"
[runners.opencode]
kind = "opencode"
model = "deepseek/deepseek-flash"
[limits]
$lim_case
EOF
  err="$(run_boss_fail config-json --project "$P_BADLIM")"; rc=$?
  check_eq "limits config: invalid $(printf '%s' "$lim_case" | tr ' ' '_') rejected" "1" "$rc"
  check_contains "limits config: invalid $(printf '%s' "$lim_case" | tr ' ' '_') token" "invalid_limits_config" "$err"
done
cat >"$P_BADLIM/boss.toml" <<'EOF'
[roles]
apply = "x"
[runners.x]
kind = "codex"
limits = "bad"
EOF
# limits as a runner field is still an unknown runner-related table? Use a
# top-level non-table limits value instead.
cat >"$P_BADLIM/boss.toml" <<'EOF'
limits = "bad"
[roles]
apply = "x"
[runners.x]
kind = "codex"
EOF
err="$(run_boss_fail config-json --project "$P_BADLIM")"; rc=$?
check_eq "limits config: non-table rejected" "1" "$rc"
check_contains "limits config: non-table token" "invalid_limits_config" "$err"
err="$(BOSS_MAX_APPLY_FIX_ROUNDS=0 run_boss_fail config-json --project "$P_LIM2")"; rc=$?
check_eq "limits config: invalid env rejected" "1" "$rc"
check_contains "limits config: invalid env token" "invalid_limits_config" "$err"
lim_doc="$(run_boss doctor --project "$P_LIM2" --json)"
check_eq "limits doctor: ok" "ok" "$(printf '%s' "$lim_doc" | jq -r '.checks[] | select(.id=="limits") | .status')"
check_contains "limits doctor: names values" "max_apply_fix_rounds=6; max_review_rounds=20" "$(printf '%s' "$lim_doc" | jq -r '.checks[] | select(.id=="limits") | .hint')"
lim_status="$(run_boss status --project "$P_LIM2" --json)"
check_eq "limits status: effective apply" "6" "$(printf '%s' "$lim_status" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "limits status: effective review" "20" "$(printf '%s' "$lim_status" | jq -r '.limits.max_review_rounds')"
check_eq "limits status: budget apply" "0/6" "$(printf '%s' "$lim_status" | jq -r '"\(.budgets.apply_fix_rounds)/\(.budgets.max_apply_fix_rounds)"')"
lim_text="$(run_boss status --project "$P_LIM2")"
check_contains "limits status text: limits line" "limits: max_apply_fix_rounds=6 max_review_rounds=20" "$lim_text"
check_contains "limits status text: budget line" "budget window: test-fix 0/6, review 0/20" "$lim_text"

finish_case
