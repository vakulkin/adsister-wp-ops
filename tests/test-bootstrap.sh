#!/usr/bin/env bash
set -euo pipefail

# Tests scripts/bootstrap-site.sh across all 3 hosting profiles (Bash 3.2+ compatible).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BOOTSTRAP="${REPO_ROOT}/scripts/bootstrap-site.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

parse_yaml_file() {
	local file="$1"
	if command -v ruby >/dev/null 2>&1; then
		ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$file"
	elif python3 -c 'import yaml' >/dev/null 2>&1; then
		python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1], encoding="utf-8"))' "$file"
	else
		echo "ERR: No YAML parser available" >&2
		exit 1
	fi
}

# 1. --dry-run creates zero files
DRY_DIR="${TMP_DIR}/dry"
bash "$BOOTSTRAP" \
	--site-slug dry-store \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--profile cpanel \
	--output-dir "$DRY_DIR" \
	--dry-run >/dev/null
if [[ -e "$DRY_DIR" ]]; then
	echo "FAIL: --dry-run should not create output dir" >&2
	exit 1
fi
echo "PASS: --dry-run creates zero files"

# 2. All 3 profiles generate valid YAML, bash scripts, and env-guard
for profile in hostinger cpanel dhosting; do
	OUT_DIR="${TMP_DIR}/${profile}"
	bash "$BOOTSTRAP" \
		--site-slug "test-${profile}" \
		--prod-url https://example.com \
		--staging-url https://staging.example.com \
		--prod-path /home/u/example.com/public_html \
		--staging-path /home/u/staging.example.com/public_html \
		--profile "$profile" \
		--with-env-guard \
		--output-dir "$OUT_DIR" >/dev/null

	for f in "${OUT_DIR}"/.github/workflows/*.yml; do
		parse_yaml_file "$f"
		if grep -qE 'secrets:[[:space:]]*inherit' "$f"; then
			echo "FAIL: Generated workflow uses secrets: inherit: ${f}" >&2
			exit 1
		fi
		if ! grep -qE 'uses:.*@v1' "$f"; then
			echo "FAIL: Generated workflow missing @v1 pin: ${f}" >&2
			exit 1
		fi
		if command -v ruby >/dev/null 2>&1; then
			wf_name="$(basename "$f")"
			ruby -ryaml -e '
				target = YAML.load_file(ARGV[0])
				caller = YAML.load_file(ARGV[1])
				wc = (target["on"] || target[true] || {})["workflow_call"] || {}
				allowed_inputs = (wc["inputs"] || {}).keys
				allowed_secrets = (wc["secrets"] || {}).keys
				caller_job = (caller["jobs"] || {}).values.first || {}
				bad_in = ((caller_job["with"] || {}).keys) - allowed_inputs
				bad_sec = ((caller_job["secrets"] || {}).keys) - allowed_secrets
				unless bad_in.empty? && bad_sec.empty?
					warn "Contract mismatch in #{ARGV[1]}: unknown with=#{bad_in} secrets=#{bad_sec}"
					exit 1
				end
			' "${REPO_ROOT}/.github/workflows/${wf_name}" "$f"
		fi
	done

	bash -n "${OUT_DIR}/scripts/ci-test.sh"
	bash -n "${OUT_DIR}/scripts/git-hooks/pre-push"
	php -l "${OUT_DIR}/wp-content/mu-plugins/00-adsister-env-guard.php" >/dev/null
	echo "PASS: profile=${profile} generated valid workflows, contracts, scripts & env-guard"
done

# 2b. Verify hostinger overrides (--php-version 8.2, --staging-auth-mode cf_zero_trust) and hostinger excludes
OV_DIR="${TMP_DIR}/hostinger-override"
bash "$BOOTSTRAP" \
	--site-slug test-override \
	--prod-url https://www.example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--profile hostinger \
	--php-version 8.2 \
	--staging-auth-mode cf_zero_trust \
	--with-env-guard \
	--output-dir "$OV_DIR" >/dev/null
grep -q "php_version: '8.2'" "${OV_DIR}/.github/workflows/ci.yml"
grep -q "staging_auth_mode: 'cf_zero_trust'" "${OV_DIR}/.github/workflows/deploy-staging.yml"
grep -q "expect_env_guard: true" "${OV_DIR}/.github/workflows/deploy-staging.yml"
grep -q "hostinger-auto-updates.php" "${OV_DIR}/scripts/rsync-excludes.txt"
echo "PASS: hostinger overrides and excludes verified"

# 2c. Omitting --with-env-guard emits expect_env_guard: false
NO_EG_DIR="${TMP_DIR}/no-env-guard"
bash "$BOOTSTRAP" \
	--site-slug test-no-eg \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--profile cpanel \
	--output-dir "$NO_EG_DIR" >/dev/null
grep -q "expect_env_guard: false" "${NO_EG_DIR}/.github/workflows/deploy-staging.yml"
echo "PASS: omitting --with-env-guard sets expect_env_guard: false"

# 2d. Reject unsafe inputs (expression injection, @main, non-https)
if bash "$BOOTSTRAP" \
	--site-slug bad-path \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path "/tmp/bad'path" \
	--staging-path /home/u/staging.example.com/public_html \
	--output-dir "${TMP_DIR}/bad1" >/dev/null 2>&1; then
	echo "FAIL: Expected unsafe --prod-path to be rejected" >&2
	exit 1
fi
if bash "$BOOTSTRAP" \
	--site-slug bad-ref \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--ops-ref main \
	--output-dir "${TMP_DIR}/bad2" >/dev/null 2>&1; then
	echo "FAIL: Expected --ops-ref main to be rejected" >&2
	exit 1
fi
if bash "$BOOTSTRAP" \
	--site-slug bad-url \
	--prod-url http://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--output-dir "${TMP_DIR}/bad3" >/dev/null 2>&1; then
	echo "FAIL: Expected non-HTTPS --prod-url to be rejected" >&2
	exit 1
fi
echo "PASS: unsafe --prod-path, --ops-ref main, and non-HTTPS --prod-url rejected"

# 3. Re-running without --force must refuse overwrite
if bash "$BOOTSTRAP" \
	--site-slug test-cpanel \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--profile cpanel \
	--output-dir "${TMP_DIR}/cpanel" >/dev/null 2>&1; then
	echo "FAIL: Expected bootstrap-site.sh to refuse overwriting without --force" >&2
	exit 1
fi
echo "PASS: refuses overwrite without --force"
