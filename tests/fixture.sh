#!/bin/sh
# For CI: a small collection for the action to release, in the current directory. The push goes to a
# local repository, and gh and the Galaxy lookup are stand-ins, so nothing leaves the runner.
#   fixture.sh setup    before the action
#   fixture.sh verify   after it, with VERSION and RELEASED set to the action's outputs
set -eu

action=$(cd "$(dirname "$0")/.." && pwd)
temp=${RUNNER_TEMP:?}
branch=${GITHUB_REF_NAME:?}
# Not the version the action pins: check.sh sees whether the caller's pin won.
ansible=2.22.0

failed() {
    echo "FAILED: $1" >&2
    exit 1
}

setup() {
    ! grep -qx "ansible-core==$ansible" "$action/requirements.txt" ||
        failed "the action pins ansible-core $ansible too: pick another version for the fixture"

    mkdir -p "$temp/stubs" meta
    cat >"$temp/stubs/gh" <<'STUB'
#!/bin/sh
echo "gh $*" >>"$RUNNER_TEMP/gh-calls"
case "$*" in "release view "*) exit 1 ;; esac
STUB
    # Galaxy "already has" the version, so nothing is published.
    printf '#!/bin/sh\nprintf 200\n' >"$temp/stubs/curl"
    chmod +x "$temp/stubs/gh" "$temp/stubs/curl"
    echo "$temp/stubs" >>"${GITHUB_PATH:?}"

    cat >galaxy.yml <<'YML'
namespace: acme
name: fixture
version: 0.0.0
readme: README.md
authors: [CI]
license: [MIT]
build_ignore: [.action]
YML
    printf -- '---\nrequires_ansible: ">=2.21"\n' >meta/runtime.yml
    printf '# Fixture\n\n    version: 0.0.0\n' >README.md
    echo "ansible-core==$ansible" >requirements-fixture.txt
    cat >check.sh <<CHECK
#!/bin/sh
set -eu
[ -z "\${GALAXY_API_KEY:-}\${GH_TOKEN:-}" ]
ansible-galaxy --version | grep -F "core $ansible"
grep -qx 'version: 0.1.0' galaxy.yml
ansible-galaxy collection build --output-path "\$RUNNER_TEMP/build"
touch "\$RUNNER_TEMP/checked"
CHECK
    chmod +x check.sh

    git init --quiet --bare --initial-branch "$branch" "$temp/origin.git"
    git init --quiet --initial-branch "$branch"
    git add galaxy.yml meta README.md requirements-fixture.txt check.sh
    git -c user.name=ci -c user.email=ci@example.com commit --quiet --message "feat: first"
    git remote add origin "$temp/origin.git"
    git push --quiet origin "$branch"
}

verify() {
    [ "${VERSION:-}" = 0.1.0 ] || failed "version output: ${VERSION:-}"
    [ "${RELEASED:-}" = true ] || failed "released output: ${RELEASED:-}"
    [ -e "$temp/checked" ] || failed "check-command did not run"
    [ "$(git -C "$temp/origin.git" log -1 --format=%s "$branch")" = "chore: release 0.1.0" ] ||
        failed "release commit not pushed"
    [ "$(git -C "$temp/origin.git" rev-parse 'v0.1.0^{commit}')" = "$(git rev-parse HEAD)" ] ||
        failed "tag not pushed"
    grep -qx 'version: 0.1.0' galaxy.yml || failed "galaxy.yml"
    grep -qx '    version: 0.1.0' README.md || failed "README"
    grep -qx '## 0.1.0' CHANGELOG.md || failed "changelog"
    grep -q '^gh release create v0.1.0 ' "$temp/gh-calls" || failed "GitHub release"
    echo "all passed"
}

case ${1:-} in
    setup) setup ;;
    verify) verify ;;
    *) failed "usage: fixture.sh setup|verify" ;;
esac
