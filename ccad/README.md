# CCAD Epilepsy DICOM to BIDS

This code lives locally and runs conversion on the remote iMac over SSH.

Remote data layout:

- DICOM input: `/Volumes/fMRI/Epilepsy_Cases/BIDS/sourcedata`
- BIDS output: `/Volumes/fMRI/Epilepsy_Cases/BIDS/rawdata`
- Remote host: `imac1@10.157.29.87`

Local sync target:

- `/Users/pw1246/Desktop/projects/support/CCAD/map18/BIDS/rawdata`

Subject folders are converted into BIDS labels by removing non-alphanumeric
characters. For example:

`Alblooshi_Abdulla_10713618` becomes `sub-AlblooshiAbdulla10713618`.

## Check Missing Subjects

From this repository:

```zsh
python3 scripts/convert_missing_dicoms_to_bids.py
```

This only reports subjects that exist in `sourcedata` but do not yet exist in
`rawdata`.

## Convert Missing Subjects

```zsh
python3 scripts/convert_missing_dicoms_to_bids.py --convert
```

The script uploads `configs/ccad_dcm2bids_config.json` to
`~/.ccad-dcm2bids/` on the remote machine, runs `dcm2bids` there, and then
rsyncs remote `rawdata` back to the local sync target.

To convert without syncing back:

```zsh
python3 scripts/convert_missing_dicoms_to_bids.py --convert --no-sync
```

## Sync Existing Rawdata

If conversion already happened on the remote and you only want to copy
`rawdata` back to the laptop:

```zsh
python3 scripts/convert_missing_dicoms_to_bids.py --sync-only
```

## Current dcm2bids Config

The current config only routes T1 MPRAGE series:

```json
{
  "datatype": "anat",
  "suffix": "T1w",
  "criteria": {
    "Modality": "MR",
    "SeriesDescription": "T1 MPRAGE Sag 1mm (IR)",
    "ProtocolName": "T1 MPRAGE Sag 1mm (IR)"
  }
}
```

Future modalities should be added as new entries in the config file's
`descriptions` list, not hard-coded in the Python script.

Useful future examples:

```json
{
  "datatype": "anat",
  "suffix": "T2w",
  "criteria": {
    "SeriesDescription": "*T2*"
  }
}
```

```json
{
  "datatype": "anat",
  "suffix": "FLAIR",
  "criteria": {
    "SeriesDescription": "*FLAIR*"
  }
}
```

Before adding new rules, use `dcm2bids_helper` on one representative subject
and inspect the generated JSON sidecars to choose reliable criteria.
