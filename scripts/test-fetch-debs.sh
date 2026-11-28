#!/usr/bin/env bash
# Self-test for scripts/fetch-debs.sh with `gh` and `dpkg-deb` replaced by stubs. No network, no secrets.
# shellcheck disable=SC2319  # "$?" after a compound [ ] && [ ] test is intended
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
TOTAL=0; PASSED=0
check() { TOTAL=$((TOTAL + 1)); if [ "$2" -eq 0 ]; then PASSED=$((PASSED + 1)); else echo "FAIL: $1" >&2; fi; }
expect_rc() { local name="$1" want="$2"; shift 2; "$@" >"$WORK/out" 2>"$WORK/err"; local rc=$?; [ "$rc" -eq "$want" ]; check "$name (rc=$rc, want $want)" $?; }

if command -v sha256sum >/dev/null 2>&1; then SUM=(sha256sum); else SUM=(shasum -a 256); fi

# gh stub: the fixture directory $FX holds tags.txt, and per tag a directory with the assets and assets.txt ("name digest").
cat > "$WORK/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "release list") cat "$FX/tags.txt" ;;
  "release view") cat "$FX/$3/assets.txt" ;;
  "release download")
    tag="$3"; shift 3; names=()
    while [ "$#" -gt 0 ]; do case "$1" in -p) names+=("$2"); shift 2 ;; -D) dir="$2"; shift 2 ;; *) shift ;; esac; done
    for n in "${names[@]}"; do cp "$FX/$tag/$n" "$dir/$n" || exit 1; done ;;
  *) exit 1 ;;
esac
STUB
# dpkg-deb stub: `-f <file> <field>` reads "Field: value" lines of the file itself.
cat > "$WORK/dpkg-deb" <<'STUB'
#!/usr/bin/env bash
grep -m1 "^$3: " "$2" | sed "s/^$3: //"
STUB
chmod +x "$WORK/gh" "$WORK/dpkg-deb"

# mkrel <tag> [pkg-field] [arch] [digest-mode: ok|bad|none] [sha-mode: ok|bad|other]
mkrel() {
  local tag="$1" pkg="${2:-kstep}" arch="${3:-amd64}" dmode="${4:-ok}" smode="${5:-ok}" v="${1#v}"
  local d="$FX/$tag" deb="kstep_${1#v}_amd64.deb"
  mkdir -p "$d"
  printf 'Package: %s\nVersion: %s\nArchitecture: %s\n' "$pkg" "$v" "$arch" > "$d/$deb"
  local h; h="$("${SUM[@]}" "$d/$deb" | cut -d' ' -f1)"
  case "$smode" in
    ok) echo "$h  $deb" > "$d/$deb.sha256" ;;
    bad) echo "$(printf '0%.0s' $(seq 64))  $deb" > "$d/$deb.sha256" ;;
    other) echo "$h  other.deb" > "$d/$deb.sha256" ;;
  esac
  case "$dmode" in
    ok) printf '%s sha256:%s\n%s.sha256 sha256:x\n' "$deb" "$h" "$deb" > "$d/assets.txt" ;;
    bad) printf '%s sha256:%s\n%s.sha256 \n' "$deb" "$(printf '1%.0s' $(seq 64))" "$deb" > "$d/assets.txt" ;;
    none) printf '%s \n%s.sha256 \n' "$deb" "$deb" > "$d/assets.txt" ;;
  esac
}
run() { FX="$FX" GH="$WORK/gh" DPKG_DEB="$WORK/dpkg-deb" bash "$HERE/fetch-debs.sh" "$@"; }
export FX
newfx() { FX="$WORK/fx-$1"; rm -rf "$FX"; mkdir -p "$FX"; export FX; : > "$FX/tags.txt"; }

