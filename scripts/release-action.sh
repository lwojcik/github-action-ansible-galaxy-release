#!/bin/sh
# Releases this action itself: commits and tags the next version, moves the major tag (v1) to it
# and creates the GitHub release. Safe to run again after a failure.
set -eu

fail() {
    echo "::error::$1" >&2
    exit 1
}

[ "${GITHUB_REF:-}" = refs/heads/main ] || fail "Releases are made from main only."

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

head=$(git rev-parse HEAD)
git fetch --quiet --tags --force origin main
tip=$(git rev-parse FETCH_HEAD)
if [ "$tip" != "$head" ]; then
    # Only an earlier attempt of this run may have moved main.
    case $(git log -1 --format=%s "$tip") in
        "chore: release "*) parent=$(git rev-parse "$tip^") ;;
        *) parent= ;;
    esac
    [ "$parent" = "$head" ] || fail "main has moved since this run started. Start a new release run."
    git checkout --quiet "$tip"
fi

subject=$(git log -1 --format=%s)
case $subject in
    "chore: release "*) version=${subject#chore: release } ;;
    *)
        previous=$(git tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | sed -n '1s/^v//p')
        if [ -z "$previous" ]; then
            version=1.0.0
        else
            next=$(git-cliff --bumped-version)
            version=${next#v}
        fi
        if [ "$version" = "$previous" ]; then
            echo "Nothing to release since $previous."
            exit 0
        fi

        notes=$(git-cliff --unreleased --tag "v$version")
        {
            printf '# Changelog\n\n%s\n' "$notes"
            if [ -f CHANGELOG.md ]; then
                echo
                tail -n +3 CHANGELOG.md
            fi
        } >CHANGELOG.md.new
        mv CHANGELOG.md.new CHANGELOG.md
        git add CHANGELOG.md
        git commit --quiet --message "chore: release $version"
        git tag --annotate "v$version" --message "v$version"
        git push --atomic origin HEAD:refs/heads/main "refs/tags/v$version"
        ;;
esac

major=v${version%%.*}
git tag --force "$major" "v$version^{commit}" >/dev/null
git push --force origin "refs/tags/$major"

awk -v heading="## $version" '
    $0 == heading { found = 1; next }
    /^## / { found = 0 }
    found
' CHANGELOG.md >"${RUNNER_TEMP:-/tmp}/notes"
if gh release view "v$version" >/dev/null 2>&1; then
    echo "GitHub release v$version already exists."
else
    gh release create "v$version" --verify-tag --title "v$version" --notes-file "${RUNNER_TEMP:-/tmp}/notes"
fi
