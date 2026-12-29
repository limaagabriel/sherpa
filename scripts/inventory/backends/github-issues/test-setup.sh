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

# --- github-projects boards ---
github_projects="$FAKE_GH_DIR/projects/users/o"
github_project_url=https://github.com/users/o/projects/1
conf="$inv/repo/settings.yaml"
two_labels="sherpa:running sherpa:waiting"
six="Backlog,Frame,Shape,Implement,Analyze,Done,"
fresh() { fresh_github; rm -rf "$inv/repo"; }
projects() { run --backend github-projects --backend-repository "$url" "$@"; }
join() { projects --backend-project "${1:-$github_project_url}"; } # [<github-project-url>]
# the GraphQL mutations sent, in order
mutations() { grep -oE 'query=mutation[^{]*\{ *[A-Za-z0-9]+' "$FAKE_GH_DIR/writes.log" | sed 's/.*{ *//' | tr '\n' ' '; }
columns() { cut -f1 "$github_projects/1/columns" | tr '\n' ,; }
column_ids() { awk -F'\t' '{ printf "%s=%s,", $1, $2 }' "$github_projects/1/columns"; }
views() { cat "$github_projects/1/views"; }
made() { ls "$github_projects" 2>/dev/null | tr '\n' ' '; }
# github_project <column>...: an empty project 1 with these columns, a table view and both automations
github_project() {
  mkdir -p "$github_projects/1"
  printf '%s\n' "$@" >"$github_projects/1/columns"
  echo "TABLE_LAYOUT Title" >"$github_projects/1/views"
  : >"$github_projects/1/items"; : >"$github_projects/1/item_closed"; : >"$github_projects/1/auto_close"
}
correct() { github_project Backlog Frame Shape Implement Analyze Done "In review"; echo "BOARD_LAYOUT Title,Labels" >>"$github_projects/1/views"; }
# stopped <label> <message part>: exit 1, the reason, no board folder
stopped() {
  assert_exit "$1: exit" "$rc" 1
  assert_contains "$1: reason" "$err" "$2"
  assert_eq "$1: stdout" "$out" ""
  [ ! -e "$inv/repo" ] || { echo "FAIL [$1]: left $inv/repo behind"; fail=1; }
}

# create
fresh
projects
assert_exit "create exit" "$rc" 0; assert_eq "create stdout" "$out" "$inv/repo"
assert_eq "create stderr" "$err" "ensure-board: created the GitHub project $github_project_url"
settings_backend "$conf"; assert_exit "create settings accepted" $? 0
assert_eq "create settings" "$BACKEND_TYPE $BACKEND_REPOSITORY $BACKEND_GITHUB_PROJECT_URL" "github-projects $url $github_project_url"
assert_eq "create columns, Todo and Done ids kept" "$(column_ids)" \
  "Backlog=opt-todo,Frame=new-frame,Shape=new-shape,Implement=new-implement,Analyze=new-analyze,Done=opt-done,"
assert_contains "create view" "$(views)" "BOARD_LAYOUT Title,Labels"
assert_eq "create link and title" "$(cat "$github_projects/1/repository" "$github_projects/1/title" | tr '\n' ' ')" "o/r sherpa: repo"
assert_eq "create mutations" "$(mutations)" "createProjectV2 updateProjectV2Field createProjectV2View "
assert_contains "the first write is the project" "$(writes | head -n 1)" "createProjectV2"
assert_eq "only the two labels" "$(labels)" "$two_labels"
assert_eq "label writes" "$(writes | grep -c '^POST repos/o/r/labels ')" 2
[ -d "$inv/repo/backlog" ] && [ -f "$inv/repo/board.md" ] || { echo "FAIL [create]: board not built"; fail=1; }

# the same board again: nothing is created, no project mutation, settings.yaml as it was
cp "$conf" "$tmp/kept"
for args in "" "--backend github-projects" "--backend-project https://github.com/users/O/projects/1/"; do
  : >"$FAKE_GH_DIR/writes.log"
  run $args
  assert_exit "projects rerun [$args] exit" "$rc" 0; assert_eq "projects rerun [$args] stderr" "$err" ""
  assert_eq "projects rerun [$args] writes" "$(writes)" ""
  cmp -s "$tmp/kept" "$conf" || { echo "FAIL [projects rerun $args]: settings.yaml changed"; fail=1; }
