// The Asset Library accepts both iPhone Duo displays in a single ordered group.
// Keep the original assets. Only replace screenshot placements for this version and locale.
import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { setTimeout as delay } from 'node:timers/promises'

const profiles = {
  phone: 'IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE',
  duo: 'IPHONE_DUO_PROFILE',
  pad: 'IPAD_13_PROFILE',
  watch: 'WATCH_ULTRA_PROFILE',
}
const category = 'APP_SCREENSHOTS_AND_PREVIEWS'
const placementType = 'APP_SCREENSHOT'
const images = 'appAssetLibraryImages', placements = 'appAssetLibraryPlacements'
const one = (type, id) => ({ data: { type, id } })
const locale = id => ({ appStoreVersionLocalization: one('appStoreVersionLocalizations', id) })
const sameOrder = (a, b) => a.length === b.length && a.every((id, i) => id === b[i])

// Check the *current* Apple specifications before uploading any images.
export function readScreenshots(folders, references, base = new URL('.', import.meta.url)) {
  const { imageSpecs, placementTypes } = references
  const { specMappings } = placementTypes.find(p => p.placementTypeId === placementType)
  return folders.map(folder => {
    const device = folder.split('/').at(-1), group = profiles[device]
    if (!group || folder !== 'screenshots/' + device) throw Error('Unknown screenshot folder ' + folder)
    const directory = new URL(folder + '/', base)
    const mapping = specMappings.find(m => m.placementGroupId === group)
    if (!mapping) throw Error('Apple has no screenshot profile for ' + device)
    const names = readdirSync(directory).filter(n => n.endsWith('.png')).sort((a, b) => a.localeCompare(b, 'en', { numeric: true }))
    if (!names.length || names.length > 10) throw Error('Expected 1–10 screenshots for ' + device)
    const files = names.map(name => {
      const bytes = readFileSync(new URL(name, directory))
      const width = bytes.readUInt32BE(16), height = bytes.readUInt32BE(20)
      const spec = imageSpecs.find(s => mapping.specs.includes(s.specId)
        && s.dimensions.minWidth === width && s.dimensions.minHeight === height)
      if (!spec || bytes.length > spec.maxFileSize || bytes.toString('hex', 0, 8) !== '89504e470d0a1a0a'
        || bytes[24] !== 8 || bytes[25] !== 2) throw Error('Expected a supported opaque RGB PNG at ' + folder + '/' + name)
      const hash = createHash('sha256').update(bytes).digest('hex').slice(0, 16)
      return { bytes, fileName: 'mesh-' + device + '-' + hash + '.png', name, specId: spec.specId, width, height }
    })
    if (new Set(files.map(f => f.fileName)).size !== files.length) throw Error('Duplicate screenshots for ' + device)
    return { device, group, files }
  })
}

async function upload(api, libraryId, known, file) {
  const { bytes, fileName, specId, width, height } = file
  const path = '/v1/' + images
  let image = known.find(item => item.attributes.fileName === fileName && !['FAILED', 'ARCHIVED'].includes(item.attributes.state))
  const attributes = { fileName, fileSize: bytes.length, category, referenceName: fileName }
  if (!image) {
    const relationships = { assetLibrary: one('appAssetLibraries', libraryId) }
    image = (await api('POST', path, { data: { type: images, attributes, relationships } })).data
  }
  const url = path + '/' + image.id
  if (image.attributes.state === 'AWAITING_UPLOAD') {
    if (!image.attributes.uploadOperations?.length) image = (await api('GET', url)).data
    const operations = image.attributes.uploadOperations
    if (!operations?.length) throw Error('Missing upload instructions for ' + fileName)
    for (const op of operations) {
      const response = await fetch(op.url, {
        method: op.method, headers: Object.fromEntries(op.requestHeaders.map(h => [h.name, h.value])),
        body: bytes.subarray(op.offset, op.offset + op.length),
        signal: AbortSignal.timeout(90000),
      })
      if (!response.ok) throw Error('Image transfer failed for ' + fileName + ' (' + response.status + ')')
    }
    image = (await api('PATCH', url, { data: { type: images, id: image.id, attributes: { uploaded: true } } })).data
  }
  for (let n = 0; n < 40 && image.attributes.state === 'UPLOAD_COMPLETE'; n++) {
    await delay(2000)
    image = (await api('GET', url)).data
  }
  const a = image.attributes
  if (!['COMPLETE', 'PREPARE_FOR_SUBMISSION', 'APPROVED', 'ACCEPTED'].includes(a.state)
    || a.specId !== specId || a.fileSize !== bytes.length || a.imageAsset?.width !== width || a.imageAsset?.height !== height) {
    throw Error('Check screenshot ' + fileName + ' in the Asset Library. State ' + a.state + ' ' + JSON.stringify(a.stateDetails))
  }
  return image.id
}

