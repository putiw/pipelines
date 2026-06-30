#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
Usage:
  ./refresh_xnat_resource_from_catalog.sh /path/to/<resource>_catalog.xml

Example:
  ./refresh_xnat_resource_from_catalog.sh \
    /Volumes/CTP-XNAT/xnat-main/xnat-data/archive/bi_MRI_QualityControl_2026/arc001/Subject_0037_ses_01/RESOURCES/rawdata/rawdata_catalog.xml

Also supports project-level resources:
  ./refresh_xnat_resource_from_catalog.sh \
    /Volumes/CTP-XNAT/xnat-main/xnat-data/archive/bi_MRI_QualityControl_2026/resources/configs/configs_catalog.xml
EOF
}

if [[ $# -ne 1 ]]; then
  usage
  exit 2
fi

CATALOG="$1"
XNAT_HOST="${XNAT_HOST:-https://xnat.abudhabi.nyu.edu}"
XNAT_ALIAS="${XNAT_ALIAS:-fc94cb97-4dbc-4522-b98b-6231768a40e2}"
XNAT_SECRET="${XNAT_SECRET:-6OBXoYGhUEWgcz0I4CJprfTlwEGJSxkhbTdN6nLzLotC3uwv1v2qa35RkI1WSrI9}"

if [[ ! -f "$CATALOG" ]]; then
  printf "ERROR: catalog file not found: %s\n" "$CATALOG" >&2
  exit 1
fi

ABS_CATALOG="$(python3 - "$CATALOG" <<'PY'
import sys
from pathlib import Path

print(Path(sys.argv[1]).expanduser().resolve())
PY
)"

RESOURCE_DIR="$(dirname "$ABS_CATALOG")"
RESOURCE_LABEL="$(basename "$RESOURCE_DIR")"
CATALOG_NAME="$(basename "$ABS_CATALOG")"
EXPECTED_CATALOG="${RESOURCE_LABEL}_catalog.xml"

if [[ "$CATALOG_NAME" != "$EXPECTED_CATALOG" ]]; then
  printf "ERROR: catalog filename does not match resource directory.\n" >&2
  printf "  catalog:  %s\n" "$CATALOG_NAME" >&2
  printf "  expected: %s\n" "$EXPECTED_CATALOG" >&2
  exit 1
fi

PARSED="$(
  python3 - "$ABS_CATALOG" <<'PY'
import sys
from pathlib import Path

catalog = Path(sys.argv[1])
parts = catalog.parts
try:
    archive_i = parts.index("archive")
except ValueError as exc:
    raise SystemExit(f"ERROR: path must contain /archive/<project>/...: {exc}")

project = parts[archive_i + 1]

if len(parts) > archive_i + 4 and parts[archive_i + 2] == "resources":
    scope = "project"
    arc = ""
    session_label = ""
    resource_label = parts[archive_i + 3]
elif "RESOURCES" in parts[archive_i:]:
    resources_i = parts.index("RESOURCES", archive_i)
    if resources_i + 2 >= len(parts):
        raise SystemExit("ERROR: catalog path is not inside a session resource directory.")
    if resources_i < archive_i + 3:
        raise SystemExit("ERROR: could not infer project/session from archive path.")
    scope = "experiment"
    arc = parts[archive_i + 2]
    session_label = parts[archive_i + 3]
    resource_label = parts[resources_i + 1]
else:
    raise SystemExit(
        "ERROR: path must match either "
        "/archive/<project>/arc001/<session>/RESOURCES/<resource>/<resource>_catalog.xml "
        "or /archive/<project>/resources/<resource>/<resource>_catalog.xml"
    )

print(scope)
print(project)
print(arc)
print(session_label)
print(resource_label)
PY
)"

SCOPE="$(printf "%s\n" "$PARSED" | sed -n '1p')"
PROJECT="$(printf "%s\n" "$PARSED" | sed -n '2p')"
ARC="$(printf "%s\n" "$PARSED" | sed -n '3p')"
SESSION_LABEL="$(printf "%s\n" "$PARSED" | sed -n '4p')"
RESOURCE_LABEL_FROM_PATH="$(printf "%s\n" "$PARSED" | sed -n '5p')"

if [[ "$RESOURCE_LABEL_FROM_PATH" != "$RESOURCE_LABEL" ]]; then
  printf "ERROR: inconsistent resource label parsing.\n" >&2
  exit 1
fi

NETRC_FILE="$(mktemp)"
TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -f "$NETRC_FILE"
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT
chmod 600 "$NETRC_FILE"

NETRC_HOST="$(python3 - "$XNAT_HOST" <<'PY'
import sys
from urllib.parse import urlparse

host = urlparse(sys.argv[1]).hostname
if not host:
    raise SystemExit(f"Could not parse host from {sys.argv[1]!r}")
print(host)
PY
)"

printf "machine %s login %s password %s\n" "$NETRC_HOST" "$XNAT_ALIAS" "$XNAT_SECRET" > "$NETRC_FILE"

curl_xnat() {
  curl -fsS --netrc-file "$NETRC_FILE" "$@"
}

fetch_json_to_file() {
  local url="$1"
  local label="$2"
  local output_file="$3"
  : > "$output_file"
  if ! curl_xnat "$url" > "$output_file"; then
    printf "ERROR: XNAT request failed while fetching %s.\n" "$label" >&2
    exit 1
  fi
  if ! python3 - "$output_file" "$label" <<'PY'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
label = sys.argv[2]
text = path.read_text(errors="replace")
try:
    json.loads(text)
except json.JSONDecodeError:
    preview = text[:800].replace("\n", "\\n")
    print(f"ERROR: XNAT returned non-JSON while fetching {label}.", file=sys.stderr)
    print(f"Response preview: {preview}", file=sys.stderr)
    raise SystemExit(1)
PY
  then
    exit 1
  fi
}