done
assert_eq "rerun made no second project" "$(made)" "1 "
before=$(snapshot "$inv/repo")
run --backend-project https://github.com/users/o/projects/2; unchanged "another project URL" "differs"
assert_contains "another project URL: names this one" "$err" "$github_project_url"
run --backend github-issues; unchanged "projects to issues" "differs"
assert_eq "differing flags write nothing" "$(writes)" ""

# a public project is made private; an organization's project is under orgs/
fresh; : >"$FAKE_GH_DIR/new_public"
projects; assert_exit "public exit" "$rc" 0
[ ! -e "$github_projects/1/public" ] || { echo "FAIL [public]: still public"; fail=1; }
fresh; echo Organization >"$gh_repo/owner_type"
projects; assert_exit "organization exit" "$rc" 0
assert_eq "organization url" "$(yq .backend.project "$conf")" "https://github.com/orgs/o/projects/1"

# a failure after the create prints the URL and how to join; columns failed, then joined
fresh; echo updateProjectV2Field >"$FAKE_GH_DIR/fail_mutation"
projects
assert_exit "columns fail exit" "$rc" 1; assert_eq "columns fail stdout" "$out" ""
assert_contains "columns fail reason" "$err" "HTTP 502"
join_flags="--backend github-projects --backend-repository $url --backend-project $github_project_url"
assert_contains "columns fail: how to join" "$err" "run again with $join_flags"
assert_eq "columns fail: settings.yaml kept" "$(yq .backend.project "$conf")" "$github_project_url"
assert_eq "columns fail: no labels yet" "$(labels)" ""
rm "$FAKE_GH_DIR/fail_mutation"; : >"$FAKE_GH_DIR/writes.log"
run $join_flags; assert_exit "joined exit" "$rc" 0
assert_contains "joined: In Progress of a half-made project is named" "$err" "removed the column(s) In Progress"
assert_eq "joined columns" "$(columns)" "$six"
assert_contains "joined view" "$(views)" "BOARD_LAYOUT Title,Labels"
assert_eq "joined mutations" "$(mutations)" "updateProjectV2Field createProjectV2View "
assert_eq "joined: one project" "$(made)" "1 "
assert_eq "joined labels" "$(labels)" "$two_labels"
# the same without the flag, after a label failure
fresh; echo "POST repos/o/r/labels" >"$FAKE_GH_DIR/fail"
projects; assert_exit "label fail exit" "$rc" 1
assert_contains "label fail: how to join" "$err" "run again with $join_flags"
rm "$FAKE_GH_DIR/fail"; : >"$FAKE_GH_DIR/writes.log"
run; assert_exit "rerun after label fail exit" "$rc" 0
assert_eq "rerun after label fail: no project mutation" "$(mutations)" ""
assert_eq "rerun after label fail: one project" "$(made)" "1 "

# a failure before settings.yaml is written: the printed flags alone join the project
fresh; rm -rf "$inv"; mkdir -p "${inv%/*}"
: >"$inv"  # a file where the inventory folder belongs: the board folder cannot be made
projects
assert_exit "no settings exit" "$rc" 1
assert_contains "no settings: how to join" "$err" "run again with $join_flags"
assert_eq "no settings: project made, not set up" "$(made)$(mutations)" "1 createProjectV2 "
flags=$(sed -n 's/.*run again with \(--backend .*--backend-project [^ ]*\).*/\1/p' <<<"$err")
rm "$inv"
: >"$FAKE_GH_DIR/writes.log"
run $flags; assert_exit "no settings, rerun exit" "$rc" 0
assert_eq "no settings, rerun: settings" "$(yq .backend.project "$conf")" "$github_project_url"
assert_eq "no settings, rerun: columns" "$(columns)" "$six"
assert_eq "no settings, rerun: one project" "$(made)" "1 "

