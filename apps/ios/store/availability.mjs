// Both initial setup paths use the storefront IDs returned by App Store Connect.
// Updating an existing draft with --existing does not write availability.
export function initialAvailability(territories, exclusions) {
  if (!Array.isArray(exclusions) || !exclusions.length) throw Error('Missing excludedTerritories in the listing.')
  const plan = new Map(territories.map(id => [id, true]))
  for (const id of exclusions) {
    if (!plan.has(id)) throw Error('Missing storefront in the App Store Connect response: ' + id)
    plan.set(id, false)
  }
  return plan
}
