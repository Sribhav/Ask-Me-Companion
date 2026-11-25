#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"

failed=0

if git grep -n -E 'ASKME_DEVICE_(EMAIL|PASSWORD)|Fictional-(Maggie|Erica)-' -- \
    '*.xcscheme' '*.xctestplan' >/dev/null 2>&1; then
    echo "error: A shared Xcode configuration appears to contain development credentials."
    failed=1
fi

if git grep -n -i 'insert into auth\.users' -- 'supabase/migrations/*.sql' >/dev/null 2>&1; then
    echo "error: A migration directly provisions Supabase Auth users."
    failed=1
fi

if git ls-files --error-unmatch .env.development.local >/dev/null 2>&1; then
    echo "error: .env.development.local is tracked."
    failed=1
fi

if [ "$failed" -ne 0 ]; then
    exit 1
fi

echo "Credential hygiene checks passed."