# a lost answer to the create: the line says where to look; nothing is written here
fresh; echo createProjectV2 >"$FAKE_GH_DIR/fail_mutation"
projects; stopped "create fails" "HTTP 502"
assert_contains "create fails: may exist" "$err" 'a project titled "sherpa: repo" may exist under o: check there first'
assert_contains "create fails: how to pass it" "$err" "--backend-project <url>"
assert_eq "create fails: one line" "$(printf '%s\n' "$err" | wc -l)" 1
assert_eq "create fails: no label" "$(labels)" ""

# a public project that cannot be made private stops the setup
fresh; : >"$FAKE_GH_DIR/new_public"; echo updateProjectV2 >"$FAKE_GH_DIR/fail_mutation"
projects
assert_exit "private fails exit" "$rc" 1; assert_eq "private fails stdout" "$out" ""
assert_contains "private fails reason" "$err" "cannot make the new project private (do it in its settings)"
assert_contains "private fails: how to join" "$err" "run again with $join_flags"
assert_eq "private fails: settings.yaml kept" "$(yq .backend.project "$conf")" "$github_project_url"
assert_eq "private fails: nothing after it" "$(mutations)$(labels)" "createProjectV2 updateProjectV2 "

# a missing permission gives GitHub's error and the command, and leaves nothing behind
for mode in no_project_scope no_project_write; do
  fresh; : >"$FAKE_GH_DIR/$mode"
  projects; stopped "create $mode" "gh auth refresh -s project"
  assert_contains "create $mode: GitHub's error" "$err" "required scopes"
  assert_not_contains "create $mode: nothing was made" "$err" "may exist"
  assert_eq "create $mode: no project" "$(made)" ""
  assert_eq "create $mode: only the create was tried" "$(writes | wc -l) $(mutations)" "1 createProjectV2 "
  assert_eq "create $mode: no label" "$(labels)" ""
  fresh; github_project Todo "In Progress" Done; : >"$FAKE_GH_DIR/$mode"
  join; stopped "join $mode" "gh auth refresh -s project"
  assert_eq "join $mode: columns" "$(columns)" "Todo,In Progress,Done,"
  assert_eq "join $mode: no label" "$(labels)" ""
done

# joining a correct board sends no project mutation; extra columns stay
fresh; correct
join; assert_exit "join correct exit" "$rc" 0; assert_eq "join correct stderr" "$err" ""
assert_eq "join correct: no mutation" "$(mutations)" ""
assert_eq "join correct: only labels written" "$(writes | grep -vc '^POST repos/o/r/labels ')" 0
assert_eq "join correct: columns" "$(columns)" "${six}In review,"
assert_eq "join correct: settings" "$(yq .backend.project "$conf")" "$github_project_url"
# without a Labels board view it only warns, also when a table shows Labels
fresh; correct; printf 'TABLE_LAYOUT Title,Labels\nBOARD_LAYOUT Title\n' >"$github_projects/1/views"
join; assert_exit "no view exit" "$rc" 0
assert_contains "no view: warning" "$err" "no board view shows Labels"
assert_contains "no view: clicks" "$err" "New view"
assert_eq "no view: no mutation" "$(mutations)" ""

# an empty wrong board is fixed
fresh; github_project Todo "In Progress" Done
join; assert_exit "empty wrong exit" "$rc" 0
assert_eq "empty wrong stderr: the removed column" "$err" \
  "github-issues: warning: removed the column(s) In Progress from $github_project_url"
assert_eq "empty wrong columns" "$(columns)" "$six"
assert_contains "empty wrong view" "$(views)" "BOARD_LAYOUT Title,Labels"
assert_eq "empty wrong mutations" "$(mutations)" "updateProjectV2Field createProjectV2View "

