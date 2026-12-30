#!/usr/bin/env bash
# Linux installer/checker/uninstaller for Antimatter Dimensions Simplified Chinese Patch.
#
# Behavior mirrors Patch.ps1 on Windows, using only Bash, POSIX awk, and
# standard coreutils. Users do not need Node.js, Python, jq, an ASAR tool,
# a network connection, or a copy of the original game archive in the patch.
#
# Usage:
#   ./Patch.sh [install|check|uninstall] [PATH] [options]

set -euo pipefail

# ---------------------------------------------------------------------------
# Globals & cleanup
# ---------------------------------------------------------------------------

SCRIPT_DIR="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT_PATH="${SCRIPT_DIR}/$(basename -- "${BASH_SOURCE[0]}")"
MANIFEST_PATH="${SCRIPT_DIR}/patch-manifest.json"
STATE_DIR="${AD_ZH_STATE_DIR:-${XDG_DATA_HOME:-${HOME}/.local/share}/AntimatterDimensionsZhPatch}"
STATE_PATH="${STATE_DIR}/state.json"

TEMP_FILES=()
cleanup_temps() {
    local f
    for f in "${TEMP_FILES[@]+"${TEMP_FILES[@]}"}"; do
        [[ -n "$f" && -e "$f" ]] && rm -f -- "$f" 2>/dev/null || true
    done
}
trap cleanup_temps EXIT

register_temp() {
    TEMP_FILES+=("$1")
}

step() {
    printf '[AD Zh-CN] %s\n' "$1"
}

die() {
    printf '[AD Zh-CN] ERROR: %s\n' "$1" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: ./Patch.sh [install|check|uninstall] [PATH] [options]

Actions (default: install):
  install     Verify game files, back up original app.asar, and apply patch
  check       Read-only status check; does not modify any files
  uninstall   Verify backup and restore the original app.asar byte-for-byte

Positional PATH (optional, same as --game-root):
  Game folder, Antimatter Dimensions.exe, resources/, resources/app.asar,
  appmanifest_1399720.acf, or a Steam library root

Options:
  --game-root PATH     Explicit path to the game or Steam library
  --steam-root PATH    Constrain Steam discovery to PATH (may be repeated)
  --interactive        Prompt for confirmation and folder selection when needed
  --non-interactive    Disable all interactive prompts (fail if ambiguous)
  -y, --yes            Skip the install [y/N] confirmation prompt
  -h, --help           Show this help message
EOF
}

# ---------------------------------------------------------------------------
# Basic utilities (POSIX / coreutils only)
# ---------------------------------------------------------------------------

require_tools() {
    local tool
    for tool in awk cat cp date head mkdir mktemp mv od rm tail tr wc; do
        command -v "$tool" >/dev/null 2>&1 || die "Required command not found: $tool"
    done
    if command -v sha256sum >/dev/null 2>&1; then
        HASH_CMD="sha256sum"
    elif command -v shasum >/dev/null 2>&1; then
        HASH_CMD="shasum"
    else
        die "Required command not found: sha256sum (or shasum)"
    fi
}

sha256_file() {
    local path="$1" out
    if [[ "$HASH_CMD" == "sha256sum" ]]; then
        out="$(sha256sum -- "$path")"
    else
        out="$(shasum -a 256 -- "$path")"
    fi
    printf '%s\n' "${out%% *}" | tr '[:lower:]' '[:upper:]'
}

sha256_stdin() {
    local out
    if [[ "$HASH_CMD" == "sha256sum" ]]; then
        out="$(sha256sum)"
    else
        out="$(shasum -a 256)"
    fi
    printf '%s\n' "${out%% *}" | tr '[:lower:]' '[:upper:]'
}

file_size_bytes() {
    local sz
    sz="$(wc -c < "$1")"
    printf '%s\n' "${sz//[[:space:]]/}"
}

utc_now_iso() {
    date -u '+%Y-%m-%dT%H:%M:%SZ'
}

restore_sudo_owner() {
    local target="$1"
    if [[ "${EUID:-$(id -u)}" -eq 0 && -n "${SUDO_UID:-}" && -n "${SUDO_GID:-}" ]]; then
        chown "${SUDO_UID}:${SUDO_GID}" -- "$target" 2>/dev/null || true
    fi
}

test_directory_writable() {
    local dir="$1" probe
    [[ -d "$dir" ]] || return 1
    probe="$(mktemp "${dir}/.ad-zh-write-test.XXXXXX.tmp" 2>/dev/null)" || return 1
    rm -f -- "$probe" 2>/dev/null || true
    return 0
}

