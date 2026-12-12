#!/usr/bin/env bash
# Run before pushing a release tag: hack/release-preflight.sh <tag> [<commit>]   (commit defaults to HEAD)
#
# Release tags are protected: once pushed they can't be moved or deleted. streamnative/product-release refuses a tag
# that fails any of these checks, and the version is then lost, so check the commit before you tag it:
#   1. the tag is ${TAG_PREFIX}X.Y.Z or ${TAG_PREFIX}X.Y.Z-rc.N, matches TAG_PATTERN if set, and doesn't exist yet;
#   2. the commit is on a protected release branch; a branch other than the default one also needs a ruleset
#      requiring an approved pull request;
#   3. its "Release checks" run (product-release's release build and vulnerability scan) succeeded;
#   4. a final release has a non-empty "## <tag>" section in the CHANGELOG at the commit (CHANGELOG="" skips this:
#      for a repo whose projects.toml entry has no changelog);
#   5. every base image in the release Dockerfiles at the commit is pinned by digest (RELEASE_DOCKERFILES="" skips
#      this: for a repo that ships no image);
#   6. each chart's Chart.yaml at the commit has this version (RELEASE_CHARTS="" skips this: for a repo that ships no
#      chart).
# It changes nothing on origin or GitHub: it reads the GitHub API with gh and fetches the release branches from
# origin (which updates this clone's remote-tracking refs). It stops at the first problem. When it prints ok, run
# product-release's own read-only check last, as it says: that one is authoritative.
# It runs one piece of the repo's code: .ci/changelog.py as of the commit, if there is one, with python3 -I and an
# empty environment (PATH aside, HOME a temporary directory), so it gets no token or credential from yours. That file
# is reviewed code on a protected branch, but it can still read your files: check a change to it before you run this.
#
# For projects product-release builds from source (build = go-images, maven-node-images, pnpm-images or helm). A
# project built elsewhere (attested-images, base-image: Private Cloud Pulsar) has no Release checks run and follows
# its own release procedure, in product-release's docs/private-cloud.md and release-<product> skill: don't copy this.
#
# Template: streamnative/eng-kb .claude/skills/product-release-onboard/references/release-preflight.sh
set -euo pipefail

# --- Settings: fill these in for the repo, from its table in product-release's projects.toml -------------------------
TAG_PREFIX="${TAG_PREFIX-sn-operator-}"                         # tag_prefix: the tag is ${TAG_PREFIX}X.Y.Z
TAG_PATTERN="${TAG_PATTERN-sn-operator-*}"                      # tag_pattern, a glob such as v2.*; empty: any
RELEASE_BRANCHES="${RELEASE_BRANCHES-main}"                     # release_branches, space-separated
RELEASE_DOCKERFILES="${RELEASE_DOCKERFILES-}"                   # each image's dockerfile; empty: no images
RELEASE_CHARTS="${RELEASE_CHARTS-sn-operator=charts/sn-operator}" # charts, as name=path pairs; empty: no charts
CHART_APP_VERSION_PREFIX="${CHART_APP_VERSION_PREFIX-v}"        # images_from: that project's tag_prefix; empty: none
CHANGELOG="${CHANGELOG-}"                                       # changelog; empty: no changelog
RELEASE_WORKFLOW="${RELEASE_WORKFLOW-release-sn-operator-chart.yml}" # the table's key, release-<product>.yml; empty: unnamed
REPO="${REPO:-}"                                                # owner/name; empty: derived from origin's URL
# ---------------------------------------------------------------------------------------------------------------------

CHECKS_APP_ID=6178815 # streamnative-product-checks, the App product-release posts Release checks with

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'usage: %s %sX.Y.Z[-rc.N] [commit]\n' "$0" "$TAG_PREFIX" >&2
  [ -z "${1:-}" ] || printf 'error: %s\n' "$1" >&2
  exit 2
}

