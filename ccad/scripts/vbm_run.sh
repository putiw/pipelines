#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: bash vbm_run.sh path/to/t1w.nii.gz" >&2
  exit 2
fi

INPUT="$1"
if [[ ! -f "$INPUT" ]]; then
  echo "Input T1w file not found: $INPUT" >&2
  exit 2
fi

INPUT_ABS="$(cd "$(dirname "$INPUT")" && pwd)/$(basename "$INPUT")"
INPUT_NAME="$(basename "$INPUT_ABS")"

if [[ "$INPUT_NAME" == *.nii.gz ]]; then
  INPUT_EXT=".nii.gz"
  INPUT_STEM="${INPUT_NAME%.nii.gz}"
else
  echo "This wrapper expects a gzipped NIfTI T1w file ending in .nii.gz." >&2
  echo "Input was: $INPUT_ABS" >&2
  exit 2
fi

BIDS_RAW_ROOT="/Users/pw1246/Library/CloudStorage/Box-Box/projects/CCAD/epilepsy/BIDSepi/rawdata"
BIDS_DERIV_ROOT="/Users/pw1246/Library/CloudStorage/Box-Box/projects/CCAD/epilepsy/BIDSepi/derivatives"
CCAD_SCRIPT_ROOT="/Users/pw1246/Documents/CCAD"
MATLAB="/Applications/MATLAB_R2024b.app/bin/matlab"

SEG_SCRIPT="${CCAD_SCRIPT_ROOT}/run_spm12_segment_ccad_map18like_samp2_regflex_subjects.m"
FEATURE_SCRIPT="${CCAD_SCRIPT_ROOT}/run_model5_one_patient_feature.sh"
Z_SCRIPT="${CCAD_SCRIPT_ROOT}/run_model5_patient_z_and_native.m"

SPM_ROOT="${BIDS_DERIV_ROOT}/spm12_segment_map18like_samp2_regflex"
MODEL5_ROOT="${BIDS_DERIV_ROOT}/map18_like_model5"
REPORT_ROOT="${BIDS_DERIV_ROOT}/report"

if [[ "$INPUT_ABS" =~ (^|/)sub-([^/]+)(/|$) ]]; then
  SUBJECT="sub-${BASH_REMATCH[2]}"
elif [[ "$INPUT_STEM" =~ ^(sub-[A-Za-z0-9_+-]+)_ ]]; then
  SUBJECT="${BASH_REMATCH[1]}"
else
  SAFE_LABEL="$(printf '%s' "$INPUT_STEM" | sed -E 's/[^A-Za-z0-9]+//g')"
  if [[ -z "$SAFE_LABEL" ]]; then
    echo "Could not derive a BIDS subject label from: $INPUT_NAME" >&2
    exit 2
  fi
  SUBJECT="sub-${SAFE_LABEL}"
fi

if [[ "$INPUT_ABS" =~ (^|/)ses-([^/]+)(/|$) ]]; then
  SESSION="ses-${BASH_REMATCH[2]}"
elif [[ "$INPUT_STEM" =~ _(ses-[A-Za-z0-9]+)_ ]]; then
  SESSION="${BASH_REMATCH[1]}"
else
  SESSION="ses-01"
fi

DEST_DIR="${BIDS_RAW_ROOT}/${SUBJECT}/${SESSION}/anat"
DEST_FILE="${DEST_DIR}/${SUBJECT}_${SESSION}_T1w${INPUT_EXT}"
mkdir -p "$DEST_DIR"

if [[ "$INPUT_ABS" != "$DEST_FILE" ]]; then
  if [[ -f "$DEST_FILE" && "${VBM_CLOBBER_RAW:-0}" != "1" ]]; then
    echo "Using existing staged BIDS T1w: $DEST_FILE"
    echo "Set VBM_CLOBBER_RAW=1 to replace it with: $INPUT_ABS"
  else
    echo "Staging input T1w:"
    echo "  from: $INPUT_ABS"
    echo "  to:   $DEST_FILE"
    /usr/bin/ditto "$INPUT_ABS" "$DEST_FILE"
  fi
else
  echo "Input is already staged in BIDS rawdata: $DEST_FILE"
fi