restart_elevated() {
    local resolved_game_root="$1" requested_action="$2"
    if (( ELEVATED )) || [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        die "Elevated mode still cannot write to the resources directory."
    fi
    command -v sudo >/dev/null 2>&1 || die "No write permission for ${resolved_game_root}/resources and 'sudo' is unavailable."
    step "Write access is unavailable. Requesting elevated permission for the game directory only."
    local rc=0
    sudo env AD_ZH_STATE_DIR="$STATE_DIR" -- \
        "$SCRIPT_PATH" "$requested_action" --game-root "$resolved_game_root" --elevated --non-interactive -y || rc=$?
    exit "$rc"
}

resolve_existing_path() {
    local p="$1"
    if [[ -d "$p" ]]; then
        (cd -P -- "$p" && pwd -P)
    elif [[ -e "$p" ]]; then
        local dir base
        dir="$(cd -P -- "$(dirname -- "$p")" && pwd -P)"
        base="$(basename -- "$p")"
        if [[ "$dir" == "/" ]]; then
            printf '/%s\n' "$base"
        else
            printf '%s/%s\n' "$dir" "$base"
        fi
    else
        return 1
    fi
}

# Clean up paths typed or dragged into a terminal (surrounding quotes, ~, escaped spaces).
clean_user_path() {
    local p="$1"
    # Trim leading/trailing whitespace
    p="${p#"${p%%[![:space:]]*}"}"
    p="${p%"${p##*[![:space:]]}"}"
    # Strip matching surrounding quotes
    if [[ ${#p} -ge 2 ]]; then
        if [[ "${p:0:1}" == '"' && "${p: -1}" == '"' ]]; then
            p="${p:1:${#p}-2}"
        elif [[ "${p:0:1}" == "'" && "${p: -1}" == "'" ]]; then
            p="${p:1:${#p}-2}"
        fi
    fi
    # Expand leading ~
    if [[ "$p" == "~" ]]; then
        p="$HOME"
    elif [[ "$p" == "~/"* ]]; then
        p="${HOME}/${p#~/}"
    fi
    # If literal path does not exist, unescape common terminal drag-and-drop escapes (\ )
    if [[ ! -e "$p" && "$p" == *'\'* ]]; then
        local unescaped="${p//\\ / }"
        [[ -e "$unescaped" ]] && p="$unescaped"
    fi
    printf '%s\n' "$p"
}

same_path() {
    local left="$1" right="$2" rl rr
    [[ -n "$left" && -n "$right" ]] || return 1
    rl="$(resolve_existing_path "$left" 2>/dev/null || printf '%s' "${left%/}")"
    rr="$(resolve_existing_path "$right" 2>/dev/null || printf '%s' "${right%/}")"
    [[ "$rl" == "$rr" ]]
}

# Write a 32-bit unsigned little-endian integer as 4 raw bytes to stdout.
write_u32_le() {
    local val="$1"
    local b0 b1 b2 b3
    b0=$(( val & 255 ))
    b1=$(( (val >> 8) & 255 ))
    b2=$(( (val >> 16) & 255 ))
    b3=$(( (val >> 24) & 255 ))
    local fmt
    fmt="$(printf '\\%03o\\%03o\\%03o\\%03o' "$b0" "$b1" "$b2" "$b3")"
    # shellcheck disable=SC2059
    printf "$fmt"
}

write_zero_bytes() {
    local count="$1" i
    for (( i = 0; i < count; i++ )); do
        printf '\000'
    done
}

# Binary-safe slice [offset, offset + size) from file to stdout.
# Caller must verify offset + size <= file_size beforehand.
read_file_slice() {
    local path="$1" offset="$2" size="$3"
    if (( size == 0 )); then
        return 0
    fi
    (
        set +o pipefail
        tail -c "+$(( offset + 1 ))" -- "$path" 2>/dev/null | head -c "$size"
    )
}

# Compare two x.y.z version strings: returns 0 if $1 < $2.
semver_lt() {
    local a="$1" b="$2"
    [[ "$a" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$b" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    local a1 a2 a3 b1 b2 b3
    IFS=. read -r a1 a2 a3 <<< "$a"
    IFS=. read -r b1 b2 b3 <<< "$b"
    if (( 10#$a1 != 10#$b1 )); then (( 10#$a1 < 10#$b1 )); return $?; fi
    if (( 10#$a2 != 10#$b2 )); then (( 10#$a2 < 10#$b2 )); return $?; fi
    (( 10#$a3 < 10#$b3 ))
}

semver_ge() {
    local a="$1" b="$2"
    [[ "$a" == "$b" ]] && return 0
    semver_lt "$b" "$a"
}

# ---------------------------------------------------------------------------
# Embedded POSIX awk JSON library (RFC 8259 parser, tree query/mutator, writer)
# Runs under LC_ALL=C so byte indexing is exact and UTF-8 passes through verbatim.
# ---------------------------------------------------------------------------

read -r -d '' AWK_JSON_LIB <<'AWK_EOF' || true
function jerr(msg) {
    print "JSON error: " msg > "/dev/stderr"
    exit 1
}

function jinit_tables(    i, hex) {
    hex = "0123456789abcdef"
    for (i = 0; i < 16; i++) {
        HEXVAL[substr(hex, i + 1, 1)] = i
        HEXVAL[toupper(substr(hex, i + 1, 1))] = i
    }
    for (i = 1; i < 32; i++) {
        CTRL_ESC[sprintf("%c", i)] = sprintf("\\u%04x", i)
    }
    CTRL_ESC["\b"] = "\\b"
    CTRL_ESC["\f"] = "\\f"
    CTRL_ESC["\n"] = "\\n"
    CTRL_ESC["\r"] = "\\r"
    CTRL_ESC["\t"] = "\\t"
    next_id = 0
}

function new_node(type, val, raw,    id) {
    id = ++next_id
    ntype[id] = type
    nval[id] = val
    nraw[id] = raw
    return id
}

function skip_ws(    c) {
    while (pos <= src_len) {
        c = substr(src, pos, 1)
        if (c == " " || c == "\t" || c == "\r" || c == "\n") {
            pos++
        } else {
            break
        }
    }
}

function codepoint_to_utf8(cp) {
    if (cp == 0) return ""
    if (cp < 128) return sprintf("%c", cp)
    if (cp < 2048) {
        return sprintf("%c%c", 192 + int(cp / 64), 128 + (cp % 64))
    }
    return sprintf("%c%c%c", 224 + int(cp / 4096), 128 + (int(cp / 64) % 64), 128 + (cp % 64))
}

function parse_string(    start, out, c, esc, h1, h2, h3, h4, cp) {
    start = pos
    if (substr(src, pos, 1) != "\"") jerr("expected '\"' at " pos)
    pos++
    out = ""
    while (pos <= src_len) {
        c = substr(src, pos, 1)
        if (c == "\"") {
            pos++
            return new_node("str", out, substr(src, start, pos - start))
        }
        if (c == "\\") {
            pos++
            if (pos > src_len) jerr("unterminated escape in string")
            esc = substr(src, pos, 1)
            pos++
            if (esc == "\"" || esc == "\\" || esc == "/") out = out esc
            else if (esc == "b") out = out "\b"
            else if (esc == "f") out = out "\f"
            else if (esc == "n") out = out "\n"
            else if (esc == "r") out = out "\r"
            else if (esc == "t") out = out "\t"
            else if (esc == "u") {
                if (pos + 3 > src_len) jerr("truncated \\u escape")
                h1 = substr(src, pos, 1); h2 = substr(src, pos + 1, 1)
                h3 = substr(src, pos + 2, 1); h4 = substr(src, pos + 3, 1)
                if (!(h1 in HEXVAL) || !(h2 in HEXVAL) || !(h3 in HEXVAL) || !(h4 in HEXVAL)) {
                    jerr("invalid \\u escape at " pos)
                }
                cp = HEXVAL[h1] * 4096 + HEXVAL[h2] * 256 + HEXVAL[h3] * 16 + HEXVAL[h4]
                pos += 4
                out = out codepoint_to_utf8(cp)
            } else {
                jerr("invalid escape '\\" esc "' at " pos)
            }
        } else {
            out = out c
            pos++
        }
    }
    jerr("unterminated string starting at " start)
}

function parse_number(    start, tail_str, raw) {
    start = pos
    tail_str = substr(src, pos)
    if (match(tail_str, /^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/)) {
        raw = substr(src, start, RLENGTH)
        pos += RLENGTH
        return new_node("num", raw, raw)
    }
    jerr("invalid number at " pos)
}

function parse_array(    id, val_id, c) {
    pos++
    id = new_node("arr", "", "")
    acnt[id] = 0
    skip_ws()
    if (pos <= src_len && substr(src, pos, 1) == "]") {
        pos++
        return id
    }
    while (pos <= src_len) {
        val_id = parse_value()
        acnt[id]++
        aval[id, acnt[id]] = val_id
        skip_ws()
        c = substr(src, pos, 1)
        if (c == ",") {
            pos++
            skip_ws()
        } else if (c == "]") {
            pos++
            return id
        } else {
            jerr("expected ',' or ']' in array at " pos)
        }
    }
    jerr("unterminated array")
}

function parse_object(    id, key_id, key, val_id, c, idx) {
    pos++
    id = new_node("obj", "", "")
    ocnt[id] = 0
    skip_ws()
    if (pos <= src_len && substr(src, pos, 1) == "}") {
        pos++
        return id
    }
    while (pos <= src_len) {
        skip_ws()
        if (substr(src, pos, 1) != "\"") jerr("expected object key at " pos)
        key_id = parse_string()
        key = nval[key_id]
        skip_ws()
        if (substr(src, pos, 1) != ":") jerr("expected ':' after object key at " pos)
        pos++
        skip_ws()
        val_id = parse_value()
        if ((id SUBSEP key) in omap) {
            idx = omap[id, key]
            okey_raw[id, idx] = nraw[key_id]
            oval[id, idx] = val_id
        } else {
            ocnt[id]++
            idx = ocnt[id]
            okey[id, idx] = key
            okey_raw[id, idx] = nraw[key_id]
            oval[id, idx] = val_id
            omap[id, key] = idx
        }
        skip_ws()
        c = substr(src, pos, 1)
        if (c == ",") {
            pos++
        } else if (c == "}") {
            pos++
            return id
        } else {
            jerr("expected ',' or '}' in object at " pos)
        }
    }
    jerr("unterminated object")
}

function parse_value(    c) {
    skip_ws()
    if (pos > src_len) jerr("unexpected end of JSON")
    c = substr(src, pos, 1)
    if (c == "{") return parse_object()
    if (c == "[") return parse_array()
    if (c == "\"") return parse_string()
    if (c == "-" || (c >= "0" && c <= "9")) return parse_number()
    if (substr(src, pos, 4) == "true") {
        pos += 4
        return new_node("bool", "true", "true")
    }
    if (substr(src, pos, 5) == "false") {
        pos += 5
        return new_node("bool", "false", "false")
    }
    if (substr(src, pos, 4) == "null") {
        pos += 4
        return new_node("null", "", "null")
    }
    jerr("unexpected character '" c "' at " pos)
}

function parse_json_root(    root) {
    jinit_tables()
    src_len = length(src)
    pos = 1
    root = parse_value()
    skip_ws()
    if (pos <= src_len) jerr("trailing characters at " pos)
    return root
}

function json_escape(s,    i, n, c, out) {
    out = "\""
    n = length(s)
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\") out = out "\\\\"
        else if (c == "\"") out = out "\\\""
        else if (c in CTRL_ESC) out = out CTRL_ESC[c]
        else out = out c
    }
    return out "\""
}

function make_str_node(s) {
    return new_node("str", s, json_escape(s))
}

function make_num_node(n) {
    return new_node("num", n, n)
}

function make_obj_node(    id) {
    id = new_node("obj", "", "")
    ocnt[id] = 0
    return id
}

function obj_get(id, key) {
    if (ntype[id] != "obj") return 0
    if ((id SUBSEP key) in omap) return oval[id, omap[id, key]]
    return 0
}

function obj_set(id, key, val_id,    idx) {
    if ((id SUBSEP key) in omap) {
        idx = omap[id, key]
        oval[id, idx] = val_id
    } else {
        ocnt[id]++
        idx = ocnt[id]
        okey[id, idx] = key
        okey_raw[id, idx] = json_escape(key)
        oval[id, idx] = val_id
        omap[id, key] = idx
    }
}

function emit_json(id,    i, out) {
    if (ntype[id] == "obj") {
        out = "{"
        for (i = 1; i <= ocnt[id]; i++) {
            if (i > 1) out = out ","
            out = out okey_raw[id, i] ":" emit_json(oval[id, i])
        }
        return out "}"
    }
    if (ntype[id] == "arr") {
        out = "["
        for (i = 1; i <= acnt[id]; i++) {
            if (i > 1) out = out ","
            out = out emit_json(aval[id, i])
        }
        return out "]"
    }
    return nraw[id]
}

function asar_get(root, path,    parts, n, i, cur, entry, files_id) {
    n = split(path, parts, /[\\\/]/)
    cur = obj_get(root, "files")
    if (!cur) return 0
    for (i = 1; i <= n; i++) {
        if (parts[i] == "") continue
        entry = obj_get(cur, parts[i])
        if (!entry) return 0
        if (i == n) return entry
        files_id = obj_get(entry, "files")
        if (!files_id) return 0
        cur = files_id
    }
    return 0
}

function asar_set(root, path, entry_id,    raw_parts, parts, raw_n, n, i, cur, child, dir_node, files_node) {
    raw_n = split(path, raw_parts, /[\\\/]/)
    n = 0
    for (i = 1; i <= raw_n; i++) {
        if (raw_parts[i] != "") parts[++n] = raw_parts[i]
    }
    if (n == 0) jerr("empty ASAR path")
    cur = obj_get(root, "files")
    if (!cur) jerr("ASAR tree missing root files object")
    for (i = 1; i < n; i++) {
        child = obj_get(cur, parts[i])
        if (!child) {
            dir_node = make_obj_node()
            files_node = make_obj_node()
            obj_set(dir_node, "files", files_node)
            obj_set(cur, parts[i], dir_node)
            cur = files_node
        } else {
            files_node = obj_get(child, "files")
            if (!files_node) jerr("ASAR path collides with a file while adding " path)
            cur = files_node
        }
    }
    obj_set(cur, parts[n], entry_id)
}
AWK_EOF

# ---------------------------------------------------------------------------
# Manifest & State JSON helpers
# ---------------------------------------------------------------------------

MANIFEST_SCHEMA_VERSION=""
MANIFEST_PATCH_VERSION=""
MANIFEST_INDEX_MARKER=""
GAME_APP_ID=""
GAME_BUILD_ID=""
GAME_VERSION=""
GAME_ORIG_ASAR_SIZE=""
GAME_ORIG_ASAR_SHA256=""
PAYLOAD_SOURCES=()
PAYLOAD_ARCHIVE_PATHS=()
PAYLOAD_SIZES=()
PAYLOAD_SHA256S=()

load_manifest() {
    [[ -f "$MANIFEST_PATH" ]] || die "Required file was not found: $MANIFEST_PATH"
    local parsed
    parsed="$(LC_ALL=C awk "${AWK_JSON_LIB}"'
        { src = src (NR > 1 ? "\n" : "") $0 }
        END {
            root = parse_json_root()
            g = obj_get(root, "game")
            p = obj_get(root, "payload")
            if (!g || !p || ntype[p] != "arr") jerr("manifest missing game or payload")
            print "META\t" nval[obj_get(root, "schemaVersion")] "\t" \
                  nval[obj_get(root, "patchVersion")] "\t" \
                  nval[obj_get(root, "indexMarker")] "\t" \
                  nval[obj_get(g, "appId")] "\t" \
                  nval[obj_get(g, "buildId")] "\t" \
                  nval[obj_get(g, "version")] "\t" \
                  nval[obj_get(g, "originalAsarSize")] "\t" \
                  toupper(nval[obj_get(g, "originalAsarSha256")])
            for (i = 1; i <= acnt[p]; i++) {
                item = aval[p, i]
                s = nval[obj_get(item, "source")]
                gsub(/\\/, "/", s)
                print "PAY\t" s "\t" \
                      nval[obj_get(item, "archivePath")] "\t" \
                      nval[obj_get(item, "size")] "\t" \
                      toupper(nval[obj_get(item, "sha256")])
            }
        }
    ' "$MANIFEST_PATH")" || die "Failed to parse patch-manifest.json"

    local tag f1 f2 f3 f4 f5 f6 f7 f8
    while IFS=$'\t' read -r tag f1 f2 f3 f4 f5 f6 f7 f8; do
        if [[ "$tag" == "META" ]]; then
            MANIFEST_SCHEMA_VERSION="$f1"
            MANIFEST_PATCH_VERSION="$f2"
            MANIFEST_INDEX_MARKER="$f3"
            GAME_APP_ID="$f4"
            GAME_BUILD_ID="$f5"
            GAME_VERSION="$f6"
            GAME_ORIG_ASAR_SIZE="$f7"
            GAME_ORIG_ASAR_SHA256="$f8"
        elif [[ "$tag" == "PAY" ]]; then
            PAYLOAD_SOURCES+=("$f1")
            PAYLOAD_ARCHIVE_PATHS+=("$f2")
            PAYLOAD_SIZES+=("$f3")
            PAYLOAD_SHA256S+=("$f4")
        fi
    done <<< "$parsed"

    # Validate manifest structure instead of hardcoding a single patchVersion,
    # so translation hotfix releases do not require bumping Patch.sh every time.
    [[ "$MANIFEST_SCHEMA_VERSION" == "1" ]] || die "Unsupported patch manifest schemaVersion: $MANIFEST_SCHEMA_VERSION"
    [[ "$MANIFEST_PATCH_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid patchVersion in manifest: $MANIFEST_PATCH_VERSION"
    [[ "$MANIFEST_INDEX_MARKER" == "AD-ZH-CN-PATCH:${MANIFEST_PATCH_VERSION}" ]] || die "Manifest indexMarker does not match patchVersion."
    (( ${#PAYLOAD_SOURCES[@]} > 0 )) || die "Manifest contains no payload entries."
}

STATE_EXISTS=0
STATE_STATUS=""
STATE_PATCH_VERSION=""
STATE_GAME_ROOT=""
STATE_ORIGINAL_SHA256=""
STATE_PATCHED_SHA256=""
STATE_BACKUP_PATH=""
STATE_STEAM_BUILD_ID=""
STATE_INSTALLED_AT=""
STATE_UNINSTALLED_AT=""

load_state() {
    [[ -f "$STATE_PATH" ]] || return 0
    local parsed
    parsed="$(LC_ALL=C awk "${AWK_JSON_LIB}"'
        { src = src (NR > 1 ? "\n" : "") $0 }
        END {
            root = parse_json_root()
            if (ntype[root] != "obj") jerr("state root is not a JSON object")
            print "status=" nval[obj_get(root, "status")]
            print "patchVersion=" nval[obj_get(root, "patchVersion")]
            print "gameRoot=" nval[obj_get(root, "gameRoot")]
            print "originalSha256=" toupper(nval[obj_get(root, "originalSha256")])
            print "patchedSha256=" toupper(nval[obj_get(root, "patchedSha256")])
            print "backupPath=" nval[obj_get(root, "backupPath")]
            print "steamBuildId=" nval[obj_get(root, "steamBuildId")]
            print "installedAt=" nval[obj_get(root, "installedAt")]
            print "uninstalledAt=" nval[obj_get(root, "uninstalledAt")]
        }
    ' "$STATE_PATH")" || die "Patch state is unreadable at ${STATE_PATH}. Refusing to guess."

    STATE_EXISTS=1
    local line key val
    while IFS= read -r line; do
        key="${line%%=*}"
        val="${line#*=}"
        case "$key" in
            status)         STATE_STATUS="$val" ;;
            patchVersion)   STATE_PATCH_VERSION="$val" ;;
            gameRoot)       STATE_GAME_ROOT="$val" ;;
            originalSha256) STATE_ORIGINAL_SHA256="$val" ;;
            patchedSha256)  STATE_PATCHED_SHA256="$val" ;;
            backupPath)     STATE_BACKUP_PATH="$val" ;;
            steamBuildId)   STATE_STEAM_BUILD_ID="$val" ;;
            installedAt)    STATE_INSTALLED_AT="$val" ;;
            uninstalledAt)  STATE_UNINSTALLED_AT="$val" ;;
        esac
    done <<< "$parsed"
}

write_state_atomic() {
    mkdir -p -- "$STATE_DIR"
    restore_sudo_owner "$STATE_DIR"
    local tmp
    tmp="$(mktemp "${STATE_DIR}/.state.json.XXXXXX")"
    register_temp "$tmp"

    ST_STATUS="$STATE_STATUS" \
    ST_PATCH_VERSION="$STATE_PATCH_VERSION" \
    ST_GAME_ROOT="$STATE_GAME_ROOT" \
    ST_ORIGINAL_SHA256="$STATE_ORIGINAL_SHA256" \
    ST_PATCHED_SHA256="$STATE_PATCHED_SHA256" \
    ST_BACKUP_PATH="$STATE_BACKUP_PATH" \
    ST_STEAM_BUILD_ID="$STATE_STEAM_BUILD_ID" \
    ST_INSTALLED_AT="$STATE_INSTALLED_AT" \
    ST_UNINSTALLED_AT="$STATE_UNINSTALLED_AT" \
    LC_ALL=C awk "${AWK_JSON_LIB}"'
        BEGIN {
            jinit_tables()
            print "{"
            print "  \"schemaVersion\": 1,"
            print "  \"status\": " json_escape(ENVIRON["ST_STATUS"]) ","
            print "  \"patchVersion\": " json_escape(ENVIRON["ST_PATCH_VERSION"]) ","
            print "  \"gameRoot\": " json_escape(ENVIRON["ST_GAME_ROOT"]) ","
            print "  \"originalSha256\": " json_escape(ENVIRON["ST_ORIGINAL_SHA256"]) ","
            print "  \"patchedSha256\": " json_escape(ENVIRON["ST_PATCHED_SHA256"]) ","
            print "  \"backupPath\": " json_escape(ENVIRON["ST_BACKUP_PATH"]) ","
            print "  \"steamBuildId\": " json_escape(ENVIRON["ST_STEAM_BUILD_ID"]) ","
            if (ENVIRON["ST_UNINSTALLED_AT"] != "") {
                print "  \"installedAt\": " json_escape(ENVIRON["ST_INSTALLED_AT"]) ","
                print "  \"uninstalledAt\": " json_escape(ENVIRON["ST_UNINSTALLED_AT"])
            } else {
                print "  \"installedAt\": " json_escape(ENVIRON["ST_INSTALLED_AT"])
            }
            print "}"
        }
    ' > "$tmp"

    restore_sudo_owner "$tmp"
    mv -f -- "$tmp" "$STATE_PATH"
}

# ---------------------------------------------------------------------------
# Steam & game installation discovery
# ---------------------------------------------------------------------------

CANDIDATE_PATHS=()

add_candidate_path() {
    local raw="$1" resolved existing
    [[ -n "$raw" ]] || return 0
    resolved="$(resolve_existing_path "$raw" 2>/dev/null)" || return 0
    for existing in "${CANDIDATE_PATHS[@]+"${CANDIDATE_PATHS[@]}"}"; do
        [[ "$existing" == "$resolved" ]] && return 0
    done
    CANDIDATE_PATHS+=("$resolved")
}

is_valid_game_root() {
    local p="$1"
    [[ -d "$p" && -f "${p}/Antimatter Dimensions.exe" && -f "${p}/resources/app.asar" ]]
}

# Reads appmanifest_1399720.acf -> prints "appId<TAB>buildId<TAB>installDir"
read_steam_app_manifest() {
    local acf="$1"
    [[ -f "$acf" ]] || return 1
    LC_ALL=C awk '
        function extract(line, key,    s) {
            if (match(line, "\"" key "\"[ \t]+\"[^\"]*\"")) {
                s = substr(line, RSTART, RLENGTH)
                sub("^[^\"]*\"[^\"]*\"[ \t]+\"", "", s)
                sub("\"$", "", s)
                return s
            }
            return ""
        }
        {
            if (app == "") { v = extract($0, "appid"); if (v != "") app = v }
            if (bld == "") { v = extract($0, "buildid"); if (v != "") bld = v }
            if (dir == "") { v = extract($0, "installdir"); if (v != "") dir = v }
        }
        END {
            print app "\t" bld "\t" dir
        }
    ' "$acf"
}

get_app_manifest_for_game_root() {
    local game_root="$1"
    local steamapps_dir
    steamapps_dir="$(dirname -- "$(dirname -- "$game_root")")"
    read_steam_app_manifest "${steamapps_dir}/appmanifest_${GAME_APP_ID}.acf"
}

# Prints all accessible library roots for a given Steam root.
get_steam_library_roots() {
    local steam_root="$1"
    printf '%s\n' "$steam_root"
    local rel vdf lib
    for rel in "steamapps/libraryfolders.vdf" "config/libraryfolders.vdf"; do
        vdf="${steam_root}/${rel}"
        [[ -f "$vdf" ]] || continue
        while IFS= read -r lib; do
            [[ -n "$lib" ]] || continue
            if [[ ! -d "$lib" ]]; then
                step "Skipping Steam library that is not mounted or unavailable: $lib" >&2
                continue
            fi
            printf '%s\n' "$lib"
        done < <(LC_ALL=C awk '
            {
                low = tolower($0)
                if (match(low, /"path"[ \t]+"[^"]+"/)) {
                    s = substr($0, RSTART, RLENGTH)
                    sub(/^[^"]*"[^"]*"[ \t]+"/, "", s)
                    sub(/"$/, "", s)
                    gsub(/\\\\/, "\\", s)
                    print s
                }
            }
        ' "$vdf")
    done
}

add_manifest_game_root() {
    local steamapps_dir="$1"
    local info app_id build_id install_dir
    info="$(read_steam_app_manifest "${steamapps_dir}/appmanifest_${GAME_APP_ID}.acf" 2>/dev/null)" || return 0
    IFS=$'\t' read -r app_id build_id install_dir <<< "$info"
    if [[ "$app_id" == "$GAME_APP_ID" && -n "$install_dir" ]]; then
        add_candidate_path "${steamapps_dir}/common/${install_dir}"
    fi
}

collect_explicit_game_roots() {
    local raw
    raw="$(clean_user_path "$1")"
    CANDIDATE_PATHS=()
    local resolved
    resolved="$(resolve_existing_path "$raw" 2>/dev/null)" || return 0

    if [[ -f "$resolved" ]]; then
        local leaf leaf_low parent parent_leaf_low
        leaf="$(basename -- "$resolved")"
        leaf_low="$(printf '%s' "$leaf" | tr '[:upper:]' '[:lower:]')"
        parent="$(dirname -- "$resolved")"
        if [[ "$leaf_low" == "antimatter dimensions.exe" ]]; then
            add_candidate_path "$parent"
        elif [[ "$leaf_low" == "app.asar" ]]; then
            parent_leaf_low="$(basename -- "$parent" | tr '[:upper:]' '[:lower:]')"
            if [[ "$parent_leaf_low" == "resources" ]]; then
                add_candidate_path "$(dirname -- "$parent")"
            fi
        elif [[ "$leaf_low" == "appmanifest_${GAME_APP_ID}.acf" ]]; then
            add_manifest_game_root "$parent"
        fi
    elif [[ -d "$resolved" ]]; then
        local leaf_low lib
        leaf_low="$(basename -- "$resolved" | tr '[:upper:]' '[:lower:]')"
        add_candidate_path "$resolved"
        if [[ "$leaf_low" == "resources" ]]; then
            add_candidate_path "$(dirname -- "$resolved")"
        fi
        add_manifest_game_root "$resolved"
        while IFS= read -r lib; do
            add_manifest_game_root "${lib}/steamapps"
        done < <(get_steam_library_roots "$resolved")
        if [[ "$leaf_low" == "common" ]]; then
            add_manifest_game_root "$(dirname -- "$resolved")"
        fi
    fi
}

# Interactive folder picker equivalent to Select-GameInstallationFolder in Patch.ps1.
select_game_installation_folder() {
    local suggested=("$@")
    local choice input_path c valid=()

    if (( ${#suggested[@]} > 0 )); then
        while true; do
            step "Multiple Antimatter Dimensions installations were found:" >&2
            local i
            for (( i = 0; i < ${#suggested[@]}; i++ )); do
                printf '  %d) %s\n' "$(( i + 1 ))" "${suggested[$i]}" >&2
            done
            printf '  0) Enter another path manually\n' >&2
            if ! read -r -p "Select an installation [1-${#suggested[@]}, 0 for custom, empty to cancel]: " choice; then
                die "Game directory selection was cancelled; no files were changed."
            fi
            choice="${choice//[[:space:]]/}"
            [[ -n "$choice" ]] || die "Game directory selection was cancelled; no files were changed."
            if [[ "$choice" == "0" ]]; then
                break
            fi
            if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#suggested[@]} )); then
                printf '%s\n' "${suggested[$(( choice - 1 ))]}"
                return 0
            fi
            step "Invalid selection: $choice" >&2
        done
    fi

    while true; do
        if ! read -r -p "Enter the Antimatter Dimensions game folder (containing Antimatter Dimensions.exe; empty to cancel): " input_path; then
            die "Game directory selection was cancelled; no files were changed."
        fi
        input_path="$(clean_user_path "$input_path")"
        [[ -n "$input_path" ]] || die "Game directory selection was cancelled; no files were changed."

        collect_explicit_game_roots "$input_path"
        valid=()
        for c in "${CANDIDATE_PATHS[@]+"${CANDIDATE_PATHS[@]}"}"; do
            is_valid_game_root "$c" && valid+=("$c")
        done
        if (( ${#valid[@]} == 1 )); then
            printf '%s\n' "${valid[0]}"
            return 0
        elif (( ${#valid[@]} > 1 )); then
            select_game_installation_folder "${valid[@]}"
            return $?
        fi
        step "That folder is not a Steam installation of Antimatter Dimensions. Select the folder containing Antimatter Dimensions.exe." >&2
    done
}

resolve_game_installation() {
    local requested_root="$1" allow_interactive="$2"
    shift 2
    local steam_roots=("$@")

    local valid=() c
    if [[ -n "$requested_root" ]]; then
        collect_explicit_game_roots "$requested_root"
        for c in "${CANDIDATE_PATHS[@]+"${CANDIDATE_PATHS[@]}"}"; do
            is_valid_game_root "$c" && valid+=("$c")
        done
        if (( ${#valid[@]} == 1 )); then
            printf '%s\n' "${valid[0]}"
            return 0
        elif (( ${#valid[@]} > 1 )); then
            if (( allow_interactive )); then
                select_game_installation_folder "${valid[@]}"
                return $?
            fi
            die "The requested path contains multiple game installations. Specify the intended game directory."
        else
            die "The requested path does not identify an Antimatter Dimensions installation: $requested_root"
        fi
    fi

    CANDIDATE_PATHS=()
    if (( ${#steam_roots[@]} == 0 )); then
        if (( STATE_EXISTS )) && [[ -n "$STATE_GAME_ROOT" ]]; then
            add_candidate_path "$STATE_GAME_ROOT"
        fi
        add_candidate_path "$SCRIPT_DIR"
        add_candidate_path "$(dirname -- "$SCRIPT_DIR")"

        local def
        for def in \
            "${HOME}/.local/share/Steam" \
            "${HOME}/.steam/steam" \
            "${HOME}/.steam/root" \
            "${HOME}/.steam/debian-installation" \
            "${HOME}/.var/app/com.valvesoftware.Steam/.local/share/Steam" \
            "${HOME}/snap/steam/common/.local/share/Steam"; do
            [[ -d "$def" ]] && steam_roots+=("$def")
        done
    fi

    local seen_steam=() sr rsr already lib
    for sr in "${steam_roots[@]+"${steam_roots[@]}"}"; do
        [[ -d "$sr" ]] || continue
        rsr="$(resolve_existing_path "$sr" 2>/dev/null)" || continue
        already=0
        for c in "${seen_steam[@]+"${seen_steam[@]}"}"; do
            [[ "$c" == "$rsr" ]] && { already=1; break; }
        done
        (( already )) && continue
        seen_steam+=("$rsr")

        while IFS= read -r lib; do
            add_manifest_game_root "${lib}/steamapps"
        done < <(get_steam_library_roots "$rsr")
    done

    for c in "${CANDIDATE_PATHS[@]+"${CANDIDATE_PATHS[@]}"}"; do
        is_valid_game_root "$c" && valid+=("$c")
    done

    if (( ${#valid[@]} == 0 )); then
        if (( allow_interactive )); then
            step "Antimatter Dimensions was not found automatically." >&2
            select_game_installation_folder
            return $?
        fi
        if (( ${#ADDITIONAL_STEAM_ROOTS[@]} > 0 )); then
            die "Antimatter Dimensions was not found under the specified Steam root."
        fi
        die "Antimatter Dimensions was not found. Run Patch.sh with --game-root followed by the game directory."
    elif (( ${#valid[@]} == 1 )); then
        printf '%s\n' "${valid[0]}"
        return 0
    else
        if (( allow_interactive )); then
            select_game_installation_folder "${valid[@]}"
            return $?
        fi
        local msg="Multiple game installations were found:"
        for c in "${valid[@]}"; do
            msg+=$'\n  '"$c"
        done
        msg+=$'\nSpecify the intended one with --game-root.'
        die "$msg"
    fi
}

assert_game_not_running() {
    [[ -d /proc ]] || return 0
    local entry pid cmdline low
    for entry in /proc/[0-9]*; do
        pid="${entry#/proc/}"
        [[ "$pid" == "$$" || "$pid" == "$PPID" ]] && continue
        [[ -r "${entry}/cmdline" ]] || continue
        cmdline="$(tr '\0' ' ' < "${entry}/cmdline" 2>/dev/null || true)"
        [[ -n "$cmdline" ]] || continue
        low="$(printf '%s' "$cmdline" | tr '[:upper:]' '[:lower:]')"
        [[ "$low" == *"patch.sh"* ]] && continue
        if [[ "$low" == *"antimatter dimensions.exe"* ]]; then
            die "Close Antimatter Dimensions before installing or removing the patch."
        fi
    done
}

# ---------------------------------------------------------------------------
# ASAR header / entry / payload operations
# ---------------------------------------------------------------------------

ASAR_DATA_OFFSET=0
ASAR_JSON_LENGTH=0
ASAR_ARCHIVE_LENGTH=0
ASAR_HEADER_FILE=""

# Parses and validates the 16-byte Electron ASAR pickle header and writes the
# raw header JSON into a temporary file referenced by ASAR_HEADER_FILE.
read_asar_header() {
    local asar_path="$1"
    [[ -f "$asar_path" ]] || die "ASAR file not found: $asar_path"
    local fsize
    fsize="$(file_size_bytes "$asar_path")"
    (( fsize >= 16 )) || die "ASAR is too small to contain a valid header."

    local bytes
    bytes=($(od -An -t u1 -N 16 -- "$asar_path"))
    (( ${#bytes[@]} == 16 )) || die "Failed to read ASAR header bytes."

    local pickle_len header_payload_len string_payload_len json_len
    pickle_len=$(( bytes[0] + (bytes[1] << 8) + (bytes[2] << 16) + (bytes[3] << 24) ))
    header_payload_len=$(( bytes[4] + (bytes[5] << 8) + (bytes[6] << 16) + (bytes[7] << 24) ))
    string_payload_len=$(( bytes[8] + (bytes[9] << 8) + (bytes[10] << 16) + (bytes[11] << 24) ))
    json_len=$(( bytes[12] + (bytes[13] << 8) + (bytes[14] << 16) + (bytes[15] << 24) ))

    if (( pickle_len != 4 || json_len < 2 || json_len > 104857600 )); then
        die "ASAR header fields are invalid."
    fi

    local padded_len=$(( (json_len + 3) & ~3 ))
    local data_offset=$(( 16 + padded_len ))
    if (( header_payload_len != 8 + padded_len || string_payload_len != 4 + padded_len || data_offset > fsize )); then
        die "ASAR pickle lengths are inconsistent."
    fi

    local hdr_tmp
    hdr_tmp="$(mktemp)"
    register_temp "$hdr_tmp"
    read_file_slice "$asar_path" 16 "$json_len" > "$hdr_tmp"
    local actual_len
    actual_len="$(file_size_bytes "$hdr_tmp")"
    (( actual_len == json_len )) || die "ASAR header is truncated."

    LC_ALL=C awk "${AWK_JSON_LIB}"'
        { src = src (NR > 1 ? "\n" : "") $0 }
        END {
            root = parse_json_root()
            if (!obj_get(root, "files")) jerr("ASAR header missing files root")
        }
    ' "$hdr_tmp" >/dev/null || die "ASAR header JSON is invalid."

    ASAR_DATA_OFFSET="$data_offset"
    ASAR_JSON_LENGTH="$json_len"
    ASAR_ARCHIVE_LENGTH="$fsize"
    ASAR_HEADER_FILE="$hdr_tmp"
}

# Look up an entry in ASAR_HEADER_FILE -> prints "exists<TAB>unpacked<TAB>offset<TAB>size"
asar_lookup_entry() {
    local internal_path="$1"
    ASAR_PATH="$internal_path" LC_ALL=C awk "${AWK_JSON_LIB}"'
        { src = src (NR > 1 ? "\n" : "") $0 }
        END {
            root = parse_json_root()
            e = asar_get(root, ENVIRON["ASAR_PATH"])
            if (!e) { print "0\t\t\t"; exit 0 }
            u = obj_get(e, "unpacked")
            o = obj_get(e, "offset")
            s = obj_get(e, "size")
            uv = (u && nval[u] == "true") ? "1" : "0"
            ov = o ? nval[o] : ""
            sv = s ? nval[s] : ""
            print "1\t" uv "\t" ov "\t" sv
        }
    ' "$ASAR_HEADER_FILE"
}

# Extract a packed file from asar_path (using already-loaded ASAR_HEADER_FILE) to stdout.
asar_extract_file() {
    local asar_path="$1" internal_path="$2"
    local info exists unpacked offset size
    info="$(asar_lookup_entry "$internal_path")"
    IFS=$'\t' read -r exists unpacked offset size <<< "$info"
    if [[ "$exists" != "1" || "$unpacked" == "1" || -z "$offset" || -z "$size" ]]; then
        die "Packed ASAR file was not found: $internal_path"
    fi
    if (( ASAR_DATA_OFFSET + offset + size > ASAR_ARCHIVE_LENGTH )); then
        die "ASAR entry is truncated: $internal_path"
    fi
    read_file_slice "$asar_path" "$(( ASAR_DATA_OFFSET + offset ))" "$size"
}

get_game_version_from_asar() {
    local asar_path="$1"
    read_asar_header "$asar_path"
    local ver_tmp
    ver_tmp="$(mktemp)"
    register_temp "$ver_tmp"
    asar_extract_file "$asar_path" "AppFiles/version.txt" > "$ver_tmp"
    LC_ALL=C awk "${AWK_JSON_LIB}"'
        { src = src (NR > 1 ? "\n" : "") $0 }
        END {
            root = parse_json_root()
            v = obj_get(root, "version")
            if (!v) jerr("version field missing")
            print nval[v]
        }
    ' "$ver_tmp"
}

get_third_party_patch_kind() {
    local asar_path="$1"
    (
        read_asar_header "$asar_path"
        local own info exists _
        for own in \
            "AppFiles/js/zh-cn-catalog.js" \
            "AppFiles/js/zh-cn-runtime.js" \
            "AppFiles/stylesheets/fonts/LXGWWenKai-Medium.ttf"; do
            info="$(asar_lookup_entry "$own")"
            IFS=$'\t' read -r exists _ <<< "$info"
            [[ "$exists" == "1" ]] && exit 0
        done
        info="$(asar_lookup_entry "AppFiles/stylesheets/zh-cn.css")"
        IFS=$'\t' read -r exists _ <<< "$info"
        if [[ "$exists" == "1" ]]; then
            printf '%s\n' "source-level build, e.g. TheNotoBarth/antimatter-dimensions-steam-zh"
            exit 0
        fi
        local idx
        idx="$(asar_extract_file "$asar_path" "AppFiles/index.html")"
        if printf '%s' "$idx" | LC_ALL=C awk '/(^|["'\''\/[:space:]])zh-cn\.css/ { found=1 } END { exit !found }'; then
            printf '%s\n' "source-level build, e.g. TheNotoBarth/antimatter-dimensions-steam-zh"
        fi
    ) 2>/dev/null || true
}

find_reclaimable_original() {
    local asar_path="$1"
    local resources name candidate
    resources="$(dirname -- "$asar_path")"
    for name in "app.asar.zh-cn-orig.bak" "app.asar.bak"; do
        candidate="${resources}/${name}"
        if [[ -f "$candidate" && "$(sha256_file "$candidate")" == "$GAME_ORIG_ASAR_SHA256" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

get_foreign_backup_names() {
    local asar_path="$1"
    local resources name found=()
    resources="$(dirname -- "$asar_path")"
    for name in "app.asar.zh-cn-orig.bak" "app.asar.bak"; do
        [[ -f "${resources}/${name}" ]] && found+=("$name")
    done
    if (( ${#found[@]} > 0 )); then
        local IFS=", "
        printf '%s\n' "${found[*]}"
    fi
}

# Extract player-added <script src="..."> tags from active AppFiles/index.html.
get_preserved_script_tags() {
    local asar_path="$1"
    [[ -f "$asar_path" ]] || return 0
    (
        read_asar_header "$asar_path"
        asar_extract_file "$asar_path" "AppFiles/index.html" | LC_ALL=C awk '
            BEGIN {
                known["js/app.js"] = 1
                known["js/chunk-vendors.js"] = 1
                known["js/steam-firebase-config.js"] = 1
                known["js/zh-cn-catalog.js"] = 1
                known["js/zh-cn-runtime.js"] = 1
            }
            { html = html (NR > 1 ? "\n" : "") $0 }
            END {
                rest = html
                while (1) {
                    low = tolower(rest)
                    if (!match(low, /<script([ \t\r\n][^>]*)?>[ \t\r\n]*<\/script>/)) break
                    tag = substr(rest, RSTART, RLENGTH)
                    rest = substr(rest, RSTART + RLENGTH)
                    tag_low = tolower(tag)
                    if (!match(tag_low, /[ \t\r\n]src[ \t\r\n]*=[ \t\r\n]*("[^"]+"|'\''[^'\'']+'\'')/)) continue
                    attr = substr(tag, RSTART, RLENGTH)
                    sub(/^[^"'\'']*["'\'']/, "", attr)
                    sub(/["'\'']$/, "", attr)
                    gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", attr)
                    if (attr == "") continue
                    norm = attr
                    sub(/^\.\//, "", norm)
                    if (norm in known || attr in seen) continue
                    seen[attr] = 1
                    gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", tag)
                    print tag
                }
            }
        '
    ) 2>/dev/null || true
}

assert_payload_integrity() {
    local i src full actual
    for (( i = 0; i < ${#PAYLOAD_SOURCES[@]}; i++ )); do
        src="${PAYLOAD_SOURCES[$i]}"
        full="${SCRIPT_DIR}/${src}"
        [[ -f "$full" ]] || die "Patch payload is missing: $full"
        actual="$(sha256_file "$full")"
        if [[ "$actual" != "${PAYLOAD_SHA256S[$i]}" ]]; then
            die "Patch payload failed SHA-256 verification: $src"
        fi
    done
}

build_patched_index_file() {
    local orig_index="$1" out_index="$2" extra_tags_file="$3"
    IDX_MARKER="$MANIFEST_INDEX_MARKER" \
    EXTRA_FILE="$extra_tags_file" \
    LC_ALL=C awk '
        function replace_all_lit(str, find, repl,    out, idx, flen) {
            flen = length(find)
            out = ""
            while ((idx = index(str, find)) > 0) {
                out = out substr(str, 1, idx - 1) repl
                str = substr(str, idx + flen)
            }
            return out str
        }
        BEGIN {
            extra = ""
            if (ENVIRON["EXTRA_FILE"] != "") {
                while ((getline line < ENVIRON["EXTRA_FILE"]) > 0) {
                    gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", line)
                    if (line != "") extra = extra "\n  " line
                }
                close(ENVIRON["EXTRA_FILE"])
            }
        }
        { html = html (NR > 1 ? "\n" : "") $0 }
        END {
            marker = ENVIRON["IDX_MARKER"]
            if (index(html, marker) > 0) {
                print "The source index already contains this patch marker." > "/dev/stderr"
                exit 1
            }
            if (index(html, "<html lang=\"en\">") == 0 ||
                index(html, "<title>Antimatter Dimensions</title>") == 0) {
                print "The source index layout is not the supported build." > "/dev/stderr"
                exit 1
            }
            html = replace_all_lit(html, "<html lang=\"en\">", "<html lang=\"zh-CN\">")
            html = replace_all_lit(html, "<title>Antimatter Dimensions</title>", "<title>Antimatter Dimensions (Zh-CN)</title>")
            style_tag = "  <link rel=\"stylesheet\" type=\"text/css\" href=\"stylesheets/zh-cn.css\">\n"
            html = replace_all_lit(html, "</head>", style_tag "</head>")
            anchor = "<script defer src=\"js/app.js\"></script>"
            if (index(html, anchor) == 0) {
                print "The game script anchor was not found in index.html." > "/dev/stderr"
                exit 1
            }
            injection = anchor "\n" \
                "  <!-- " marker " -->\n" \
                "  <script defer src=\"js/zh-cn-catalog.js\"></script>\n" \
                "  <script defer src=\"js/zh-cn-runtime.js\"></script>" extra
            html = replace_all_lit(html, anchor, injection)
            printf "%s", html
        }
    ' "$orig_index" > "$out_index" || die "Failed to patch AppFiles/index.html"
}

build_patched_asar() {
    local original_path="$1" output_path="$2" extra_tags_file="$3"
    assert_payload_integrity
    read_asar_header "$original_path"

    local orig_data_offset="$ASAR_DATA_OFFSET"
    local orig_data_len=$(( ASAR_ARCHIVE_LENGTH - ASAR_DATA_OFFSET ))
    local orig_header_file="$ASAR_HEADER_FILE"

    local orig_index patched_index updates_file new_header_file
    orig_index="$(mktemp)"
    patched_index="$(mktemp)"
    updates_file="$(mktemp)"
    new_header_file="$(mktemp)"
    register_temp "$orig_index"
    register_temp "$patched_index"
    register_temp "$updates_file"
    register_temp "$new_header_file"

    asar_extract_file "$original_path" "AppFiles/index.html" > "$orig_index"
    build_patched_index_file "$orig_index" "$patched_index" "$extra_tags_file"

    local append_files=("$patched_index")
    local append_paths=("AppFiles/index.html")
    local i
    for (( i = 0; i < ${#PAYLOAD_SOURCES[@]}; i++ )); do
        append_files+=("${SCRIPT_DIR}/${PAYLOAD_SOURCES[$i]}")
        append_paths+=("${PAYLOAD_ARCHIVE_PATHS[$i]}")
    done

    local next_offset="$orig_data_len" fsize
    : > "$updates_file"
    for (( i = 0; i < ${#append_files[@]}; i++ )); do
        fsize="$(file_size_bytes "${append_files[$i]}")"
        printf '%s\t%s\t%s\n' "${append_paths[$i]}" "$fsize" "$next_offset" >> "$updates_file"
        next_offset=$(( next_offset + fsize ))
    done

    UPDATES_FILE="$updates_file" LC_ALL=C awk "${AWK_JSON_LIB}"'
        { src = src (NR > 1 ? "\n" : "") $0 }
        END {
            root = parse_json_root()
            while ((getline line < ENVIRON["UPDATES_FILE"]) > 0) {
                n = split(line, parts, "\t")
                if (n != 3) jerr("invalid update line")
                entry = make_obj_node()
                obj_set(entry, "size", make_num_node(parts[2]))
                obj_set(entry, "offset", make_str_node(parts[3]))
                asar_set(root, parts[1], entry)
            }
            close(ENVIRON["UPDATES_FILE"])
            printf "%s", emit_json(root)
        }
    ' "$orig_header_file" > "$new_header_file" || die "Failed to build updated ASAR header JSON."

    local header_len padded_len pad_bytes
    header_len="$(file_size_bytes "$new_header_file")"
    padded_len=$(( (header_len + 3) & ~3 ))
    pad_bytes=$(( padded_len - header_len ))

    {
        write_u32_le 4
        write_u32_le $(( 8 + padded_len ))
        write_u32_le $(( 4 + padded_len ))
        write_u32_le "$header_len"
        cat -- "$new_header_file"
        if (( pad_bytes > 0 )); then
            write_zero_bytes "$pad_bytes"
        fi
        tail -c "+$(( orig_data_offset + 1 ))" -- "$original_path"
        for (( i = 0; i < ${#append_files[@]}; i++ )); do
            cat -- "${append_files[$i]}"
        done
    } > "$output_path"
}

assert_patched_asar() {
    local asar_path="$1"
    read_asar_header "$asar_path"

    local req info exists unpacked offset size
    for req in "package.json" "main.js" "AppFiles/index.html" "AppFiles/js/app.js"; do
        info="$(asar_lookup_entry "$req")"
        IFS=$'\t' read -r exists _ <<< "$info"
        [[ "$exists" == "1" ]] || die "Generated ASAR is missing required game file: $req"
    done

    local i ap actual_hash
    for (( i = 0; i < ${#PAYLOAD_ARCHIVE_PATHS[@]}; i++ )); do
        ap="${PAYLOAD_ARCHIVE_PATHS[$i]}"
        info="$(asar_lookup_entry "$ap")"
        IFS=$'\t' read -r exists unpacked offset size <<< "$info"
        if [[ "$exists" != "1" || "$unpacked" == "1" || "$size" != "${PAYLOAD_SIZES[$i]}" ]]; then
            die "Generated ASAR has an invalid payload entry: $ap"
        fi
        actual_hash="$(asar_extract_file "$asar_path" "$ap" | sha256_stdin)"
        if [[ "$actual_hash" != "${PAYLOAD_SHA256S[$i]}" ]]; then
            die "Generated ASAR failed payload verification: $ap"
        fi
    done

    local idx_text
    idx_text="$(asar_extract_file "$asar_path" "AppFiles/index.html")"
    if [[ "$idx_text" != *"$MANIFEST_INDEX_MARKER"* ]]; then
        die "Generated ASAR does not contain the patch marker."
    fi
}

assert_compatible_original() {
    local game_root="$1" asar_path="$2" current_hash="$3"
    if [[ "$current_hash" != "$GAME_ORIG_ASAR_SHA256" ]]; then
        die "Unsupported app.asar SHA-256: ${current_hash}. Steam may have updated the game; no files were changed."
    fi
    local sz
    sz="$(file_size_bytes "$asar_path")"
    if [[ "$sz" != "$GAME_ORIG_ASAR_SIZE" ]]; then
        die "The app.asar size does not match the supported build."
    fi
    local game_ver
    game_ver="$(get_game_version_from_asar "$asar_path")"
    if [[ "$game_ver" != "$GAME_VERSION" ]]; then
        die "Unsupported in-game version: $game_ver"
    fi
    local acf_info app_id build_id install_dir
    acf_info="$(get_app_manifest_for_game_root "$game_root")" || \
        die "Steam appmanifest_${GAME_APP_ID}.acf was not found for this installation."
    IFS=$'\t' read -r app_id build_id install_dir <<< "$acf_info"
    if [[ "$app_id" != "$GAME_APP_ID" || "$build_id" != "$GAME_BUILD_ID" ]]; then
        die "Unsupported Steam build. Expected ${GAME_BUILD_ID}, found ${build_id}."
    fi
}

ensure_original_backup() {
    local asar_path="$1"
    local backups_root="${STATE_DIR}/backups"
    local backup_dir="${backups_root}/${GAME_ORIG_ASAR_SHA256}"
    local backup_path="${backup_dir}/app.asar"
    mkdir -p -- "$backup_dir"
    restore_sudo_owner "$STATE_DIR"
    restore_sudo_owner "$backups_root"
    restore_sudo_owner "$backup_dir"
    if [[ -f "$backup_path" ]]; then
        if [[ "$(sha256_file "$backup_path")" != "$GAME_ORIG_ASAR_SHA256" ]]; then
            die "Existing backup failed SHA-256 verification: $backup_path"
        fi
        printf '%s\n' "$backup_path"
        return 0
    fi
    local tmp
    tmp="$(mktemp "${backup_dir}/app.XXXXXX.tmp")"
    register_temp "$tmp"
    cp -- "$asar_path" "$tmp"
    if [[ "$(sha256_file "$tmp")" != "$GAME_ORIG_ASAR_SHA256" ]]; then
        die "New backup failed SHA-256 verification."
    fi
    restore_sudo_owner "$tmp"
    mv -f -- "$tmp" "$backup_path"
    printf '%s\n' "$backup_path"
}

INSTALL_ORIG_PATH=""
INSTALL_BACKUP_PATH=""
INSTALL_IS_UPGRADE=0

resolve_install_source() {
    local game_root="$1" asar_path="$2" current_hash="$3"
    INSTALL_ORIG_PATH=""
    INSTALL_BACKUP_PATH=""
    INSTALL_IS_UPGRADE=0

    if [[ "$current_hash" == "$GAME_ORIG_ASAR_SHA256" ]]; then
        assert_compatible_original "$game_root" "$asar_path" "$current_hash"
        INSTALL_ORIG_PATH="$asar_path"
        return 0
    fi

    if (( ! STATE_EXISTS )) || [[ "$STATE_STATUS" != "installed" ]] || \
       [[ -z "$STATE_PATCHED_SHA256" || "$current_hash" != "$STATE_PATCHED_SHA256" ]]; then
        local reclaimable
        if reclaimable="$(find_reclaimable_original "$asar_path")"; then
            assert_compatible_original "$game_root" "$reclaimable" "$GAME_ORIG_ASAR_SHA256"
            step "Detected another Chinese patch. Its backup is the supported original: $reclaimable"
            step "The new patch will be built from that verified original archive."
            INSTALL_ORIG_PATH="$reclaimable"
            return 0
        fi
        local third_party
        third_party="$(get_third_party_patch_kind "$asar_path")"
        if [[ -n "$third_party" ]]; then
            die "Another Simplified Chinese patch is installed (${third_party}). Restore the original files with that patch's own restore option (or Steam 'Verify integrity of game files'), then run this installer again. No files were changed."
        fi
        local foreign
        foreign="$(get_foreign_backup_names "$asar_path")"
        if [[ -n "$foreign" ]]; then
            die "Another patch installer left ${foreign} next to app.asar, but it is not the supported original archive. Restore the original files (Steam 'Verify integrity of game files'), then run this installer again. No files were changed."
        fi
        die "Unsupported app.asar SHA-256: ${current_hash}. Steam may have updated the game; no files were changed."
    fi

    if [[ -z "$STATE_PATCH_VERSION" || "$STATE_PATCH_VERSION" == "$MANIFEST_PATCH_VERSION" ]]; then
        die "Patch state matches the current version but not its expected installation state. Refusing to overwrite."
    fi
    if ! ( semver_ge "$STATE_PATCH_VERSION" "0.1.0" && semver_lt "$STATE_PATCH_VERSION" "$MANIFEST_PATCH_VERSION" ); then
        die "Installed patch version ${STATE_PATCH_VERSION} is not a supported upgrade source. Refusing to downgrade or overwrite it."
    fi
    if [[ "$STATE_ORIGINAL_SHA256" != "$GAME_ORIG_ASAR_SHA256" ]]; then
        die "The installed patch was created from a different original game archive. Refusing to upgrade."
    fi
    if [[ "$STATE_STEAM_BUILD_ID" != "$GAME_BUILD_ID" ]]; then
        die "The installed patch belongs to a different Steam build. Refusing to upgrade."
    fi
    if ! same_path "$STATE_GAME_ROOT" "$game_root" && [[ -d "$STATE_GAME_ROOT" ]]; then
        die "Patch state belongs to another existing game directory: $STATE_GAME_ROOT"
    fi

    read_asar_header "$asar_path"
    local idx_text old_marker
    idx_text="$(asar_extract_file "$asar_path" "AppFiles/index.html")"
    old_marker="AD-ZH-CN-PATCH:${STATE_PATCH_VERSION}"
    if [[ "$idx_text" != *"$old_marker"* ]]; then
        die "The active archive does not contain the marker recorded by the installed patch. Refusing to upgrade."
    fi

    if [[ ! -f "$STATE_BACKUP_PATH" || "$(sha256_file "$STATE_BACKUP_PATH")" != "$GAME_ORIG_ASAR_SHA256" ]]; then
        die "Verified original backup is unavailable: $STATE_BACKUP_PATH"
    fi
    assert_compatible_original "$game_root" "$STATE_BACKUP_PATH" "$GAME_ORIG_ASAR_SHA256"
    INSTALL_ORIG_PATH="$STATE_BACKUP_PATH"
    INSTALL_BACKUP_PATH="$STATE_BACKUP_PATH"
    INSTALL_IS_UPGRADE=1
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

action_check() {
    local game_root="$1"
    local asar_path="${game_root}/resources/app.asar"
    local current_hash
    current_hash="$(sha256_file "$asar_path")"

    step "Game directory: $game_root"
    step "Current app.asar SHA-256: $current_hash"

    if [[ "$current_hash" == "$GAME_ORIG_ASAR_SHA256" ]]; then
        step "Status: supported original build (patch is not installed)."
        return 0
    fi

    if (( STATE_EXISTS )) && [[ -n "$STATE_PATCHED_SHA256" && "$current_hash" == "$STATE_PATCHED_SHA256" && "$STATE_PATCH_VERSION" == "$MANIFEST_PATCH_VERSION" ]]; then
        step "Status: Simplified Chinese patch ${STATE_PATCH_VERSION} is installed."
        return 0
    fi

    if (( STATE_EXISTS )) && [[ -n "$STATE_PATCHED_SHA256" && -n "$STATE_PATCH_VERSION" && \
          "$current_hash" == "$STATE_PATCHED_SHA256" && "$STATE_ORIGINAL_SHA256" == "$GAME_ORIG_ASAR_SHA256" ]] && \
       semver_ge "$STATE_PATCH_VERSION" "0.1.0" && semver_lt "$STATE_PATCH_VERSION" "$MANIFEST_PATCH_VERSION"; then
        step "Status: older Simplified Chinese patch ${STATE_PATCH_VERSION} is installed; run 'install' to upgrade safely."
        return 0
    fi

    if (
        read_asar_header "$asar_path"
        idx_text="$(asar_extract_file "$asar_path" "AppFiles/index.html")"
        [[ "$idx_text" == *"$MANIFEST_INDEX_MARKER"* ]]
    ) 2>/dev/null; then
        step "Status: patch marker exists, but local state does not match. Automatic overwrite is disabled."
        return 0
    fi

    local reclaimable
    if reclaimable="$(find_reclaimable_original "$asar_path")"; then
        step "Status: another Simplified Chinese patch is installed; it left the supported original at ${reclaimable}."
        step "Run 'install' to rebuild this patch from that verified original archive."
        return 0
    fi

    local third_party
    third_party="$(get_third_party_patch_kind "$asar_path")"
    if [[ -n "$third_party" ]]; then
        step "Status: another Simplified Chinese patch is installed (${third_party})."
        step "This installer will not overwrite it. Restore the original files first, then run 'install'."
        return 0
    fi

    local foreign
    foreign="$(get_foreign_backup_names "$asar_path")"
    if [[ -n "$foreign" ]]; then
        step "Status: another patch installer left ${foreign} next to app.asar, but the current archive is not the supported original."
        step "Restore the original files (Steam 'Verify integrity of game files'), then run 'install'."
        return 0
    fi

    step "Status: unknown or updated game archive. The patch will refuse to overwrite it."
}

action_install() {
    local game_root="$1"
    assert_game_not_running "$game_root"

    if (( STATE_EXISTS )) && [[ "$STATE_STATUS" == "installed" || "$STATE_STATUS" == "installing" ]] && \
       [[ -n "$STATE_GAME_ROOT" ]] && ! same_path "$STATE_GAME_ROOT" "$game_root" && [[ -d "$STATE_GAME_ROOT" ]]; then
        die "This account already manages a patch in another game directory: ${STATE_GAME_ROOT}. Uninstall that copy before patching a second installation."
    fi

    local resources="${game_root}/resources"
    local asar_path="${resources}/app.asar"
    local current_hash
    current_hash="$(sha256_file "$asar_path")"

    if (( STATE_EXISTS )) && [[ -n "$STATE_PATCHED_SHA256" && "$current_hash" == "$STATE_PATCHED_SHA256" && "$STATE_PATCH_VERSION" == "$MANIFEST_PATCH_VERSION" ]]; then
        assert_payload_integrity
        assert_patched_asar "$asar_path"
        if [[ "$STATE_STATUS" == "installing" ]]; then
            STATE_STATUS="installed"
            write_state_atomic
            step "Recovered an interrupted installation state after verifying the installed archive."
        elif [[ "$STATE_STATUS" != "installed" ]]; then
            die "The installed archive matches this patch, but its state is '${STATE_STATUS}'. Refusing to guess ownership."
        fi
        step "Patch ${MANIFEST_PATCH_VERSION} is already installed."
        return 0
    fi

    resolve_install_source "$game_root" "$asar_path" "$current_hash"
    assert_payload_integrity

    if ! test_directory_writable "$resources"; then
        restart_elevated "$game_root" "install"
    fi

    local backup_path
    if [[ -n "$INSTALL_BACKUP_PATH" ]]; then
        backup_path="$INSTALL_BACKUP_PATH"
    else
        backup_path="$(ensure_original_backup "$INSTALL_ORIG_PATH")"
    fi

    local extra_tags_file tmp_asar
    extra_tags_file="$(mktemp)"
    tmp_asar="$(mktemp "${resources}/.app.asar.zh-cn.XXXXXX.tmp")"
    register_temp "$extra_tags_file"
    register_temp "$tmp_asar"

    if (( INSTALL_IS_UPGRADE )); then
        step "Upgrading patch ${STATE_PATCH_VERSION} to ${MANIFEST_PATCH_VERSION} from the verified original backup..."
    else
        step "Building a patched ASAR from the verified local game archive..."
    fi

    if (( INSTALL_IS_UPGRADE )) || same_path "$INSTALL_ORIG_PATH" "$asar_path"; then
        get_preserved_script_tags "$asar_path" > "$extra_tags_file"
        local preserved_count
        preserved_count="$(wc -l < "$extra_tags_file")"
        preserved_count="${preserved_count//[[:space:]]/}"
        if (( preserved_count > 0 )); then
            step "Preserving ${preserved_count} existing user script tag(s) from the active index.html."
        fi
    fi

    build_patched_asar "$INSTALL_ORIG_PATH" "$tmp_asar" "$extra_tags_file"
    assert_patched_asar "$tmp_asar"
    local patched_hash
    patched_hash="$(sha256_file "$tmp_asar")"

    STATE_STATUS="installing"
    STATE_PATCH_VERSION="$MANIFEST_PATCH_VERSION"
    STATE_GAME_ROOT="$game_root"
    STATE_ORIGINAL_SHA256="$GAME_ORIG_ASAR_SHA256"
    STATE_PATCHED_SHA256="$patched_hash"
    STATE_BACKUP_PATH="$backup_path"
    STATE_STEAM_BUILD_ID="$GAME_BUILD_ID"
    STATE_INSTALLED_AT="$(utc_now_iso)"
    STATE_UNINSTALLED_AT=""
    write_state_atomic

    chmod --reference="$asar_path" "$tmp_asar" 2>/dev/null || true
    mv -f -- "$tmp_asar" "$asar_path"

    if [[ "$(sha256_file "$asar_path")" != "$patched_hash" ]]; then
        die "Installed archive failed final SHA-256 verification."
    fi

    STATE_STATUS="installed"
    write_state_atomic
    step "Patch installed successfully. Original backup: $backup_path"
}

action_uninstall() {
    local game_root="$1"
    assert_game_not_running "$game_root"
    (( STATE_EXISTS )) || die "No patch state exists. Refusing to guess which archive should be restored."

    local resources="${game_root}/resources"
    local asar_path="${resources}/app.asar"
    local current_hash
    current_hash="$(sha256_file "$asar_path")"

    if ! same_path "$STATE_GAME_ROOT" "$game_root"; then
        if [[ -d "$STATE_GAME_ROOT" ]]; then
            die "Patch state belongs to another existing game directory: $STATE_GAME_ROOT"
        fi
        if [[ -z "$STATE_PATCHED_SHA256" || "$current_hash" != "$STATE_PATCHED_SHA256" ]]; then
            die "The game directory changed and its app.asar does not match the archive installed by this patch."
        fi
        local acf_info app_id build_id install_dir
        acf_info="$(get_app_manifest_for_game_root "$game_root" 2>/dev/null || true)"
        IFS=$'\t' read -r app_id build_id install_dir <<< "$acf_info"
        if [[ "$app_id" != "$GAME_APP_ID" || "$build_id" != "$GAME_BUILD_ID" ]]; then
            die "The game directory changed and the new Steam manifest does not match the supported build."
        fi
        step "Detected a Steam library move. The verified installation will be restored at its new location."
    fi

    if [[ "$current_hash" == "$GAME_ORIG_ASAR_SHA256" ]]; then
        if [[ "$STATE_STATUS" != "uninstalled" ]]; then
            STATE_STATUS="uninstalled"
            STATE_UNINSTALLED_AT="$(utc_now_iso)"
            write_state_atomic
        fi
        step "The original archive is already active. Nothing to remove."
        return 0
    fi

    if [[ -z "$STATE_PATCHED_SHA256" || "$current_hash" != "$STATE_PATCHED_SHA256" ]]; then
        die "Current app.asar is not the archive installed by this patch. Steam may have updated it; refusing to overwrite."
    fi

    if [[ ! -f "$STATE_BACKUP_PATH" || "$(sha256_file "$STATE_BACKUP_PATH")" != "$GAME_ORIG_ASAR_SHA256" ]]; then
        die "Verified original backup is unavailable: $STATE_BACKUP_PATH"
    fi
    if ! test_directory_writable "$resources"; then
        restart_elevated "$game_root" "uninstall"
    fi

    local tmp_restore
    tmp_restore="$(mktemp "${resources}/.app.asar.restore.XXXXXX.tmp")"
    register_temp "$tmp_restore"
    cp -- "$STATE_BACKUP_PATH" "$tmp_restore"
    if [[ "$(sha256_file "$tmp_restore")" != "$GAME_ORIG_ASAR_SHA256" ]]; then
        die "Restore copy failed SHA-256 verification."
    fi
    read_asar_header "$tmp_restore"

    chmod --reference="$asar_path" "$tmp_restore" 2>/dev/null || true
    mv -f -- "$tmp_restore" "$asar_path"
    if [[ "$(sha256_file "$asar_path")" != "$GAME_ORIG_ASAR_SHA256" ]]; then
        die "Restored archive failed final SHA-256 verification."
    fi

    STATE_STATUS="uninstalled"
    STATE_GAME_ROOT="$game_root"
    STATE_UNINSTALLED_AT="$(utc_now_iso)"
    write_state_atomic
    step "Patch removed successfully. The original archive was restored byte-for-byte."
}

# ---------------------------------------------------------------------------
# CLI entrypoint
# ---------------------------------------------------------------------------

ACTION=""
REQUESTED_GAME_ROOT=""
ADDITIONAL_STEAM_ROOTS=()
INTERACTIVE_MODE="auto"
ASSUME_YES=0
ELEVATED=0

parse_args() {
    while (( $# > 0 )); do
        case "$1" in
            check|Check|CHECK|install|Install|INSTALL|uninstall|Uninstall|UNINSTALL)
                [[ -z "$ACTION" ]] || die "Only one action may be specified."
                ACTION="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
                shift
                ;;
            --game-root)
                (( $# >= 2 )) || die "--game-root requires a path argument."
                [[ -z "$REQUESTED_GAME_ROOT" ]] || die "Only one game path may be specified."
                REQUESTED_GAME_ROOT="$2"
                shift 2
                ;;
            --game-root=*)
                [[ -z "$REQUESTED_GAME_ROOT" ]] || die "Only one game path may be specified."
                REQUESTED_GAME_ROOT="${1#*=}"
                shift
                ;;
            --steam-root)
                (( $# >= 2 )) || die "--steam-root requires a path argument."
                ADDITIONAL_STEAM_ROOTS+=("$2")
                shift 2
                ;;
            --steam-root=*)
                ADDITIONAL_STEAM_ROOTS+=("${1#*=}")
                shift
                ;;
            --interactive)
                INTERACTIVE_MODE="on"
                shift
                ;;
            --non-interactive)
                INTERACTIVE_MODE="off"
                shift
                ;;
            --elevated)
                ELEVATED=1
                shift
                ;;
            -y|--yes)
                ASSUME_YES=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            -*)
                die "Unknown option: $1 (use --help for usage)"
                ;;
            *)
                [[ -z "$REQUESTED_GAME_ROOT" ]] || die "Only one path may be specified (got extra argument: $1)."
                REQUESTED_GAME_ROOT="$1"
                shift
                ;;
        esac
    done

    # Default action matches Patch.ps1 ($Action = "Install").
    [[ -n "$ACTION" ]] || ACTION="install"
}

main() {
    parse_args "$@"
    require_tools
    load_manifest
    load_state

    local interactive=0
    case "$INTERACTIVE_MODE" in
        on)   interactive=1 ;;
        off)  interactive=0 ;;
        auto) [[ -t 0 ]] && interactive=1 || interactive=0 ;;
    esac

    local game_root
    game_root="$(resolve_game_installation "$REQUESTED_GAME_ROOT" "$interactive" "${ADDITIONAL_STEAM_ROOTS[@]+"${ADDITIONAL_STEAM_ROOTS[@]}"}")"

    if (( interactive )); then
        step "Selected game directory: $game_root"
        if [[ "$ACTION" == "install" ]] && (( ! ASSUME_YES )); then
            local confirmation=""
            if ! read -r -p "Install the Simplified Chinese patch to this directory? [Y/N] " confirmation; then
                die "Installation was cancelled; no files were changed."
            fi
            case "$(printf '%s' "$confirmation" | tr '[:upper:]' '[:lower:]')" in
                y|yes) ;;
                *) die "Installation was cancelled; no files were changed." ;;
            esac
        fi
    fi

    case "$ACTION" in
        check)     action_check "$game_root" ;;
        install)   action_install "$game_root" ;;
        uninstall) action_uninstall "$game_root" ;;
    esac
}

main "$@"
