#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage:" >&2
  echo "  bash model5_ai_score_patient.sh sub-MRN10106333" >&2
  echo "  bash model5_ai_score_patient.sh /path/to/junction_conv5_wm10_sub-..._T1w.nii" >&2
  exit 2
fi

INPUT="$1"

BASE="${CCAD_EPILEPSY_ROOT:-/Users/pw1246/Library/CloudStorage/Box-Box/projects/CCAD/epilepsy}"
CCAD_SCRIPT_ROOT="${CCAD_SCRIPT_ROOT:-/Users/pw1246/Documents/CCAD}"
MATLAB="${MATLAB:-/Applications/MATLAB_R2024b.app/bin/matlab}"
SPM_DIR="${SPM_DIR:-${CCAD_SCRIPT_ROOT}/tools/spm12-maca64}"

FEATURE_ROOT="${MODEL5_FEATURE_ROOT:-${BASE}/BIDSepi/derivatives/map18_like_model5/features}"
OUT_ROOT="${MODEL5_AI_OUT_ROOT:-${BASE}/BIDSepi/derivatives/model5_asymmetry_ai}"
SPM_SEG_ROOT="${PATIENT_SPM_ROOT:-${BASE}/BIDSepi/derivatives/spm12_segment_map18like_samp2_regflex}"
STATS_MAT="${MODEL5_AI_STATS_MAT:-${BASE}/BIDSnorm/derivatives/model5_asymmetry_ai/model5_junction_wm10_neuromorphometrics_ai_stats.mat}"
ATLAS_FILE="${MODEL5_ATLAS_FILE:-${SPM_DIR}/tpm/labels_Neuromorphometrics.nii}"
VALID_MASK="${MODEL5_VALID_MASK:-${BASE}/BIDSnorm/derivatives/map18_like_model5/normative_stats/Model5_ARIplusDS004199HCplusHCPYAall_junction_wm10_validMask.nii}"
SCORE_SCRIPT="${MODEL5_AI_SCORE_SCRIPT:-${CCAD_SCRIPT_ROOT}/score_patient_model5_ai.m}"

if [[ "$INPUT" == *.nii ]]; then
  PATIENT_MNI_JUNCTION="$INPUT"
  if [[ ! -f "$PATIENT_MNI_JUNCTION" ]]; then
    echo "Patient MNI junction feature map not found: $PATIENT_MNI_JUNCTION" >&2
    exit 2
  fi
  if [[ "$PATIENT_MNI_JUNCTION" =~ (^|/)(sub-[^/]+)(/|_) ]]; then
    SUB="${BASH_REMATCH[2]}"
  else
    echo "Could not derive subject label from path; pass subject ID instead." >&2
    exit 2
  fi