NII_BASE="${SUBJECT}_${SESSION}_T1w"
SEG_ANAT_DIR="${SPM_ROOT}/${SUBJECT}/${SESSION}/anat"
WM_T1="${SEG_ANAT_DIR}/wm${NII_BASE}.nii"
M5_NATIVE="${MODEL5_ROOT}/${SUBJECT}/${SESSION}/anat/${SUBJECT}_${SESSION}_space-T1w_desc-m5JunctionWM10_morphometricZ.nii"

echo
echo "Subject: $SUBJECT"
echo "Session: $SESSION"
echo "Raw T1w: $DEST_FILE"
echo "Derivatives root: $BIDS_DERIV_ROOT"
echo

echo "Step 1/4: SPM12 samp2/regflex segmentation"
CCAD_SUBJECT_FILTER="$SUBJECT" \
CCAD_WORKER_INDEX=1 \
CCAD_NUM_WORKERS=1 \
"$MATLAB" -batch "run('$SEG_SCRIPT')"

if [[ ! -f "$WM_T1" ]]; then
  echo "Expected normalized bias-corrected T1 was not created: $WM_T1" >&2
  exit 1
fi

echo
echo "Step 2/4: Model 5 feature maps"
"$FEATURE_SCRIPT" "$WM_T1"

echo
echo "Step 3/4: Model 5 z maps and native-space export"
CCAD_SUBJECT_FILTER="$SUBJECT" \
CCAD_WORKER_INDEX=1 \
CCAD_NUM_WORKERS=1 \
"$MATLAB" -batch "run('$Z_SCRIPT')"

if [[ ! -f "$M5_NATIVE" ]]; then
  echo "Expected native Model 5 junction map was not created: $M5_NATIVE" >&2
  exit 1
fi

echo
echo "Step 4/4: Report folder"
REPORT_NIFTI_DIR="${REPORT_ROOT}/${SUBJECT}/nifti"
mkdir -p "$REPORT_NIFTI_DIR"
REPORT_M5="${REPORT_NIFTI_DIR}/${SUBJECT}_${SESSION}_space-T1w_desc-m5_GWjunction.nii"
REPORT_T1_LINK="${REPORT_NIFTI_DIR}/${SUBJECT}_${SESSION}_space-T1w_desc-raw_T1w.nii.gz"
/usr/bin/ditto "$M5_NATIVE" "$REPORT_M5"
if [[ ! -e "$REPORT_T1_LINK" && ! -L "$REPORT_T1_LINK" ]]; then
  ln -s "$DEST_FILE" "$REPORT_T1_LINK"
fi

LAUNCHER="${REPORT_NIFTI_DIR}/open.command"
MAP18="${REPORT_NIFTI_DIR}/${SUBJECT}_${SESSION}_space-T1w_desc-map18_GWjunction.hdr"
M3="${REPORT_NIFTI_DIR}/${SUBJECT}_${SESSION}_space-T1w_desc-m3_GWjunction.nii"
M5="${REPORT_NIFTI_DIR}/${SUBJECT}_${SESSION}_space-T1w_desc-m5_GWjunction.nii"
MELD="${REPORT_NIFTI_DIR}/${SUBJECT}_${SESSION}_space-T1w_desc-MELD_prediction.nii.gz"

cat > "$LAUNCHER" <<EOF
#!/bin/zsh
set -e

ITKSNAP="/usr/local/bin/itksnap"
if [[ ! -x "\$ITKSNAP" ]]; then
  ITKSNAP="/Applications/ITK-SNAP.app/Contents/MacOS/ITK-SNAP"
fi

MAP18="$MAP18"
M3="$M3"
M5="$M5"
MELD="$MELD"

main=""
overlays=()
for f in "\$MAP18" "\$M3" "\$M5" "\$MELD"; do
  if [[ -f "\$f" ]]; then
    if [[ -z "\$main" ]]; then
      main="\$f"
    else
      overlays+=("\$f")
    fi
  fi
done

if [[ -z "\$main" ]]; then
  osascript -e 'display dialog "No image files found in this folder." buttons {"OK"} default button "OK"'
  exit 1
fi

if (( \${#overlays[@]} > 0 )); then
  exec "\$ITKSNAP" -g "\$main" -o "\${overlays[@]}"
else
  exec "\$ITKSNAP" -g "\$main"
fi
EOF
chmod +x "$LAUNCHER"

echo
echo "Done."
echo "M5 native junction map:"
echo "$M5_NATIVE"
echo
echo "Report copy:"
echo "$REPORT_M5"
echo
echo "Open command:"
echo "$LAUNCHER"
