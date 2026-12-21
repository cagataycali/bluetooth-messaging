// node --test apps/ios/store/screenshots.test.mjs. No account or network access.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { readScreenshots, syncScreenshots } from './screenshots.mjs'

const profiles = {
  IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE: [[1320, 2868]],
  IPHONE_DUO_PROFILE: [[1398, 2034], [2853, 2007], [2007, 2853]],
  IPAD_13_PROFILE: [[2064, 2752], [2752, 2064]],
  WATCH_ULTRA_PROFILE: [[422, 514]],
}
const specMappings = Object.entries(profiles).map(([placementGroupId, sizes]) =>
  ({ placementGroupId, specs: sizes.map(size => size.join('x')) }))
const ref = {
  placementTypes: [{ placementTypeId: 'APP_SCREENSHOT', specMappings }],
  imageSpecs: Object.values(profiles).flat().map(([minWidth, minHeight]) => ({
    specId: minWidth + 'x' + minHeight, dimensions: { minWidth, minHeight }, maxFileSize: 10_000_000,
  })),
}
const folders = JSON.parse(readFileSync(new URL('listing.json', import.meta.url))).screenshots

test('the listing has native RGB screenshots for each device and both Duo displays', () => {
  const plan = readScreenshots(folders, ref)
  assert.deepEqual(plan.map(p => p.group).sort(), Object.keys(profiles).sort())
  const duo = plan.find(p => p.device === 'duo')
  assert.ok(duo.files.some(f => f.width === 1398))
  assert.ok(duo.files.some(f => f.width === 2853))
  assert.throws(() => readScreenshots(['screenshots/other'], ref), /Unknown/)
})

test('the gallery links to pictures in the listing', () => {
  const relative = new Set(readScreenshots(folders, ref).flatMap(p => p.files.map(f => 'screenshots/' + p.device + '/' + f.name)))
  const gallery = readFileSync(new URL('README.md', import.meta.url), 'utf8')
  const images = [...gallery.matchAll(/!\[[^\]]*\]\(([^)]+)\)/g)].map(m => m[1])
  assert.ok(images.length > 0)
  for (const image of images) assert.ok(relative.has(image), 'Missing screenshot ' + image)
})

function fixture() {
  const [plan] = readScreenshots(['screenshots/pad'], ref)
  const images = plan.files.map((f, i) => ({
    id: String(i), type: 'appAssetLibraryImages',
    attributes: {
      fileName: f.fileName, fileSize: f.bytes.length, specId: f.specId, state: 'PREPARE_FOR_SUBMISSION',
      imageAsset: { width: f.width, height: f.height },
    },
  }))
  const existing = id => ({
    type: 'appAssetLibraryPlacements', id: 'p' + id, relationships: { image: { data: { id } } },
    attributes: { placementGroup: plan.group, state: 'ACTIVE' },
  })
  const ordered = images.map(x => existing(x.id)), changes = []
  const api = async (method, url, body) => {
    if (method === 'GET') {
      if (url.endsWith('/assetLibrary')) return { data: { id: 'library' } }
      if (url.endsWith('/appAssetLibraryRefData')) return { data: [{ attributes: ref }] }
      if (url.includes('/library/images?')) return { data: images }
      if (url.includes('/appStoreVersionLocalizations/draft/placements?')) return { data: ordered, included: images }
    }
    changes.push([method, url])
    if (method === 'POST' && url === '/v1/appAssetLibraryPlacements') {
      const r = body.data.relationships
      assert.equal(r.appStoreVersionLocalization.data.id, 'draft')
      const p = existing(r.image.data.id)
      ordered.push(p)
      return { data: p }
    }
    if (method === 'DELETE' && url === '/v1/appAssetLibraryPlacements/pold') {
      ordered.splice(ordered.findIndex(p => p.id === 'pold'), 1)
      return {}
    }
    if (method === 'POST' && url === '/v1/appAssetLibraryPlacementOrderingRequests') {
      const r = body.data.relationships
      assert.equal(r.appStoreVersionLocalization.data.id, 'draft')
      const sorted = r.orderedPlacements.data.map(p => ordered.find(i => i.id === p.id))
      ordered.splice(0, ordered.length, ...sorted)
      return body
    }
    assert.fail('Unexpected request ' + method + ' ' + url)
  }
  return {
    changes, ordered, images, run: options => syncScreenshots(api, 'mesh', 'draft', ['screenshots/pad'], options),
    replaceOne(fileName) {
      images.push({ id: 'old', type: 'appAssetLibraryImages', attributes: { fileName } })
      ordered[0] = existing('old')
    },
  }
}

test('same count with changed content updates only the target placement, in order, once', async () => {
  const f = fixture()
  f.replaceOne('1-nearby.png')
  await f.run()
  assert.deepEqual(f.changes.map(c => c[0]), ['POST', 'DELETE', 'POST'])
  assert.equal(f.ordered[0].id, 'p0')
  f.changes.length = 0
  await f.run()
  assert.deepEqual(f.changes, [])
})

test('unrecognized manual placements are preserved', async () => {
  const f = fixture()
  f.replaceOne('hand-edited.png')
  await assert.rejects(f.run, /Another editor/)
  assert.deepEqual(f.changes, [])
})

test('a staged upload leaves current placements untouched', async () => {
  const f = fixture()
  f.replaceOne('3-network.png')
  await f.run({ stageOnly: true })
  assert.equal(f.ordered[0].id, 'pold')
  assert.deepEqual(f.changes, [])
})

test('a mismatched image in the asset library stops placement changes', async () => {
  const f = fixture()
  f.replaceOne('1-nearby.png')
  f.images[1].attributes.imageAsset.width = 1
  await assert.rejects(f.run, /Check screenshot/)
  assert.equal(f.ordered[0].id, 'pold')
  assert.deepEqual(f.changes, [])
})
