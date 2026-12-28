import { expect, test } from 'vitest'
import { exampleFolder, exampleResult } from '../history/fixtures'
import { APP_VERSION } from '../history/history'
import { resultMethods } from './exports'

// (the fixture is a search of ProSE: ProSE desktop recorded its own version with it)
test('the methods section names the app that is open, not the version the record keeps', async () => {
  const result = await exampleResult(exampleFolder('no-psm-fdr'))
  const text = resultMethods({ ...result, stored: { name: 'x', appVersion: '0.2.1', moduleVersion: '3.7.0' } }).paragraphs.join(' ')
  expect(text).toContain('was searched with ProSE (OpenMS ')
  expect(text).toContain(`inspected with the VerSE desktop app ${APP_VERSION} (github.com/okohlbacher/VerSE-gui).`)
})
