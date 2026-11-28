#!/usr/bin/env bash
# Download and verify the kstep .deb files of the most recent kSTEP releases.
# Usage: fetch-debs.sh <releases> <out-dir>
# Env:   KSTEP_REPO (default kstep-lang/kSTEP), GH (default gh), DPKG_DEB (default dpkg-deb) -- the last two for tests.
# Every kSTEP release is a pre-release while the version is 0.x, so pre-releases are included on purpose.
# A release without a .deb (v0.1 to v0.5) is skipped with a notice; a release with only one of .deb/.sha256 is an error.
# Checks per package: .sha256 format, sha256sum -c, the GitHub asset digest when GitHub reports one, and the
# Package/Version/Architecture fields. Exit 0 ok, 1 verification failure or no package, 2 usage error.
set -euo pipefail

GH="${GH:-gh}"
DPKG_DEB="${DPKG_DEB:-dpkg-deb}"
REPO="${KSTEP_REPO:-kstep-lang/kSTEP}"
fail() { echo "::error::fetch-debs: $*" >&2; exit 1; }
[ "$#" -eq 2 ] || { echo "::error::usage: fetch-debs.sh <releases> <out-dir>" >&2; exit 2; }
N="$1"
OUT="$2"
[[ "$N" =~ ^[1-9][0-9]?$ ]] && [ "$N" -le 20 ] || { echo "::error::fetch-debs: releases must be an integer from 1 to 20" >&2; exit 2; }
[[ "$REPO" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || { echo "::error::fetch-debs: invalid repository" >&2; exit 2; }
mkdir -p "$OUT"

if command -v sha256sum >/dev/null 2>&1; then SUM=(sha256sum); else SUM=(shasum -a 256); fi
TRE='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

TAGS="$("$GH" release list --repo "$REPO" --limit 50 --exclude-drafts --json tagName -q '.[].tagName')" || fail "cannot list the releases"
SELECTED=()
while IFS= read -r t; do
  if [[ "$t" =~ $TRE ]]; then
    SELECTED+=("$t")
  elif [ -n "$t" ]; then
    echo "::warning::ignoring a tag with an unexpected name" >&2
  fi
done <<< "$TAGS"
[ "${#SELECTED[@]}" -gt 0 ] || fail "no release tags found"
LATEST="$(printf '%s\n' "${SELECTED[@]}" | sort -V -r | head -n "$N")"
SELECTED=()
while IFS= read -r t; do SELECTED+=("$t"); done <<< "$LATEST"

COUNT=0
for tag in "${SELECTED[@]}"; do
  v="${tag#v}"
  deb="kstep_${v}_amd64.deb"
  assets="$("$GH" release view "$tag" --repo "$REPO" --json assets -q '.assets[] | .name + " " + (.digest // "")')" \
    || fail "cannot read the assets of $tag"
  has_deb=0; has_sha=0; digest=""
  while read -r name dg; do
    [ "$name" = "$deb" ] && { has_deb=1; digest="${dg:-}"; }
    [ "$name" = "$deb.sha256" ] && has_sha=1
  done <<< "$assets"
  if [ "$has_deb" = 0 ] && [ "$has_sha" = 0 ]; then
    echo "::notice::$tag has no Debian package, skipped"
    continue
  fi
  [ "$has_deb" = 1 ] && [ "$has_sha" = 1 ] || fail "$tag has only one of $deb and $deb.sha256"
  "$GH" release download "$tag" --repo "$REPO" -p "$deb" -p "$deb.sha256" -D "$OUT" --clobber || fail "download of $tag failed"
  line="$(cat "$OUT/$deb.sha256")"
  [[ "$line" =~ ^([0-9a-f]{64})\ \ (.+)$ ]] || fail "$deb.sha256 is not '<64 hex>  <file name>'"
  [ "${BASH_REMATCH[2]}" = "$deb" ] || fail "$deb.sha256 names another file"
  declared="${BASH_REMATCH[1]}"
  actual="$("${SUM[@]}" "$OUT/$deb" | cut -d' ' -f1)"
  [ "$declared" = "$actual" ] || fail "$deb does not match its .sha256"
  if [ -n "$digest" ]; then
    [ "$digest" = "sha256:$actual" ] || fail "$deb does not match the GitHub asset digest"
  else
    echo "::notice::GitHub reports no asset digest for $deb"
  fi
  [ "$("$DPKG_DEB" -f "$OUT/$deb" Package)" = "kstep" ] || fail "$deb: Package is not kstep"
  [ "$("$DPKG_DEB" -f "$OUT/$deb" Version)" = "$v" ] || fail "$deb: Version does not match the tag"
  [ "$("$DPKG_DEB" -f "$OUT/$deb" Architecture)" = "amd64" ] || fail "$deb: Architecture is not amd64"
  echo "verified $deb ($actual)"
  COUNT=$((COUNT + 1))
done
[ "$COUNT" -gt 0 ] || fail "no kstep .deb found in the $N most recent releases"
echo "fetched $COUNT package(s)"