printf "Catalog:       %s\n" "$ABS_CATALOG"
printf "Scope:         %s\n" "$SCOPE"
printf "Project:       %s\n" "$PROJECT"
if [[ "$SCOPE" == "experiment" ]]; then
  printf "Archive:       %s\n" "$ARC"
  printf "Session label: %s\n" "$SESSION_LABEL"
fi
printf "Resource:      %s\n" "$RESOURCE_LABEL"

if [[ "$SCOPE" == "experiment" ]]; then
  EXPERIMENTS_JSON="$TMP_DIR/experiments.json"
  fetch_json_to_file "$XNAT_HOST/data/archive/projects/$PROJECT/experiments?format=json" "project experiments" "$EXPERIMENTS_JSON"

  EXP_ID="$(
    python3 - "$EXPERIMENTS_JSON" "$SESSION_LABEL" <<'PY'
import json
import sys
from pathlib import Path

data_path = Path(sys.argv[1])
session_label = sys.argv[2]
data = json.loads(data_path.read_text())
matches = [
    r for r in data.get("ResultSet", {}).get("Result", [])
    if r.get("label") == session_label or r.get("xnat:mrSessionData/label") == session_label
]
if len(matches) != 1:
    print(f"ERROR: expected exactly 1 experiment match for {session_label!r}, found {len(matches)}.", file=sys.stderr)
    raise SystemExit(1)
print(matches[0].get("ID") or matches[0].get("xnat:mrSessionData/ID"))
PY
  )"

  if [[ -z "$EXP_ID" || "$EXP_ID" == "None" ]]; then
    printf "ERROR: could not determine experiment ID.\n" >&2
    exit 1
  fi

  printf "Experiment ID: %s\n" "$EXP_ID"
  RESOURCE_LIST_URL="$XNAT_HOST/data/experiments/$EXP_ID/resources?format=json"
  RESOURCE_URI="/archive/projects/$PROJECT/experiments/$EXP_ID/resources/$RESOURCE_LABEL"
else
  EXP_ID=""
  RESOURCE_LIST_URL="$XNAT_HOST/data/projects/$PROJECT/resources?format=json"
  RESOURCE_URI="/archive/projects/$PROJECT/resources/$RESOURCE_LABEL"
fi

RESOURCES_JSON="$TMP_DIR/resources.json"
fetch_json_to_file "$RESOURCE_LIST_URL" "$SCOPE resources" "$RESOURCES_JSON"

RESOURCE_EXISTS="$(
  python3 - "$RESOURCES_JSON" "$RESOURCE_LABEL" <<'PY'
import json
import sys
from pathlib import Path

data_path = Path(sys.argv[1])
label = sys.argv[2]
data = json.loads(data_path.read_text())
for r in data.get("ResultSet", {}).get("Result", []):
    if r.get("label") == label:
        print("yes")
        break
else:
    print("no")
PY
)"

if [[ "$RESOURCE_EXISTS" != "yes" ]]; then
  if [[ "$SCOPE" == "experiment" ]]; then
    printf "ERROR: resource %s is not registered in XNAT for %s.\n" "$RESOURCE_LABEL" "$EXP_ID" >&2
  else
    printf "ERROR: resource %s is not registered in XNAT for project %s.\n" "$RESOURCE_LABEL" "$PROJECT" >&2
  fi
  printf "Register it first, then rerun this refresh script.\n" >&2
  exit 1
fi

ENTRY_COUNT="$(grep -c '<cat:entry ' "$ABS_CATALOG" || true)"
FILE_COUNT="$(find "$RESOURCE_DIR" -type f ! -name "$EXPECTED_CATALOG" ! -name '.DS_Store' | wc -l | tr -d ' ')"
printf "Catalog entries: %s\n" "$ENTRY_COUNT"
printf "Resource files:   %s\n" "$FILE_COUNT"

if [[ "$ENTRY_COUNT" != "$FILE_COUNT" ]]; then
  printf "WARNING: catalog entry count does not match resource file count.\n" >&2
  printf "Continuing with populateStats,append so XNAT can append missing files.\n" >&2
fi

printf "Refreshing:     %s\n" "$RESOURCE_URI"
curl_xnat -X POST "$XNAT_HOST/data/services/refresh/catalog?options=populateStats,append&resource=$RESOURCE_URI" >/dev/null

REFRESHED_RESOURCES_JSON="$TMP_DIR/refreshed_resources.json"
fetch_json_to_file "$RESOURCE_LIST_URL" "refreshed $SCOPE resources" "$REFRESHED_RESOURCES_JSON"

python3 - "$REFRESHED_RESOURCES_JSON" "$RESOURCE_LABEL" <<'PY'
import json
import sys
from pathlib import Path

data_path = Path(sys.argv[1])
label = sys.argv[2]
data = json.loads(data_path.read_text())
for r in data.get("ResultSet", {}).get("Result", []):
    if r.get("label") == label:
        print(f"Done: {r.get('label')} file_count={r.get('file_count')} file_size={r.get('file_size')}")
        break
else:
    raise SystemExit(f"ERROR: resource {label!r} was not found after refresh.")
PY