[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
tag="$1"
ref="${2:-HEAD}"

# --- 1. The tag ------------------------------------------------------------------------------------------------------
num='(0|[1-9][0-9]*)'
version_re="^${num}\\.${num}\\.${num}(-rc\\.${num})?\$"
version="${tag#"$TAG_PREFIX"}"
if [ "$version" = "$tag" ] && [ -n "$TAG_PREFIX" ]; then
  usage "'$tag' is not a release tag: it doesn't start with '$TAG_PREFIX'"
fi
if [[ ! "$version" =~ $version_re ]]; then
  usage "'$tag' is not a release tag: use ${TAG_PREFIX}X.Y.Z or ${TAG_PREFIX}X.Y.Z-rc.N, numbers without leading zeros"
fi
if [ -n "$TAG_PATTERN" ]; then
  # shellcheck disable=SC2254 # TAG_PATTERN is a glob
  case "$tag" in
  $TAG_PATTERN) ;;
  *) usage "'$tag' doesn't match this repo's tag pattern '$TAG_PATTERN'" ;;
  esac
fi
case "$version" in
*-rc.*) final="" ;;
*) final=1 ;;
esac

sha="$(git rev-parse --verify --quiet "${ref}^{commit}")" || die "'$ref' is not a commit"
command -v gh >/dev/null || die "gh (the GitHub CLI) is required, signed in to github.com (gh auth login)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# The git checks read origin and the API checks read REPO: they must be one repo.
url="$(git config --get remote.origin.url)" || die "no origin remote"
url_repo="$(printf '%s\n' "$url" | sed -E 's#^.*github\.com[:/]+##; s#\.git$##; s#/+$##')"
if [ -z "$REPO" ]; then
  REPO="$url_repo"
elif [[ "$url" == *github.com[:/]* ]] &&
  [ "$(printf '%s' "$url_repo" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]')" ]; then
  die "origin is $url_repo, not REPO=$REPO: the checks read both, so point origin at $REPO"
fi
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "can't tell the GitHub repo from origin: set REPO=owner/name"

remote_tag="$(git ls-remote --tags origin "refs/tags/$tag")" || die "git ls-remote origin failed"
[ -z "$remote_tag" ] || die "tag $tag already exists on origin: release tags can't be moved or reused, pick the next version"
# Not on origin, so the version is still free. A tag made here but not pushed must be at this commit.
if local_tag="$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}")" && [ "$local_tag" != "$sha" ]; then
  die "tag $tag exists only here, at $local_tag, not $sha: it was never pushed; delete it (git tag -d $tag) and run this again"
fi

# --- 2. The protected release branch ---------------------------------------------------------------------------------
# As product-release decides it: the first of RELEASE_BRANCHES that holds the commit and is protected. The default
# branch is left to its own protection (often classic branch protection, which a reader can't inspect); any other
# branch must also be under a ruleset requiring an approved pull request.
[ -n "${RELEASE_BRANCHES// /}" ] || die "RELEASE_BRANCHES is empty: set it in the settings at the top of $0"
read -r -a branches <<<"$RELEASE_BRANCHES"
branch=""
missing=""
unprotected=""
for b in "${branches[@]}"; do
  if ! git fetch --quiet origin "+refs/heads/$b:refs/remotes/origin/$b" 2>"$tmp/fetch.err"; then
    heads="$(git ls-remote --heads origin "refs/heads/$b")" || die "git ls-remote origin failed"
    [ -z "$heads" ] || die "git fetch origin $b failed: $(cat "$tmp/fetch.err")"
    missing="$missing $b"
    continue
  fi
  rc=0
  git merge-base --is-ancestor "$sha" "refs/remotes/origin/$b" || rc=$?
  [ "$rc" = 0 ] || [ "$rc" = 1 ] || die "git merge-base --is-ancestor $sha origin/$b failed (exit $rc): a shallow clone? git fetch --unshallow"
  [ "$rc" = 0 ] || continue
  protected="$(gh api "repos/$REPO/branches/$b" --jq '.protected')" ||
    die "couldn't read branch $b of $REPO (gh api repos/$REPO/branches/$b)"
  if [ "$protected" = "true" ]; then
    branch="$b"
    break
  fi
  unprotected="$unprotected $b"
done
# A remote-tracking ref given as the commit (origin/main) was resolved before the fetch: it must not have moved.
now="$(git rev-parse --verify --quiet "${ref}^{commit}")" || true
[ "$now" = "$sha" ] || die "$ref was $sha before the fetch and is ${now:-gone} now: run this again with the commit you mean to tag"
if [ -z "$branch" ]; then
  msg="commit $sha is not on a protected release branch on origin ($RELEASE_BRANCHES): merge it through a pull request first"
  [ -z "$unprotected" ] || msg="$msg; on but not protected:$unprotected"
  [ -z "$missing" ] || msg="$msg; not on origin:$missing"
  die "$msg"
