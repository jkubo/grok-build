#!/usr/bin/env bash
# Throwaway HOME and a fake program. Nothing here installs onto a real account.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LAUNCHER_SRC="$ROOT/fork/grok-jkubo-launcher.sh"
SYNC="$ROOT/scripts/sync-upstream.sh"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
say() { printf 'ok: %s\n' "$*"; }

[[ -f "$LAUNCHER_SRC" ]] || fail "missing launcher"
[[ -f "$SYNC" ]] || fail "missing sync script"
grep -F 'GROK_JKUBO_ENV' "$LAUNCHER_SRC" >/dev/null || fail "launcher has no env hook"
grep -F 'readlink -f' "$LAUNCHER_SRC" >/dev/null || fail "launcher does not resolve its own path"
grep -F 'self.elf' "$LAUNCHER_SRC" >/dev/null || fail "launcher does not exec the sibling program"
if grep -E '^[[:space:]]*exit[[:space:]]*\(\)' "$LAUNCHER_SRC"; then
  fail "launcher defines a function named exit"
fi
grep -F 'install_grok_bin "$bin" "$dest" "$launcher"' "$SYNC" >/dev/null \
  || fail "sync install does not publish through the rename helper"
grep -F 'fork/grok-jkubo-launcher.sh' "$SYNC" >/dev/null \
  || fail "sync install does not use the launcher"
grep -F 'staged program failed --version' "$SYNC" >/dev/null \
  || fail "sync install does not reject a program that fails --version"
grep -F 'installed program failed --version' "$SYNC" >/dev/null \
  || fail "install log does not stop when the published program fails --version"
if grep -F '|| echo ok' "$SYNC"; then
  fail "install log still reports a failed version as ok"
fi
if grep -F 'install -m 755 "$bin" "$dest"' "$SYNC"; then
  fail "install still writes the program onto dest in place"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME"
unset GROK_JKUBO_ENV
unset GROK_LAUNCH_MARK

bindir="$tmp/bin"
mkdir -p "$bindir"
cp "$LAUNCHER_SRC" "$bindir/grok-jkubo"
chmod 755 "$bindir/grok-jkubo"

cat >"$bindir/grok-jkubo.elf" <<'EOF'
#!/bin/bash
printf '%s\n' "$#" >"${FAKE_OUT:?}/argc"
printf '%s\n' "$@" >"${FAKE_OUT:?}/args"
printf '%s\n' "${GROK_LAUNCH_MARK-}" >"${FAKE_OUT:?}/mark"
printf '%s\n' "${LATE-}" >"${FAKE_OUT:?}/late"
exit "${FAKE_RC:-0}"
EOF
chmod 755 "$bindir/grok-jkubo.elf"

launch() {
  local out="$1" rc="$2"
  shift 2
  mkdir -p "$out"
  env -u GROK_LAUNCH_MARK FAKE_OUT="$out" FAKE_RC="$rc" "$bindir/grok-jkubo" "$@"
}

assert_args() {
  local out="$1"
  shift
  local n=0 arg
  [[ "$(cat "$out/argc")" == "$#" ]] || fail "argc got $(cat "$out/argc") want $#"
  while IFS= read -r arg || [[ -n "$arg" ]]; do
    n=$((n + 1))
    [[ "$arg" == "${!n}" ]] || fail "arg $n got [$arg] want [${!n}]"
  done <"$out/args"
  [[ "$n" -eq "$#" ]] || fail "arg lines $n want $#"
}

# Arguments with spaces, and the program's exit code.
launch "$tmp/spaced" 0 one "two words" 'three "quotes"'
assert_args "$tmp/spaced" one "two words" 'three "quotes"'
[[ "$(cat "$tmp/spaced/mark")" == "" ]] || fail "mark set with no env file"
say "arguments with spaces"

set +e
launch "$tmp/exitcode" 17 only
ec=$?
set -e
[[ "$ec" -eq 17 ]] || fail "exit code $ec want 17"
say "exit code"

# Env file present on the default path.
mkdir -p "$HOME/.config/grok-jkubo"
printf 'export GROK_LAUNCH_MARK=from-env\n' >"$HOME/.config/grok-jkubo/env.sh"
launch "$tmp/present" 0 ping
[[ "$(cat "$tmp/present/mark")" == "from-env" ]] || fail "present env did not export"
say "env file present"

# Explicit path overrides the default file.
printf 'export GROK_LAUNCH_MARK=from-override\n' >"$tmp/override.sh"
mkdir -p "$tmp/override-out"
env -u GROK_LAUNCH_MARK GROK_JKUBO_ENV="$tmp/override.sh" FAKE_OUT="$tmp/override-out" FAKE_RC=0 \
  "$bindir/grok-jkubo" over
[[ "$(cat "$tmp/override-out/mark")" == "from-override" ]] || fail "GROK_JKUBO_ENV was ignored"
say "env file override"

