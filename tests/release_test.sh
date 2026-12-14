#!/bin/sh
# Runs release.sh against throwaway repositories, with stand-ins for gh, ansible-galaxy and curl.
# Needs git and git-cliff.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

mkdir "$work/bin"
cat >"$work/bin/gh" <<'EOF'
#!/bin/sh
echo "gh $*" >>"$CALLS"
case "$*" in
    *"/status?"*) echo "ci/test" ;;
    *"/check-runs?"*) echo "lint" ;;
    "release view "*) grep -q "^gh release create $3 " "$CALLS" ;;
esac
EOF
cat >"$work/bin/ansible-galaxy" <<'EOF'
#!/bin/sh
echo "ansible-galaxy $*" >>"$CALLS"
EOF
cat >"$work/bin/curl" <<'EOF'
#!/bin/sh
printf 404
EOF
chmod +x "$work"/bin/*
export PATH="$work/bin:$PATH"

failed() {
    echo "FAILED: $1" >&2
    cat "$work/log" >&2
    exit 1
}

# A repository with one feature commit, pushed to a local origin.
new_repo() {
    rm -rf "$work/origin" "$work/repo" "$work/calls" "$work/output"
    git init --quiet --bare --initial-branch main "$work/origin"
    git init --quiet --initial-branch main "$work/repo"
    cd "$work/repo"
    printf '    version: %s\n' "$1" >README.md
    [ -z "${2:-}" ] || printf 'namespace: acme\nname: tools\nversion: 0.0.0\n' >galaxy.yml
    git add .
    git commit --quiet --message "feat: first"
    git remote add origin "$work/origin"
    git push --quiet origin main
}

# Arguments are more settings, such as DRY_RUN=true. They go through env: a setting written before a
# function call would stay set for the cases that follow.
release() {
    env CALLS="$work/calls" GITHUB_OUTPUT="$work/output" GITHUB_REPOSITORY=acme/ansible-role-tools \
        GITHUB_REF=refs/heads/main GITHUB_SHA="$(git rev-parse HEAD)" GALAXY_API_KEY=key "$@" \
        "$root/release.sh" >"$work/log" 2>&1
}

echo "a role gets its first release"
new_repo v0.0.1
release || failed "release"
git -C "$work/origin" rev-parse --quiet --verify refs/tags/v0.1.0 >/dev/null || failed "tag"
grep -qx '    version: v0.1.0' README.md || failed "README"
grep -qx '## 0.1.0' CHANGELOG.md || failed "changelog"
grep -q 'role import --token key --branch main acme ansible-role-tools' "$work/calls" || failed "import"
grep -qx 'released=true' "$work/output" || failed "output"

echo "running again changes nothing"
release || failed "second run"
[ "$(git rev-list --count HEAD)" = 2 ] || failed "another commit was made"

echo "a fix bumps the patch and keeps the earlier entry"
git commit --quiet --allow-empty --message "fix: second"
git push --quiet origin main
release || failed "release"
[ "$(grep -cxE '## 0\.1\.[01]' CHANGELOG.md)" = 2 ] || failed "changelog"

echo "a commit that changes nothing releases nothing"
git commit --quiet --allow-empty --message "ci: third"
git push --quiet origin main
release || failed "release"
grep -q 'Nothing to release since 0.1.1' "$work/log" || failed "message"

echo "a collection is versioned in galaxy.yml and published"
new_repo 0.0.1 collection
release REQUIRED_STATUSES='ci/test
lint' CHECK_COMMAND='grep -qx "version: 0.1.0" galaxy.yml' || failed "release"
grep -qx 'version: 0.1.0' galaxy.yml || failed "galaxy.yml"
grep -qx '    version: 0.1.0' README.md || failed "README"
grep -q 'collection publish .*/acme-tools-0.1.0.tar.gz' "$work/calls" || failed "publish"

echo "a missing status stops the release"
new_repo v0.0.1
! release REQUIRED_STATUSES='ci/test
ci/other' || failed "released anyway"
grep -q 'ci/other has not passed' "$work/log" || failed "message"
[ -z "$(git -C "$work/origin" tag)" ] || failed "tag was pushed"

echo "a failing check command stops the release"
new_repo v0.0.1
! release CHECK_COMMAND=false || failed "released anyway"
[ -z "$(git -C "$work/origin" tag)" ] || failed "tag was pushed"

echo "a dry run changes nothing"
new_repo v0.0.1
release DRY_RUN=true GALAXY_API_KEY= || failed "dry run"
grep -qx 'version=0.1.0' "$work/output" || failed "output"
[ -z "$(git tag)" ] && [ ! -e CHANGELOG.md ] || failed "something was written"

echo "a shallow checkout is refused"
new_repo v0.0.1
git commit --quiet --allow-empty --message "fix: second"
git push --quiet origin main
git clone --quiet --depth 1 "file://$work/origin" "$work/shallow"
cd "$work/shallow"
! release || failed "released anyway"
grep -q 'fetch-depth: 0' "$work/log" || failed "message"
rm -rf "$work/shallow"

echo "other versions in the README and a changelog without a title stay"
new_repo v0.0.1
release || failed "first release"
printf '    version: v0.1.0\n    version: v2.3.4\n' >README.md
printf '## 0.1.0\n\nwritten by hand\n' >CHANGELOG.md
git commit --quiet --all --message "fix: second"
git push --quiet origin main
release || failed "second release"
grep -qx '    version: v0.1.1' README.md || failed "own version"
grep -qx '    version: v2.3.4' README.md || failed "other version"
grep -qx 'written by hand' CHANGELOG.md || failed "changelog"

echo "the check command does not get the secrets"
new_repo v0.0.1
# shellcheck disable=SC2016 # expands inside the check command, not here
release CHECK_COMMAND='[ -z "${GALAXY_API_KEY:-}${GH_TOKEN:-}" ]' GH_TOKEN=token || failed "release"

echo "a rerun after a failed publish finishes it"
new_repo v0.0.1
head=$(git rev-parse HEAD)
mv "$work/bin/ansible-galaxy" "$work/bin/ansible-galaxy.real"
printf '#!/bin/sh\nexit 1\n' >"$work/bin/ansible-galaxy"
chmod +x "$work/bin/ansible-galaxy"
! release || failed "succeeded anyway"
mv "$work/bin/ansible-galaxy.real" "$work/bin/ansible-galaxy"
git checkout --quiet --detach "$head"
release || failed "rerun"
grep -q 'role import' "$work/calls" || failed "import"
[ "$(git -C "$work/origin" rev-list --count main)" = 2 ] || failed "another commit was made"

echo "the GitHub release can be left out"
new_repo v0.0.1
release GITHUB_RELEASE=false || failed "release"
git -C "$work/origin" rev-parse --quiet --verify refs/tags/v0.1.0 >/dev/null || failed "tag"
! grep -q '^gh release' "$work/calls" || failed "GitHub release"
grep -q 'role import' "$work/calls" || failed "import"
grep -qx 'released=true' "$work/output" || failed "output"

echo "all passed"
