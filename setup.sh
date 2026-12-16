#!/usr/bin/env bash
# Routes Claude Code and/or Codex on this Mac through the Traceforce test AI gateway
# (Apigee + Traceforce guardrail). For evaluation only, not the final product setup.
# Works the same with or without Traceforce Scout on the Mac.
#
#   ./setup.sh install [--claude-only | --codex-only] [--key-stdin] [--skip-test]
#   ./setup.sh test    [--claude-only | --codex-only]
#   ./setup.sh status
#   ./setup.sh uninstall
#
# install sets up every tool it finds (Claude Code, Codex CLI, the Codex in the ChatGPT app),
# unless --claude-only or --codex-only is given. What it changes, and nothing else:
#   - Keychain: one generic password, service "Traceforce AI Gateway", holding the gateway key.
#     Claude Code and Codex share it.
#   - Claude Code: ~/.claude/settings.json (or $CLAUDE_CONFIG_DIR/settings.json):
#     env.ANTHROPIC_BASE_URL and apiKeyHelper. Other settings are kept.
#   - Codex: ~/.codex/config.toml (or $CODEX_HOME/config.toml): a top-level model_provider line
#     and a [model_providers.traceforce] table, each between "# >>> Traceforce AI Gateway" marker
#     lines. An existing top-level model_provider line is commented out; uninstall restores it.
#   - Claude Desktop (Code tab): writes traceforce-claude-desktop.json next to this script (or in
#     the current folder) for you to import in the app. The app's own files are never touched.
#     The file holds no key: the app reads it from the Keychain item above.
#   A timestamped backup of each file is written before it changes.
# It never touches Claude Code's managed settings or /etc/codex, which Traceforce Scout owns.
# The key is never written to disk in plain text and never passed on a command line.
set -euo pipefail