# Missing default file, and an explicit path that is not there.
rm -f "$HOME/.config/grok-jkubo/env.sh"
launch "$tmp/missing" 0 still
[[ -s "$tmp/missing/argc" ]] || fail "missing env file did not start"
[[ "$(cat "$tmp/missing/mark")" == "" ]] || fail "missing env file set a mark"
mkdir -p "$tmp/missing-explicit"
env -u GROK_LAUNCH_MARK GROK_JKUBO_ENV="$tmp/no-such-env.sh" FAKE_OUT="$tmp/missing-explicit" FAKE_RC=0 \
  "$bindir/grok-jkubo" still
[[ -s "$tmp/missing-explicit/argc" ]] || fail "missing explicit env file did not start"
say "env file missing"

# A source that exits, and one that fails under set -e. The program's status wins.
printf 'exit 1\n' >"$HOME/.config/grok-jkubo/env.sh"
set +e
launch "$tmp/fail-exit" 23 after-exit
ec=$?
set -e
[[ "$ec" -eq 23 ]] || fail "failing exit env returned $ec want 23"
[[ -s "$tmp/fail-exit/argc" ]] || fail "exit in the env file did not start"
printf 'set -e\nfalse\n' >"$HOME/.config/grok-jkubo/env.sh"
set +e
launch "$tmp/fail-sete" 0 after-false
ec=$?
set -e
[[ "$ec" -eq 0 ]] || fail "set -e env returned $ec"
[[ -s "$tmp/fail-sete/argc" ]] || fail "set -e env file did not start"
say "env file failing"

install_into() {
  local payload="$1" dest="$2"
  (
    export SYNC_UPSTREAM_REEXEC=1
    export SYNC_UPSTREAM_SOURCE_ONLY=1
    # shellcheck disable=SC1090
    source "$SYNC"
    install_grok_bin "$payload" "$dest" "$LAUNCHER_SRC"
  )
}

idir="$tmp/inst"
mkdir -p "$idir"
dest="$idir/grok-jkubo"
printf 'OLD-ELF\n' >"$dest"
chmod 755 "$dest"
cp -- "$dest" "$tmp/old-program"
old_inode="$(stat -c %i "$dest")"

cat >"$tmp/elf1" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == "--version" ]]; then
  printf '%s\n' "fake-1"
  exit 0
fi
printf 'NEW-ELF-1 %s\n' "$*" >"${INSTALL_MARK:?}"
exit 0
EOF
chmod 755 "$tmp/elf1"
install_into "$tmp/elf1" "$dest"
[[ ! -e "$dest.elf" ]] && fail "first install did not publish the program" || true
cmp -s "$tmp/elf1" "${dest}.elf" || fail "first install program bytes differ"
cmp -s "$tmp/old-program" "${dest}.elf.prev" || fail "first install did not keep the previous program"
cmp -s "$LAUNCHER_SRC" "$dest" || fail "first install did not put the launcher at dest"
if grep -F 'OLD-ELF' "$dest"; then
  fail "dest still holds the old program"
fi
[[ "$(stat -c %i "$dest")" != "$old_inode" ]] || fail "first install rewrote dest in place"
[[ -x "$dest" && -x "${dest}.elf" ]] || fail "first install left a file non-executable"
INSTALL_MARK="$tmp/ran1" "$dest" "spaced arg"
[[ "$(cat "$tmp/ran1")" == "NEW-ELF-1 spaced arg" ]] || fail "first install did not run the new program: $(cat "$tmp/ran1")"
if find "$idir" -name '.grok-jkubo*' -print | grep -q .; then
  fail "first install left a staged file"
fi
say "first install over an old program"

dest_inode="$(stat -c %i "$dest")"
elf_inode="$(stat -c %i "${dest}.elf")"
cat >"$tmp/elf2" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == "--version" ]]; then
  printf '%s\n' "fake-2"
  exit 0
fi
printf 'NEW-ELF-2\n' >"${INSTALL_MARK:?}"
exit 0
EOF
chmod 755 "$tmp/elf2"
install_into "$tmp/elf2" "$dest"
cmp -s "$tmp/elf2" "${dest}.elf" || fail "second install program bytes differ"
cmp -s "$tmp/elf1" "${dest}.elf.prev" || fail "second install did not keep the previous program"
cmp -s "$LAUNCHER_SRC" "$dest" || fail "second install launcher bytes differ"
[[ "$(stat -c %i "$dest")" != "$dest_inode" ]] || fail "second install rewrote dest in place"
[[ "$(stat -c %i "${dest}.elf")" != "$elf_inode" ]] || fail "second install rewrote the program in place"
INSTALL_MARK="$tmp/ran2" "$dest"
[[ "$(cat "$tmp/ran2")" == "NEW-ELF-2" ]] || fail "second install did not run the new program"
if find "$idir" -name '.grok-jkubo*' -print | grep -q .; then
  fail "second install left a staged file"
fi
say "second install"

