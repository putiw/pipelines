
import os
import glob
import subprocess
import shutil
import sys
import argparse
import nibabel as nib
import numpy as np

# Ensure we can import utils
sys.path.append(os.path.dirname(os.path.abspath(__file__)))
from utils import swi_skull_strip

def run_command(cmd):
    """Run a shell command and print output"""
    print(f"Running: {cmd}")
    try:
        subprocess.check_call(cmd, shell=True)
        return True
    except subprocess.CalledProcessError as e:
        print(f"Error running command: {e}")
        return False

def ensure_dir(path):
    if not os.path.exists(path):
        os.makedirs(path)

def process_subject(subject_dir, derivatives_dir, ants_bin, bet_bin):
    subject_id = os.path.basename(subject_dir)
    print(f"\nProcessing {subject_id}...")
    
    # Define Input Paths
    ses_dir = os.path.join(subject_dir, 'ses-01')
    anat_dir = os.path.join(ses_dir, 'anat')
    swi_in_dir = os.path.join(ses_dir, 'swi')
    
    # Use glob to find files flexibly
    flair_files = glob.glob(os.path.join(anat_dir, '*FLAIR.nii.gz'))
    swi_files = glob.glob(os.path.join(swi_in_dir, '*swi.nii.gz'))
    swi_mag_files = glob.glob(os.path.join(swi_in_dir, '*part-mag*.nii.gz'))
    
    if not flair_files:
        print(f"Skipping {subject_id}: Missing FLAIR in {anat_dir}")
        return
    flair_raw = flair_files[0]
    
    if not swi_mag_files:
        print(f"Skipping {subject_id}: Missing SWI Mag in {swi_in_dir}")
        return
    swi_mag = swi_mag_files[0]
    
    if not swi_files:
        print(f"Skipping {subject_id}: Missing SWI in {swi_in_dir}")
        return
    swi_raw = swi_files[0]

    print(f"  Found inputs:\n    FLAIR: {os.path.basename(flair_raw)}\n    SWI: {os.path.basename(swi_raw)}\n    SWI Mag: {os.path.basename(swi_mag)}")

    # Define Output Paths
    out_dir = os.path.join(derivatives_dir, 'flairStar', subject_id)
    ensure_dir(out_dir)
    
    tmp_dir = os.path.join(out_dir, 'tmp')
    ensure_dir(tmp_dir)
    
    # Intermediate files
    flair_brain = os.path.join(tmp_dir, 'flair_brain.nii.gz')
    swi_mag_brain = os.path.join(tmp_dir, 'swi_mag_brain.nii.gz')
    
    # Final files
    new_flair_aligned = os.path.join(out_dir, f'{subject_id}_ses-01_space-swi_FLAIR.nii.gz')
    new_flairstar = os.path.join(out_dir, f'{subject_id}_ses-01_space-swi_FLAIRSTAR.nii.gz')
    
    # 1. Skull Stripping
    # 1a. FLAIR (Standard BET)
    if not os.path.exists(flair_brain):
        print("  Step 1a: Skull stripping FLAIR...")
        if not run_command(f"{bet_bin} {flair_raw} {flair_brain} -f 0.5 -R"):
            return

    # 1b. SWI Mag (Custom)
    if not os.path.exists(swi_mag_brain):
        print("  Step 1b: Skull stripping SWI Mag (Custom)...")
        swi_prefix = os.path.join(tmp_dir, 'swi_custom_')
        result = swi_skull_strip.strip_swi(flair_brain, swi_mag, swi_prefix, ants_bin, bet_bin)
        if result:
            shutil.copy(result, swi_mag_brain)
        else:
            print("  Error in custom SWI skull stripping")
            return
            
    # 2. Register FLAIR Brain -> SWI Mag Brain
    ants_prefix = os.path.join(tmp_dir, 'ants_')
    transform_mat = f"{ants_prefix}0GenericAffine.mat"
    
    cmd_reg = f"{ants_bin}/antsRegistration -d 3 -v 1 " \
              f"-o [{ants_prefix},{new_flair_aligned}] " \
              f"-t Rigid[0.1] " \
              f"-m MI[{swi_mag_brain},{flair_brain},1,32,Regular,0.25] " \
              f"-c [1000x500x250x0,1e-6,10] " \
              f"-f 8x4x2x1 " \
              f"-s 3x2x1x0 " \
              f"-t Affine[0.1] " \
              f"-m MI[{swi_mag_brain},{flair_brain},1,32,Regular,0.25] " \
              f"-c [1000x500x250x0,1e-6,10] " \
              f"-f 8x4x2x1 " \
              f"-s 3x2x1x0"
              
    if not os.path.exists(transform_mat):
        print("  Step 2: Registering FLAIR Brain -> SWI Mag Brain...")
        if not run_command(cmd_reg):
            return
    else:
        print("  Step 2: Registration already done.")

    # 3. Apply transform to Full FLAIR
    # Note: The registration command above outputted {new_flair_aligned}, but that was applying the transform to the moving image (flair_brain).
    # We want to apply it to flair_raw.
    
    print("  Step 3: Warping full FLAIR...")
    cmd_warp_flair = f"{ants_bin}/antsApplyTransforms -d 3 " \
                     f"-i {flair_raw} " \
                     f"-r {swi_mag_brain} " \
                     f"-o {new_flair_aligned} " \
                     f"-n Linear " \
                     f"-t {transform_mat}"
                     
    if not run_command(cmd_warp_flair):
        return

    # 4. Generate FLAIRSTAR
    if os.path.exists(new_flair_aligned) and os.path.exists(swi_raw):
        print("  Step 4: Generating FLAIRSTAR...")
        img_flair = nib.load(new_flair_aligned)
        img_swi = nib.load(swi_raw)
        
        data_flair = img_flair.get_fdata()
        data_swi = img_swi.get_fdata()
        
        # Check shapes
        if data_flair.shape != data_swi.shape:
             print(f"  WARNING: Shape mismatch (FLAIR: {data_flair.shape}, SWI: {data_swi.shape}). Resampling SWI to FLAIR space...")
             # Resample SWI to FLAIR space (identity transform resample)
             resampled_swi_path = os.path.join(tmp_dir, 'swi_resampled.nii.gz')
             cmd_resample = f"{ants_bin}/antsApplyTransforms -d 3 -i {swi_raw} -r {new_flair_aligned} -o {resampled_swi_path} -n Linear -t identity"
             run_command(cmd_resample)
             img_swi = nib.load(resampled_swi_path)
             data_swi = img_swi.get_fdata()

        # Normalize if needed (simple multiplication)
        # Assuming intensities are appropriate for multiplication
        data_flairstar = data_flair * data_swi
        
        new_img = nib.Nifti1Image(data_flairstar, img_flair.affine, img_flair.header)
        nib.save(new_img, new_flairstar)
        print(f"  Saved {new_flairstar}")

