
import os
import subprocess
import nibabel as nib
import numpy as np
from scipy import ndimage

def run_command(cmd):
    """Run a shell command and print output"""
    print(f"Running: {cmd}")
    try:
        subprocess.check_call(cmd, shell=True)
        return True
    except subprocess.CalledProcessError as e:
        print(f"Error running command: {e}")
        return False

def strip_swi(flair_brain_path, swi_raw_path, output_prefix, ants_bin, bet_bin):
    """
    Custom skull stripping for SWI using Aggressive BET + Gradient-Based Refinement.
    """
    print(f"Starting Custom SWI Skull Strip (Gradient Refinement)...")
    
    # 1. Step 1: Aggressive BET (-f 0.3)
    swi_brain_pre = f"{output_prefix}swi_brain_pre.nii.gz"
    
    print("  Step 1: Running Aggressive BET (-f 0.3)...")
    cmd_bet = f"{bet_bin} {swi_raw_path} {swi_brain_pre} -f 0.3 -R"
    
    if not run_command(cmd_bet):
        print("  BET failed, falling back to FLAIR registration...")
        # Fallback: Use FLAIR registration as base mask if BET fails
        flair_in_swi = f"{output_prefix}flair_brain_in_swi.nii.gz"
        cmd_reg = f"{ants_bin}/antsRegistration -d 3 -v 1 " \
                  f"-o [{output_prefix},{flair_in_swi}] " \
                  f"-t Rigid[0.1] " \
                  f"-m MI[{swi_raw_path},{flair_brain_path},1,32,Regular,0.25] " \
                  f"-c [1000x500x250x0,1e-6,10] " \
                  f"-f 8x4x2x1 " \
                  f"-s 3x2x1x0"
        if run_command(cmd_reg):
             swi_brain_pre = flair_in_swi
        else:
            return None

    # 2. Load Data
    img_pre = nib.load(swi_brain_pre)
    data_pre = img_pre.get_fdata()
    img_raw = nib.load(swi_raw_path)
    data_raw = img_raw.get_fdata()
    
    # Create binary mask from Step 1
    mask = data_pre > 0
    
    # 3. Step 2: Gradient Refinement (Inside-Out)
    print("  Step 2: Gradient-Based Refinement (Inside-Out)...")
    
    # 8 iterations of erosion
    core_mask = ndimage.binary_erosion(mask, iterations=8)
    final_mask = mask.copy()
    
    nx, ny, nz = mask.shape
    core_cols = np.any(core_mask, axis=2)
    x_indices, y_indices = np.where(core_cols)
    
    count_cuts = 0
    
    for x, y in zip(x_indices, y_indices):
        col_core = core_mask[x, y, :]
        z_core_top = np.max(np.where(col_core)[0])
        
        col_mask = mask[x, y, :]
        if not np.any(col_mask):
            continue
        z_mask_top = np.max(np.where(col_mask)[0])
        
        cut_z = -1
        
        for z in range(z_core_top, z_mask_top):
            if z + 1 >= nz:
                break
                
            val_curr = data_raw[x, y, z]
            val_next = data_raw[x, y, z+1]
            gradient = val_next - val_curr
            
            # Thresholds: Sharp jump (> 15) or Absolute high intensity (> 145)
            if gradient > 15 or val_next > 145:
                cut_z = z
                break
        
        if cut_z != -1:
            final_mask[x, y, cut_z+1:] = False
            count_cuts += 1
            
    print(f"  Refined {count_cuts} columns.")
    
    # 4. Morphological Smoothing
    print("  Step 4: Morphological smoothing (Enhanced)...")
    struct = ndimage.generate_binary_structure(3, 1)
    struct_open = ndimage.iterate_structure(struct, 2)
    final_mask = ndimage.binary_opening(final_mask, structure=struct_open)
    struct_close = ndimage.iterate_structure(struct, 3)
    final_mask = ndimage.binary_closing(final_mask, structure=struct_close)
    
    # 5. Connectivity
    print("  Step 5: Keeping largest component...")
    labeled_array, num_features = ndimage.label(final_mask)
    if num_features > 0:
        sizes = ndimage.sum(final_mask, labeled_array, range(num_features + 1))
        max_label = np.argmax(sizes)
        final_mask = (labeled_array == max_label)
        
    final_mask = ndimage.binary_fill_holes(final_mask)
    
    # 6. Save
    data_swi_brain = data_raw * final_mask
    swi_brain_path = f"{output_prefix}swi_brain.nii.gz"
    new_img = nib.Nifti1Image(data_swi_brain, img_raw.affine, img_raw.header)
    nib.save(new_img, swi_brain_path)
    
    # Save mask
    mask_path = f"{output_prefix}swi_brain_mask.nii.gz"
    mask_img = nib.Nifti1Image(final_mask.astype(np.uint8), img_raw.affine, img_raw.header)
    nib.save(mask_img, mask_path)
    
    print(f"  Saved {swi_brain_path}")
    return swi_brain_path
