
# FLAIRSTAR Pipeline

This pipeline generates a FLAIRSTAR image by combining FLAIR and SWI MRI scans.

## Requirements

1.  **Python 3.8+**
2.  **External Tools**:
    *   **FSL**: Ensure `bet` is installed and accessible.
    *   **ANTs**: Ensure `antsRegistration` and `antsApplyTransforms` are installed.

## Installation

1.  Install Python dependencies:
    ```bash
    pip install -r requirements.txt
    ```

## Usage

```bash
python run_pipeline.py <input_dir> <output_dir> [options]
```

### Arguments

*   `input_dir`: Path to the BIDS-formatted subject directory (e.g., `data/rawdata/sub-001`) or a rawdata directory containing multiple subjects.
*   `output_dir`: Directory where the results will be saved.

### Options

*   `--ants-bin`: Path to the ANTs bin directory (default: `/opt/ANTs/bin` or via `ANTS_BIN` env var).
*   `--bet-bin`: Path to the FSL bet executable (default: `bet` or via `BET_BIN` env var).

### Example

```bash
python run_pipeline.py \
  /path/to/data/rawdata/sub-001 \
  /path/to/data/derivatives \
  --ants-bin /opt/ANTs/bin \
  --bet-bin /usr/local/fsl/bin/bet
```

## Output

The pipeline generates:
*   `sub-XXX_ses-01_space-swi_FLAIRSTAR.nii.gz`: The final output image.
*   Intermediate files in `derivatives/flairStar/sub-XXX/tmp/`.
