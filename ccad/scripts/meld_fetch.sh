#!/usr/bin/env bash
# meld_fetch.sh — Check if MELD report is ready for a subject and pull it to Box
#
# Usage:
#   bash meld_fetch.sh <subject_id>
#
# Example:
#   bash meld_fetch.sh sub-MRN10999999

set -euo pipefail

# ── Config ────────────────────────────────────────────────────────────────────
REMOTE_HOST="monai.abudhabi.nyu.edu"
REMOTE_USER="mri"
SSH_PORT="4410"
REMOTE_DATA="/home/mri/Documents/MRI/CCAD/map18/meld_data"
LOCAL_DEST="/Users/pw1246/Library/CloudStorage/Box-Box/projects/CCAD/epilepsy/BIDSepi/derivatives/meld_graph/predictions_reports"
LOCAL_REPORT_DEST="/Users/pw1246/Library/CloudStorage/Box-Box/projects/CCAD/epilepsy/BIDSepi/derivatives/report"
# ─────────────────────────────────────────────────────────────────────────────

SUBJECT_ID="${1:-}"

if [ -z "$SUBJECT_ID" ]; then
    echo "Usage: bash meld_fetch.sh <subject_id>"
    echo "Example: bash meld_fetch.sh sub-MRN10999999"
    exit 1
fi

SSH="ssh -p ${SSH_PORT} ${REMOTE_USER}@${REMOTE_HOST}"
REMOTE_REPORT="${REMOTE_DATA}/output/predictions_reports/${SUBJECT_ID}"

echo ""
echo "Subject : $SUBJECT_ID"
echo ""

# Check if report PDF exists on monai
PDF_EXISTS=$($SSH "find ${REMOTE_REPORT}/reports -name '*.pdf' 2>/dev/null | wc -l" 2>/dev/null || echo "0")

if [ "$PDF_EXISTS" -eq 0 ]; then
    # Check if pipeline is still running
    SCREEN_NAME="meld_${SUBJECT_ID//[^A-Za-z0-9]/_}"
    RUNNING=$($SSH "screen -ls 2>/dev/null | grep -c ${SCREEN_NAME} || true")
    LOG_TAIL=$($SSH "tail -3 ${REMOTE_DATA}/meld_run_${SUBJECT_ID}.log 2>/dev/null || echo '(no log yet)'")

    echo "Not ready yet — no PDF report found on monai."
    echo ""
    if [ "$RUNNING" -gt 0 ]; then
        echo "Pipeline is still running (screen '${SCREEN_NAME}' is alive)."
    else
        echo "Screen is not running — pipeline may have finished or errored."
    fi
    echo ""
    echo "Last log lines:"
    echo "$LOG_TAIL"
    exit 0
fi

# Report exists — fetch it
echo "Report found! Fetching to:"
echo "  ${LOCAL_DEST}/${SUBJECT_ID}/"
echo ""

mkdir -p "${LOCAL_DEST}"

rsync -avz --progress -e "ssh -p ${SSH_PORT}" \
    "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_REPORT}/" \
    "${LOCAL_DEST}/${SUBJECT_ID}/"

echo ""
echo "✓ Done. Report saved to:"
echo "  ${LOCAL_DEST}/${SUBJECT_ID}/reports/"

# Copy PDF and prediction NIfTI to derivatives/report/sub-*/
REPORT_DIR="${LOCAL_REPORT_DEST}/${SUBJECT_ID}"
mkdir -p "${REPORT_DIR}/nifti"

SRC_PDF="${LOCAL_DEST}/${SUBJECT_ID}/reports/${SUBJECT_ID}_report.pdf"
SRC_NII="${LOCAL_DEST}/${SUBJECT_ID}/predictions/${SUBJECT_ID}_prediction.nii.gz"

if [ -f "$SRC_PDF" ]; then
    cp "$SRC_PDF" "${REPORT_DIR}/MELD_report_${SUBJECT_ID}.pdf"
    echo "  PDF  → ${REPORT_DIR}/MELD_report_${SUBJECT_ID}.pdf"
fi

if [ -f "$SRC_NII" ]; then
    cp "$SRC_NII" "${REPORT_DIR}/nifti/${SUBJECT_ID}_ses-01_space-T1w_desc-MELD_prediction.nii.gz"
    echo "  NIfTI→ ${REPORT_DIR}/nifti/${SUBJECT_ID}_ses-01_space-T1w_desc-MELD_prediction.nii.gz"
fi

# Show what was detected
CSV="${LOCAL_DEST}/${SUBJECT_ID}/reports/info_clusters_${SUBJECT_ID}.csv"
if [ -f "$CSV" ]; then
    CLUSTERS=$(wc -l < "$CSV")
    if [ "$CLUSTERS" -gt 1 ]; then
        echo ""
        echo "⚠ MELD detected cluster(s) — review the PDF report."
        cat "$CSV"
    else
        echo ""
        echo "No clusters detected (negative result)."
    fi
fi