fi

default_branch="$(gh api "repos/$REPO" --jq '.default_branch')" || die "couldn't read $REPO (gh api repos/$REPO)"
if [ "$branch" = "$default_branch" ]; then
  protection="the default branch, protected"
else
  rules="$(gh api --paginate "repos/$REPO/rules/branches/$branch" \
    --jq '.[] | select(.type == "pull_request" and ((.parameters.required_approving_review_count // 0) >= 1)) | .type')" ||
    die "couldn't read the rules for $branch in $REPO (gh api repos/$REPO/rules/branches/$branch)"
  [ -n "$rules" ] ||
    die "$branch has no ruleset requiring an approved pull request in $REPO: product-release would refuse the release; ask the admins for the reviewed-branches ruleset"
  protection="a ruleset requires an approved pull request"
fi

# --- 3. Release checks -----------------------------------------------------------------------------------------------
check="$(gh api "repos/$REPO/commits/$sha/check-runs?check_name=Release%20checks&app_id=$CHECKS_APP_ID&per_page=100" \
  --jq 'if (.check_runs | length) == 0 then "none" else (.check_runs | max_by(.id) | .status, (.conclusion // ""), (.html_url // "")) end')" ||
  die "couldn't read the check runs of $sha in $REPO"
status=""
conclusion=""
check_url=""
{
  IFS= read -r status || true
  IFS= read -r conclusion || true
  IFS= read -r check_url || true
} <<<"$check"
if [ "$status" = "none" ]; then
  die "no Release checks run on $sha yet: dispatch product-release's product-preflight.yml for it, or push it to a pull request into a release branch"
fi
[ "$status" = "completed" ] || die "Release checks on $sha is $status, not finished yet: wait for it ($check_url)"
[ "$conclusion" = "success" ] || die "Release checks on $sha concluded '$conclusion': fix it before tagging ($check_url)"

