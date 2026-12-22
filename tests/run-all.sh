#!/usr/bin/env bash
set -euo pipefail

# Runs all local platform checks (Bash 3.2+ compatible).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

echo "==> 1. Shell syntax check (bash -n)"
for f in \
	"${REPO_ROOT}/ops/health_watch.sh" \
	"${REPO_ROOT}/scripts/bootstrap-site.sh" \
	"${REPO_ROOT}/templates/scripts/ci-test.sh" \
	"${REPO_ROOT}/templates/scripts/git-hooks/pre-push" \
	"${REPO_ROOT}"/tests/*.sh; do
	bash -n "$f"
done
echo "PASS: bash -n on all shell scripts"

echo "==> 2. PHP syntax check (php -l)"
for f in \
	"${REPO_ROOT}/mu-plugins/00-adsister-env-guard.php" \
	"${REPO_ROOT}/tests/test-env-guard.php"; do
	php -l "$f" >/dev/null
done
echo "PASS: php -l on all PHP files"

echo "==> 3. Workflow & anonymization checks"
bash "${REPO_ROOT}/tests/test-workflows.sh"

echo "==> 4. Universal env-guard unit tests"
php "${REPO_ROOT}/tests/test-env-guard.php"

echo "==> 5. Health monitor unit tests"
bash "${REPO_ROOT}/tests/test-health-watch.sh"

echo "==> 6. Site bootstrap generator tests"
bash "${REPO_ROOT}/tests/test-bootstrap.sh"

echo "==> 7. Secret scan (gitleaks)"
if command -v gitleaks >/dev/null 2>&1; then
	gitleaks detect --no-git --redact --no-banner --source "$REPO_ROOT"
	echo "PASS: gitleaks 0 leaks"
else
	echo "SKIP: gitleaks not installed"
fi

echo "OK: All adsister-wp-ops checks passed."
