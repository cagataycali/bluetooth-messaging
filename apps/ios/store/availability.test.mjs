import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { initialAvailability } from './availability.mjs'

const { excludedTerritories } = JSON.parse(readFileSync(new URL('listing.json', import.meta.url)))

test('setup excludes mainland China and France and leaves other storefronts available', () => {
  const available = initialAvailability(['USA', 'CHN', 'HKG', 'MAC', 'FRA', 'TWN', 'TUR'], excludedTerritories)
  assert.deepEqual(Object.fromEntries(available), {
    USA: true, CHN: false, HKG: true, MAC: true, FRA: false, TWN: true, TUR: true,
  })
})

test('a missing exclusion or an incomplete storefront response stops setup', () => {
  assert.throws(() => initialAvailability(['USA', 'FRA'], excludedTerritories), /CHN/)
  assert.throws(() => initialAvailability(['USA', 'CHN'], excludedTerritories), /FRA/)
  assert.throws(() => initialAvailability(['CHN', 'FRA']), /excludedTerritories/)
})
