#!/bin/bash
# Tests for e4-build-record.sh's source-tree check of `.swiftpm/` (#680) and the record's helper
# build-string line. Everything runs against a throwaway git repository and a throwaway app
# bundle built from tiny C programs, ad-hoc signed; nothing reads the real tree, no helper is
# run and no hardware is touched.
#
#     scripts/e4-build-record.test.sh
#
# Exits 0 only when every case passed and the last line was reached.

set -u
here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "${here}/.." && pwd)
script="${here}/e4-build-record.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/e4-build-record-test.XXXXXX") || exit 1
trap 'rm -rf "${work}"' EXIT

failures=0
cases=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# Compiles a small C program to $1, with the extra source text $2, and ad-hoc signs it.
make_binary() {
    local out="$1" extra="$2"
    printf '%s\nint main(void) { return 0; }\n' "${extra}" > "${work}/p.c"
    /usr/bin/cc -o "${out}" "${work}/p.c" || { echo "cannot compile a fixture binary" >&2; exit 1; }
    /usr/bin/codesign --force -s - "${out}" 2>/dev/null || { echo "cannot sign a fixture binary" >&2; exit 1; }
}

# $1 = the helper's source text (decides whether a build string is in its string table).
make_app() {
    local dir="$1" helper_source="$2"
    mkdir -p "${dir}/Contents/MacOS"
    make_binary "${dir}/Contents/MacOS/Aeolus" ""
    make_binary "${dir}/Contents/MacOS/fanctl" ""
    make_binary "${dir}/Contents/MacOS/AeolusHelper" "${helper_source}"
    cat > "${dir}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleShortVersionString</key><string>0.0.0</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
}

# A clean one-commit repository that carries the real .gitignore, so `.swiftpm/` is ignored
# exactly as it is in the real tree.
make_tree() {
    local tree="$1"
    mkdir -p "${tree}"
    git -C "${tree}" init -q
    cp "${repo_root}/.gitignore" "${tree}/.gitignore"
    echo x > "${tree}/tracked.txt"
    git -C "${tree}" add -- .gitignore tracked.txt
    git -C "${tree}" -c user.name=t -c user.email=t@example.invalid commit -q -m fixture
}

app_long="${work}/long.app"
app_short="${work}/short.app"
make_app "${app_long}" 'const char *b = "0.0.0 (E4 bring-up)"; const char **keep = &b;'
make_app "${app_short}" 'int unrelated;'

# expect <name> <expected-exit> <app> <tree> [<output-substring>]
expect() {
    local name="$1" want="$2" app="$3" tree="$4" needle="${5:-}" out err status
    cases=$((cases + 1))
    out=$("${script}" "${app}" "${tree}" 2>"${work}/err"); status=$?
    err=$(cat "${work}/err")
    if [ "${status}" -ne "${want}" ]; then
        fail "${name}: exit ${status}, wanted ${want}; stderr: ${err}"
        return
    fi
    if [ -n "${needle}" ] && ! printf '%s\n%s\n' "${out}" "${err}" | grep -qF -- "${needle}"; then
        fail "${name}: output lacks: ${needle}"
        return
    fi
    LAST_OUT="${out}"
}

tree="${work}/tree"
make_tree "${tree}"

# 1. Nothing untracked: a record is made, with the long build string read.
expect "baseline" 0 "${app_long}" "${tree}" "0.0.0 (E4 bring-up)"

# 2. What every Full build leaves: .swiftpm/ with only empty xcode/ and configuration/.
mkdir -p "${tree}/.swiftpm/xcode" "${tree}/.swiftpm/configuration"
expect "swiftpm with only the empty Xcode directories is allowed" 0 "${app_long}" "${tree}" "E4 build record"

# 3. A .swiftpm/ holding no entries at all.
rmdir "${tree}/.swiftpm/xcode" "${tree}/.swiftpm/configuration"
expect "an empty .swiftpm is allowed" 0 "${app_long}" "${tree}" "E4 build record"
rm -rf "${tree}/.swiftpm"

# 4. A mirror configuration is refused.
mkdir -p "${tree}/.swiftpm/configuration"
echo '{}' > "${tree}/.swiftpm/configuration/mirrors.json"
expect "configuration/mirrors.json is refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/.swiftpm"

# 5. Any other file is refused, wherever it sits.
mkdir -p "${tree}/.swiftpm/xcode"
echo x > "${tree}/.swiftpm/other.txt"
expect "a file directly in .swiftpm is refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/.swiftpm"
mkdir -p "${tree}/.swiftpm/xcode/package.xcworkspace"
echo x > "${tree}/.swiftpm/xcode/package.xcworkspace/contents.xcworkspacedata"
expect "a file inside xcode/ is refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/.swiftpm"

# 6. An unknown empty directory, and a symlink standing in for a known one, are refused: only
#    the two known names are known state.
mkdir -p "${tree}/.swiftpm/somethingelse"
expect "an unknown empty directory is refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/.swiftpm"
mkdir -p "${work}/elsewhere" "${tree}/.swiftpm"
ln -s "${work}/elsewhere" "${tree}/.swiftpm/configuration"
expect "a symlink named configuration is refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/.swiftpm"

# 6b. The known names hold no entries of any kind: a hidden file, a nested empty directory,
#     and a regular file standing in for a known directory are each refused.
mkdir -p "${tree}/.swiftpm/xcode"
: > "${tree}/.swiftpm/xcode/.DS_Store"
expect "a hidden file inside xcode/ is refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/.swiftpm"
mkdir -p "${tree}/.swiftpm/xcode/sub"
expect "a nested empty directory inside xcode/ is refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/.swiftpm"
mkdir -p "${tree}/.swiftpm"
: > "${tree}/.swiftpm/xcode"
expect "a regular file named xcode is refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/.swiftpm"

# 7. A .swiftpm that is itself a symlink is refused.
ln -s "${work}/elsewhere" "${tree}/.swiftpm"
expect "a symlinked .swiftpm is refused" 3 "${app_long}" "${tree}"
rm -f "${tree}/.swiftpm"

# 8. An unrelated ignored path is still refused (the allowed set did not widen).
mkdir -p "${tree}/Packages"
expect "an unrelated ignored path is still refused" 3 "${app_long}" "${tree}"
rm -rf "${tree}/Packages"

# 9. A helper binary with no readable build string: the record says so and points to the
#    run-time read, rather than offering advice that cannot succeed.
expect "a short build string is explained" 0 "${app_short}" "${tree}" "fanctl status"
printf '%s\n' "${LAST_OUT}" | grep -qF "stored inline in the code" \
    || fail "a short build string is explained: the record does not say why it cannot be read"

echo "${cases} cases, ${failures} failure(s)"
[ "${failures}" -eq 0 ] || exit 1
echo "e4-build-record tests: all passed"