newfx ok; mkrel v0.6.0; mkrel v0.7.0; mkdir -p "$FX/v0.5.0"; echo "kstep-cli-0.5.0.zip sha256:aa" > "$FX/v0.5.0/assets.txt"
printf 'v0.5.0\nv0.7.0\nv0.6.0\n' > "$FX/tags.txt"
expect_rc "two verified releases, a release without a package is skipped" 0 run 5 "$WORK/o1"
[ -f "$WORK/o1/kstep_0.7.0_amd64.deb" ] && [ -f "$WORK/o1/kstep_0.6.0_amd64.deb" ]; check "both packages downloaded" $?
grep -q "has no Debian package" "$WORK/out"; check "skip is reported as a notice" $?
expect_rc "only the newest release" 0 run 1 "$WORK/o1b"
[ -f "$WORK/o1b/kstep_0.7.0_amd64.deb" ] && [ ! -f "$WORK/o1b/kstep_0.6.0_amd64.deb" ]; check "N=1 takes only the newest" $?

newfx nodigest; mkrel v0.6.0 kstep amd64 none; echo v0.6.0 > "$FX/tags.txt"
expect_rc "a missing asset digest is a notice only" 0 run 5 "$WORK/o2"

newfx shabad; mkrel v0.6.0 kstep amd64 ok bad; echo v0.6.0 > "$FX/tags.txt"
expect_rc "sha256 mismatch" 1 run 5 "$WORK/o3"
newfx shaother; mkrel v0.6.0 kstep amd64 ok other; echo v0.6.0 > "$FX/tags.txt"
expect_rc ".sha256 names another file" 1 run 5 "$WORK/o3b"
newfx digestbad; mkrel v0.6.0 kstep amd64 bad; echo v0.6.0 > "$FX/tags.txt"
expect_rc "asset digest mismatch" 1 run 5 "$WORK/o4"
newfx pkgbad; mkrel v0.6.0 other amd64; echo v0.6.0 > "$FX/tags.txt"
expect_rc "wrong Package field" 1 run 5 "$WORK/o5"
newfx archbad; mkrel v0.6.0 kstep arm64; echo v0.6.0 > "$FX/tags.txt"
expect_rc "wrong Architecture field" 1 run 5 "$WORK/o6"
newfx vermismatch; mkrel v0.6.0; sed -i.bak 's/^Version: .*/Version: 0.9.9/' "$FX/v0.6.0/kstep_0.6.0_amd64.deb"
h="$("${SUM[@]}" "$FX/v0.6.0/kstep_0.6.0_amd64.deb" | cut -d' ' -f1)"; echo "$h  kstep_0.6.0_amd64.deb" > "$FX/v0.6.0/kstep_0.6.0_amd64.deb.sha256"
printf 'kstep_0.6.0_amd64.deb sha256:%s\nkstep_0.6.0_amd64.deb.sha256 \n' "$h" > "$FX/v0.6.0/assets.txt"; echo v0.6.0 > "$FX/tags.txt"
expect_rc "Version field differs from the tag" 1 run 5 "$WORK/o7"
newfx inject; mkrel v0.6.0; printf 'v0.6.0;touch %s/pwned\nv0.6.0\n' "$WORK" > "$FX/tags.txt"
expect_rc "a tag with an injection payload is ignored" 0 run 5 "$WORK/o8"
[ ! -e "$WORK/pwned" ]; check "no command was run from a tag name" $?
newfx none; mkdir -p "$FX/v0.5.0"; echo "x.zip " > "$FX/v0.5.0/assets.txt"; echo v0.5.0 > "$FX/tags.txt"
expect_rc "no package in any release" 1 run 5 "$WORK/o9"
newfx half; mkrel v0.6.0; rm "$FX/v0.6.0/kstep_0.6.0_amd64.deb.sha256"; printf 'kstep_0.6.0_amd64.deb sha256:x\n' > "$FX/v0.6.0/assets.txt"; echo v0.6.0 > "$FX/tags.txt"
expect_rc "a .deb without its .sha256" 1 run 5 "$WORK/o10"
for bad in abc 999 0 -1 "" "5;x"; do expect_rc "releases input [$bad]" 2 run "$bad" "$WORK/o11"; done
expect_rc "usage" 2 run 5

echo "PASS $PASSED/$TOTAL"
[ "$PASSED" -eq "$TOTAL" ]
