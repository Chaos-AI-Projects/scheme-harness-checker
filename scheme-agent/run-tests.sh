#!/bin/bash
# Run all scheme-agent tests and report summary.
# Tests requiring Ollama are marked as such and skipped if unavailable.
#
# packrat-extended is looked for at $PACKRAT, then beside the harness-checker
# root, then one level further up. --print-libdirs prints the --libdirs value
# the tests use, and runs none of them.

# No set -e: a failing test must be reported and counted, not end the run.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
if [ -z "${PACKRAT:-}" ]; then
  PACKRAT="$CHECKER_ROOT/../packrat-extended"
  [ -d "$PACKRAT" ] || PACKRAT="$CHECKER_ROOT/../../packrat-extended"
fi
if [ ! -d "$PACKRAT" ]; then
  echo "packrat-extended not found. Clone it beside this repo, or set PACKRAT." >&2
  exit 1
fi
PACKRAT="$(cd "$PACKRAT" && pwd)"
LIBDIRS="$SCRIPT_DIR/src:$CHECKER_ROOT/src:$PACKRAT:$PACKRAT/examples"
if [ "${1:-}" = "--print-libdirs" ]; then
  echo "$LIBDIRS"
  exit 0
fi
# test-main.ss starts main.ss as a child with the same libraries.
export SCHEME_AGENT_LIBDIRS="$LIBDIRS"

# Colors (if terminal supports them)
if [ -t 1 ]; then
  GREEN='\033[0;32m'
  RED='\033[0;31m'
  YELLOW='\033[0;33m'
  NC='\033[0m'
else
  GREEN=''
  RED=''
  YELLOW=''
  NC=''
fi

passed=0
failed=0
skipped=0

# Check Ollama availability
ollama_available=false
if curl -s --connect-timeout 2 http://127.0.0.1:11434/api/tags >/dev/null 2>&1; then
  ollama_available=true
fi

# Tests that don't require Ollama
UNIT_TESTS=(
  "src/tests/test-util.ss"
  "src/tests/test-repl.ss"
  "src/tests/test-repl-edge.ss"
  "src/tests/test-tool-registry.ss"
  "src/tests/test-ask-user.ss"
  "src/tests/test-safety.ss"
  "src/tests/test-agent-loop-edge.ss"
  "src/tests/test-llm-client-edge.ss"
  "src/tests/test-agent-setup.ss"
  "src/tests/test-http-local.ss"
  "src/tests/test-sqlite.ss"
  "src/tests/test-sqlite-env.ss"
  "src/tests/test-fts.ss"
  "src/tests/test-graph-store.ss"
  "src/tests/test-louvain.ss"
  "src/tests/test-procedures.ss"
  "src/tests/test-graph-subgraph.ss"
  "src/tests/test-graph-record.ss"
  "src/tests/test-graph-context.ss"
  "src/tests/test-live-conversation.ss"
  "src/tests/test-graph-describe.ss"
  "src/tests/test-graph-tools.ss"
  "src/tests/test-graph-import.ss"
  "src/tests/test-main.ss"
)

# Tests that require Ollama
INTEGRATION_TESTS=(
  "src/tests/test-http.ss"
  "src/tests/test-llm-client.ss"
  "src/tests/test-agent-loop.ss"
  "src/tests/test-embedding.ss"
)

run_test() {
  local test_file="$1"
  local label="$2"
  local timeout_secs="${3:-180}"
  printf "  %-45s " "$label"

  output=$(cd "$CHECKER_ROOT" && timeout "$timeout_secs" scheme --libdirs "$LIBDIRS" --program "$SCRIPT_DIR/$test_file" 2>&1)
  exit_code=$?

  if [ $exit_code -eq 0 ]; then
    # Extract pass count from output
    count=$(echo "$output" | grep -Eo '[0-9]+ passed' | grep -Eo '[0-9]+')
    printf "${GREEN}PASS${NC} (%s tests)\n" "${count:-?}"
    passed=$((passed + 1))
  else
    printf "${RED}FAIL${NC}\n"
    # Show last few lines of output for debugging
    echo "$output" | grep -E '(FAIL|Error|Exception)' | head -5 | sed 's/^/    /'
    failed=$((failed + 1))
  fi
}

echo "=== scheme-agent test suite ==="
echo ""

echo "Unit tests:"
for test in "${UNIT_TESTS[@]}"; do
  label=$(basename "$test" .ss | sed 's/^test-//')
  run_test "$test" "$label"
done

echo ""
echo "Integration tests (require Ollama):"
if [ "$ollama_available" = true ]; then
  for test in "${INTEGRATION_TESTS[@]}"; do
    label=$(basename "$test" .ss | sed 's/^test-//')
    run_test "$test" "$label" 300
  done
else
  for test in "${INTEGRATION_TESTS[@]}"; do
    label=$(basename "$test" .ss | sed 's/^test-//')
    printf "  %-45s ${YELLOW}SKIP${NC} (Ollama unavailable)\n" "$label"
    skipped=$((skipped + 1))
  done
fi

echo ""
echo "=== Summary: $passed passed, $failed failed, $skipped skipped ==="

if [ $failed -gt 0 ]; then
  exit 1
fi
