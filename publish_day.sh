#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Usage:
#   ./publish_day.sh <PAPER_FOLDER_NAME> "<PAPER_TITLE>" [PATH_TO_APK] [APK_VERSION_CODE]
#
# Examples:
#   ./publish_day.sh Paper-one "Medical Laboratory Basics"
#   ./publish_day.sh Paper-two "Cosmetology & Hygiene" ./app-release.apk 2
# ==============================================================================

BASE_DIR="/home/steve/LE"
REPO="NjineS/le"
DIST_ROOT="${BASE_DIR}/dist"
MANIFEST_FILE="${BASE_DIR}/manifest.json"

FOLDER_NAME="${1:-}"
PAPER_TITLE="${2:-}"
APK_PATH="${3:-}"
APK_VERSION_CODE="${4:-}"

if [[ -z "$FOLDER_NAME" || -z "$PAPER_TITLE" ]]; then
  echo "Usage: $0 <PAPER_FOLDER_NAME> \"<PAPER_TITLE>\" [PATH_TO_APK] [APK_VERSION_CODE]"
  echo "Example: $0 Paper-one \"Medical Laboratory Basics\""
  exit 1
fi

# Check required CLI tools (python3 ships with built-in sqlite3 module, plus sqlite3 CLI)
for cmd in python3 sqlite3 zip gh git; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: '$cmd' is required but not installed."
    exit 1
  fi
done

PAPER_DIR="${BASE_DIR}/${FOLDER_NAME}"
PAPER_SQL="${PAPER_DIR}/Paper.sql"
PAPER_DB="${PAPER_DIR}/Paper.db"

if [[ ! -d "$PAPER_DIR" ]]; then
  echo "Error: Folder not found at $PAPER_DIR"
  exit 1
fi
if [[ ! -f "$PAPER_SQL" ]]; then
  echo "Error: Paper.sql not found at $PAPER_SQL"
  exit 1
fi

# 1. Compile Paper.sql into Paper.db & validate 50 questions + 50 exact images
echo "[1/5] Compiling $PAPER_SQL into $PAPER_DB and validating 50 images..."
rm -f "$PAPER_DB"
sqlite3 "$PAPER_DB" < "$PAPER_SQL"

META_OUTPUT=$(python3 - "$PAPER_DB" "$PAPER_DIR" << 'EOF'
import os, sqlite3, sys

db_path, paper_dir = sys.argv[1], sys.argv[2]
conn = sqlite3.connect(db_path)
cur = conn.cursor()

# Verify required tables exist
tables = {row[0] for row in cur.execute("SELECT name FROM sqlite_master WHERE type='table';")}
if "paper_meta" not in tables or "questions" not in tables:
    sys.exit("Validation Error: Paper.db must contain 'paper_meta' and 'questions' tables.")

meta = cur.execute("SELECT paper, paper_order FROM paper_meta LIMIT 1;").fetchone()
if not meta or not isinstance(meta[1], int) or meta[1] < 1:
    sys.exit("Validation Error: 'paper_order' in paper_meta must be a positive integer.")

paper_name, order = meta[0], meta[1]

rows = cur.execute("""
    SELECT id, lessonTitle, questionText, optionA, optionB, optionC, optionD,
           correctAnswerIndex, trainingNotes, imageFileName
    FROM questions
    ORDER BY id ASC;
""").fetchall()

if len(rows) != 50:
    sys.exit(f"Validation Error: Expected 50 questions, found {len(rows)}.")

expected_files = set()
for idx, row in enumerate(rows, start=1):
    q_id, lesson, q_text, opt_a, opt_b, opt_c, opt_d, ans_idx, notes, img_name = row
    if q_id != idx:
        sys.exit(f"Validation Error: Expected sequential id {idx}, found {q_id}.")
    if ans_idx not in (0, 1, 2, 3):
        sys.exit(f"Validation Error: Question {q_id} has invalid correctAnswerIndex '{ans_idx}'.")
    if not img_name:
        sys.exit(f"Validation Error: Question {q_id} is missing 'imageFileName'.")
    if img_name in expected_files:
        sys.exit(f"Validation Error: Duplicate imageFileName '{img_name}' in question {q_id}.")
    expected_files.add(img_name)

    full_img_path = os.path.join(paper_dir, img_name)
    if not os.path.isfile(full_img_path):
        sys.exit(f"Validation Error: Referenced image '{img_name}' (from Q{q_id}) not found in {paper_dir}.")

# Ensure no unreferenced extra files exist in the folder
ignored_files = {"Paper.sql", "Paper.db"}
actual_files = {
    f for f in os.listdir(paper_dir)
    if os.path.isfile(os.path.join(paper_dir, f))
    and not f.startswith(".")
    and f not in ignored_files
}

extra_files = actual_files - expected_files
if extra_files:
    sys.exit(f"Validation Error: Unreferenced extra files in {paper_dir}: {sorted(extra_files)}")

conn.close()
print(f"Success: Verified 50 SQLite rows and 50 exact matching images for order #{order}.", file=sys.stderr)
print(f"{order}|{paper_name}")
EOF
)

