#!/bin/sh
# Releases the next version of the Ansible role or collection in the current directory, worked out
# from the Conventional Commits since the last tag: commits and tags it, pushes, creates the GitHub
# release unless GITHUB_RELEASE is false, and publishes to Galaxy. A repository with a galaxy.yml is a collection, else a role.
#
# Safe to run again after a failure: it finishes the steps that are missing.
set -eu

action=$(cd "$(dirname "$0")" && pwd)
branch=${RELEASE_BRANCH:-main}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

[ -f cliff.toml ] || export GIT_CLIFF_CONFIG="$action/cliff.toml"

fail() {
    echo "::error::$1" >&2
    exit 1
}

output() {
    echo "$1=$2" >>"${GITHUB_OUTPUT:-/dev/null}"
}

# Prints a top-level value of galaxy.yml.
galaxy_value() {
    sed -n "s/^$1:[[:space:]]*[\"']\{0,1\}\([^\"'#[:space:]]*\).*/\1/p" galaxy.yml
}

next_version() {
    next=$(git-cliff --bumped-version)
    echo "${next#v}"
}

# The version a "chore: release X" commit on HEAD names.
released_version() {
    git log -1 --format=%s | sed -n 's/^chore: release //p'
}

# Whether the current version has its tag: galaxy.yml may name one that was never released.
is_released() {
    git rev-parse --quiet --verify "refs/tags/v$1" >/dev/null
}

nothing_to_release() {
    echo "Nothing to release since $1."
    output released false
    exit 0
}

git rev-parse --git-dir >/dev/null 2>&1 || fail "Check out the repository before this action."
[ "$(git rev-parse --is-shallow-repository)" = false ] ||
    fail "The git history is incomplete. Set fetch-depth: 0 on actions/checkout."

if [ "${DRY_RUN:-}" = true ]; then
    version=$(next_version)
    output version "$version"
    ! is_released "$version" || nothing_to_release "$version"
    output released false
    git-cliff --unreleased --tag "v$version"
    exit 0
fi

[ -n "${GALAXY_API_KEY:-}" ] || fail "galaxy-api-key is not set."
[ "${GITHUB_REF:-}" = "refs/heads/$branch" ] || fail "Releases are made from $branch only."

if [ -n "${REQUIRED_STATUSES:-}" ]; then
    {
        gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/status?per_page=100" \
            --jq '.statuses[] | select(.state == "success") | .context'
        # Needs the "checks: read" permission in a private repository.
        gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/check-runs?per_page=100" \
            --jq '.check_runs[] | select(.conclusion == "success") | .name'
    } >"$work/passed"
    printf '%s\n' "$REQUIRED_STATUSES" | while IFS= read -r context; do
        [ -z "$context" ] || grep -Fqx "$context" "$work/passed" ||
            fail "$context has not passed on $GITHUB_SHA"
    done
fi

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

head=$(git rev-parse HEAD)
git fetch --quiet --tags origin "$branch"
tip=$(git rev-parse FETCH_HEAD)

if [ "$tip" != "$head" ]; then
    # Either an earlier attempt of this run already pushed the release, or the branch has moved on.
    subject=$(git log -1 --format=%s "$tip")
    case $subject in
        "chore: release "*) parent=$(git rev-parse "$tip^") ;;
        *) parent= ;;
    esac
    [ "$parent" = "$head" ] || fail "$branch has moved since this run started. Start a new release run."
    git checkout --quiet "$tip"
    version=$(released_version)
else
    case $(git log -1 --format=%s) in
        "chore: release "*) version=$(released_version) ;;
        *) version=$(next_version) ;;
    esac
fi
output version "$version"

if ! is_released "$version"; then
    previous=$(git tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | sed -n '1s/^v//p' | sed 's/\./\\./g')
    {
        printf '# Changelog\n\n'
        git-cliff --unreleased --tag "v$version"
        # Earlier entries, without the title and the blank line after it.
        if [ -f CHANGELOG.md ]; then
            echo
            awk 'NR == 1 && /^# / { title = 1; next } title && /^$/ { title = 0; next } { title = 0; print }' \
                CHANGELOG.md
        fi
    } >"$work/changelog"
    cp "$work/changelog" CHANGELOG.md
    git add CHANGELOG.md

    if [ -f galaxy.yml ]; then
        sed "s/^version: .*/version: $version/" galaxy.yml >"$work/galaxy.yml"
        cp "$work/galaxy.yml" galaxy.yml
        git add galaxy.yml
        prefix=
    else
        prefix=v
    fi
    # The install example in the README. After the first release only lines at the previous version
    # change, so that the versions of other roles and collections stay as they are.
    if [ -f README.md ]; then
        sed "s/^\(    version: \)$prefix${previous:-[0-9][0-9.]*}\$/\1$prefix$version/" README.md >"$work/README.md"
        cp "$work/README.md" README.md
        git add README.md
    fi

    # Fail before anything is pushed.
    [ -z "${CHECK_COMMAND:-}" ] || (
        unset GALAXY_API_KEY GH_TOKEN
        exec sh -ec "$CHECK_COMMAND"
    )

    git commit --quiet --message "chore: release $version"
    git tag --annotate "v$version" --message "v$version"
    git push --atomic origin "HEAD:refs/heads/$branch" "refs/tags/v$version"
elif [ "$(git rev-parse "v$version^{commit}")" != "$(git rev-parse HEAD)" ]; then
    nothing_to_release "$version"
fi

if [ "${GITHUB_RELEASE:-true}" != false ]; then
    # The release notes are this version's changelog section, without its heading.
    awk -v heading="## $version" '
        $0 == heading { found = 1; next }
        /^## / { found = 0 }
        found
    ' CHANGELOG.md >"$work/notes"

    if gh release view "v$version" >/dev/null 2>&1; then
        echo "GitHub release v$version already exists."
    else
        gh release create "v$version" --verify-tag --title "v$version" --notes-file "$work/notes"
    fi
fi

if [ -f galaxy.yml ]; then
    namespace=$(galaxy_value namespace)
    name=$(galaxy_value name)
    url=https://galaxy.ansible.com/api/v3/plugin/ansible/content/published/collections/index/$namespace/$name
    case $(curl --silent --show-error --output /dev/null --write-out '%{http_code}' "$url/versions/$version/") in
        200) echo "Galaxy already has $version." ;;
        404)
            ansible-galaxy collection build --output-path "$work"
            ansible-galaxy collection publish "$work/$namespace-$name-$version.tar.gz" \
                --token "$GALAXY_API_KEY"
            ;;
        *) fail "Could not look up $version on Galaxy." ;;
    esac
else
    # Galaxy reads the role and its tags from GitHub. Importing again is harmless.
    ansible-galaxy role import --token "$GALAXY_API_KEY" --branch "$branch" \
        "${GITHUB_REPOSITORY%/*}" "${GITHUB_REPOSITORY#*/}"
fi
output released true