# A program that fails --version must not replace dest, dest.elf, or dest.elf.prev.
baddir="$tmp/bad"
mkdir -p "$baddir"
bad_dest="$baddir/grok-jkubo"
printf 'KEEP-DEST\n' >"$bad_dest"
printf 'KEEP-ELF\n' >"${bad_dest}.elf"
printf 'KEEP-PREV\n' >"${bad_dest}.elf.prev"
chmod 755 "$bad_dest" "${bad_dest}.elf" "${bad_dest}.elf.prev"
cp -- "$bad_dest" "$tmp/bad-dest"
cp -- "${bad_dest}.elf" "$tmp/bad-elf-bytes"
cp -- "${bad_dest}.elf.prev" "$tmp/bad-prev"
cat >"$tmp/bad-prog" <<'EOF'
#!/bin/bash
exit 1
EOF
chmod 755 "$tmp/bad-prog"
set +e
install_into "$tmp/bad-prog" "$bad_dest" 2>"$tmp/bad.err"
ec=$?
set -e
[[ "$ec" -ne 0 ]] || fail "broken program install succeeded"
cmp -s "$tmp/bad-dest" "$bad_dest" || fail "broken program changed dest"
cmp -s "$tmp/bad-elf-bytes" "${bad_dest}.elf" || fail "broken program changed dest.elf"
cmp -s "$tmp/bad-prev" "${bad_dest}.elf.prev" || fail "broken program changed dest.elf.prev"
if find "$baddir" -name '.grok-jkubo*' -print | grep -q .; then
  fail "broken program left a staged file"
fi
say "broken program leaves the previous install"

# POSIXLY_CORRECT refuses a function named exit. The program must still start.
printf 'export GROK_LAUNCH_MARK=posix-mark\n' >"$HOME/.config/grok-jkubo/env.sh"
mkdir -p "$tmp/posix"
set +e
env -u GROK_LAUNCH_MARK POSIXLY_CORRECT=1 FAKE_OUT="$tmp/posix" FAKE_RC=0 \
  "$bindir/grok-jkubo" posix-arg
ec=$?
set -e
[[ "$ec" -eq 0 ]] || fail "POSIXLY_CORRECT returned $ec"
[[ "$(cat "$tmp/posix/mark")" == "posix-mark" ]] || fail "POSIXLY_CORRECT did not export the mark"
say "POSIXLY_CORRECT still starts"

# An install under another name starts that name's program, not grok-jkubo.elf.
trialdir="$tmp/trial"
mkdir -p "$trialdir"
cat >"$trialdir/grok-jkubo.elf" <<'EOF'
#!/bin/bash
printf 'DECOY\n'
exit 0
EOF
chmod 755 "$trialdir/grok-jkubo.elf"
cat >"$tmp/trial-elf" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == "--version" ]]; then
  exit 0
fi
printf 'TRIAL\n'
exit 0
EOF
chmod 755 "$tmp/trial-elf"
install_into "$tmp/trial-elf" "$trialdir/grok-trial"
out="$(GROK_JKUBO_ENV="$tmp/no-such-env.sh" "$trialdir/grok-trial")"
[[ "$out" == "TRIAL" ]] || fail "other name ran [$out]"
say "other install name"

# A symlink must start the program next to the real file, not next to the link.
linkdir="$tmp/links"
mkdir -p "$linkdir" "$tmp/symlink-out"
ln -s "$bindir/grok-jkubo" "$linkdir/grok"
env -u GROK_LAUNCH_MARK GROK_JKUBO_ENV="$tmp/no-such-env.sh" FAKE_OUT="$tmp/symlink-out" FAKE_RC=0 \
  "$linkdir/grok" via-link
[[ -s "$tmp/symlink-out/argc" ]] || fail "symlink did not start"
say "symlink"

# A settings file that changes directory must not hide the program from a relative start.
printf 'cd /\n' >"$HOME/.config/grok-jkubo/env.sh"
mkdir -p "$tmp/cd-out"
set +e
(
  cd "$bindir"
  env -u GROK_LAUNCH_MARK FAKE_OUT="$tmp/cd-out" FAKE_RC=0 ./grok-jkubo relative
)
ec=$?
set -e
[[ "$ec" -eq 0 ]] || fail "cd then relative returned $ec"
[[ -s "$tmp/cd-out/argc" ]] || fail "cd then relative did not start"
say "cd then relative"

# exit in the settings file stops the file. Later exports must not reach the program.
printf 'export GROK_LAUNCH_MARK=before\nexit 0\nexport GROK_LAUNCH_MARK=after\nexport LATE=ran-after-exit\n' \
  >"$HOME/.config/grok-jkubo/env.sh"
mkdir -p "$tmp/late"
set +e
env -u GROK_LAUNCH_MARK -u LATE FAKE_OUT="$tmp/late" FAKE_RC=17 \
  "$bindir/grok-jkubo" after
ec=$?
set -e
[[ "$ec" -eq 17 ]] || fail "exit in env returned $ec want 17"
[[ "$(cat "$tmp/late/mark")" == "before" ]] || fail "mark after exit got [$(cat "$tmp/late/mark")]"
[[ "$(cat "$tmp/late/late")" == "" ]] || fail "lines after exit ran: [$(cat "$tmp/late/late")]"
say "exit stops the env file"

say "launcher tests passed"