# --- 4. Release notes ------------------------------------------------------------------------------------------------
# A final release needs its section; a release candidate may have one, and then it is its notes.
notes=""
if [ -n "$CHANGELOG" ]; then
  mkdir -p "$tmp/src/$(dirname "$CHANGELOG")"
  if git show "$sha:$CHANGELOG" >"$tmp/src/$CHANGELOG" 2>/dev/null; then
    if git cat-file -e "$sha:.ci/changelog.py" 2>/dev/null; then
      # The repo's own rule, as of the commit being tagged: its structure check (released sections aren't compared
      # with their tags here), then the section.
      command -v python3 >/dev/null || die "python3 is required: $CHANGELOG is checked with the repo's .ci/changelog.py"
      git show "$sha:.ci/changelog.py" >"$tmp/changelog.py"
      mkdir "$tmp/home"
      # stdout is the result; stderr (warnings, ::error lines) is only for the message when it fails.
      changelog_py() {
        (cd "$tmp/src" && env -i PATH="$PATH" HOME="$tmp/home" CHANGELOG="$CHANGELOG" \
          python3 -I -X utf8 "$tmp/changelog.py" "$@" 2>"$tmp/changelog.err")
      }
      changelog_err() { cat "$tmp/changelog.err" - | sed 's/^::error[^:]*:://'; }
      if ! out="$(changelog_py check)"; then
        die "$(printf '%s\n' "$out" | changelog_err)"
      fi
      if ! notes="$(changelog_py section "$tag")"; then
        [ -z "$final" ] || die "$(printf '%s\n' "$notes" | changelog_err)"
        notes=""
      fi
    else
      # The same rule as .ci/changelog.py and product-release: the section starts at a heading matching
      # ^## \[?<tag>\]?([ \t].*)?$ and runs to the next "## " heading.
      notes="$(awk -v tag="$tag" '
        function heading(line,   s) {
          if (substr(line, 1, 3) != "## ") return 0
          s = substr(line, 4)
          if (substr(s, 1, 1) == "[") s = substr(s, 2)
          if (substr(s, 1, length(tag)) != tag) return 0
          s = substr(s, length(tag) + 1)
          if (substr(s, 1, 1) == "]") s = substr(s, 2)
          return s == "" || substr(s, 1, 1) == " " || substr(s, 1, 1) == "\t"
        }
        found && /^## / { exit }
        found { print }
        !found && heading($0) { found = 1 }
      ' "$tmp/src/$CHANGELOG")"
    fi
    notes="${notes#"${notes%%[![:space:]]*}"}"
    notes="${notes%"${notes##*[![:space:]]}"}"
  elif [ -n "$final" ]; then
    die "$sha has no $CHANGELOG: a final release needs its '## $tag' section"
  fi
  if [ -n "$final" ] && [ -z "$notes" ]; then
    die "$CHANGELOG at $sha has no '## $tag' section, or it is empty: add it in a pull request before tagging"
  fi
  # Characters as product-release counts them (code points), in any locale: UTF-8 bytes less continuation bytes.
  chars="$(printf '%s' "$notes" | LC_ALL=C tr -d '\200-\277' | wc -c | tr -d ' ')"
  [ "$chars" -le 20000 ] || die "the '## $tag' section of $CHANGELOG is $chars characters; the limit is 20000"
fi

# --- 5. Digest pins --------------------------------------------------------------------------------------------------
if [ -n "${RELEASE_DOCKERFILES// /}" ]; then
  read -r -a dockerfiles <<<"$RELEASE_DOCKERFILES"
  for f in "${dockerfiles[@]}"; do
    git show "$sha:$f" >"$tmp/Dockerfile" 2>/dev/null || die "$sha has no $f (RELEASE_DOCKERFILES)"
    # product-release's rule: every image a FROM, COPY --from, ADD --from or RUN --mount=...from= names is
    # image@sha256:<64 hex> (scratch, an earlier stage's name and a stage number aside), no FROM image uses a
    # variable, and there is no parser directive (# syntax=, # escape=, # check=). Continued lines are joined first.
    # This is a port of product-release's unpinned_base_images, limits included: it doesn't parse like BuildKit
    # (heredoc bodies, comment lines inside a continued instruction and words after RUN's flags are read as
    # instructions and flags too). Change it only with that function, so this never passes or refuses what
    # product-release wouldn't.
    unpinned="$(awk '
      function pinned(image) { return match(image, /@sha256:[0-9a-f]+$/) && RLENGTH == 72 }
      function stage_ok(ref) { return ref ~ /^[0-9]+$/ || (tolower(ref) in stages) || pinned(ref) }
      function check(text, n,   w, k, verb, i, s, ref, p, q, rest, args, na) {
        sub(/^[ \t]+/, "", text)
        k = split(text, w, /[ \t]+/)
        verb = toupper(w[1])
        if (verb == "COPY" || verb == "ADD" || verb == "RUN") {
          for (i = 2; i <= k; i++) {
            ref = ""
            if (substr(w[i], 1, 7) == "--from=") {
              ref = substr(w[i], 8)
            } else if (substr(w[i], 1, 8) == "--mount=") {
              s = substr(w[i], 9)
              # the last from= that starts the string or follows a non-word character
              for (p = 1; (q = index(substr(s, p), "from=")) > 0; p += q) {
                if (p + q - 1 == 1 || substr(s, p + q - 2, 1) !~ /[A-Za-z0-9_]/) {
                  rest = substr(s, p + q + 4)
                  ref = rest
                  sub(/,.*/, "", ref)
                }
              }
            }
            if (ref != "" && !stage_ok(ref)) { print "  line " n ": " text; return }
          }
          return
        }
        if (verb != "FROM") return
        na = 0
        for (i = 2; i <= k; i++) if (substr(w[i], 1, 2) != "--") args[++na] = w[i]
        if (na == 0) { print "  line " n ": " text; return }
        # Against earlier stages only: in FROM golang AS golang the image is the registry image, not the stage.
        if (tolower(args[1]) != "scratch" && !(tolower(args[1]) in stages) && (index(args[1], "$") || !pinned(args[1])))
          print "  line " n ": " text
        if (na >= 3 && toupper(args[2]) == "AS") stages[tolower(args[3])] = 1
      }
      {
        line = $0
        sub(/\r$/, "", line)
        if (tolower(line) ~ /^[ \t]*#[ \t]*(syntax|escape|check)[ \t]*=/) print "  line " NR ": " line " (a parser directive)"
        if (buf == "") start = NR
        if (line ~ /\\$/) { buf = buf substr(line, 1, length(line) - 1) " "; next }
        check(buf line, start)
        buf = ""
      }
      END { if (buf != "") check(buf, start) }
    ' "$tmp/Dockerfile")"
    [ -z "$unpinned" ] || die "$(printf '%s at %s has a base image not pinned by digest (use image@sha256:<digest>):\n%s' "$f" "$sha" "$unpinned")"
  done
fi

# --- 6. Charts -------------------------------------------------------------------------------------------------------
chart_field() { # chart_field <Chart.yaml> <field>: the field's value, as product-release reads it
  sed -nE "s/^$2:[[:blank:]]*['\"]?([^'\"[:space:]#]+)['\"]?[[:blank:]]*(#.*)?\$/\\1/p" "$1" | head -n 1
}
charts_summary=""
if [ -n "${RELEASE_CHARTS// /}" ]; then
  read -r -a charts <<<"$RELEASE_CHARTS"
  app_version=""
  for c in "${charts[@]}"; do
    name="${c%%=*}"
    path="${c#*=}"
    [ "$name" != "$c" ] && [ -n "$name" ] && [ -n "$path" ] || die "RELEASE_CHARTS: '$c' is not name=path"
    git show "$sha:$path/Chart.yaml" >"$tmp/Chart.yaml" 2>/dev/null || die "$sha has no $path/Chart.yaml (RELEASE_CHARTS)"
    [ "$(chart_field "$tmp/Chart.yaml" name)" = "$name" ] || die "$path/Chart.yaml at $sha is not chart '$name'"
    v="$(chart_field "$tmp/Chart.yaml" version)"
    [ -n "$v" ] || die "can't read a version from $path/Chart.yaml at $sha: write it as one line, version: X.Y.Z"
    [ "$v" = "$version" ] || die "$path/Chart.yaml at $sha has version '${v}', not $version: set it in a pull request before tagging"
    ! grep -Eq '^dependencies[[:space:]]*:' "$tmp/Chart.yaml" ||
      die "$path/Chart.yaml at $sha declares dependencies; a release packages only the chart's own files"
    app="$(chart_field "$tmp/Chart.yaml" appVersion)"
    if [ -n "$CHART_APP_VERSION_PREFIX" ]; then
      [ -z "$app_version" ] || [ "$app" = "$app_version" ] ||
        die "the charts' appVersions ($app_version, $app) at $sha are not one release"
      app_version="$app"
      app_v="${app#"$CHART_APP_VERSION_PREFIX"}"
      if [ "$app_v" = "$app" ] || [[ ! "$app_v" =~ $version_re ]]; then
        die "$path/Chart.yaml appVersion '$app' at $sha is not a release tag (${CHART_APP_VERSION_PREFIX}X.Y.Z or ${CHART_APP_VERSION_PREFIX}X.Y.Z-rc.N)"
      fi
      case "$app_v" in
      *-rc.*) [ -z "$final" ] || die "a final chart release ($version) can't deploy a release candidate ($app)" ;;
      esac
    fi
    charts_summary="$charts_summary$name $v ($path), appVersion ${app:-none}"$'\n'
  done
fi

# --- Summary ---------------------------------------------------------------------------------------------------------
echo "tag:            $tag"
echo "commit:         $sha"
echo "branch:         $branch ($protection)"
echo "Release checks: success ($check_url)"
if [ -n "$charts_summary" ]; then
  printf '%s' "$charts_summary" | sed 's/^/chart:          /'
fi
if [ -n "$notes" ]; then
  echo "release notes (## $tag in $CHANGELOG):"
  printf '%s\n' "$notes" | sed 's/^/  /'
elif [ -z "$CHANGELOG" ]; then
  echo "release notes:  none (no CHANGELOG for this repo)"
else
  echo "release candidate: no notes required"
fi
echo
echo "ok: tag $tag at $sha passes this repo's checks."
echo "Last, before you push the tag, run product-release's read-only check, the final and authoritative one, from a"
echo "streamnative/product-release checkout:"
echo "  python3 scripts/product_release.py pretag $REPO $tag $sha"
if [ -n "$RELEASE_WORKFLOW" ]; then
  echo "Then push the tag and run $RELEASE_WORKFLOW in streamnative/product-release with tag=$tag."
fi
