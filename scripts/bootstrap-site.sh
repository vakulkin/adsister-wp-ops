#!/usr/bin/env bash
set -euo pipefail

# Generate thin caller workflows and helper scripts for a new WordPress/WooCommerce site.
# Strictly Bash 3.2+ compatible (macOS default shell).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SITE_SLUG=""
PROD_URL=""
STAGING_URL=""
PROD_PATH=""
STAGING_PATH=""
PROFILE="cpanel"
PHP_VERSION="8.3"
STAGING_AUTH_MODE_OVERRIDE=""
OPS_REPO="adsistercom/adsister-wp-ops"
OPS_REF="v1"
OUTPUT_DIR=""
WITH_ENV_GUARD=0
FORCE=0
DRY_RUN=0

usage() {
	cat <<'USAGE'
Usage: bootstrap-site.sh [options]
  --site-slug <slug>          Required lowercase alphanumeric/dash identifier (e.g. my-store)
  --prod-url <url>            Required production base URL (e.g. https://example.com)
  --staging-url <url>         Required staging base URL (e.g. https://staging.example.com)
  --prod-path <path>          Required production absolute docroot path
  --staging-path <path>       Required staging absolute docroot path
  --profile <name>            hostinger | cpanel | dhosting (default: cpanel)
  --php-version <ver>         PHP version for CI lint/tests (default: 8.3)
  --staging-auth-mode <mode>  Override staging guard: basic_auth | cf_zero_trust
  --ops-repo <owner/repo>     Central workflows repo (default: adsistercom/adsister-wp-ops)
  --ops-ref <tag>             Pinned tag/ref for reusable workflows (default: v1)
  --output-dir <dir>          Required target site repository root directory
  --with-env-guard            Also copy mu-plugins/00-adsister-env-guard.php
  --force                     Overwrite existing generated files
  --dry-run                   Print planned files and checklist without writing
  -h, --help                  Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		--site-slug)
			[[ $# -ge 2 ]] || { echo "ERR: --site-slug requires a value" >&2; exit 2; }
			SITE_SLUG="$2"; shift 2 ;;
		--prod-url)
			[[ $# -ge 2 ]] || { echo "ERR: --prod-url requires a value" >&2; exit 2; }
			PROD_URL="$2"; shift 2 ;;
		--staging-url)
			[[ $# -ge 2 ]] || { echo "ERR: --staging-url requires a value" >&2; exit 2; }
			STAGING_URL="$2"; shift 2 ;;
		--prod-path)
			[[ $# -ge 2 ]] || { echo "ERR: --prod-path requires a value" >&2; exit 2; }
			PROD_PATH="$2"; shift 2 ;;
		--staging-path)
			[[ $# -ge 2 ]] || { echo "ERR: --staging-path requires a value" >&2; exit 2; }
			STAGING_PATH="$2"; shift 2 ;;
		--profile)
			[[ $# -ge 2 ]] || { echo "ERR: --profile requires a value" >&2; exit 2; }
			PROFILE="$2"; shift 2 ;;
		--php-version)
			[[ $# -ge 2 ]] || { echo "ERR: --php-version requires a value" >&2; exit 2; }
			PHP_VERSION="$2"; shift 2 ;;
		--staging-auth-mode)
			[[ $# -ge 2 ]] || { echo "ERR: --staging-auth-mode requires a value" >&2; exit 2; }
			STAGING_AUTH_MODE_OVERRIDE="$2"; shift 2 ;;
		--ops-repo)
			[[ $# -ge 2 ]] || { echo "ERR: --ops-repo requires a value" >&2; exit 2; }
			OPS_REPO="$2"; shift 2 ;;
		--ops-ref)
			[[ $# -ge 2 ]] || { echo "ERR: --ops-ref requires a value" >&2; exit 2; }
			OPS_REF="$2"; shift 2 ;;
		--output-dir)
			[[ $# -ge 2 ]] || { echo "ERR: --output-dir requires a value" >&2; exit 2; }
			OUTPUT_DIR="$2"; shift 2 ;;
		--with-env-guard)
			WITH_ENV_GUARD=1; shift ;;
		--force)
			FORCE=1; shift ;;
		--dry-run)
			DRY_RUN=1; shift ;;
		-h|--help)
			usage; exit 0 ;;
		*)
			echo "ERR: Unknown option: $1" >&2
			usage >&2
			exit 2 ;;
	esac
done

for req in SITE_SLUG PROD_URL STAGING_URL PROD_PATH STAGING_PATH OUTPUT_DIR; do
	val="${!req}"
	if [[ -z "$val" ]]; then
		echo "ERR: Missing required option for ${req}" >&2
		usage >&2
		exit 2
	fi
done

if ! [[ "$SITE_SLUG" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
	echo "ERR: --site-slug must match ^[a-z0-9][a-z0-9-]*$ (got '${SITE_SLUG}')" >&2
	exit 2
fi

if ! [[ "$PHP_VERSION" =~ ^[0-9]+\.[0-9]+$ ]]; then
	echo "ERR: --php-version must match ^[0-9]+\\.[0-9]+$ (got '${PHP_VERSION}')" >&2
	exit 2
fi

validate_safe_path() {
	local label="$1" val="$2"
	if ! [[ "$val" =~ ^(\$HOME/|/)[A-Za-z0-9_./-]+$ ]] || [[ "$val" == *..* ]]; then
		echo "ERR: Unsafe ${label} '${val}' (use absolute /... or \$HOME/... without ~/ or ..)" >&2
		exit 2
	fi
}

validate_safe_url() {
	local label="$1" val="$2"
	if ! [[ "$val" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9_./-]*)?$ ]]; then
		echo "ERR: ${label} must use https:// and safe characters (got '${val}')" >&2
		exit 2
	fi
}

validate_safe_path "--prod-path" "$PROD_PATH"
validate_safe_path "--staging-path" "$STAGING_PATH"
validate_safe_url "--prod-url" "$PROD_URL"
validate_safe_url "--staging-url" "$STAGING_URL"

if ! [[ "$OPS_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
	echo "ERR: --ops-repo must match owner/repo (got '${OPS_REPO}')" >&2
	exit 2
fi

if ! [[ "$OPS_REF" =~ ^[A-Za-z0-9_./-]+$ ]] || [[ "$OPS_REF" == "main" || "$OPS_REF" == "master" ]]; then
	echo "ERR: --ops-ref must be a safe pinned tag/ref and never main/master (got '${OPS_REF}')" >&2
	exit 2
fi

if [[ "${PROD_PATH%/}" == "${STAGING_PATH%/}" ]]; then
	echo "ERR: --prod-path and --staging-path must differ" >&2
	exit 2
fi

case "$PROFILE" in
	hostinger)
		WP_CLI_CMD="/usr/local/bin/wp"
		DB_DUMP_MODE="mysqldump_cnf"
		DEPLOY_STRATEGY="two_phase_hardlink"
		MAINT_DEFAULT="false"
		STAGING_AUTH_MODE="basic_auth"
		EXPECT_CF_RAY="true"
		EXPECT_EXT_OBJECT_CACHE="true"
		MIN_PROD_DUMP_BYTES="3145728"
		SMOKE_ROUTES="/ /wp-json/"
		SSH_PORT_HINT="65002"
		;;
	cpanel)
		WP_CLI_CMD="wp"
		DB_DUMP_MODE="mysqldump_cnf"
		DEPLOY_STRATEGY="two_phase_hardlink"
		MAINT_DEFAULT="false"
		STAGING_AUTH_MODE="cf_zero_trust"
		EXPECT_CF_RAY="true"
		EXPECT_EXT_OBJECT_CACHE="false"
		MIN_PROD_DUMP_BYTES="1048576"
		SMOKE_ROUTES="/ /cart/"
		SSH_PORT_HINT="22"
		;;
	dhosting)
		ALT_PHP_VER="${PHP_VERSION//./}"
		WP_CLI_CMD="/opt/alt/php${ALT_PHP_VER}/usr/bin/php -d memory_limit=512M /usr/local/bin/wp-cli.phar"
		DB_DUMP_MODE="wp_cli"
		DEPLOY_STRATEGY="direct_maintenance"
		MAINT_DEFAULT="true"
		STAGING_AUTH_MODE="basic_auth"
		EXPECT_CF_RAY="false"
		EXPECT_EXT_OBJECT_CACHE="false"
		MIN_PROD_DUMP_BYTES="1048576"
		SMOKE_ROUTES="/ /cart/"
		SSH_PORT_HINT="22"
		;;
	*)
		echo "ERR: Unsupported --profile '${PROFILE}' (expected hostinger|cpanel|dhosting)" >&2
		exit 2 ;;
esac

if [[ -n "$STAGING_AUTH_MODE_OVERRIDE" ]]; then
	case "$STAGING_AUTH_MODE_OVERRIDE" in
		basic_auth|cf_zero_trust)
			STAGING_AUTH_MODE="$STAGING_AUTH_MODE_OVERRIDE" ;;
		*)
			echo "ERR: Unsupported --staging-auth-mode '${STAGING_AUTH_MODE_OVERRIDE}' (expected basic_auth|cf_zero_trust)" >&2
			exit 2 ;;
	esac
fi

if [[ "$WITH_ENV_GUARD" -eq 1 ]]; then
	EXPECT_ENV_GUARD="true"
else
	EXPECT_ENV_GUARD="false"
fi

PROD_URL="${PROD_URL%/}"
STAGING_URL="${STAGING_URL%/}"
PROD_PATH="${PROD_PATH%/}"
STAGING_PATH="${STAGING_PATH%/}"
OPS_USES_PREFIX="${OPS_REPO}/.github/workflows"

PLANNED_FILES=(
	"${OUTPUT_DIR}/.github/workflows/ci.yml"
	"${OUTPUT_DIR}/.github/workflows/deploy-staging.yml"
	"${OUTPUT_DIR}/.github/workflows/deploy-prod.yml"
	"${OUTPUT_DIR}/.github/workflows/rollback-prod.yml"
	"${OUTPUT_DIR}/.github/workflows/wp-core-update.yml"
	"${OUTPUT_DIR}/scripts/ci-test.sh"
	"${OUTPUT_DIR}/scripts/rsync-excludes.txt"
	"${OUTPUT_DIR}/scripts/rsync-includes.txt"
	"${OUTPUT_DIR}/scripts/git-hooks/pre-push"
)
if [[ "$WITH_ENV_GUARD" -eq 1 ]]; then
	PLANNED_FILES+=("${OUTPUT_DIR}/wp-content/mu-plugins/00-adsister-env-guard.php")
fi

check_target() {
	local path="$1"
	if [[ -e "$path" && "$FORCE" -ne 1 ]]; then
		echo "ERR: File already exists (pass --force to overwrite): ${path}" >&2
		exit 1
	fi
}

if [[ "$DRY_RUN" -eq 1 ]]; then
	echo "DRY-RUN: Would generate files for site='${SITE_SLUG}' profile='${PROFILE}':"
	for f in "${PLANNED_FILES[@]}"; do
		echo "  - ${f}"
	done
	exit 0
fi

for f in "${PLANNED_FILES[@]}"; do
	check_target "$f"
done

mkdir -p \
	"${OUTPUT_DIR}/.github/workflows" \
	"${OUTPUT_DIR}/scripts/git-hooks"

cat > "${OUTPUT_DIR}/.github/workflows/ci.yml" <<EOF
name: CI

on:
  pull_request:
    branches: [staging, main]

permissions:
  contents: read

jobs:
  ci:
    uses: ${OPS_USES_PREFIX}/ci.yml@${OPS_REF}
    with:
      php_version: '${PHP_VERSION}'
      lint_paths: 'wp-content/mu-plugins wp-content/themes scripts tests tools'
      gitleaks_targets: 'docs scripts .github tests tools wp-content/mu-plugins wp-content/themes'
      test_script: 'scripts/ci-test.sh'
EOF

cat > "${OUTPUT_DIR}/.github/workflows/deploy-staging.yml" <<EOF
name: Deploy Staging

on:
  push:
    branches: [staging]
  workflow_dispatch:
    inputs:
      run_db_updates:
        description: 'Force wp core update-db and wp wc update'
        type: boolean
        required: false
        default: false

permissions:
  contents: read

jobs:
  deploy-staging:
    uses: ${OPS_USES_PREFIX}/deploy-staging.yml@${OPS_REF}
    with:
      remote_path: '${STAGING_PATH}'
      prod_path_guard: '${PROD_PATH}'
      site_url: '${STAGING_URL}'
      wp_cli_cmd: '${WP_CLI_CMD}'
      db_dump_mode: '${DB_DUMP_MODE}'
      db_cnf_path: '\$HOME/.config/backup/staging.my.cnf'
      staging_auth_mode: '${STAGING_AUTH_MODE}'
      expect_cf_ray: ${EXPECT_CF_RAY}
      expect_env_guard: ${EXPECT_ENV_GUARD}
      env_guard_constant: 'ADSISTER_ENV_GUARD_ACTIVE'
      run_db_updates: \${{ inputs.run_db_updates || false }}
      php_version: '${PHP_VERSION}'
      lint_paths: 'wp-content/mu-plugins wp-content/themes scripts tests tools'
      gitleaks_targets: 'docs scripts .github tests tools wp-content/mu-plugins wp-content/themes'
      test_script: 'scripts/ci-test.sh'
    secrets:
      DEPLOY_SSH_KEY: \${{ secrets.DEPLOY_SSH_KEY }}
      DEPLOY_SSH_HOST: \${{ secrets.DEPLOY_SSH_HOST }}
      DEPLOY_SSH_PORT: \${{ secrets.DEPLOY_SSH_PORT }}
      DEPLOY_SSH_USER: \${{ secrets.DEPLOY_SSH_USER }}
      DEPLOY_SSH_KNOWN_HOSTS: \${{ secrets.DEPLOY_SSH_KNOWN_HOSTS }}
      STAGING_BASIC_AUTH: \${{ secrets.STAGING_BASIC_AUTH }}
      CF_ACCESS_CLIENT_ID: \${{ secrets.CF_ACCESS_CLIENT_ID }}
      CF_ACCESS_CLIENT_SECRET: \${{ secrets.CF_ACCESS_CLIENT_SECRET }}
EOF

cat > "${OUTPUT_DIR}/.github/workflows/deploy-prod.yml" <<EOF
name: Deploy Production

on:
  workflow_dispatch:
    inputs:
      confirm:
        description: 'Type DEPLOY-PROD to confirm Production deploy from main'
        type: string
        required: true
      maintenance_mode:
        description: 'Activate WP maintenance mode during apply'
        type: boolean
        required: false
        default: ${MAINT_DEFAULT}
      run_db_updates:
        description: 'Force wp core update-db and wp wc update'
        type: boolean
        required: false
        default: false

permissions:
  contents: read

jobs:
  deploy-prod:
    uses: ${OPS_USES_PREFIX}/deploy-prod.yml@${OPS_REF}
    with:
      confirm: \${{ inputs.confirm }}
      remote_path: '${PROD_PATH}'
      site_url: '${PROD_URL}'
      wp_cli_cmd: '${WP_CLI_CMD}'
      deploy_strategy: '${DEPLOY_STRATEGY}'
      maintenance_mode: \${{ inputs.maintenance_mode || false }}
      run_db_updates: \${{ inputs.run_db_updates || false }}
      db_dump_mode: '${DB_DUMP_MODE}'
      db_cnf_path: '\$HOME/.config/backup/wp.my.cnf'
      min_dump_bytes: ${MIN_PROD_DUMP_BYTES}
      smoke_routes: '${SMOKE_ROUTES}'
      expect_cf_ray: ${EXPECT_CF_RAY}
      expect_ext_object_cache: ${EXPECT_EXT_OBJECT_CACHE}
      purge_litespeed: true
      php_version: '${PHP_VERSION}'
      lint_paths: 'wp-content/mu-plugins wp-content/themes scripts tests tools'
      gitleaks_targets: 'docs scripts .github tests tools wp-content/mu-plugins wp-content/themes'
      test_script: 'scripts/ci-test.sh'
    secrets:
      DEPLOY_SSH_KEY: \${{ secrets.DEPLOY_SSH_KEY }}
      DEPLOY_SSH_HOST: \${{ secrets.DEPLOY_SSH_HOST }}
      DEPLOY_SSH_PORT: \${{ secrets.DEPLOY_SSH_PORT }}
      DEPLOY_SSH_USER: \${{ secrets.DEPLOY_SSH_USER }}
      DEPLOY_SSH_KNOWN_HOSTS: \${{ secrets.DEPLOY_SSH_KNOWN_HOSTS }}
EOF

cat > "${OUTPUT_DIR}/.github/workflows/rollback-prod.yml" <<EOF
name: Rollback Production

on:
  workflow_dispatch:
    inputs:
      confirm:
        description: 'Type ROLLBACK-PROD to confirm Production code rollback'
        type: string
        required: true
      release:
        description: "Release snapshot name under releases_root or 'latest'"
        type: string
        required: false
        default: 'latest'

permissions:
  contents: read

jobs:
  rollback-prod:
    uses: ${OPS_USES_PREFIX}/rollback-prod.yml@${OPS_REF}
    with:
      confirm: \${{ inputs.confirm }}
      release: \${{ inputs.release || 'latest' }}
      remote_path: '${PROD_PATH}'
      site_url: '${PROD_URL}'
      wp_cli_cmd: '${WP_CLI_CMD}'
      smoke_routes: '${SMOKE_ROUTES}'
      expect_cf_ray: ${EXPECT_CF_RAY}
      expect_ext_object_cache: ${EXPECT_EXT_OBJECT_CACHE}
      purge_litespeed: true
    secrets:
      DEPLOY_SSH_KEY: \${{ secrets.DEPLOY_SSH_KEY }}
      DEPLOY_SSH_HOST: \${{ secrets.DEPLOY_SSH_HOST }}
      DEPLOY_SSH_PORT: \${{ secrets.DEPLOY_SSH_PORT }}
      DEPLOY_SSH_USER: \${{ secrets.DEPLOY_SSH_USER }}
      DEPLOY_SSH_KNOWN_HOSTS: \${{ secrets.DEPLOY_SSH_KNOWN_HOSTS }}
EOF

cat > "${OUTPUT_DIR}/.github/workflows/wp-core-update.yml" <<EOF
name: WordPress Core Update

on:
  workflow_dispatch:
    inputs:
      environment:
        description: 'Target environment'
        type: choice
        required: true
        default: 'staging'
        options:
          - staging
          - production
      version:
        description: 'Target WordPress version (leave empty for latest stable)'
        type: string
        required: false
        default: ''
      locale:
        description: 'Optional WP locale (e.g. uk, pl_PL)'
        type: string
        required: false
        default: ''
      confirm:
        description: 'Type UPDATE-PROD when targeting production'
        type: string
        required: false
        default: ''

permissions:
  contents: read

jobs:
  wp-core-update:
    uses: ${OPS_USES_PREFIX}/wp-core-update.yml@${OPS_REF}
    with:
      environment: \${{ inputs.environment }}
      version: \${{ inputs.version || '' }}
      locale: \${{ inputs.locale || '' }}
      confirm: \${{ inputs.confirm || '' }}
      remote_path: \${{ inputs.environment == 'production' && '${PROD_PATH}' || '${STAGING_PATH}' }}
      site_url: \${{ inputs.environment == 'production' && '${PROD_URL}' || '${STAGING_URL}' }}
      wp_cli_cmd: '${WP_CLI_CMD}'
      db_dump_mode: '${DB_DUMP_MODE}'
      db_cnf_path: \${{ inputs.environment == 'production' && '\$HOME/.config/backup/wp.my.cnf' || '\$HOME/.config/backup/staging.my.cnf' }}
      min_dump_bytes: \${{ inputs.environment == 'production' && ${MIN_PROD_DUMP_BYTES} || 1048576 }}
      staging_auth_mode: '${STAGING_AUTH_MODE}'
      smoke_routes: '${SMOKE_ROUTES}'
      expect_cf_ray: ${EXPECT_CF_RAY}
      expect_ext_object_cache: ${EXPECT_EXT_OBJECT_CACHE}
      purge_litespeed: true
    secrets:
      DEPLOY_SSH_KEY: \${{ secrets.DEPLOY_SSH_KEY }}
      DEPLOY_SSH_HOST: \${{ secrets.DEPLOY_SSH_HOST }}
      DEPLOY_SSH_PORT: \${{ secrets.DEPLOY_SSH_PORT }}
      DEPLOY_SSH_USER: \${{ secrets.DEPLOY_SSH_USER }}
      DEPLOY_SSH_KNOWN_HOSTS: \${{ secrets.DEPLOY_SSH_KNOWN_HOSTS }}
      STAGING_BASIC_AUTH: \${{ secrets.STAGING_BASIC_AUTH }}
      CF_ACCESS_CLIENT_ID: \${{ secrets.CF_ACCESS_CLIENT_ID }}
      CF_ACCESS_CLIENT_SECRET: \${{ secrets.CF_ACCESS_CLIENT_SECRET }}
EOF

cp "${REPO_ROOT}/templates/scripts/ci-test.sh" "${OUTPUT_DIR}/scripts/ci-test.sh"
chmod +x "${OUTPUT_DIR}/scripts/ci-test.sh"
cp "${REPO_ROOT}/templates/scripts/rsync-excludes.txt" "${OUTPUT_DIR}/scripts/rsync-excludes.txt"
cp "${REPO_ROOT}/templates/scripts/rsync-includes.txt" "${OUTPUT_DIR}/scripts/rsync-includes.txt"
cp "${REPO_ROOT}/templates/scripts/git-hooks/pre-push" "${OUTPUT_DIR}/scripts/git-hooks/pre-push"
chmod +x "${OUTPUT_DIR}/scripts/git-hooks/pre-push"

if [[ "$PROFILE" == "hostinger" ]]; then
	cat >> "${OUTPUT_DIR}/scripts/rsync-excludes.txt" <<'EOF'

# Hostinger system MU-plugins
hostinger-auto-updates.php
hostinger-preview-domain.php
EOF
fi

if [[ "$WITH_ENV_GUARD" -eq 1 ]]; then
	mkdir -p "${OUTPUT_DIR}/wp-content/mu-plugins"
	cp "${REPO_ROOT}/mu-plugins/00-adsister-env-guard.php" "${OUTPUT_DIR}/wp-content/mu-plugins/00-adsister-env-guard.php"
fi

echo "OK: Generated ${#PLANNED_FILES[@]} files for '${SITE_SLUG}' (profile=${PROFILE}) in ${OUTPUT_DIR}"
echo ""
echo "Next steps (manual in GitHub & server):"
echo "  1. Enable local pre-push hook:  git -C \"${OUTPUT_DIR}\" config core.hooksPath scripts/git-hooks"
echo "  2. Create GitHub Environments:  staging, production (optional required reviewers / branch policy)"
echo "  3. Add Repository Secrets (required for cross-org explicit mapping):"
echo "       DEPLOY_SSH_KEY, DEPLOY_SSH_HOST, DEPLOY_SSH_PORT (${SSH_PORT_HINT}), DEPLOY_SSH_USER, DEPLOY_SSH_KNOWN_HOSTS"
if [[ "$STAGING_AUTH_MODE" == "basic_auth" ]]; then
	echo "       STAGING_BASIC_AUTH (user:pass, optional for authenticated staging smoke)"
else
	echo "       CF_ACCESS_CLIENT_ID, CF_ACCESS_CLIENT_SECRET (optional for authenticated Zero Trust smoke)"
fi
echo "  4. Customize scripts/ci-test.sh and scripts/rsync-excludes.txt for site-specific tests/excludes."
