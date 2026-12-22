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
		wf_name="$(basename "$f")"
		if command -v ruby >/dev/null 2>&1; then
			ruby -ryaml -e '
				target = YAML.load_file(ARGV[0])
				caller = YAML.load_file(ARGV[1])
				wf_name = ARGV[2]
				wc = (target["on"] || target[true] || {})["workflow_call"] || {}
				inputs = wc["inputs"] || {}
				secrets = wc["secrets"] || {}
				allowed_inputs = inputs.keys
				allowed_secrets = secrets.keys
				req_inputs = inputs.select { |_k, v| v.is_a?(Hash) && v["required"] == true }.keys
				req_secrets = secrets.select { |_k, v| v.is_a?(Hash) && v["required"] == true }.keys
				jobs = caller["jobs"] || {}
				exit 1 if jobs.empty?
				jobs.each do |_jname, job|
					unless job["uses"].to_s.match?(%r{/\.github/workflows/#{Regexp.escape(wf_name)}@v1$})
						warn "Bad uses target in #{ARGV[1]}: #{job["uses"]}"
						exit 1
					end
					c_in = (job["with"] || {}).keys
					c_sec = (job["secrets"] || {}).keys
					bad_in = c_in - allowed_inputs
					bad_sec = c_sec - allowed_secrets
					miss_in = req_inputs - c_in
					miss_sec = req_secrets - c_sec
					unless bad_in.empty? && bad_sec.empty? && miss_in.empty? && miss_sec.empty?
						warn "Contract mismatch in #{ARGV[1]}: unknown with=#{bad_in} secrets=#{bad_sec} missing with=#{miss_in} secrets=#{miss_sec}"
						exit 1
					end
				end
			' "${REPO_ROOT}/.github/workflows/${wf_name}" "$f" "$wf_name"
		elif command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' >/dev/null 2>&1; then
			python3 - "${REPO_ROOT}/.github/workflows/${wf_name}" "$f" "$wf_name" <<'PY'
import re, sys, yaml
target = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
caller = yaml.safe_load(open(sys.argv[2], encoding="utf-8"))
wf_name = sys.argv[3]
on_sec = target.get("on") or target.get(True) or {}
wc = on_sec.get("workflow_call") or {}
inputs = wc.get("inputs") or {}
secrets = wc.get("secrets") or {}
req_in = {k for k, v in inputs.items() if isinstance(v, dict) and v.get("required") is True}
req_sec = {k for k, v in secrets.items() if isinstance(v, dict) and v.get("required") is True}
jobs = caller.get("jobs") or {}
if not jobs:
    sys.exit(f"No jobs in {sys.argv[2]}")
pat = re.compile(rf"/\.github/workflows/{re.escape(wf_name)}@v1$")
for jname, job in jobs.items():
    if not pat.search(str(job.get("uses") or "")):
        sys.exit(f"Bad uses target in {sys.argv[2]}: {job.get('uses')}")
    c_in = set((job.get("with") or {}).keys())
    c_sec = set((job.get("secrets") or {}).keys())
    if (c_in - set(inputs)) or (c_sec - set(secrets)) or (req_in - c_in) or (req_sec - c_sec):
        sys.exit(f"Contract mismatch in {sys.argv[2]}")
PY
		else
			echo "FAIL: Neither ruby+yaml nor python3+PyYAML available for contract verification" >&2
			exit 1
		fi
	done

	bash -n "${OUT_DIR}/scripts/ci-test.sh"
	bash -n "${OUT_DIR}/scripts/git-hooks/pre-push"
	test -f "${OUT_DIR}/scripts/rsync-includes.txt"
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

# 4. --force overwrite, --ops-repo, dhosting --php-version 8.2, and additional rejections
FORCE_DIR="${TMP_DIR}/dhosting-force"
bash "$BOOTSTRAP" \
	--site-slug test-dh82 \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--profile dhosting \
	--php-version 8.2 \
	--ops-repo customorg/custom-wp-ops \
	--output-dir "$FORCE_DIR" >/dev/null
grep -q '/opt/alt/php82/usr/bin/php' "${FORCE_DIR}/.github/workflows/deploy-prod.yml"
grep -q 'uses: customorg/custom-wp-ops/.github/workflows/ci.yml@v1' "${FORCE_DIR}/.github/workflows/ci.yml"
bash "$BOOTSTRAP" \
	--site-slug test-dh82 \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--profile dhosting \
	--php-version 8.2 \
	--ops-repo customorg/custom-wp-ops \
	--force \
	--output-dir "$FORCE_DIR" >/dev/null
echo "PASS: --force overwrite, --ops-repo, and dhosting --php-version 8.2 verified"

if bash "$BOOTSTRAP" \
	--site-slug tilde-test \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path '~/example.com/public_html' \
	--staging-path /home/u/staging.example.com/public_html \
	--output-dir "${TMP_DIR}/bad4" >/dev/null 2>&1; then
	echo "FAIL: Expected ~/ --prod-path to be rejected" >&2
	exit 1
fi
if bash "$BOOTSTRAP" \
	--site-slug bad-prof \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--profile unknown \
	--output-dir "${TMP_DIR}/bad5" >/dev/null 2>&1; then
	echo "FAIL: Expected invalid --profile to be rejected" >&2
	exit 1
fi
if bash "$BOOTSTRAP" \
	--site-slug Bad_Slug \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/staging.example.com/public_html \
	--output-dir "${TMP_DIR}/bad6" >/dev/null 2>&1; then
	echo "FAIL: Expected invalid --site-slug to be rejected" >&2
	exit 1
fi
if bash "$BOOTSTRAP" \
	--site-slug same-path \
	--prod-url https://example.com \
	--staging-url https://staging.example.com \
	--prod-path /home/u/example.com/public_html \
	--staging-path /home/u/example.com/public_html/ \
	--output-dir "${TMP_DIR}/bad7" >/dev/null 2>&1; then
	echo "FAIL: Expected identical prod/staging paths to be rejected" >&2
	exit 1
fi
echo "PASS: rejects ~/, invalid --profile, invalid --site-slug, and identical paths"