else
  SUB="$INPUT"
  if [[ "$SUB" != sub-* ]]; then
    SUB="sub-${SUB}"
  fi
  PATIENT_MNI_JUNCTION="${FEATURE_ROOT}/${SUB}/ses-01/anat/junction_conv5_wm10_${SUB}_ses-01_T1w.nii"
  if [[ ! -f "$PATIENT_MNI_JUNCTION" ]]; then
    alt_count=$(find "${FEATURE_ROOT}/${SUB}/ses-01/anat" -maxdepth 1 -type f -name 'junction_conv5_wm10_*.nii' 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$alt_count" == "1" ]]; then
      PATIENT_MNI_JUNCTION="$(find "${FEATURE_ROOT}/${SUB}/ses-01/anat" -maxdepth 1 -type f -name 'junction_conv5_wm10_*.nii')"
    else
      echo "Patient MNI junction feature map not found:" >&2
      echo "  $PATIENT_MNI_JUNCTION" >&2
      echo "If this subject has a nonstandard filename, pass the full junction_conv5_wm10_*.nii path." >&2
      exit 2
    fi
  fi
fi

for required in "$MATLAB" "$SCORE_SCRIPT" "$STATS_MAT" "$ATLAS_FILE" "$VALID_MASK"; do
  if [[ ! -e "$required" ]]; then
    echo "Required file not found: $required" >&2
    exit 2
  fi
done

OUTDIR="${OUT_ROOT}/${SUB}/ses-01/anat"
OUT_TSV="${OUTDIR}/${SUB}_ses-01_desc-model5NeuromorphometricsAI_zscores.tsv"
OUT_MNI_NII="${OUTDIR}/${SUB}_ses-01_space-MNI_desc-model5NeuromorphometricsAI_abnormalSideZ.nii"
OUT_NATIVE_NII="${OUTDIR}/${SUB}_ses-01_space-T1w_desc-model5NeuromorphometricsAI_abnormalSideZ.nii"
OUT_MNI_LABELS_NII="${OUTDIR}/${SUB}_ses-01_space-MNI_desc-NeuromorphometricsLabels.nii"
OUT_NATIVE_LABELS_NII="${OUTDIR}/${SUB}_ses-01_space-T1w_desc-NeuromorphometricsLabels.nii"
mkdir -p "$OUTDIR"

INVERSE_DEFORMATION="${PATIENT_INVERSE_DEFORMATION:-${SPM_SEG_ROOT}/${SUB}/ses-01/anat/iy_${SUB}_ses-01_T1w.nii}"
if [[ ! -f "$INVERSE_DEFORMATION" ]]; then
  alt_iy_count=$(find "${SPM_SEG_ROOT}/${SUB}/ses-01/anat" -maxdepth 1 -type f -name 'iy_*.nii' 2>/dev/null | wc -l | tr -d ' ')
  if [[ "$alt_iy_count" == "1" ]]; then
    INVERSE_DEFORMATION="$(find "${SPM_SEG_ROOT}/${SUB}/ses-01/anat" -maxdepth 1 -type f -name 'iy_*.nii')"
  else
    INVERSE_DEFORMATION=""
  fi
fi

echo "Subject: $SUB"
echo "Patient MNI junction feature:"
echo "  $PATIENT_MNI_JUNCTION"
echo "TSV output:"
echo "  $OUT_TSV"
echo "MNI NIfTI output:"
echo "  $OUT_MNI_NII"
echo "MNI label NIfTI output:"
echo "  $OUT_MNI_LABELS_NII"
if [[ -n "$INVERSE_DEFORMATION" ]]; then
  echo "Native NIfTI output:"
  echo "  $OUT_NATIVE_NII"
  echo "Native label NIfTI output:"
  echo "  $OUT_NATIVE_LABELS_NII"
  echo "Inverse deformation:"
  echo "  $INVERSE_DEFORMATION"
else
  echo "Native NIfTI output: skipped; no inverse deformation found."
fi
echo

SPM_DIR="$SPM_DIR" \
MODEL5_AI_STATS_MAT="$STATS_MAT" \
MODEL5_ATLAS_FILE="$ATLAS_FILE" \
MODEL5_VALID_MASK="$VALID_MASK" \
PATIENT_MNI_JUNCTION="$PATIENT_MNI_JUNCTION" \
MODEL5_AI_OUT_TSV="$OUT_TSV" \
MODEL5_AI_OUT_MNI_NII="$OUT_MNI_NII" \
MODEL5_AI_OUT_NATIVE_NII="$OUT_NATIVE_NII" \
MODEL5_AI_OUT_MNI_LABELS_NII="$OUT_MNI_LABELS_NII" \
MODEL5_AI_OUT_NATIVE_LABELS_NII="$OUT_NATIVE_LABELS_NII" \
PATIENT_INVERSE_DEFORMATION="$INVERSE_DEFORMATION" \
"$MATLAB" -batch "run('$SCORE_SCRIPT')"

echo
echo "Done:"
echo "$OUT_TSV"
echo "$OUT_MNI_NII"
echo "$OUT_MNI_LABELS_NII"
if [[ -f "$OUT_NATIVE_NII" ]]; then
  echo "$OUT_NATIVE_NII"
fi
if [[ -f "$OUT_NATIVE_LABELS_NII" ]]; then
  echo "$OUT_NATIVE_LABELS_NII"
fi
