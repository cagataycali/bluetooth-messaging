// Sends an uploaded build to external TestFlight testers: node testflight.mjs <build number>. Safe to run again.
// Needs APPSTORE_HELPER, see submit.mjs. Apple reviews the first external build, which often takes about a day.
import { readFileSync } from 'node:fs'
const L = JSON.parse(readFileSync(new URL('listing.json', import.meta.url), 'utf8')), A = await import(process.env.APPSTORE_HELPER), creds = A.resolveCredentials().creds
async function api(method, path, body) {
  const r = await fetch('https://api.appstoreconnect.apple.com' + path, { method, headers: { authorization: 'Bearer ' + A.bearer(creds), 'content-type': 'application/json' }, body: body && JSON.stringify(body) })
  const t = await r.text(), j = t ? JSON.parse(t) : {}
  if (!r.ok) throw new Error(`${method} ${path.split('?')[0]} ${r.status}: ` + (j.errors ?? []).map(e => `${e.code} ${e.detail}`).join(' | '))
  return j
}
const one = (type, id) => ({ data: { type, id } })
const make = (type, attributes, relationships) => api('POST', '/v1/' + type, { data: { type, attributes, relationships } })
const change = (type, id, attributes) => api('PATCH', `/v1/${type}/${id}`, { data: { type, id, attributes } })
const step = async (name, f) => { try { const r = await f(); console.log('ok   ', name); return r } catch (e) { console.log('ERROR', name, '\n     ', e.message); process.exitCode = 1 } }
const app = (await api('GET', '/v1/apps?filter[bundleId]=technology.tiny.bluetoothmessaging')).data[0]
const build = app && (await api('GET', `/v1/builds?filter[app]=${app.id}&filter[version]=${process.argv[2]}`)).data[0]
if (build?.attributes.processingState !== 'VALID') { console.log(app ? 'The build is ' + (build?.attributes.processingState ?? 'not there yet') : 'There is no app entry yet.'); process.exit(2) }

const contact = (await api('GET', `/v1/apps/${(await api('GET', '/v1/apps?filter[bundleId]=technology.tiny.one')).data[0].id}/appStoreVersions?limit=1&include=appStoreReviewDetail`)).included[0].attributes
await step('contact for the review', async () => change('betaAppReviewDetails', (await api('GET', `/v1/apps/${app.id}/betaAppReviewDetail`)).data.id, {
  contactFirstName: contact.contactFirstName, contactLastName: contact.contactLastName, contactPhone: contact.contactPhone, contactEmail: contact.contactEmail, demoAccountRequired: false, notes: L.reviewNotes }))
await step('about the app', async () => {
  const a = { description: L.testflight.description, feedbackEmail: 'cagatay.developer@gmail.com', marketingUrl: L.marketingUrl, privacyPolicyUrl: L.privacyPolicyUrl }
  const old = (await api('GET', `/v1/apps/${app.id}/betaAppLocalizations`)).data.find(x => x.attributes.locale === 'en-US')
  return old ? change('betaAppLocalizations', old.id, a) : make('betaAppLocalizations', { locale: 'en-US', ...a }, { app: one('apps', app.id) })
})
await step('what to test', async () => {
  const old = (await api('GET', `/v1/builds/${build.id}/betaBuildLocalizations`)).data.find(x => x.attributes.locale === 'en-US')
  return old ? change('betaBuildLocalizations', old.id, { whatsNew: L.testflight.whatsNew }) : make('betaBuildLocalizations', { locale: 'en-US', whatsNew: L.testflight.whatsNew }, { build: one('builds', build.id) })
})
const group = await step('group of testers', async () => (await api('GET', `/v1/apps/${app.id}/betaGroups`)).data.find(g => !g.attributes.isInternalGroup)
  ?? (await make('betaGroups', { name: 'Testers', publicLinkEnabled: true, publicLinkLimitEnabled: true, publicLinkLimit: 1000, feedbackEnabled: true }, { app: one('apps', app.id) })).data)
if (group) await step('build for the group', () => api('POST', `/v1/betaGroups/${group.id}/relationships/builds`, { data: [{ type: 'builds', id: build.id }] }))
if (!process.exitCode) await step('SENT TO BETA REVIEW', async () => {
  const s = (await api('GET', `/v1/builds/${build.id}/betaAppReviewSubmission`).catch(() => null))?.data ?? (await make('betaAppReviewSubmissions', undefined, { build: one('builds', build.id) })).data
  console.log('      state:', s.attributes.betaReviewState, '\n      link for testers, works after the approval:', group.attributes.publicLink)
})
