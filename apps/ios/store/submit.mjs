// Fills in the App Store entry of Mesh from listing.json and, with --submit, sends it to review.
// node submit.mjs <build number> --existing [--submit]
// Both paths select automatic release after approval. --existing preserves the
// current contact, compliance answers, categories, prices and availability.
// The sign-in comes from the App Store helper of the Tiny project, whose path is in APPSTORE_HELPER. Nothing secret is printed.
import { syncScreenshots } from './screenshots.mjs'
import { initialAvailability } from './availability.mjs'
import { readFileSync } from 'node:fs'
import { setTimeout as delay } from 'node:timers/promises'
const L = JSON.parse(readFileSync(new URL('listing.json', import.meta.url), 'utf8'))
const existing = process.argv.includes('--existing')
const releaseType = 'AFTER_APPROVAL'
const [number, ...options] = process.argv.slice(2), submit = options.includes('--submit'), VERSION = '0.2.0'
if (!/^\d+([.]\d+){0,2}$/.test(number)) throw Error('Enter the exact Mesh build number.')
if (options.some(o => !['--existing', '--submit'].includes(o))) throw Error('Unknown option. For a draft use --existing [--submit].')
const A = await import(process.env.APPSTORE_HELPER), creds = A.resolveCredentials().creds
async function api(method, path, body) {
  // A timed-out write may already have reached Apple. Only retry reads.
  for (let attempt = 0; ; attempt++) {
    let r
    try { r = await A.ascRequest(creds, method, path, body) }
    catch (error) {
      if (method !== 'GET' || attempt >= 3) throw error
    }
    if (r?.ok) return r.json ?? {}
    if (r && (method !== 'GET' || attempt >= 3 || ![429, 500, 502, 503, 504].includes(r.status))) {
      throw new Error(`${method} ${path.split('?')[0]} ${r.status}: ` + (r.json?.errors ?? []).map(e => `${e.code} ${e.detail} ${JSON.stringify(e.meta?.associatedErrors ?? '')}`).join(' | '))
    }
    await delay(2000 * 2 ** attempt)
  }
}
const one = (type, id) => ({ data: { type, id } })
const make = (type, attributes, relationships) => api('POST', '/v1/' + type, { data: { type, attributes, relationships } })
const change = (type, id, attributes, relationships) => api('PATCH', `/v1/${type}/${id}`, { data: { type, id, attributes, relationships } })
const step = async (name, f) => { try { const r = await f(); console.log('ok   ', name); return r } catch (e) { console.log('ERROR', name, '\n     ', e.message); process.exitCode = 1 } }

const app = (await api('GET', '/v1/apps?filter[bundleId]=technology.tiny.bluetoothmessaging')).data[0]
if (!app) { console.log('There is no app entry yet.'); process.exit(2) }
const build = (await api('GET', `/v1/builds?filter[app]=${app.id}&filter[version]=${number}`)).data[0]
if (build?.attributes.processingState !== 'VALID') { console.log('The build is', build?.attributes.processingState ?? 'not there yet'); process.exit(3) }

if (!existing) {
  await step('rights', () => change('apps', app.id, { contentRightsDeclaration: 'DOES_NOT_USE_THIRD_PARTY_CONTENT' }))
  const info = (await api('GET', `/v1/apps/${app.id}/appInfos?include=ageRatingDeclaration,appInfoLocalizations`))
  await step('categories', () => change('appInfos', info.data[0].id, undefined, { primaryCategory: one('appCategories', L.primaryCategory), secondaryCategory: one('appCategories', L.secondaryCategory) }))
  const words = info.included.find(x => x.type === 'appInfoLocalizations' && x.attributes.locale === 'en-US')
  await step('name and privacy', () => change('appInfoLocalizations', words.id, { name: L.name, subtitle: L.subtitle, privacyPolicyUrl: L.privacyPolicyUrl }))
  const NONE = ['sexualContentGraphicAndNudity', 'horrorOrFearThemes', 'violenceRealisticProlongedGraphicOrSadistic', 'matureOrSuggestiveThemes', 'violenceCartoonOrFantasy', 'medicalOrTreatmentInformation',
    'alcoholTobaccoOrDrugUseOrReferences', 'gamblingSimulated', 'violenceRealistic', 'profanityOrCrudeHumor', 'contests', 'gunsOrOtherWeapons', 'sexualContentOrNudity']
  const NO = ['gambling', 'parentalControls', 'advertising', 'healthOrWellnessTopics', 'unrestrictedWebAccess', 'lootBox', 'ageAssurance', 'socialMedia']
  await step('age rating', () => change('ageRatingDeclarations', info.included.find(x => x.type === 'ageRatingDeclarations').id,
    { ...Object.fromEntries(NONE.map(k => [k, 'NONE'])), ...Object.fromEntries(NO.map(k => [k, false])), messagingAndChat: true, userGeneratedContent: true }))
}