# a wrong board with any card is refused with no change
card='"fieldValueByName":{"name":"Backlog"},"content":{"number":1,"state":"OPEN","repository":{"nameWithOwner":"o/r"}}'
for case in "backlog {\"type\":\"ISSUE\",\"isArchived\":false,$card}" \
  'draft {"type":"DRAFT_ISSUE","isArchived":false,"fieldValueByName":null,"content":{}}' \
  "closed {\"type\":\"ISSUE\",\"isArchived\":false,${card/OPEN/CLOSED}}" \
  "archived {\"type\":\"ISSUE\",\"isArchived\":true,$card}"; do
  fresh; github_project Backlog "In Progress" Done
  printf '%s\n' "${case#* }" >"$github_projects/1/items"
  before=$(snapshot "$github_projects/1")
  join; stopped "only a ${case%% *} card" "lacks the Status column(s): Frame, Shape, Implement, Analyze; it has 1 card(s)"
  assert_eq "only a ${case%% *} card: one line" "$(printf '%s\n' "$err" | wc -l)" 1
  assert_eq "only a ${case%% *} card: project" "$(snapshot "$github_projects/1")" "$before"
  assert_eq "only a ${case%% *} card: no write" "$(writes)" ""
done
# a count that fails is a refusal
fresh; github_project Todo Done; echo '{"data":' >"$github_projects/1/response.0"
join; stopped "count fails" "github-issues:"
assert_eq "count fails: no write" "$(writes)" ""

# a project without Todo or Done gets them, with a warning; an existing Backlog keeps its id
fresh; github_project Ideas
join; assert_exit "no Todo exit" "$rc" 0
assert_eq "no Todo columns" "$(columns)" "$six"
assert_contains "no Todo warning" "$err" "point GitHub's automations at the new columns"
assert_contains "no Todo: removed column" "$err" "removed the column(s) Ideas from"
# every removed column is named, a Todo beside a Backlog too; the renamed Todo and stages are not
fresh; github_project Todo "In Progress" "Blocked by QA" "Frame Shape" frame Done
join; assert_exit "custom columns exit" "$rc" 0
assert_contains "custom columns named" "$err" \
  "removed the column(s) In Progress, Blocked by QA, Frame Shape from $github_project_url"
fresh; github_project $'Backlog\tkeep-me' $'Done\tmine'
join; assert_exit "own Backlog exit" "$rc" 0
assert_contains "own Backlog kept" "$(column_ids)" "Backlog=keep-me,"
assert_contains "own Done kept" "$(column_ids)" "Done=mine,"
assert_contains "no Todo beside Backlog: warning" "$err" "point GitHub's automations"
fresh; github_project Todo Backlog Done
join; assert_contains "Todo beside Backlog is named" "$err" "removed the column(s) Todo from"

# each automation that is off warns
fresh; correct; rm "$github_projects/1/item_closed"
join; assert_exit "item closed off exit" "$rc" 0
assert_contains "item closed off" "$err" '"Item closed" is off, so closing an issue will not move its card to Done'
assert_not_contains "item closed off only" "$err" "Auto-close issue"
fresh; correct; rm "$github_projects/1/auto_close"
join; assert_exit "auto-close off exit" "$rc" 0
assert_contains "auto-close off" "$err" '"Auto-close issue" is off, so moving a card to Done will not close its issue'
assert_not_contains "auto-close off only" "$err" "Item closed"

# a view that cannot be added is a warning
fresh; github_project Todo Done; echo createProjectV2View >"$FAKE_GH_DIR/fail_mutation"
join; assert_exit "view fails exit" "$rc" 0
assert_contains "view fails warning" "$err" "warning: github-issues: cannot add a board view"
assert_contains "view fails clicks" "$err" "New view"
assert_eq "view fails: board ready" "$(yq .backend.type "$conf")" github-projects

# a bad --backend-project is refused before any write, and a token is never printed
fresh
for bad in https://github.com/o/r https://github.com/users/o/projects/1/views/2 \
  https://ghe.example/users/o/projects/1 https://me:s3cret@github.com/users/o/projects/1 ''; do
  join "${bad:- }"; stopped "project url [$bad]" "--backend-project"
  assert_not_contains "project url token [$bad]" "$out$err" "s3cret"
done
assert_eq "bad project urls write nothing" "$(writes)" ""
# neither flag fits a board of another type
github; assert_exit "issues board exit" "$rc" 0
before=$(snapshot "$inv/repo")
run --backend-project "$github_project_url"; unchanged "project url on an issues board" "does not apply"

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
