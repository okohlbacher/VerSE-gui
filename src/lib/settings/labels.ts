// Labels for people of the allowed values of some VerSE parameters, the same on the page and in the
// "All parameters" dialog.

export const DECOY_LABELS: Readonly<Record<string, string>> = {
  auto: 'Use the database’s, else generate',
  generate: 'Generate',
  ignore: 'None (no FDR)',
}

export const INSTRUMENT_LABELS: Readonly<Record<string, string>> = {
  QE: 'Q Exactive / Orbitrap',
  Lumos: 'Orbitrap Lumos / Fusion',
  timsTOF: 'timsTOF',
  SciexTOF: 'SCIEX TOF',
  ThermoTOF: 'Thermo TOF (Astral)',
}

/** (parameters stored by app 0.8.0 have the booleans true and false, where it was a switch) */
export const LOW_MEMORY_LABELS: Readonly<Record<string, string>> = {
  auto: 'Automatic (if the memory is short and it is faster)',
  true: 'On (less memory, slower)',
  false: 'Off',
}

const LABELS: Readonly<Record<string, Readonly<Record<string, string>>>> = {
  decoys: DECOY_LABELS,
  low_memory: LOW_MEMORY_LABELS,
  'peptdeep:instrument': INSTRUMENT_LABELS,
}

/** The label of an allowed value of `parameter` (the value itself where there is none). */
export function choiceLabel(parameter: string, value: string): string {
  return LABELS[parameter]?.[value] ?? value
}