const platform = 'filter[platform]=IOS&filter[versionString]=' + VERSION
let version = (await api('GET', `/v1/apps/${app.id}/appStoreVersions?${platform}`)).data[0]
if (existing) {
  if (!['PREPARE_FOR_SUBMISSION', 'READY_FOR_REVIEW'].includes(version?.attributes.appStoreState)) throw Error('No editable Mesh draft for ' + VERSION)
  const pre = (await api('GET', '/v1/builds/' + build.id + '/preReleaseVersion')).data.attributes
  if (pre.version !== VERSION || pre.platform !== 'IOS' || build.attributes.expired) throw Error('Check build version or expiration.')
}
version ??= (await make('appStoreVersions', { platform: 'IOS', versionString: VERSION }, { app: one('apps', app.id) })).data
await step('version', () => change('appStoreVersions', version.id, { versionString: VERSION, copyright: L.copyright, releaseType }, { build: one('builds', build.id) }))
const local = (await api('GET', `/v1/appStoreVersions/${version.id}/appStoreVersionLocalizations`)).data.find(x => x.attributes.locale === 'en-US')
await step('texts', () => change('appStoreVersionLocalizations', local.id, { description: L.description, keywords: L.keywords, promotionalText: L.promotionalText, supportUrl: L.supportUrl, marketingUrl: L.marketingUrl }))

if (process.exitCode) throw Error('Could not prepare the version. Screenshots unchanged.')
await syncScreenshots(api, app.id, local.id, L.screenshots)

if (!existing) {
  await step('free of charge', async () => {
    const free = (await api('GET', `/v1/apps/${app.id}/appPricePoints?filter[territory]=USA&limit=1`)).data[0]
    if (+free.attributes.customerPrice) throw new Error('the first price is not 0')
    await api('POST', '/v1/appPriceSchedules', { data: { type: 'appPriceSchedules', relationships: { app: one('apps', app.id), baseTerritory: one('territories', 'USA'), manualPrices: { data: [{ type: 'appPrices', id: '${p}' }] } } },
      included: [{ type: 'appPrices', id: '${p}', attributes: { startDate: null }, relationships: { appPricePoint: one('appPricePoints', free.id) } }] })
  })
  await step('store availability', async () => {
    const there = await api('GET', `/v1/apps/${app.id}/appAvailabilityV2`).catch(error => {
      if (error.message.includes('appAvailabilityV2 404')) return null
      throw error
    })
    if (there?.data) {
      const t = (await api('GET', `/v2/appAvailabilities/${there.data.id}/territoryAvailabilities?limit=200&include=territory`)).data
      const plan = initialAvailability(t.map(x => x.relationships.territory.data.id), L.excludedTerritories)
      for (const x of t) {
        const want = plan.get(x.relationships.territory.data.id)
        if (x.attributes.available !== want) await change('territoryAvailabilities', x.id, { available: want })
      }
      return
    }
    const t = (await api('GET', '/v1/territories?limit=200')).data.map(x => x.id)
    const plan = initialAvailability(t, L.excludedTerritories)
    await api('POST', '/v2/appAvailabilities', { data: { type: 'appAvailabilities', attributes: { availableInNewTerritories: false }, relationships: { app: one('apps', app.id), territoryAvailabilities: { data: t.map(x => ({ type: 'territoryAvailabilities', id: '${' + x + '}' })) } } },
      included: t.map(x => ({ type: 'territoryAvailabilities', id: '${' + x + '}', attributes: { available: plan.get(x) }, relationships: { territory: one('territories', x) } })) })
  })
  await step('contact for the review', async () => { // the same person as for the Tiny app
    const tiny = (await api('GET', '/v1/apps?filter[bundleId]=technology.tiny.one')).data[0]
    const c = (await api('GET', `/v1/apps/${tiny.id}/appStoreVersions?limit=1&include=appStoreReviewDetail`)).included[0].attributes
    const a = { contactFirstName: c.contactFirstName, contactLastName: c.contactLastName, contactPhone: c.contactPhone, contactEmail: c.contactEmail, demoAccountRequired: false, notes: L.reviewNotes }
    const old = (await api('GET', `/v1/appStoreVersions/${version.id}/appStoreReviewDetail`).catch(() => null))?.data
    return old ? change('appStoreReviewDetails', old.id, a) : make('appStoreReviewDetails', a, { appStoreVersion: one('appStoreVersions', version.id) })
  })
} else {
  const detail = (await api('GET', '/v1/appStoreVersions/' + version.id + '/appStoreReviewDetail')).data
  if (!detail) throw Error('Missing App Review contact.')
  await change('appStoreReviewDetails', detail.id, { notes: L.reviewNotes })
}
const saved = (await api('GET', '/v1/appStoreVersions/' + version.id + '?include=build')).data
if (saved.relationships.build?.data?.id !== build.id || saved.attributes.releaseType !== releaseType) {
  throw Error('Check the selected build and automatic release after approval in App Store Connect.')
}
if (process.exitCode) console.log('\nNot submitted: see the errors above.')
else if (!submit) console.log('\nEverything is filled in. Run again with --submit to send it to review.')
else await step('SENT TO REVIEW', async () => {
  const open = (await api('GET', `/v1/reviewSubmissions?filter[app]=${app.id}&filter[platform]=IOS&filter[state]=READY_FOR_REVIEW`)).data[0] ?? (await make('reviewSubmissions', { platform: 'IOS' }, { app: one('apps', app.id) })).data
  const items = async () => (await api('GET', '/v1/reviewSubmissions/' + open.id + '/items?include=appStoreVersion')).data
  if (!(await items()).length) {
    await make('reviewSubmissionItems', undefined, { reviewSubmission: one('reviewSubmissions', open.id), appStoreVersion: one('appStoreVersions', version.id) })
  }
  const pending = await items()
  if (pending.length !== 1 || pending[0].relationships.appStoreVersion?.data?.id !== version.id) {
    throw Error('The review contains other changes. Check the review items.')
  }
  console.log('      state:', (await change('reviewSubmissions', open.id, { submitted: true })).data.attributes.state)
})
