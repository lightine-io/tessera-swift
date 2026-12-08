#!/usr/bin/env bash
# Public-API guard for the Swift products: TesseraUI (default) and Tessera (the hand-written Swift layer).
#
# Tessera (TES-346) has its own baseline, api/Tessera.baseline.json: the Swift layer's own declarations
# (what it re-exports from the TesseraCore binary is not in the dump). It builds against the
# Kotlin API that the published release does not have yet, so until a release carries it, run both
# modes with the local framework: TESSERA_LOCAL_XCFRAMEWORK=1 ./scripts/check-public-api.sh Tessera
#

# TesseraUI's public surface FREEZES at the 0.5.0 tag under ADR-007. This guard makes any change to that
# surface — additions, removals, or signature changes — a deliberate, reviewed act: it dumps the module's
# current API with swift-api-digester and diffs it against the committed baseline. A full-dump diff (rather
# than swift-api-digester's -diagnose-sdk breakage report) is used on purpose: -diagnose-sdk reports only
# BREAKING changes and silently ignores additions, but a frozen surface must catch an accidental new public
# symbol too. Any difference fails CI.
#
#   ./scripts/check-public-api.sh                       # TesseraUI: verify current API == baseline (CI mode)
#   ./scripts/check-public-api.sh --update              # TesseraUI: regenerate the baseline after an intentional change
#   ./scripts/check-public-api.sh Tessera               # Tessera: verify
#   ./scripts/check-public-api.sh Tessera --update      # Tessera: regenerate
#   ./scripts/check-public-api.sh TesseraUI Tessera     # both modules from ONE clean build (CI mode);
#                                                       # with --update it regenerates both baselines
#
# Regenerating the baseline is how you ACCEPT a surface change; the diff in review shows exactly what moved.
set -euo pipefail

MODULES=()
UPDATE=0
for arg in "$@"; do
  case "$arg" in
    --update) UPDATE=1 ;;
    TesseraUI|Tessera) MODULES+=("$arg") ;;
    *) echo "ERROR: unknown argument '$arg' (modules: TesseraUI, Tessera; flag: --update)" >&2; exit 2 ;;
  esac
done
[[ ${#MODULES[@]} -gt 0 ]] || MODULES=(TesseraUI)
# One build serves every module: TesseraUI depends on Tessera, so building the TesseraUI scheme also
# puts the Tessera module in the same products folder. Tessera alone builds its own scheme.
SCHEME="Tessera"
for m in "${MODULES[@]}"; do [[ "$m" != "TesseraUI" ]] || SCHEME="TesseraUI"; done
TARGET_TRIPLE="arm64-apple-ios15.0-simulator"       # matches Package.swift .iOS(.v15)
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_SUFFIX=""
[[ "$SCHEME" == "TesseraUI" ]] || DERIVED_SUFFIX="-$SCHEME"
DDP="${API_GUARD_DERIVED_DATA:-$REPO_ROOT/.build-apiguard$DERIVED_SUFFIX}"
PRODUCTS="$DDP/Build/Products/Debug-iphonesimulator"

# Strip the machine-specific -I/-F search paths swift-api-digester echoes into the dump, so the baseline is
# portable across machines/CI. The paths appear as JSON string values (with escaped slashes) containing
# "Debug-iphonesimulator"; replace each such quoted value wholesale. The API structure carries no paths.
# Two machine/run-specific tokens the digester echoes into the dump's tool-args tail: the -I/-F products
# search paths, and the -o temp output filename (a fresh mktemp name each run). Neutralize both.
#
# Hardened at the 0.5.0 release gate (TES-82): the original sed pass left two other toolchain-varying
# artifacts in the dump, which broke baseline portability the first time the local Xcode and the CI
# runner's Xcode diverged (26.6 local vs 26.3 CI):
#   1. tool_arguments — embeds the absolute SDK path and -sdk-version build id of whichever Xcode ran
#      the digester. Dropped wholesale: invocation echo, not API surface.
#   2. Suppressible conformances (Copyable / Escapable / BitwiseCopyable) — whether the digester EMITS
#      them varies by Swift toolchain version. Dropped from conformance lists. Deliberate trade-off:
#      the guard no longer catches a real `~Copyable`/`~Escapable` surface change — rare enough to
#      accept for a portable baseline, and a change that drastic surfaces in review regardless.
# JSON-aware (python3, present on macOS + the runners) so the scrub survives formatting differences.
normalize() {
  python3 - "$1" <<'PY'
import json, sys

SUPPRESSIBLE = {"Copyable", "Escapable", "BitwiseCopyable"}
# Compiler-internal attributes whose EMISSION varies by digester version (e.g. @_semantics
# surfacing as "Semantics" on newer toolchains). Not API surface; dropped for portability.
INTERNAL_ATTRS = {"Semantics"}

def scrub(node):
    if isinstance(node, dict):
        node.pop("tool_arguments", None)
        conformances = node.get("conformances")
        if isinstance(conformances, list):
            kept = [
                c for c in conformances
                if not (isinstance(c, dict) and c.get("printedName") in SUPPRESSIBLE)
            ]
            # Emission ORDER also varies by digester version; the set is the contract, not the order.
            node["conformances"] = sorted(kept, key=lambda c: json.dumps(c, sort_keys=True))
        attrs = node.get("declAttributes")
        if isinstance(attrs, list):
            node["declAttributes"] = sorted(a for a in attrs if a not in INTERNAL_ATTRS)
        for value in node.values():
            scrub(value)
    elif isinstance(node, list):
        for value in node:
            scrub(value)

with open(sys.argv[1]) as f:
    data = json.load(f)
scrub(data)
json.dump(data, sys.stdout, indent=1, sort_keys=True)
sys.stdout.write("\n")
PY
}

echo "==> Building $SCHEME for iOS Simulator (clean, into $DDP)"
rm -rf "$DDP"
xcodebuild build \
  -scheme "$SCHEME" \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DDP" \
  -skipPackagePluginValidation \
  -quiet

SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
FAILED=0
for MODULE in "${MODULES[@]}"; do
  BASELINE="$REPO_ROOT/api/$MODULE.baseline.json"
  CURRENT="$(mktemp -t "$MODULE.current.XXXXXX.json")"
  echo "==> Dumping $MODULE public API"
  xcrun --sdk iphonesimulator swift-api-digester -dump-sdk \
    -module "$MODULE" \
    -o "$CURRENT" \
    -I "$PRODUCTS" -F "$PRODUCTS" -F "$PRODUCTS/PackageFrameworks" \
    -target "$TARGET_TRIPLE" -sdk "$SDK" \
    -avoid-location \
    -abort-on-module-fail

  if [[ $UPDATE -eq 1 ]]; then
    normalize "$CURRENT" > "$BASELINE"
    echo "==> Baseline regenerated: $BASELINE"
    continue
  fi

  if [[ ! -f "$BASELINE" ]]; then
    echo "ERROR: no baseline at $BASELINE. Create it with: $0 $MODULE --update" >&2
    exit 1
  fi

  DIFF_FILE="${TMPDIR:-/tmp}/$MODULE-api.diff"
  if diff -u <(normalize "$BASELINE") <(normalize "$CURRENT") > "$DIFF_FILE"; then
    echo "==> OK: $MODULE public API matches the baseline."
  else
    echo "ERROR: $MODULE public API differs from the baseline (TesseraUI: frozen under ADR-007)." >&2
    echo "       If the change is intentional, review the diff and run: $0 $MODULE --update" >&2
    echo "----------------------------------------------------------------------" >&2
    cat "$DIFF_FILE" >&2
    FAILED=1
  fi
done
exit $FAILED