async function placed(api, localId) {
  // Query the selected version and locale directly. An image can be reused by
  // other versions, product pages and experiments with independent ordering.
  const url = '/v1/appStoreVersionLocalizations/' + localId + '/placements'
  const result = await api('GET', url + '?include=image&filter[placementType]=APP_SCREENSHOT&sort=placementGroupPosition&limit=200')
  if (result.links?.next) throw Error('Incomplete placements for this localization')
  return result.data.map(p => {
    const image = p.relationships.image.data.id
    const file = result.included.find(i => i.type === images && i.id === image).attributes.fileName
    return { id: p.id, image, file, group: p.attributes.placementGroup, state: p.attributes.state }
  })
}

export async function syncScreenshots(api, appId, localId, folders, { stageOnly = false, base } = {}) {
  const library = (await api('GET', '/v1/apps/' + appId + '/assetLibrary')).data.id
  const ref = (await api('GET', '/v1/appAssetLibraryRefData')).data[0].attributes
  const plan = readScreenshots(folders, ref, base)
  const catalog = await api('GET', '/v1/appAssetLibraries/' + library + '/images?limit=200')
  if (catalog.links?.next) throw Error('Incomplete Asset Library results')
  const known = catalog.data
  for (const { device, files } of plan) {
    for (const file of files) {
      file.id = await upload(api, library, known, file)
      console.log('Ready', device, file.name, file.width + '×' + file.height)
    }
  }
  if (stageOnly) return
  const assigned = await placed(api, localId)
  for (const { device, group, files } of plan) {
    const current = assigned.filter(p => p.group === group)
    if (sameOrder(current.map(p => p.image), files.map(f => f.id))) continue
    const old = current.filter(p => !files.some(f => f.id === p.image))
    // Only manage our own uploads and the named screenshots from the previous uploader.
    const legacy = /^(1-nearby|2-chat|3-network|4-compass|5-talk|6-emergency)\.png$/
    for (const p of old) {
      if (!((p.file.startsWith('mesh-' + device + '-') && /^mesh-\w+-[0-9a-f]{16}\.png$/.test(p.file)) || (['phone', 'pad'].includes(device) && legacy.test(p.file)))) {
        throw Error('Another editor added ' + p.file + ' to ' + device + '. Review it before replacing this set.')
      }
    }
    // Keep at least one existing placement until a replacement has been attached.
    const remove = id => api('DELETE', '/v1/' + placements + '/' + id)
    const order = []
    let count = current.length
    for (const file of files) {
      let id = current.find(p => p.image === file.id)?.id
      if (!id) {
        if (count === 10) { await remove(old.pop().id); count-- }
        const attributes = { placementType, placementGroup: group }
        const relationships = { ...locale(localId), image: one(images, file.id) }
        id = (await api('POST', '/v1/' + placements, { data: { type: placements, attributes, relationships } })).data.id
        count++
      }
      order.push({ type: placements, id })
    }
    for (const previous of old) await remove(previous.id)
    const type = 'appAssetLibraryPlacementOrderingRequests'
    const relationships = { ...locale(localId), orderedPlacements: { data: order } }
    const { data } = await api('POST', '/v1/' + type, { data: { type, attributes: { placementGroup: group }, relationships } })
    const ordered = data.relationships?.orderedPlacements?.data
    if (ordered && (ordered.length !== order.length || ordered.some((p, i) => p.id !== order[i].id))) throw Error('Unexpected order for ' + device)
  }
  const final = await placed(api, localId)
  for (const { device, group, files } of plan) {
    const actual = final.filter(p => p.group === group)
    if (actual.some(p => !['ACTIVE', 'PARENT_PREPARE_FOR_SUBMISSION'].includes(p.state))
      || !sameOrder(actual.map(p => p.image), files.map(f => f.id))) throw Error('Check ' + device + ' placements in App Store Connect')
    console.log('Verified', actual.length, device, 'screenshots')
  }
}