GATEWAY_URL="${TF_GATEWAY_URL:-https://34-160-202-203.nip.io/anthropic}"         # Claude Code gateway
CODEX_URL="${TF_CODEX_GATEWAY_URL:-https://34-160-202-203.nip.io/openai/v1}"     # Codex gateway
TEST_MODEL="${TF_TEST_MODEL:-claude-haiku-5-5}"
CODEX_TEST_MODEL="${TF_CODEX_TEST_MODEL:-gpt-6-luna}"   # verified on the gateway 2026-12-17
SERVICE="${TF_KEYCHAIN_SERVICE:-Traceforce AI Gateway}"   # override only for testing
ACCOUNT="${USER:-$(id -un)}"
CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SETTINGS="$CONFIG_DIR/settings.json"
MANAGED="/Library/Application Support/ClaudeCode/managed-settings.json"
HELPER="/usr/bin/security find-generic-password -s '$SERVICE' -a '$ACCOUNT' -w"
CODEX_DIR="${CODEX_HOME:-$HOME/.codex}"
CODEX_CFG="$CODEX_DIR/config.toml"
CODEX_APP_CLI="/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
CODEX_MANAGED_DIR="/etc/codex"   # Scout-managed: read only, never written
DESKTOP_APP="${TF_DESKTOP_APP:-/Applications/Claude.app}"   # override only for testing
DESKTOP_NAME="traceforce-claude-desktop.json"
DESKTOP_3P_LIB="$HOME/Library/Application Support/Claude-3p/configLibrary"   # the app's own; never touched
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
err()  { printf 'ERROR: %s\n' "$*" >&2; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
info() { printf '%s\n' "$*"; }
usage() { awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit "${1:-0}"; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# JSON get/set/del for settings files. JXA ships with macOS, so no python or jq needed.
# A parse error aborts before anything is written.
cat >"$TMP/json.js" <<'EOF'
ObjC.import('Foundation');
function run(argv) {
  const [op, path, key, val] = argv;
  const raw = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
  if (op === 'errmsg') { // error text from an Anthropic, OpenAI or Apigee error body
    if (raw.isNil() || raw.js.trim() === '') return '';
    try {
      const j = JSON.parse(raw.js), e = j.error;
      const m = (e && typeof e === 'object' && e.message) || (typeof e === 'string' && e) || j.message
        || (j.fault && j.fault.faultstring) || '';
      return String(m);
    } catch (x) { return raw.js.slice(0, 200).replace(/\s+/g, ' '); }
  }
  const s = raw.isNil() || raw.js.trim() === '' ? {} : JSON.parse(raw.js);
  const ks = key.split('.');
  if (op === 'get') {
    const v = ks.reduce((o, k) => (o == null ? undefined : o[k]), s);
    return v === undefined || v === null ? '' : String(v);
  }
  if (op === 'set') {
    let o = s;
    ks.slice(0, -1).forEach(k => { if (typeof o[k] !== 'object' || o[k] === null) o[k] = {}; o = o[k]; });
    o[ks[ks.length - 1]] = val;
  }
  if (op === 'del') {
    let o = s;
    for (const k of ks.slice(0, -1)) o = o == null ? o : o[k];
    if (o) delete o[ks[ks.length - 1]];
    if (s.env && typeof s.env === 'object' && Object.keys(s.env).length === 0) delete s.env;
  }
  const ok = $(JSON.stringify(s, null, 2) + '\n').writeToFileAtomicallyEncodingError(path, true, $.NSUTF8StringEncoding, null);
  if (!ok) throw new Error('could not write ' + path);
  return '';
}
EOF
json() { local out; out=$(osascript -l JavaScript "$TMP/json.js" "$@") || return 1; [ -n "$out" ] && printf '%s\n' "$out"; return 0; }

keychain_get()    { /usr/bin/security find-generic-password -s "$SERVICE" -a "$ACCOUNT" -w 2>/dev/null; }
keychain_delete() { /usr/bin/security delete-generic-password -s "$SERVICE" -a "$ACCOUNT" >/dev/null 2>&1; }

# Stores the key through `security -i` (commands on stdin) so it never appears in `ps`.
keychain_store() {
  printf 'add-generic-password -U -s "%s" -a "%s" -l "%s" -w "%s"\n' "$SERVICE" "$ACCOUNT" "$SERVICE" "$1" \
    | /usr/bin/security -i >/dev/null || die "could not save the key to the login Keychain"
  [ "$(keychain_get)" = "$1" ] || die "the key read back from the Keychain does not match"
}

backup_file() {
  [ -f "$1" ] || return 0
  local b n=1; b="$1.bak-$(date +%Y%m%d%H%M%S)"
  while [ -e "$b" ]; do b="${b%-[0-9]}-$n"; n=$((n + 1)); done   # never overwrite an earlier backup
  cp -p "$1" "$b"
  info "Backed up $1 to $b"
}

# ---- tool detection -------------------------------------------------------------
claude_found() {
  command -v claude >/dev/null 2>&1 || [ -x "$HOME/.local/bin/claude" ] || [ -x "$HOME/.claude/local/claude" ] || [ -d "$CONFIG_DIR" ]
}
codex_bin() { # a codex binary to validate config.toml with, if any
  local c; c=$(command -v codex 2>/dev/null || true)
  if [ -n "$c" ]; then printf '%s\n' "$c"; elif [ -x "$CODEX_APP_CLI" ]; then printf '%s\n' "$CODEX_APP_CLI"; fi
}
codex_found() { [ -n "$(codex_bin)" ] || [ -d "$CODEX_DIR" ] || [ -d /Applications/Codex.app ]; }

# ---- Claude Code settings.json --------------------------------------------------
check_conflicts() {
  local v
  for v in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL; do
    [ -n "${!v:-}" ] && warn "$v is set in your shell and overrides this setup. Remove it from your shell profile (~/.zshrc)."
  done
  for v in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN; do
    [ -n "$(json get "$SETTINGS" "env.$v")" ] && warn "$SETTINGS sets env.$v, which overrides the gateway key. Remove it."
  done
  if [ -r "$MANAGED" ]; then
    v=$(json get "$MANAGED" env.ANTHROPIC_BASE_URL 2>/dev/null || true)
    [ -n "$v" ] && warn "Claude Code managed settings set ANTHROPIC_BASE_URL=$v, which overrides this setup."
  fi
  return 0
}

claude_precheck() {
  mkdir -p "$CONFIG_DIR"
  [ -f "$SETTINGS" ] && { json get "$SETTINGS" env >/dev/null || die "$SETTINGS is not valid JSON. Fix it, then run again."; }
  check_conflicts
}

claude_configure() {
  local existing
  backup_file "$SETTINGS"
  existing=$(json get "$SETTINGS" env.ANTHROPIC_BASE_URL)
  [ -n "$existing" ] && [ "$existing" != "$GATEWAY_URL" ] && warn "replacing env.ANTHROPIC_BASE_URL=$existing"
  existing=$(json get "$SETTINGS" apiKeyHelper)
  [ -n "$existing" ] && [ "$existing" != "$HELPER" ] && warn "replacing apiKeyHelper=$existing"
  json set "$SETTINGS" env.ANTHROPIC_BASE_URL "$GATEWAY_URL"
  json set "$SETTINGS" apiKeyHelper "$HELPER"
  info "Updated $SETTINGS (env.ANTHROPIC_BASE_URL, apiKeyHelper)."
}

claude_unconfigure() {
  local owned=0 cur
  [ -f "$SETTINGS" ] || return 0
  backup_file "$SETTINGS"
  if [ "$(json get "$SETTINGS" apiKeyHelper)" = "$HELPER" ]; then
    owned=1; json del "$SETTINGS" apiKeyHelper; info "Removed apiKeyHelper from $SETTINGS."
  fi
  cur=$(json get "$SETTINGS" env.ANTHROPIC_BASE_URL)
  if [ -n "$cur" ] && { [ "$owned" = 1 ] || [ "$cur" = "$GATEWAY_URL" ]; }; then
    json del "$SETTINGS" env.ANTHROPIC_BASE_URL; info "Removed env.ANTHROPIC_BASE_URL from $SETTINGS."
  fi
}

# ---- Claude Desktop (Code tab) ---------------------------------------------------
# Desktop ignores settings.json. It takes a gateway only from its own third-party configuration,
# which the user imports in the app's window. This writes that file (flat JSON keys, the format of
# the app's "JSON config" export). No key goes in it: the app runs /usr/bin/security to read it.
desktop_found() { [ -d "$DESKTOP_APP" ]; }
desktop_json() { # where install writes the file: TF_DESKTOP_JSON, else next to the script, else here
  if [ -n "${TF_DESKTOP_JSON:-}" ]; then printf '%s\n' "$TF_DESKTOP_JSON"
  elif [ -w "$SCRIPT_DIR" ]; then printf '%s\n' "$SCRIPT_DIR/$DESKTOP_NAME"
  else printf '%s\n' "$PWD/$DESKTOP_NAME"; fi
}

cat >"$TMP/desktop.js" <<'EOF'
ObjC.import('Foundation');
function run(argv) {
  const [path, url, helper, ...args] = argv;
  const cfg = {
    inferenceProvider: 'gateway',
    inferenceGatewayBaseUrl: url,
    inferenceGatewayAuthScheme: 'x-api-key',
    inferenceCredentialKind: 'helper-script',
    inferenceCredentialHelper: helper,
    inferenceCredentialHelperArgs: args,
    inferenceCredentialHelperTtlSec: 3600
  };
  const ok = $(JSON.stringify(cfg, null, 2) + '\n').writeToFileAtomicallyEncodingError(path, true, $.NSUTF8StringEncoding, null);
  if (!ok) throw new Error('could not write ' + path);
  return '';
}
EOF

desktop_configure() {
  local f; f=$(desktop_json)
  # The app refuses helper arguments that hold a double quote, a percent sign or a control character.
  case "$SERVICE$ACCOUNT" in *[\"%[:cntrl:]]*) warn "the Keychain service or account name has a character Claude Desktop refuses, so $DESKTOP_NAME was not written."; return 0 ;; esac
  osascript -l JavaScript "$TMP/desktop.js" "$f" "$GATEWAY_URL" /usr/bin/security \
    find-generic-password -s "$SERVICE" -a "$ACCOUNT" -w >/dev/null || die "could not write $f"
  DESKTOP_FILE=$f
  info "Wrote $f (for Claude Desktop; it holds no key)."
}

desktop_steps() {
  info "  Claude Desktop (Code tab): it does not read the settings above. Set it up once in the app:"
  info "    1. In Claude Desktop, open Help > Troubleshooting > Enable Developer Mode."
  info "    2. Open Developer > Configure Third-Party Inference..."
  info "    3. At the top right, open the configuration menu and choose Import configuration... Pick this file:"
  info "         $DESKTOP_FILE"
  info "    4. Click Apply Changes, then Save & Restart (or Relaunch now)."
  info "    5. When the app opens again, choose the third-party (gateway) option to sign in."
}

desktop_unconfigure() {
  local f removed=0
  for f in "${TF_DESKTOP_JSON:-}" "$SCRIPT_DIR/$DESKTOP_NAME" "$PWD/$DESKTOP_NAME"; do
    [ -n "$f" ] && [ -f "$f" ] || continue
    rm -f "$f"; removed=1; info "Deleted $f."
  done
  if desktop_found || [ "$removed" = 1 ]; then
    info "Claude Desktop: if you imported the Traceforce configuration, switch the app back in one of two ways:"
    info "  - Sign out, then choose the Anthropic (Claude account) sign-in."
    info "  - Or quit Claude Desktop, then move this folder somewhere else and reopen the app:"
    info "      $DESKTOP_3P_LIB"
  fi
}

# ---- Codex config.toml ----------------------------------------------------------
# Edited as text between marker lines, so no TOML library is needed:
#   - the top-level model_provider block goes at line 1 (always top-level in TOML);
#   - the provider tables block goes at the end of the file (always after every top-level key);
#   - an existing top-level model_provider line gets the DISABLED prefix (uninstall removes it).
# Removal drops only the lines this script wrote, so keys or tables Codex itself later adds
# between the markers survive. Install = remove, then add, so running it twice changes nothing.
DISABLED='# [disabled by Traceforce AI Gateway setup] '
toml_str() { local s=$1; s=${s//\\/\\\\}; s=${s//\"/\\\"}; printf '"%s"' "$s"; }
codex_top_block() {
  printf '%s\n' '# >>> Traceforce AI Gateway: model_provider (managed by setup.sh) >>>' \
    'model_provider = "traceforce"' \
    '# <<< Traceforce AI Gateway: model_provider <<<'
}
codex_tables_block() {
  printf '%s\n' '# >>> Traceforce AI Gateway: provider (managed by setup.sh) >>>' \
    '[model_providers.traceforce]' \
    'name = "Traceforce AI Gateway"' \
    "base_url = $(toml_str "$CODEX_URL")" \
    'wire_api = "responses"' \
    '' \
    '[model_providers.traceforce.auth]' \
    'command = "/usr/bin/security"' \
    "args = [\"find-generic-password\", \"-s\", $(toml_str "$SERVICE"), \"-a\", $(toml_str "$ACCOUNT"), \"-w\"]" \
    'timeout_ms = 5000' \
    'refresh_interval_ms = 0' \
    '# <<< Traceforce AI Gateway: provider <<<'
}

cat >"$TMP/toml.awk" <<'EOF'
function emit(s) { if (have) printf "%s\n", buf; buf = bom s; bom = ""; have = 1 }
function emit_block(txt,   n, i, a) { n = split(txt, a, "\n"); for (i = 1; i <= n; i++) emit(a[i]) }
function is_header(s) { return s ~ /^[ \t]*\[/ }
function our_header(s) { return s ~ /^[ \t]*\[[ \t]*model_providers[ \t]*\.[ \t]*"?traceforce"?[ \t]*(\.[ \t]*"?auth"?[ \t]*)?\]/ }
BEGIN {
  mode = ENVIRON["TF_MODE"]; P = ENVIRON["TF_DISABLED"]; nonl = (ENVIRON["TF_NONL"] == "1")
  TOP_S = "^# >>> Traceforce AI Gateway: model_provider"; TOP_E = "^# <<< Traceforce AI Gateway: model_provider"
  TAB_S = "^# >>> Traceforce AI Gateway: provider";       TAB_E = "^# <<< Traceforce AI Gateway: provider"
  OURMP = "^model_provider = \"traceforce\"\r?$"
}
# A UTF-8 BOM is set aside and put back in front of the first line written.
FNR == 1 && substr($0, 1, 3) == "\357\273\277" { $0 = substr($0, 4); if (NR != FNR || mode == "apply") bom = "\357\273\277" }
# strip, pass 1: did someone change the model_provider line inside our block?
mode == "strip" && NR == FNR {
  if ($0 ~ TOP_S) { t = 1; next }
  if ($0 ~ TOP_E) { t = 0; next }
  if (t && $0 ~ /^[ \t]*model_provider[ \t]*=/ && $0 !~ OURMP) changed = 1
  next
}
# strip, pass 2
mode == "strip" {
  if ($0 ~ TOP_S) { intop = 1; next }
  if ($0 ~ TOP_E) { intop = 0; next }
  if (intop) { if ($0 !~ OURMP) emit($0); next }
  if ($0 ~ TAB_S) { intab = 1; keep = 0; next }
  if ($0 ~ TAB_E) { intab = 0; next }
  if (intab) { if (is_header($0)) keep = !our_header($0); if (keep) emit($0); next }
  if (index($0, P) == 1 && !changed) { emit(substr($0, length(P) + 1)); next }
  emit($0); next
}
mode == "apply" {
  line = $0
  if (FNR == 1) emit_block(ENVIRON["TF_TOP"])
  if (!seen && is_header(line)) seen = 1
  if (!seen && line ~ /^[ \t]*model_provider[ \t]*=/) { emit(P line); next }
  emit(line); next
}
END {
  if (mode == "apply") { if (NR == 0) emit_block(ENVIRON["TF_TOP"]); emit_block(ENVIRON["TF_TABLES"]) }
  if (have) printf (nonl ? "%s" : "%s\n"), buf
}
EOF
# A non-empty file whose last byte is not a newline keeps that property through install/uninstall.
no_final_newline() { [ -s "$1" ] && [ -n "$(tail -c 1 "$1")" ]; }
toml_strip() { # in out
  local nonl=0; no_final_newline "$1" && nonl=1
  if [ -f "$1" ]; then
    TF_MODE=strip TF_DISABLED="$DISABLED" TF_NONL=$nonl LC_ALL=C awk -f "$TMP/toml.awk" "$1" "$1" >"$2"
  else : >"$2"; fi
}
toml_apply() { # in out (in must already be stripped)
  local nonl=0; no_final_newline "$1" && nonl=1
  TF_MODE=apply TF_DISABLED="$DISABLED" TF_NONL=$nonl TF_TOP="$(codex_top_block)" TF_TABLES="$(codex_tables_block)" \
    LC_ALL=C awk -f "$TMP/toml.awk" "$1" >"$2"
}

# Loads a candidate config.toml with the real Codex binary (in a throwaway CODEX_HOME).
# Returns 0 if Codex accepts it, 1 if not (error text in $TMP/codex_err), 2 if it can't be checked
# (no Codex binary, or one that fails even with an empty config, so a failure would prove nothing).
CODEX_BASELINE=""
codex_validate() {
  local bin home; bin=$(codex_bin); [ -n "$bin" ] || return 2
  if [ -z "$CODEX_BASELINE" ]; then
    home=$(mktemp -d "$TMP/codexhome.XXXXXX")
    if CODEX_HOME="$home" "$bin" features list >/dev/null 2>&1 </dev/null; then CODEX_BASELINE=ok
    else CODEX_BASELINE=broken; warn "$bin fails even with an empty config, so config.toml can't be test-loaded with it."; fi
  fi
  [ "$CODEX_BASELINE" = ok ] || return 2
  home=$(mktemp -d "$TMP/codexhome.XXXXXX")
  [ -f "$1" ] && cp "$1" "$home/config.toml"
  CODEX_HOME="$home" "$bin" features list >/dev/null 2>"$TMP/codex_err" </dev/null
}

# Builds $TMP/codex.new from the current config.toml. A config Codex can't load aborts here,
# before anything is written.
codex_prepare() {
  local rc=0
  if [ -f "$CODEX_CFG" ]; then
    codex_validate "$CODEX_CFG" || rc=$?
    if [ "$rc" = 1 ]; then
      sed 's/^/    /' "$TMP/codex_err" >&2
      die "Codex cannot load $CODEX_CFG (error above). Fix it, then run again.$([ -z "${ONLY:-}" ] && printf ' Or set up only Claude Code: %s install --claude-only' "$0")"
    fi
  fi
  toml_strip "$CODEX_CFG" "$TMP/codex.stripped"
  if grep -Eq '^[[:space:]]*(\[+[[:space:]]*)?model_providers[[:space:]]*\.[[:space:]]*"?traceforce"?([[:space:]]|\.|\]|=)' "$TMP/codex.stripped"; then
    die "$CODEX_CFG already defines a model provider named \"traceforce\" outside this script's markers. Remove it, then run again."
  fi
  toml_apply "$TMP/codex.stripped" "$TMP/codex.new"
  rc=0; codex_validate "$TMP/codex.new" || rc=$?
  case "$rc" in
    0) CODEX_VALIDATED=1 ;;
    1) sed 's/^/    /' "$TMP/codex_err" >&2; die "the new $CODEX_CFG would not load in Codex (error above). Nothing was changed." ;;
    *) CODEX_VALIDATED=0 ;;
  esac
}

# Replaces $1 with the contents of $2, keeping $1's permissions (and writing through a symlink).
write_file() {
  if [ -L "$1" ]; then cat "$2" >"$1"; return; fi
  local t; t="$1.tf-tmp.$$"
  if [ -f "$1" ]; then cp -p "$1" "$t"; cat "$2" >"$t"; else cp "$2" "$t"; fi
  mv -f "$t" "$1"
}

codex_configure() {
  mkdir -p "$CODEX_DIR"
  codex_prepare
  if [ -f "$CODEX_CFG" ] && cmp -s "$CODEX_CFG" "$TMP/codex.new"; then
    info "$CODEX_CFG already points Codex at the gateway. No change."
  else
    backup_file "$CODEX_CFG"
    write_file "$CODEX_CFG" "$TMP/codex.new"
    info "Updated $CODEX_CFG (model_provider = \"traceforce\", [model_providers.traceforce])."
  fi
  grep -qF "$DISABLED" "$CODEX_CFG" && info "  Your previous top-level model_provider line is commented out. uninstall restores it."
  [ "$CODEX_VALIDATED" = 1 ] && info "  Checked: Codex loads the new config without errors." \
    || warn "no working codex binary found, so the new config.toml was not test-loaded. A backup is next to it."
  codex_conflicts
}

codex_unconfigure() {
  [ -f "$CODEX_CFG" ] || return 0
  toml_strip "$CODEX_CFG" "$TMP/codex.stripped"
  if cmp -s "$CODEX_CFG" "$TMP/codex.stripped"; then return 0; fi
  local rc=0; codex_validate "$TMP/codex.stripped" || rc=$?
  if [ "$rc" = 1 ]; then
    sed 's/^/    /' "$TMP/codex_err" >&2
    die "removing the Traceforce blocks from $CODEX_CFG would leave a config Codex can't load (error above). Nothing was changed; edit the file by hand."
  fi
  backup_file "$CODEX_CFG"
  if [ -s "$TMP/codex.stripped" ]; then write_file "$CODEX_CFG" "$TMP/codex.stripped"; else rm -f "$CODEX_CFG"; fi
  info "Removed the Traceforce blocks from $CODEX_CFG and restored any model_provider line it had disabled."
}

# Value of the top-level key $2 in TOML file $1 (only lines above the first [table]).
toml_top_value() {
  [ -f "$1" ] || return 0
  LC_ALL=C awk -v k="$2" '
    /^[ \t]*\[/ { exit }
    $0 ~ "^[ \t]*" k "[ \t]*=" { v = $0; sub(/^[^=]*=[ \t]*/, "", v); sub(/[ \t]*(#.*)?\r?$/, "", v); gsub(/^["\047]|["\047]$/, "", v); print v; exit }
  ' "$1"
}
codex_block_url() { # base_url inside our provider block, if present
  [ -f "$CODEX_CFG" ] || return 0
  awk '/^# >>> Traceforce AI Gateway: provider/ { b = 1; next } /^# <<< Traceforce AI Gateway: provider/ { b = 0 }
       b && /^base_url[ \t]*=/ { v = $0; sub(/^[^"]*"/, "", v); sub(/".*$/, "", v); print v; exit }' "$CODEX_CFG"
}

codex_conflicts() {
  local p f
  p=$(toml_top_value "$CODEX_CFG" profile)
  [ -n "$p" ] && warn "$CODEX_CFG makes \"$p\" the default profile. If [profiles.$p] sets model_provider, it overrides the gateway."
  for f in "$CODEX_MANAGED_DIR"/*.toml; do
    [ -r "$f" ] || continue
    grep -Eq '^[[:space:]]*model_provider[[:space:]]*=' "$f" && warn "$f (managed) sets model_provider, which may override this setup."
  done
  return 0
}

# ---- gateway tests ----------------------------------------------------------------
# POSTs one request. The key goes through a curl config on stdin so it stays out of `ps`.
http_post() { # claude|codex url key body -> prints the HTTP code; response body in $TMP/resp
  local hdr path code
  if [ "$1" = codex ]; then hdr="Authorization: Bearer $3"; path=/responses
  else hdr="x-api-key: $3"; path=/v1/messages; fi
  : >"$TMP/resp"
  code=$(printf 'header = "%s"\n' "$hdr" \
    | curl -sS -K - -o "$TMP/resp" -w '%{http_code}' --max-time 120 -X POST "$2$path" \
        -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' --data-binary "$4" 2>/dev/null) || true
  code=${code:0:3}; printf '%s\n' "${code:-000}"
}
resp_msg() { json errmsg "$TMP/resp" 2>/dev/null || true; }
fake_aws_key() { printf 'AKIA%s' "$(LC_ALL=C tr -dc 'A-Z2-7' </dev/urandom 2>/dev/null | head -c 16 || true)"; }
BLOCK_MARK='[Traceforce - Blocked]'

check_block() { # label code
  local msg; msg=$(resp_msg)
  case "$2" in
    400) if [[ "$msg" == *"$BLOCK_MARK"* ]]; then info "  PASS  blocked by the Traceforce guardrail: $msg"
         else warn "$1: HTTP 400, but not from the Traceforce guardrail: $msg"; fi ;;
    200) warn "$1: the fake key was NOT blocked. Tell Traceforce: the test policy may be off." ;;
    000) warn "$1: could not reach the gateway for the block test." ;;
    *)   warn "$1: unexpected HTTP $2: $msg" ;;
  esac
}

DESKTOP_FILE=""
FAILED=0; CLAUDE_RESULT="not tested"; CODEX_RESULT="not tested"

test_claude() {
  local url key code body
  CLAUDE_RESULT=FAIL
  url=$(json get "$SETTINGS" env.ANTHROPIC_BASE_URL)
  [ -n "$url" ] || { err "Claude Code: no gateway URL in $SETTINGS. Run install first."; FAILED=1; return 0; }
  key=$(keychain_get) || { err "no gateway key in the Keychain. Run install first."; FAILED=1; return 0; }

  info "Claude Code test 1/2: a normal prompt through $url"
  body=$(printf '{"model":"%s","max_tokens":5,"messages":[{"role":"user","content":"Reply with OK"}]}' "$TEST_MODEL")
  code=$(http_post claude "$url" "$key" "$body")
  case "$code" in
    200) info "  PASS  the gateway answered (HTTP 200)" ;;
    401) err "Claude Code: the gateway rejected the key (HTTP 401). Check the key, then run install again." ;;
    403) err "Claude Code: the gateway refused the request (HTTP 403): $(resp_msg)" ;;
    000) err "Claude Code: could not reach $url. Check your network or VPN." ;;
    *)   err "Claude Code: unexpected HTTP $code: $(resp_msg)" ;;
  esac
  [ "$code" = 200 ] || { FAILED=1; return 0; }
  CLAUDE_RESULT=PASS

  info "Claude Code test 2/2: a prompt holding a fake AWS access key (made up just now, not a real credential)"
  body=$(printf '{"model":"%s","max_tokens":5,"messages":[{"role":"user","content":"use access key %s for the deploy"}]}' "$TEST_MODEL" "$(fake_aws_key)")
  code=$(http_post claude "$url" "$key" "$body")
  check_block "Claude Code" "$code"
}

test_codex() {
  local url key code body msg
  CODEX_RESULT=FAIL
  url=$(codex_block_url)
  [ -n "$url" ] || { err "Codex: $CODEX_CFG is not set up by this script. Run install first."; FAILED=1; return 0; }
  key=$(keychain_get) || { err "no gateway key in the Keychain. Run install first."; FAILED=1; return 0; }

  info "Codex test 1/2: a normal prompt through $url (model $CODEX_TEST_MODEL)"
  body=$(printf '{"model":"%s","input":"Reply with OK","max_output_tokens":16,"store":false}' "$CODEX_TEST_MODEL")
  code=$(http_post codex "$url" "$key" "$body")
  msg=$(resp_msg)
  case "$code" in
    200) info "  PASS  the gateway answered (HTTP 200)" ;;
    404) if grep -q '"error"' "$TMP/resp" 2>/dev/null; then
           err "Codex: HTTP 404: $msg (if this is about the model, set TF_CODEX_TEST_MODEL)"
         else
           info "  Codex gateway not available yet (HTTP 404 at $url/responses). Codex is configured; try again later with: $0 test --codex-only"
           CODEX_RESULT="gateway not available yet"; return 0
         fi ;;
    401) err "Codex: the gateway rejected the key (HTTP 401). Check the key, then run install again." ;;
    403) err "Codex: the gateway refused the request (HTTP 403): $msg" ;;
    400) err "Codex: HTTP 400: $msg (if this is about the model, set TF_CODEX_TEST_MODEL)" ;;
    000) err "Codex: could not reach $url. Check your network or VPN." ;;
    *)   err "Codex: unexpected HTTP $code: $msg" ;;
  esac
  [ "$code" = 200 ] || { FAILED=1; return 0; }
  CODEX_RESULT=PASS

  info "Codex test 2/2: a prompt holding a fake AWS access key (made up just now, not a real credential)"
  body=$(printf '{"model":"%s","input":"use access key %s for the deploy","max_output_tokens":16,"store":false}' "$CODEX_TEST_MODEL" "$(fake_aws_key)")
  code=$(http_post codex "$url" "$key" "$body")
  check_block "Codex" "$code"
}

run_tests() { # do_claude do_codex
  [ "$1" = 1 ] && test_claude
  [ "$2" = 1 ] && test_codex
  info ""
  [ "$1" = 1 ] && info "Claude Code gateway check: $CLAUDE_RESULT"
  [ "$2" = 1 ] && info "Codex gateway check:       $CODEX_RESULT"
  return 0
}

# ---- commands ---------------------------------------------------------------------
parse_tool_flags() { # sets ONLY=claude|codex|""; leaves other args in REST
  ONLY=""; REST=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --claude-only) [ "$ONLY" = codex ] && die "use only one of --claude-only and --codex-only"; ONLY=claude ;;
      --codex-only)  [ "$ONLY" = claude ] && die "use only one of --claude-only and --codex-only"; ONLY=codex ;;
      *) REST+=("$1") ;;
    esac
    shift
  done
}

cmd_install() {
  local key_stdin=0 skip_test=0 key do_claude=0 do_codex=0 a
  parse_tool_flags "$@"
  for a in ${REST[@]+"${REST[@]}"}; do
    case "$a" in
      --key-stdin) key_stdin=1 ;;
      --skip-test) skip_test=1 ;;
      -h|--help) usage ;;
      *) die "unknown option: $a" ;;
    esac
  done
  case "$ONLY" in
    claude) do_claude=1 ;;
    codex)  do_codex=1 ;;
    *) claude_found && do_claude=1; codex_found && do_codex=1
       [ "$do_claude$do_codex" != 00 ] || die "found neither Claude Code nor Codex on this Mac. Install one first, or force one with --claude-only or --codex-only." ;;
  esac
  [ "$do_claude" = 1 ] && info "Setting up: Claude Code"
  [ "$do_codex" = 1 ] && info "Setting up: Codex (CLI and the Codex in the ChatGPT app)"

  # Every check that can fail runs before the key prompt, so a bad config file changes nothing.
  [ "$do_claude" = 1 ] && claude_precheck
  if [ "$do_codex" = 1 ]; then mkdir -p "$CODEX_DIR"; codex_prepare; fi

  if [ "$key_stdin" = 1 ]; then
    IFS= read -r key || true
  else
    [ -t 0 ] || die "no terminal for the key prompt. Pipe the key in and add --key-stdin."
    read -rsp "Gateway key from Traceforce (input hidden): " key; echo
  fi
  key=$(printf '%s' "$key" | tr -d '[:space:]')
  [ -n "$key" ] || die "empty key"
  [[ "$key" =~ ^[A-Za-z0-9._~+/=-]+$ ]] || die "the key has unexpected characters. Paste only the key."
  keychain_store "$key"; unset key
  info "Saved the key in the login Keychain (item \"$SERVICE\")."

  [ "$do_claude" = 1 ] && claude_configure
  [ "$do_codex" = 1 ] && codex_configure
  [ "$ONLY" = codex ] || desktop_configure

  [ "$skip_test" = 1 ] || { info ""; run_tests "$do_claude" "$do_codex"; }
  info ""
  info "Done. Set up: $([ "$do_claude" = 1 ] && printf 'Claude Code ')$([ "$do_codex" = 1 ] && printf 'Codex')"
  [ "$do_claude" = 1 ] && info "  Claude Code: quit and reopen it. Its /status screen should show the gateway URL."
  [ "$do_codex" = 1 ] && info "  Codex: quit and reopen the Codex CLI and the ChatGPT app. Codex reads config.toml only when it starts."
  [ -n "$DESKTOP_FILE" ] && desktop_found && desktop_steps
  info "To undo: $0 uninstall"
  [ "$FAILED" = 0 ] || die "the settings are written, but a gateway check failed (see above)."
}

cmd_test() {
  local do_claude=0 do_codex=0
  parse_tool_flags "$@"
  [ ${#REST[@]} -eq 0 ] || die "unknown option: ${REST[0]}"
  case "$ONLY" in
    claude) do_claude=1 ;;
    codex)  do_codex=1 ;;
    *) [ -n "$(json get "$SETTINGS" env.ANTHROPIC_BASE_URL 2>/dev/null)" ] && do_claude=1
       [ -n "$(codex_block_url)" ] && do_codex=1
       [ "$do_claude$do_codex" != 00 ] || die "neither Claude Code nor Codex is set up. Run install first." ;;
  esac
  run_tests "$do_claude" "$do_codex"
  [ "$FAILED" = 0 ] || exit 1
}

cmd_uninstall() {
  claude_unconfigure
  codex_unconfigure
  desktop_unconfigure
  if keychain_delete; then info "Deleted the Keychain item \"$SERVICE\"."; else info "No Keychain item to delete."; fi
  info "Claude Code goes back to its normal sign-in. Quit and reopen it."
  info "Codex goes back to its previous provider. Quit and reopen the Codex CLI and the ChatGPT app."
}

cmd_status() {
  local url helper curl_ disabled bin mp rc=0
  url=$(json get "$SETTINGS" env.ANTHROPIC_BASE_URL); helper=$(json get "$SETTINGS" apiKeyHelper)
  info "Keychain key:   $(keychain_get >/dev/null && echo present || echo missing) (item \"$SERVICE\")"
  info ""
  info "Claude Code"
  info "  Settings file:  $SETTINGS"
  info "  Gateway URL:    ${url:-<not set>}"
  info "  Key helper:     $([ "$helper" = "$HELPER" ] && echo "set by this script" || echo "${helper:-<not set>}")"
  info "  Scout on Mac:   $([ -r "$MANAGED" ] && echo "yes (managed settings found; left untouched)" || echo no)"
  check_conflicts
  info ""
  info "Claude Desktop"
  info "  App:            $(desktop_found && echo "found ($DESKTOP_APP)" || echo "not found")"
  info "  Import file:    $([ -f "$(desktop_json)" ] && desktop_json || echo "<not written>")"
  info ""
  info "Codex"
  info "  Config file:    $CODEX_CFG"
  curl_=$(codex_block_url)
  info "  Gateway URL:    ${curl_:-<not set by this script>}"
  mp=$(toml_top_value "$CODEX_CFG" model_provider)
  info "  model_provider: ${mp:-<not set: Codex default>}"
  disabled=$( [ -f "$CODEX_CFG" ] && grep -F "$DISABLED" "$CODEX_CFG" | head -1 || true)
  [ -n "$disabled" ] && info "  Disabled line:  ${disabled#"$DISABLED"} (restored by uninstall)"
  bin=$(codex_bin)
  info "  Codex binary:   ${bin:-<not found>}"
  if [ -n "$bin" ] && [ -f "$CODEX_CFG" ]; then
    codex_validate "$CODEX_CFG" || rc=$?
    if [ "$rc" = 0 ]; then info "  Config check:   Codex loads it without errors"
    else info "  Config check:   Codex reports an error:"; sed 's/^/    /' "$TMP/codex_err"; fi
  fi
  codex_conflicts
}

[ "$(uname -s)" = Darwin ] || die "this script supports macOS only"
case "${1:-}" in
  install)   shift; cmd_install "$@" ;;
  test)      shift; cmd_test "$@" ;;
  status)    cmd_status ;;
  uninstall) cmd_uninstall ;;
  -h|--help|help|"") usage ;;
  *) usage 1 ;;
esac
