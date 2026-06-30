#!/usr/bin/env bash
# meld_run.sh — Send a T1 to monai and launch MELD in a detached screen
#
# Usage:
#   bash meld_run.sh /path/to/T1.nii.gz <subject_id>
#   bash meld_run.sh /path/to/sub-MRN12345_ses-01_T1w.nii.gz   # subject_id auto-derived
#
# Examples:
#   bash meld_run.sh ~/Downloads/Patient123_T1.nii.gz sub-MRN10999999
#   bash meld_run.sh /path/to/sub-MRN10999999_ses-01_T1w.nii.gz

set -euo pipefail

# ── Config ────────────────────────────────────────────────────────────────────
REMOTE_HOST="monai.abudhabi.nyu.edu"
REMOTE_USER="mri"
SSH_PORT="4410"
REMOTE_MELD="/home/mri/software/meld_graph"
REMOTE_DATA="/home/mri/Documents/MRI/CCAD/map18/meld_data"
REMOTE_FS="/home/mri/software/freesurfer"
REMOTE_PYTHON="/opt/miniconda3/envs/meld_graph/bin/python"
# ─────────────────────────────────────────────────────────────────────────────

T1_FILE="${1:-}"
SUBJECT_ID="${2:-}"

if [ -z "$T1_FILE" ]; then
    echo "Usage: bash meld_run.sh /path/to/T1.nii.gz [subject_id]"
    exit 1
fi

if [ ! -f "$T1_FILE" ]; then
    echo "ERROR: T1 file not found: $T1_FILE"
    exit 1
fi

# Derive subject ID from filename if not provided
if [ -z "$SUBJECT_ID" ]; then
    BASENAME=$(basename "$T1_FILE")
    if [[ "$BASENAME" =~ ^(sub-[A-Za-z0-9]+)_ ]]; then
        SUBJECT_ID="${BASH_REMATCH[1]}"
        echo "Derived subject ID: $SUBJECT_ID"
    else
        echo "ERROR: Could not derive subject ID from filename '${BASENAME}'."
        echo "       Please provide it explicitly: bash meld_run.sh T1.nii.gz sub-MYSUBJECTID"
        exit 1
    fi
fi

SSH="ssh -p ${SSH_PORT} ${REMOTE_USER}@${REMOTE_HOST}"
REMOTE_SUBJ="${REMOTE_DATA}/input/${SUBJECT_ID}/ses-01/anat"
SCREEN_NAME="meld_${SUBJECT_ID//[^A-Za-z0-9]/_}"

echo ""
echo "Subject  : $SUBJECT_ID"
echo "T1 file  : $T1_FILE"
echo "Screen   : $SCREEN_NAME"
echo "Remote   : ${REMOTE_USER}@${REMOTE_HOST}:${SSH_PORT}"
echo ""

# Step 1: Create BIDS directory structure on monai
echo "── Step 1: Creating remote BIDS structure..."
$SSH "mkdir -p ${REMOTE_SUBJ}"

# Step 2: Copy T1 (rename to BIDS if needed)
T1_BIDS_NAME="${SUBJECT_ID}_ses-01_T1w.nii.gz"
echo "── Step 2: Copying T1 → ${REMOTE_SUBJ}/${T1_BIDS_NAME}"
rsync -az --progress -e "ssh -p ${SSH_PORT}" \
    "$T1_FILE" \
    "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_SUBJ}/${T1_BIDS_NAME}"

# Step 3: Ensure meld_bids_config.json is present
echo "── Step 3: Ensuring meld_bids_config.json is on monai..."
rsync -az -e "ssh -p ${SSH_PORT}" \
    "$(dirname "$0")/../BIDS/rawdata/meld_bids_config.json" \
    "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DATA}/input/" 2>/dev/null \
|| $SSH "test -f ${REMOTE_DATA}/input/meld_bids_config.json" \
|| { echo "ERROR: meld_bids_config.json not found locally or on monai."; exit 1; }

# Step 4: Write subjects list and pipeline script on monai, launch screen
echo "── Step 4: Launching pipeline on monai in screen '${SCREEN_NAME}'..."
$SSH "
set -e
echo '${SUBJECT_ID}' > ${REMOTE_DATA}/input/subjects_list_${SUBJECT_ID}.txt

cat > /tmp/run_meld_${SUBJECT_ID}.sh << 'SCRIPT'
#!/bin/bash
export FREESURFER_HOME=${REMOTE_FS}
source \$FREESURFER_HOME/SetUpFreeSurfer.sh
export MELD_LICENSE=${REMOTE_MELD}/meld_license.txt
export PATH=/opt/miniconda3/envs/meld_graph/bin:\$PATH
cd ${REMOTE_MELD}
${REMOTE_PYTHON} scripts/new_patient_pipeline/new_pt_pipeline.py \
    -ids ${REMOTE_DATA}/input/subjects_list_${SUBJECT_ID}.txt \
    2>&1 | tee ${REMOTE_DATA}/meld_run_${SUBJECT_ID}.log
SCRIPT

chmod +x /tmp/run_meld_${SUBJECT_ID}.sh
screen -dmS ${SCREEN_NAME} bash /tmp/run_meld_${SUBJECT_ID}.sh
sleep 2
screen -ls | grep ${SCREEN_NAME}
"

echo ""
echo "✓ Pipeline launched. FreeSurfer recon-all takes ~4–5 hours."
echo ""
echo "Check progress:"
echo "  ssh -p ${SSH_PORT} ${REMOTE_USER}@${REMOTE_HOST} \"tail -20 ${REMOTE_DATA}/meld_run_${SUBJECT_ID}.log\""
echo ""
echo "Fetch results when done:"
echo "  bash $(dirname "$0")/meld_fetch.sh ${SUBJECT_ID}"
