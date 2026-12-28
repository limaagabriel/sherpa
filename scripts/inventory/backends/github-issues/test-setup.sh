#!/usr/bin/env bash
# Usage: test-setup.sh
# Input:  none; builds fixtures in a temp SHERPA_CONFIG_DIR and HOME, with fake-gh.sh first on PATH
#   as `gh`. Needs yq and git. Never touches the network.
# Output: "PASS: all setup cases" or FAIL lines plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
inventory=$(cd "$here/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
source "$here/../../../lib/assert.sh"
source "$here/../../../lib/inventory.sh"
export SHERPA_CONFIG_DIR="$tmp/cfg" HOME="$tmp/home" FAKE_GH_DIR="$tmp/gh" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL
mkdir -p "$HOME" "$tmp/bin" "$tmp/elsewhere"
ln -s "$here/fake-gh.sh" "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
inv="$SHERPA_CONFIG_DIR/inventory"
repository="$tmp/repo"
git init -q "$repository"; git -C "$repository" commit -q --allow-empty -m init
git -C "$repository" remote add origin "$tmp/origin.git"
url=https://github.com/o/r
gh_repo="$FAKE_GH_DIR/repos/o/r"
all_labels="sherpa:analyze sherpa:frame sherpa:implement sherpa:running sherpa:shape sherpa:waiting"

# GitHub with one repository the logged-in account can write to
fresh_github() {
  rm -rf "$FAKE_GH_DIR"; mkdir -p "$gh_repo/permission"
  echo github.com >"$FAKE_GH_DIR/hosts"; echo tester >"$FAKE_GH_DIR/login"
  echo write >"$gh_repo/permission/tester"
  printf 'bug\n' >"$gh_repo/labels"
  : >"$FAKE_GH_DIR/writes.log"
}
run() { out=$(cd "${cwd:-$repository}" && bash "$inventory/ensure-board.sh" "$@" 2>"$tmp/err"); rc=$?; err=$(cat "$tmp/err"); }
github() { run "$@" --backend github-issues --backend-repository "$url"; } # [<project>]
writes() { cat "$FAKE_GH_DIR/writes.log"; }
labels() { grep '^sherpa:' "$gh_repo/labels" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
snapshot() { (cd "$1" && find . | LC_ALL=C sort && find . -type f | LC_ALL=C sort | xargs cksum); } # <dir>

# refused <label> <project> <message part>: after `run`, exit 1 with one line and no project folder
refused() {
  assert_exit "$1: exit" "$rc" 1
  assert_contains "$1: reason" "$err" "$3"
  assert_eq "$1: one line" "$(printf '%s\n' "$err" | wc -l)" 1
  assert_eq "$1: stdout" "$out" ""
  [ ! -e "$inv/$2" ] || { echo "FAIL [$1]: left $inv/$2 behind"; fail=1; }
}

# --- fresh GitHub board ---
fresh_github
echo "Sherpa:Shape" >>"$gh_repo/labels"
run --backend github-issues --backend-repository "$url.git/"
assert_exit "fresh exit" "$rc" 0; assert_eq "fresh stdout" "$out" "$inv/repo"; assert_eq "fresh stderr" "$err" ""
conf="$inv/repo/settings.yaml"
assert_eq "fresh type" "$(yq .backend.type "$conf")" "github-issues"
assert_eq "fresh url" "$(yq .backend.repository "$conf")" "$url"
assert_eq "fresh repository.path" "$(yq .repository.path "$conf")" "$repository"
assert_contains "backend.repository comment" "$(grep -B1 "^  repository: " "$conf")" "# backend.repository:"
assert_contains "repository comment" "$(grep -B3 "^repository:" "$conf")" "# repository (top level):"
for s in backlog frame shape implement analyze done; do
  [ -d "$inv/repo/$s" ] || { echo "FAIL [fresh stages]: missing $s"; fail=1; }
done
[ -f "$inv/repo/board.md" ] || { echo "FAIL [fresh board]: not built"; fail=1; }
assert_eq "fresh settings mode" "$(stat -c %a "$conf")" "$(printf '%o' $((0666 & ~$(umask))))"
assert_eq "only the missing labels are created" "$(writes | wc -l)" 5
assert_not_contains "existing label left alone" "$(writes)" "name=sherpa:shape"
assert_eq "labels" "$(labels)" "sherpa:analyze sherpa:frame sherpa:implement sherpa:running sherpa:waiting"
assert_contains "other labels kept" "$(cat "$gh_repo/labels")" "bug"

# --- the same board again ---
echo "# my edit" >>"$conf"; cp "$conf" "$tmp/edited"
: >"$FAKE_GH_DIR/writes.log"
for args in "--backend github-issues --backend-repository $url" "" "--backend github-issues" \
  "--backend-repository https://github.com/O/R/"; do
  run $args
  assert_exit "rerun [$args] exit" "$rc" 0; assert_eq "rerun [$args] stderr" "$err" ""
  cmp -s "$conf" "$tmp/edited" || { echo "FAIL [rerun $args]: settings.yaml changed"; fail=1; }
done
assert_eq "rerun writes nothing" "$(writes)" ""
# a missing label is added, and nothing else
sed -i '/^sherpa:waiting$/d' "$gh_repo/labels"
run; assert_exit "relabel exit" "$rc" 0
assert_eq "relabel writes" "$(writes | wc -l)" 1
assert_contains "relabel name" "$(writes)" "POST repos/o/r/labels name=sherpa:waiting "
cmp -s "$conf" "$tmp/edited" || { echo "FAIL [relabel]: settings.yaml changed"; fail=1; }

# --- an existing board that is refused stays as it is ---
echo stale >"$inv/repo/board.md"
before=$(snapshot "$inv/repo")
unchanged() { # <label> <message part>
  assert_exit "$1: exit" "$rc" 1; assert_contains "$1: reason" "$err" "$2"
  assert_eq "$1: board folder" "$(snapshot "$inv/repo")" "$before"
}
: >"$FAKE_GH_DIR/writes.log"
run --backend local; unchanged "type differs" "differs"
run --backend-repository https://github.com/o/other; unchanged "url differs" "$url"
assert_eq "mismatch writes nothing" "$(writes)" ""
echo read >"$gh_repo/permission/tester"; run; unchanged "existing, no write access" "no write access"
echo write >"$gh_repo/permission/tester"
sed -i '/^sherpa:waiting$/d' "$gh_repo/labels"; echo "POST repos/o/r/labels" >"$FAKE_GH_DIR/fail"
run; unchanged "existing, label write fails" "HTTP 502"
rm "$FAKE_GH_DIR/fail"
# the origin check is on the board's own checkout, not on the folder init runs in
git init -q "$tmp/bare-checkout"
cp "$conf" "$tmp/kept"
sed -i "s|^  path: '$repository'$|  path: '$tmp/bare-checkout'|" "$conf"
before=$(snapshot "$inv/repo"); run; unchanged "existing, checkout without origin" "origin"
cp "$tmp/kept" "$conf"
# bad backend settings stop init
sed -i 's/^  type: github-issues$/  type: jira/' "$conf"
before=$(snapshot "$inv/repo"); run; unchanged "existing, unknown type" "unknown backend.type"
rm -rf "$inv/repo"

# --- fresh setups that are refused leave nothing behind ---
fresh_github
run --backend github-issues --backend-repository https://ghe.invalid/o/r
refused "not logged in" repo "gh auth login --hostname ghe.invalid"
run --backend github-issues --backend-repository https://github.com/o/none; refused "no such repository" repo "HTTP 404"
echo false >"$gh_repo/has_issues"; github; refused "issues disabled" repo "issues are disabled"
rm "$gh_repo/has_issues"
for p in read none; do
  echo "$p" >"$gh_repo/permission/tester"; github; refused "$p access" repo "no write access"
done
# an answered permission call passes only with admin or write
touch "$gh_repo/permission_readable"
for p in read "" owner; do
  echo "$p" >"$gh_repo/permission/tester"; github
  refused "answered '$p'" repo "no write access to o/r: permission is ${p:-unknown}"
done
rm "$gh_repo/permission_readable"
# a permission call that fails and prints nothing is a refusal too
echo write >"$gh_repo/permission/tester"
echo "GET repos/o/r/collaborators/*/permission silent" >"$FAKE_GH_DIR/fail"
github; refused "silent permission failure" repo "no write access to o/r: the permission call failed"
rm "$FAKE_GH_DIR/fail"
cwd="$tmp/bare-checkout" github; refused "no origin" bare-checkout "origin"
assert_eq "failed checks write nothing" "$(writes)" ""
echo "GET repos/o/r/labels" >"$FAKE_GH_DIR/fail"; github; refused "label list fails" repo "HTTP 502"
echo "POST repos/o/r/labels" >"$FAKE_GH_DIR/fail"; github; refused "label write fails" repo "HTTP 502"
rm "$FAKE_GH_DIR/fail"
# a folder that was there before, without settings.yaml, is not changed either
mkdir -p "$inv/repo/frame"; echo note >"$inv/repo/note"; before=$(snapshot "$inv/repo")
echo "POST repos/o/r/labels" >"$FAKE_GH_DIR/fail"; github
assert_exit "old folder exit" "$rc" 1; assert_eq "old folder unchanged" "$(snapshot "$inv/repo")" "$before"
rm "$FAKE_GH_DIR/fail"; rm -rf "$inv/repo"
echo admin >"$gh_repo/permission/tester"; github; assert_exit "admin exit" "$rc" 0; rm -rf "$inv/repo"

# --- every page of labels is read ---
fresh_github
{ seq -f 'label-%g' 120; printf '%s\n' $all_labels; } >"$gh_repo/labels"
github; assert_exit "many labels exit" "$rc" 0; assert_eq "many labels stderr" "$err" ""
assert_eq "labels past the first page are not created again" "$(writes)" ""
rm -rf "$inv/repo"

# --- flags ---
fresh_github
run --backend github-issues; refused "github without url" repo "needs --backend-repository"
run --backend-repository "$url"; refused "url without type" repo "--backend-repository"
run --backend local --backend-repository "$url"; refused "url with local" repo "--backend-repository"
run --backend jira; refused "unknown type flag" repo "unknown --backend"
run --backend ''; refused "empty type flag" repo "unknown --backend"
for bad in http://github.com/o/r git@github.com:o/r https://github.com/o https://github.com/o/r/issues \
  "https://github.com/o/r?x=1" https://github.com/o/.. ''; do
  run --backend github-issues --backend-repository "$bad"; refused "url [$bad]" repo "--backend-repository"
done
run --backend; assert_exit "--backend without value" "$rc" 2
run --backend-repository; assert_exit "--backend-repository without value" "$rc" 2
# a login or token is refused and never printed, wherever it is given
for args in "--backend github-issues --backend-repository https://me:s3cret@github.com/o/r" \
  "--backend github-issues --backend-repository https://s3cret@github.com/o/r" \
  "--backend-repository http://me:s3cret@github.com/o/r" "--backend https://me:s3cret@github.com/o/r" \
  "https://me:s3cret@github.com/o/r" "--backend-repository=https://me:s3cret@github.com/o/r" \
  "--repository https://me:s3cret@github.com/o/r"; do
  run $args
  [ "$rc" -ne 0 ] || { echo "FAIL [token: $args]: accepted"; fail=1; }
  assert_not_contains "token not printed [$args]" "$out$err" "s3cret"
done
[ ! -e "$inv/repo" ] || { echo "FAIL [flags]: left $inv/repo behind"; fail=1; }
assert_eq "refused flags write nothing" "$(writes)" ""

# --- local boards need no gh ---
rm -rf "$FAKE_GH_DIR"
run --backend local; assert_exit "local exit" "$rc" 0; assert_eq "local stderr" "$err" ""
assert_eq "local type" "$(yq .backend.type "$inv/repo/settings.yaml")" "local"
assert_eq "local has no url" "$(yq '.backend | has("repository")' "$inv/repo/settings.yaml")" "false"
rm -rf "$inv/repo"
run; assert_exit "default exit" "$rc" 0
assert_eq "default type" "$(yq .backend.type "$inv/repo/settings.yaml")" "local"
cp "$inv/repo/settings.yaml" "$tmp/kept"
run --backend local; assert_exit "local rerun exit" "$rc" 0
before=$(snapshot "$inv/repo")
run --backend github-issues --backend-repository "$url"; unchanged "local to github" "differs"
run --backend-repository "$url"; unchanged "url on a local board" "--backend-repository"
# a board from before the backend key is local, and is not rewritten
yq -i 'del(.backend)' "$inv/repo/settings.yaml"; cp "$inv/repo/settings.yaml" "$tmp/kept"
run --backend local; assert_exit "no key exit" "$rc" 0
cmp -s "$tmp/kept" "$inv/repo/settings.yaml" || { echo "FAIL [no key]: settings.yaml changed"; fail=1; }

# --- settings_backend rules ---
s="$tmp/settings.yaml"
# reads <label> <yaml> <type> <url>
reads() {
  printf '%b' "$2" >"$s"; settings_backend "$s"; local rc=$?
  assert_exit "$1: exit" "$rc" 0; assert_eq "$1: type" "$BACKEND_TYPE" "$3"; assert_eq "$1: url" "$BACKEND_REPOSITORY" "$4"
}
# rejects <label> <yaml> <message part>
rejects() {
  printf '%b' "$2" >"$s"; settings_backend "$s"; local rc=$?
  assert_exit "$1: exit" "$rc" 1; assert_contains "$1: reason" "$BACKEND_ERR" "$3"
  assert_eq "$1: nothing set" "$BACKEND_TYPE$BACKEND_REPOSITORY" ""
  assert_not_contains "$1: token not printed" "$BACKEND_ERR" "s3cret"
}
gh_yaml='backend:\n  type: github-issues\n  repository: '
reads "empty file" '' local ''
reads "no backend key" 'name: x\nrepository:\n  path: /r\n' local ''
reads "local" 'backend:\n  type: local\n' local ''
reads "local ignores a url" 'backend:\n  type: local\n  repository: nonsense\n' local ''
reads "github" "$gh_yaml$url\n" github-issues "$url"
reads "github .git" "$gh_yaml$url.git\n" github-issues "$url"
reads "github trailing slash" "$gh_yaml$url/\n" github-issues "$url"
reads "other host" "${gh_yaml}https://ghe.example/o_1/r.js\n" github-issues https://ghe.example/o_1/r.js
reads "alias" "x: &u $url\nbackend:\n  type: github-issues\n  repository: *u\n" github-issues "$url"
reads "alias for the map" 'x: &b {type: local}\nbackend: *b\n' local ''
rejects "plain value" 'backend: local\n' "not a plain value"
rejects "empty backend" 'backend:\nname: x\n' "not a plain value"
rejects "list" 'backend: [local]\n' "not a plain value"
rejects "no type" "backend:\n  repository: $url\n" "backend.type is missing"
rejects "unknown type" 'backend:\n  type: jira\n' "unknown backend.type 'jira'"
rejects "token as type" 'backend:\n  type: https://me:s3cret@github.com/o/r\n' "unknown backend.type"
rejects "no url" 'backend:\n  type: github-issues\n' "needs backend.repository"
rejects "url not text" "$gh_yaml[a]\n" "needs backend.repository"
rejects "host with port" "${gh_yaml}https://ghe.example:8443/o/r\n" "https URL"
rejects "http url" "${gh_yaml}http://github.com/o/r\n" "https URL"
rejects "no repo in url" "${gh_yaml}https://github.com/o\n" "https URL"
rejects "multi-line url" "$gh_yaml|\n    $url\n    $url\n" "https URL"
rejects "token url" "${gh_yaml}https://me:s3cret@github.com/o/r\n" "login or token"
rejects "not YAML" 'backend: [\n' "not a YAML map"
rejects "not a map" '- a\n' "not a YAML map"
rejects "two documents" 'a: 1\n---\nbackend:\n  type: local\n' "not a YAML map"
settings_backend "$tmp/absent.yaml"; assert_exit "missing file exit" $? 0; assert_eq "missing file type" "$BACKEND_TYPE" local
ln -s "$tmp/absent.yaml" "$tmp/dangling.yaml"
settings_backend "$tmp/dangling.yaml"; assert_exit "dangling link exit" $? 1

[ "$fail" -eq 0 ] && echo "PASS: all setup cases" || { echo FAILED; exit 1; }
