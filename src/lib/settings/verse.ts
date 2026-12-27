// VerSE's search parameters that the app may set (the shim's allowlist, src-tauri/src/args.rs
// `PARAMETERS`), with VerSE's defaults, types, descriptions and allowed values. Generated at build
// time from the pinned VerSE tool (`VerSE -write_ini`) by scripts/verse-parameters.mjs into
// verse-parameters.json and modifications.json; the web app read the same from its module at run time.
// The form is hand-made (SettingsCard): these only give its defaults and choices.

import entries from './verse-parameters.json'
import modificationNames from './modifications.json'
import type { ParamEntry } from './parameters'

/** VerSE's modification names, one residue or terminus each ("Oxidation (M)", "Acetyl (Protein N-term)"). */
export const MODIFICATION_NAMES: readonly string[] = modificationNames

/** The parameters, the modification lists with their allowed names. */
export const VERSE_PARAMETERS: ParamEntry[] = (entries as ParamEntry[]).map((e) =>
  e.name === 'modifications:fixed' || e.name === 'modifications:variable' ? { ...e, validStrings: [...modificationNames] } : e,
)