def main():
    parser = argparse.ArgumentParser(description="Run FLAIRSTAR pipeline on BIDS-formatted subjects.")
    parser.add_argument('input_dir', help="Path to input BIDS directory (e.g. /path/to/rawdata/sub-XXX)")
    parser.add_argument('output_dir', help="Path to output derivatives directory")
    parser.add_argument('--ants-bin', default=os.environ.get('ANTS_BIN', '/opt/ANTs/bin'), help="Path to ANTs bin directory")
    parser.add_argument('--bet-bin', default=os.environ.get('BET_BIN', 'bet'), help="Path to FSL bet executable")
    
    args = parser.parse_args()

    print("Starting Processing Pipeline...")
    
    if not os.path.exists(args.input_dir):
        print(f"Input directory not found: {args.input_dir}")
        return

    # Check if input_dir is a subject directory or a rawdata directory
    if os.path.basename(args.input_dir).startswith('sub-'):
         process_subject(args.input_dir, args.output_dir, args.ants_bin, args.bet_bin)
    else:
        # Assuming run on rawdata folder with multiple subjects
        subjects = glob.glob(os.path.join(args.input_dir, 'sub-*'))
        subjects = sorted(subjects)
        
        if not subjects:
            print(f"No subjects found in {args.input_dir}.")
            return
            
        for sub_dir in subjects:
            process_subject(sub_dir, args.output_dir, args.ants_bin, args.bet_bin)
        
    print("\nProcessing finished.")

if __name__ == "__main__":
    main()
