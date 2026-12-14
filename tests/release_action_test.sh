#!/bin/sh
# Runs scripts/release-action.sh against a throwaway repository, with a stand-in for gh.
# Needs git and git-cliff.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CLIFF_CONFIG="$root/cliff.toml"

mkdir "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/bin/sh
echo "gh $*" >>"$CALLS"
case "$*" in
    "release view "*) grep -q "^gh release create $3 " "$CALLS" ;;
esac
STUB
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" CALLS="$work/calls" RUNNER_TEMP="$work" GITHUB_REF=refs/heads/main

failed() {
    echo "FAILED: $1" >&2
    cat "$work/log" >&2
    exit 1
}

release() {
    "$root/scripts/release-action.sh" >"$work/log" 2>&1
}

commit() {
    git commit --quiet --allow-empty --message "$1"
    git push --quiet origin main
}

# The commit a tag on origin points at.
at() {
    git -C "$work/origin" rev-parse "$1^{commit}"
}

git init --quiet --bare --initial-branch main "$work/origin"
git init --quiet --initial-branch main "$work/repo"
cd "$work/repo"
git remote add origin "$work/origin"

echo "the first release is 1.0.0 and v1"
commit "feat: first"
release || failed "release"
[ "$(at v1)" = "$(at v1.0.0)" ] || failed "v1"
grep -q '^gh release create v1.0.0 ' "$work/calls" || failed "GitHub release"

echo "a fix moves v1 on"
commit "fix: second"
release || failed "release"
[ "$(at v1)" = "$(at v1.0.1)" ] || failed "v1"

echo "running again changes nothing"
release || failed "second run"
[ "$(git rev-list --count HEAD)" = 4 ] || failed "another commit was made"

echo "a breaking change starts v2 and leaves v1"
old=$(at v1)
commit "feat!: third"
release || failed "release"
[ "$(at v2)" = "$(at v2.0.0)" ] || failed "v2"
[ "$(at v1)" = "$old" ] || failed "v1 moved"

echo "all passed"