ORDER_NUM="${META_OUTPUT%%|*}"
PAPER_KEY="${META_OUTPUT#*|}"

DAY_PAD=$(printf "%03d" "$ORDER_NUM")
DAY_TAG="day_${DAY_PAD}"
ZIP_NAME="${DAY_TAG}.zip"
ZIP_PATH="${DIST_ROOT}/${ZIP_NAME}"

mkdir -p "$DIST_ROOT"

# 2. Create Store-mode (0% compression) ZIP archive with Paper.db + all 50 images
echo "[2/5] Creating uncompressed archive $ZIP_PATH..."
rm -f "$ZIP_PATH"
(
  cd "$PAPER_DIR"
  shopt -s nullglob
  IMG_FILES=(*.jpeg *.jpg *.png *.webp)
  zip -0 "$ZIP_PATH" Paper.db "${IMG_FILES[@]}"
)

# 3. Upload to GitHub Releases via gh CLI
echo "[3/5] Publishing GitHub Release '$DAY_TAG' to $REPO..."
RELEASE_ASSETS=("$ZIP_PATH")
if [[ -n "$APK_PATH" ]]; then
  if [[ ! -f "$APK_PATH" ]]; then
    echo "Error: APK file not found at $APK_PATH"
    exit 1
  fi
  RELEASE_ASSETS+=("$APK_PATH")
fi

if gh release view "$DAY_TAG" --repo "$REPO" >/dev/null 2>&1; then
  echo "Release $DAY_TAG already exists; uploading/overwriting assets..."
  gh release upload "$DAY_TAG" "${RELEASE_ASSETS[@]}" --clobber --repo "$REPO"
else
  gh release create "$DAY_TAG" "${RELEASE_ASSETS[@]}" \
    --repo "$REPO" \
    --title "Day ${DAY_PAD} (${FOLDER_NAME}): ${PAPER_TITLE}" \
    --notes "Uncompressed SQLite exam bundle (${ZIP_NAME}) with 50 visuals."
fi

ARCHIVE_URL="https://github.com{REPO}/releases/download/${DAY_TAG}/${ZIP_NAME}"
APK_URL=""
if [[ -n "$APK_PATH" ]]; then
  APK_BASENAME=$(basename "$APK_PATH")
  APK_URL="https://github.com{REPO}/releases/download/${DAY_TAG}/${APK_BASENAME}"
fi

# 4. Update manifest.json cumulatively
echo "[4/5] Updating $MANIFEST_FILE..."
python3 - "$MANIFEST_FILE" "$PAPER_DB" "$DAY_TAG" "$FOLDER_NAME" "$PAPER_TITLE" "$ARCHIVE_URL" "$ZIP_PATH" "$APK_URL" "$APK_VERSION_CODE" << 'EOF'
import json, os, sqlite3, sys
from datetime import datetime, timezone

(manifest_path, db_path, day_tag, folder_name, title,
 archive_url, zip_path, apk_url, apk_ver) = sys.argv[1:10]

conn = sqlite3.connect(db_path)
cur = conn.cursor()
paper_name, order_num = cur.execute("SELECT paper, paper_order FROM paper_meta LIMIT 1;").fetchone()
q_count = cur.execute("SELECT COUNT(*) FROM questions;").fetchone()[0]
conn.close()

if os.path.isfile(manifest_path):
    with open(manifest_path, "r", encoding="utf-8") as f:
        manifest = json.load(f)
else:
    manifest = {
        "latestApkVersionCode": 1,
        "latestApkUrl": "",
        "studentPasscode": "4829",
        "updatedAt": "",
        "papers": []
    }

if apk_url:
    manifest["latestApkUrl"] = apk_url
if apk_ver:
    manifest["latestApkVersionCode"] = int(apk_ver)

size_mb = round(os.path.getsize(zip_path) / (1024 * 1024), 2)

entry = {
    "paperId": day_tag,
    "paper": paper_name or folder_name,
    "order": order_num,
    "title": title,
    "questionCount": q_count,
    "archiveUrl": archive_url,
    "archiveSizeMb": size_mb
}

papers = [p for p in manifest.get("papers", []) if p.get("paperId") != day_tag]
papers.append(entry)
papers.sort(key=lambda x: x.get("order", 0))

manifest["papers"] = papers
manifest["updatedAt"] = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")

print(f"Updated manifest.json (Total cumulative papers: {len(papers)}).")
EOF

# 5. Commit and push manifest.json to main
echo "[5/5] Committing and pushing $MANIFEST_FILE to GitHub..."
cd "$BASE_DIR"
git add "$MANIFEST_FILE"
git commit -m "Publish ${DAY_TAG} (${FOLDER_NAME}): ${PAPER_TITLE}"
git push origin main

echo "Done! ${DAY_TAG} is live at: ${ARCHIVE_URL}"
