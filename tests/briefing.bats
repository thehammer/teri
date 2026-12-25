#!/usr/bin/env bats
# Tests for teri-briefing
bats_require_minimum_version 1.5.0

load helpers.bash

setup() {
  export TERI_DATA_HOME
  TERI_DATA_HOME="$(mktemp -d -t teri-test-XXXXXX)"
  TERI_REPO_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
  export TERI_REPO_ROOT
  export PATH="${TERI_REPO_ROOT}/bin:${PATH}"
  teri-todo init >/dev/null 2>&1

  # Create state dirs
  mkdir -p "${TERI_DATA_HOME}/state" "${TERI_DATA_HOME}/cache/jira" \
           "${TERI_DATA_HOME}/cache/email" "${TERI_DATA_HOME}/cache/calendar" \
           "${TERI_DATA_HOME}/cache/sentry"

  # Set sentinel active
  touch "${TERI_DATA_HOME}/state/active"
}

teardown() {
  if [[ -n "${TERI_DATA_HOME:-}" && "$TERI_DATA_HOME" == /tmp/* ]]; then
    rm -rf "$TERI_DATA_HOME"
  fi
}

# ---------------------------------------------------------------------------
# Guards
# ---------------------------------------------------------------------------
@test "sentinel guard: no active file -> --auto exits 0 silently" {
  rm -f "${TERI_DATA_HOME}/state/active"
  run --separate-stderr teri-briefing --auto
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "TTL guard: recent last-briefing -> --auto exits 0 silently" {
  touch "${TERI_DATA_HOME}/state/last-briefing"
  export TERI_BRIEFING_TTL_MIN=60
  run --separate-stderr teri-briefing --auto
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "quiet hours guard: skips when in quiet window" {
  # Set quiet hours to cover all 24 hours
  export TERI_BRIEFING_QUIET_HOURS="00-23"
  run --separate-stderr teri-briefing --auto
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "--force bypasses all guards" {
  rm -f "${TERI_DATA_HOME}/state/active"
  export TERI_BRIEFING_QUIET_HOURS="00-23"
  export TERI_BRIEFING_TTL_MIN=999
  touch "${TERI_DATA_HOME}/state/last-briefing"
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"### Today"* ]]
}

# ---------------------------------------------------------------------------
# Markdown sections
# ---------------------------------------------------------------------------
@test "morning briefing contains all six section headers" {
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"### Today"* ]]
  [[ "$output" == *"### On your plate"* ]]
  [[ "$output" == *"### Inbox"* ]]
  [[ "$output" == *"### Jira"* ]]
  [[ "$output" == *"### Sentry"* ]]
}

# ---------------------------------------------------------------------------
# Persistence
# ---------------------------------------------------------------------------
@test "morning briefing writes a briefings row" {
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  count=$(sqlite3 "${TERI_DATA_HOME}/teri.db" "SELECT COUNT(*) FROM briefings WHERE kind='morning';")
  [ "$count" -ge 1 ]
}

@test "morning briefing updates last-briefing mtime" {
  # Remove existing last-briefing
  rm -f "${TERI_DATA_HOME}/state/last-briefing"
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  [ -f "${TERI_DATA_HOME}/state/last-briefing" ]
}

# ---------------------------------------------------------------------------
# EOD
# ---------------------------------------------------------------------------
@test "EOD --non-interactive writes a briefings row with kind=eod" {
  # Add an in-progress todo
  run --separate-stderr teri-todo add --title "Finish the widget"
  id=$(echo "$output" | python3 -c "import json,sys; print(json.load(sys.stdin)['id'])")
  run --separate-stderr teri-todo status "$id" in_progress

  run --separate-stderr teri-briefing --kind eod --non-interactive
  [ "$status" -eq 0 ]
  count=$(sqlite3 "${TERI_DATA_HOME}/teri.db" "SELECT COUNT(*) FROM briefings WHERE kind='eod';")
  [ "$count" -ge 1 ]
}

@test "EOD payload_json contains in_progress_titles" {
  run --separate-stderr teri-todo add --title "EOD test task"
  id=$(echo "$output" | python3 -c "import json,sys; print(json.load(sys.stdin)['id'])")
  run --separate-stderr teri-todo status "$id" in_progress

  run --separate-stderr teri-briefing --kind eod --non-interactive
  [ "$status" -eq 0 ]

  payload=$(sqlite3 "${TERI_DATA_HOME}/teri.db" "SELECT payload_json FROM briefings WHERE kind='eod' ORDER BY id DESC LIMIT 1;")
  has_key=$(echo "$payload" | python3 -c "import json,sys; d=json.load(sys.stdin); print('yes' if 'in_progress_titles' in d else 'no')" 2>/dev/null)
  [ "$has_key" = "yes" ]
}

@test "morning briefing after EOD contains Yesterday section" {
  # Create an in-progress todo and run EOD
  run --separate-stderr teri-todo add --title "Yesterday task"
  id=$(echo "$output" | python3 -c "import json,sys; print(json.load(sys.stdin)['id'])")
  run --separate-stderr teri-todo status "$id" in_progress
  run --separate-stderr teri-briefing --kind eod --non-interactive

  # Now run morning briefing — should include Yesterday
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"Yesterday"* ]]
}

# ---------------------------------------------------------------------------
# Plans section (Lambert board)
# ---------------------------------------------------------------------------
# Writes a fake `nostromo` that cats a fixture (or fails) and points
# TERI_NOSTROMO_BIN at it.
fake_nostromo() {
  local fixture="${1:-}"
  local bin="${TERI_DATA_HOME}/fake-nostromo"
  if [[ -n "$fixture" ]]; then
    printf '#!/usr/bin/env bash\ncat "%s"\n' "${TERI_REPO_ROOT}/tests/fixtures/plans/${fixture}.json" >"$bin"
  else
    printf '#!/usr/bin/env bash\necho "daemon unreachable" >&2\nexit 3\n' >"$bin"
  fi
  chmod +x "$bin"
  export TERI_NOSTROMO_BIN="$bin"
}

@test "plans: section directly follows the title and precedes ### Today" {
  fake_nostromo groups
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  title_line="$(echo "$output" | grep -n '^## Teri — Morning briefing' | cut -d: -f1)"
  [ "$(echo "$output" | sed -n "$((title_line + 2))p")" = "### Plans" ]
  [[ "$output" == *"### Plans"*"### Today"* ]]
}

@test "plans: groups render in order with rows" {
  fake_nostromo groups
  run --separate-stderr teri-briefing --force
  plans="$(echo "$output" | sed -n '/^### Plans/,/^### Today/p')"
  b="$(echo "$plans" | grep -n 'Blocked on you' | cut -d: -f1)"
  n="$(echo "$plans" | grep -n 'Needs a look' | cut -d: -f1)"
  f="$(echo "$plans" | grep -n 'In flight' | cut -d: -f1)"
  [ "$b" -lt "$n" ] && [ "$n" -lt "$f" ]
  [[ "$plans" == *"- Watch: Phone or daemon?"* ]]
  [[ "$plans" == *"- Bare blocked: a decision waits on you"* ]]
  [[ "$plans" == *"- Failing: a task failed"* ]]
  [[ "$plans" == *"- Moving 9/14, 1 running, 2 ready"* ]]
  [[ "$plans" == *"- Null progress 1 ready"* ]]
}

@test "plans: each attention reason renders in its words" {
  fake_nostromo reasons
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"a task failed"* ]]
  [[ "$output" == *"a job is waiting on you"* ]]
  [[ "$output" == *"two tasks collide, unresolved"* ]]
  [[ "$output" == *"an approach it relied on changed"* ]]
  [[ "$output" == *"quiet for "*" days"* ]]
  [[ "$output" == *"its status disagrees with its jobs"* ]]
  [[ "$output" == *"everything merged: mark done?"* ]]
  [[ "$output" == *"the framer made a choice for you to review"* ]]
  [[ "$output" == *"its PRD changed since it was framed"* ]]
}

@test "plans_section.py: stale uses days from --now" {
  run python3 "${TERI_REPO_ROOT}/lib/plans_section.py" --now 2026-12-25T08:00:00-06:00 \
    <"${TERI_REPO_ROOT}/tests/fixtures/plans/reasons.json"
  [ "$status" -eq 0 ]
  [[ "$output" == *"R4: quiet for 5 days"* ]]
}

@test "plans: capped at 10 rows with the right overflow count" {
  fake_nostromo many
  run --separate-stderr teri-briefing --force
  plans="$(echo "$output" | sed -n '/^### Plans/,/^### Today/p')"
  [ "$(echo "$plans" | grep -c '^- ')" -eq 10 ]
  [[ "$plans" == *"and 4 more in flight"* ]]
}

@test "plans: no roots says Nothing in flight and unregistered count closes the section" {
  fake_nostromo empty
  run --separate-stderr teri-briefing --force
  [[ "$output" == *"Nothing in flight"* ]]
  [[ "$output" == *"2 PRDs are not yet Lambert nodes"*"### Today"* ]]
}

@test "plans: nostromo failing yields one line and other sections render" {
  fake_nostromo
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | grep -c 'Plans: Lambert could not be reached.')" -eq 1 ]
  [[ "$output" != *"### Plans"* ]]
  [[ "$output" == *"### Today"* ]]
  [[ "$output" == *"### Sentry"* ]]
}

@test "plans: missing nostromo binary yields the failure line" {
  export TERI_NOSTROMO_BIN="${TERI_DATA_HOME}/does-not-exist"
  run --separate-stderr teri-briefing --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"Plans: Lambert could not be reached."* ]]
  [[ "$output" == *"### Today"* ]]
}

@test "plans: invalid JSON yields the failure line" {
  printf '#!/usr/bin/env bash\necho "not json"\n' >"${TERI_DATA_HOME}/bad"; chmod +x "${TERI_DATA_HOME}/bad"
  export TERI_NOSTROMO_BIN="${TERI_DATA_HOME}/bad"
  run --separate-stderr teri-briefing --force
  [[ "$output" == *"Plans: Lambert could not be reached."* ]]
  [[ "$output" == *"### Today"* ]]
}

@test "plans: --json carries plans lines" {
  fake_nostromo groups
  run --separate-stderr teri-briefing --force --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json,sys
d=json.load(sys.stdin)
assert d['kind']=='morning' and d['ok'] is True
assert any('Watch: Phone or daemon?' in l for l in d['plans']), d['plans']
"
}
