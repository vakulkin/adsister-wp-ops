#!/usr/bin/env bash
set -euo pipefail

# Standardized project test entrypoint invoked by adsister-wp-ops CI workflow.
# Add your site-specific PHPUnit, standalone PHP, or shell tests below.

echo "==> Running project tests (scripts/ci-test.sh)"

# Example 1: Standalone PHP test scripts under tests/unit and tests/int
# if [[ -d tests/unit ]]; then
#   while IFS= read -r -d '' f; do
#     echo "PHP unit test: $f"
#     php "$f"
#   done < <(find tests/unit -type f -name '*.php' -print0 | sort -z)
# fi

# Example 2: Plugin PHPUnit suite
# if [[ -f wp-content/plugins/my-plugin/composer.json ]]; then
#   (cd wp-content/plugins/my-plugin && composer install --no-interaction --prefer-dist --no-progress && composer run test:unit)
# fi

# Example 3: Custom boundary / policy verification script
# if [[ -f scripts/verify-boundaries.sh ]]; then
#   bash scripts/verify-boundaries.sh
# fi

echo "OK: Project test hook finished (customize scripts/ci-test.sh to add suites)."
