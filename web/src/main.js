import 'joellithgow-design-system'
import * as THREE from 'three'
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js'
import { CSS2DRenderer, CSS2DObject } from 'three/examples/jsm/renderers/CSS2DRenderer.js'
import { LineSegments2 } from 'three/examples/jsm/lines/LineSegments2.js'
import { LineSegmentsGeometry } from 'three/examples/jsm/lines/LineSegmentsGeometry.js'
import { LineMaterial } from 'three/examples/jsm/lines/LineMaterial.js'
import { ViewHelper } from 'three/examples/jsm/helpers/ViewHelper.js'

import {
  buildModel,
  computeBlastRadius,
  computeImportCycles,
  computeRangeDelta,
  existsAt,
  layoutCity,
  layoutGraph,
  locAt,
  offboardingImpact,
  stateAt,
} from './data.js'
import { authorColor, getTheme, onSchemeChange } from './theme.js'
import { feedbackUrl } from './feedback.js'
import { highlightLines } from './highlight.js'
import { isMarkdownPath, renderMarkdown } from './markdown.js'
import { extractSymbols, parsesSymbols } from './parse.js'
import { GithubError, fetchPullGuide, fetchText, listPulls, loadGithub, parseRepoSpec } from './github.js'
import { GUIDE_FILE, commitIndexOf, parseGuide, splitAnchor, validateGuide } from './guide.js'
import { LocalError, loadLocal, pickFolder } from './local.js'

const $ = (id) => document.getElementById(id)
// Escapes for text and for quoted attributes: repo paths and commit text come from arbitrary GitHub
// repos, and git allows quotes in file names.
const esc = (s) =>
  String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;')

const VIEWS = [
  { id: 'city', label: 'CITY', hint: 'files as towers, folders as districts' },
  { id: 'graph', label: 'GRAPH', hint: 'import network in free space' },
  { id: 'strata', label: 'STRATA', hint: 'each tower built from its commits' },
]
const LENSES = [
  { id: 'change', label: 'CHANGE', hint: 'what the selected commit touched' },
  { id: 'language', label: 'LANGUAGE', hint: 'colour by language' },
  { id: 'churn', label: 'CHURN', hint: 'lines added + removed so far' },
  { id: 'age', label: 'AGE', hint: 'how recently each file moved' },
  { id: 'ownership', label: 'OWNERSHIP', hint: 'primary author & offboarding simulation' },
  { id: 'busfactor', label: 'BUS FACTOR', hint: 'single-owner risk weighted by size & churn' },
]

let theme = getTheme()

const TOKEN_KEY = 'codemap.token'
const OAUTH_STATE_KEY = 'codemap.oauth-state'
const OAUTH_RETURN_KEY = 'codemap.oauth-return'
const TOKEN_ENDPOINT = '/.netlify/functions/github-token'
const OAUTH_CLIENT_ID = import.meta.env.VITE_GITHUB_CLIENT_ID ?? ''
const OAUTH_SCOPE = import.meta.env.VITE_GITHUB_SCOPE ?? ''
let params = new URLSearchParams(location.search)

function showLoading(text, done = 0, total = 0) {
  $('loading').hidden = false
  $('loading-text').textContent = total ? `${text} ${done}/${total}` : text
  $('loading-bar').style.width = total ? `${(done / total) * 100}%` : '8%'
}

async function completeOAuth() {
  const code = params.get('code')
  const state = params.get('state')
  if (!code || !state) return
  const expected = sessionStorage.getItem(OAUTH_STATE_KEY)
  const returnSearch = sessionStorage.getItem(OAUTH_RETURN_KEY) ?? ''
  sessionStorage.removeItem(OAUTH_STATE_KEY)
  sessionStorage.removeItem(OAUTH_RETURN_KEY)
  history.replaceState(null, '', `${location.pathname}${returnSearch}`)
  params = new URLSearchParams(returnSearch)
  if (state !== expected) await stall('Sign-in could not be verified (state mismatch). Try again.')

  showLoading('signing in with GitHub')
  const res = await fetch(TOKEN_ENDPOINT, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ code }),
  })
  const body = await res.json().catch(() => ({}))
  if (!res.ok || !body.access_token) await stall(`Sign-in failed: ${body.error ?? res.status}`)
  sessionStorage.setItem(TOKEN_KEY, body.access_token)
}

function startOAuth() {
  const state = crypto.randomUUID()
  sessionStorage.setItem(OAUTH_STATE_KEY, state)
  sessionStorage.setItem(OAUTH_RETURN_KEY, location.search)
  const url = new URL('https://github.com/login/oauth/authorize')
  url.searchParams.set('client_id', OAUTH_CLIENT_ID)
  url.searchParams.set('state', state)
  if (OAUTH_SCOPE) url.searchParams.set('scope', OAUTH_SCOPE)
  location.href = url.toString()
}

async function stall(message) {
  $('loading').hidden = false
  $('loading-text').innerHTML = `${esc(message)}<br><br><a class="chip" href="${esc(location.pathname)}">BACK</a>`
  $('loading-bar').style.width = '0%'
  await new Promise(() => {})
}

async function readManifest(url, base) {
  try {
    const res = await fetch(`${url}?t=${Date.now()}`)
    if (!res.ok || !res.headers.get('content-type')?.includes('json')) return []
    return (await res.json()).map((m) => ({ ...m, base }))
  } catch {
    return []
  }
}

// The folder picker only opens on a click, so ?local waits on a button. Closing the picker
// without choosing shows the button again.
async function chooseFolder() {
  $('loading').hidden = false
  $('loading-bar').style.width = '0%'
  $('loading-text').innerHTML =
    'Pick a folder to map. Its files and .git are read inside this tab and never leave your computer.' +
    `<br><br><button id="pick-folder" class="chip">CHOOSE FOLDER</button> <a class="chip" href="${esc(location.pathname)}">BACK</a>`
  for (;;) {
    await new Promise((resolve) => ($('pick-folder').onclick = resolve))
    try {
      return await pickFolder()
    } catch (error) {
      if (error.name !== 'AbortError') throw error
    }
  }
}

async function loadSource() {
  if (params.has('local')) {
    try {
      const folder = await chooseFolder()
      showLoading(`opening ${folder.name}`)
      const doc = await loadLocal(folder, { commitLimit: Number(params.get('n') ?? 50), onProgress: showLoading })
      return { doc, ctx: null, name: doc.repo, manifest: await loadManifests(), publicName: null }
    } catch (error) {
      await stall(error instanceof LocalError ? error.message : `Load failed: ${error.message}`)
    }
  }
  const spec = params.get('gh')
  if (spec) {
    showLoading('connecting to GitHub')
    try {
      const parsed = parseRepoSpec(spec)
      if (params.has('pr')) parsed.pull = Number(params.get('pr'))
      const { doc, ctx } = await loadGithub(parsed, {
        token,
        commitLimit: Number(params.get('n') ?? 50),
        onProgress: showLoading,
      })
      // Without a token GitHub only serves public repos; with one the repo may be private.
      const name = `${doc.owner}/${doc.repo}`
      return { doc, ctx, name, manifest: await loadManifests(), publicName: token ? null : name }
    } catch (error) {
      await stall(error instanceof GithubError ? error.message : `Load failed: ${error.message}`)
    }
  }
  const manifest = await loadManifests()
  if (!manifest.length) await stall('No maps found. Run `npm run scan -- <repo>`, or load a GitHub repo or a local folder from the menu.')
  const requested = params.get('repo')
  const entry = manifest.find((m) => m.name === requested) ?? manifest[0]
  showLoading(`loading ${entry.name}`)
  const doc = await (await fetch(`${entry.base}${entry.name}.json?t=${Date.now()}`)).json()
  // Only the bundled demo maps are known to be public; a scan in local-maps/ may be private.
  return { doc, ctx: null, name: entry.name, manifest, publicName: entry.base === '/demo/' ? entry.label ?? entry.name : null }
}

const DEFAULT_DEMO = 'joellithgow95-codemap'

async function loadManifests() {
  const [local, demo] = await Promise.all([readManifest('/maps/manifest.json', '/maps/'), readManifest('/demo/manifest.json', '/demo/')])
  const names = new Set(local.map((m) => m.name))
  // The bundled default demo leads (it is what loads with no ?repo=); the rest follow by commit count.
  const rank = (m) => (m.name === DEFAULT_DEMO ? 1 : 0)
  return [...local, ...demo.filter((m) => !names.has(m.name)).sort((a, b) => rank(b) - rank(a) || b.commits - a.commits)]
}

await completeOAuth()
const token = sessionStorage.getItem(TOKEN_KEY) ?? ''
const source = await loadSource()
const { manifest, ctx: ghCtx } = source
const repoName = source.name
const model = buildModel(source.doc)
const cycles = model.cycles ?? computeImportCycles(model)
const cycleEdgeSet = new Set(cycles.edges.map((e) => `${e.from}\0${e.to}`))
$('loading').hidden = true
const { files, count, commits } = model
const remoteFetch = ghCtx
  ? async (cur) => {
      try {
        cur.text = await fetchText(ghCtx, { path: cur.path, sha: cur.sha })
        cur.loc = cur.text.split('\n').length - (cur.text.endsWith('\n') ? 1 : 0)
        cur.symbols = extractSymbols(cur.text, cur.lang)
      } catch {
        cur.binary = true
      }
    }
  : null
const state = {
  view: 'city',
  lens: 'change',
  k: model.data.files.some((f) => f.status !== 'clean') ? count : count - 1,
  selected: null,
  hovered: null,
  fly: false,
  playing: false,
  tab: 'code',
  // Folder the view is focused on ('' = repo root). Everything outside it is pushed apart and ghosted.
  focus: '',
  changedOnly: true,
  // Tree rows the user expanded or collapsed by hand; unlisted folders follow changedOnly.
  open: new Map(),
  // True when TOP switched to orthographic; orbiting away switches back to perspective.
  orthoAuto: false,
  // Looking straight down orthographically: left-drag pans like a map instead of orbiting.
  mapMode: false,
  // The running guide ({ entry, i }) and the files its current step spotlights (a Set, or null).
  guide: null,
  spotlight: null,
  // Temporal coupling (co-change) dashed bridge arcs for the selected file.
  showCoupling: true,
  // User override for the inspector's Coupled Files drawer (null = auto-open on desktop when present).
  couplingOpen: null,
  // Transitive blast-radius analysis (1 | 2 | 3 | Infinity) and circular import cycle highlight.
  blastDepth: 1,
  blastOn: false,
  showCycles: false,
  // Authors toggled as departed during Offboarding Simulation in the Ownership lens.
  mutedAuthors: new Set(),
  // Timeline Range Delta compare mode: compareBase is the pinned base stop index (A), or null.
  compareBase: null,
  rangeDelta: null,
}

const BLAST_DEPTHS = [
  { value: 1, label: '1' },
  { value: 2, label: '2' },
  { value: 3, label: '3' },
  { value: Infinity, label: 'All' },
]

function activeSceneBlast() {
  if (!state.selected) return null
  if (!state.blastOn && state.blastDepth <= 1) return null
  return computeBlastRadius(model, state.selected.path, state.blastDepth)
}

function blastHopColor(hop) {
  return theme.blastStops[Math.min(Math.max(0, hop - 1), theme.blastStops.length - 1)]
}

function blastArcColor(hop) {
  return theme.blastArcStops[Math.min(Math.max(0, hop - 1), theme.blastArcStops.length - 1)]
}

const city = layoutCity(files)
const graph = layoutGraph(files)
const districtByPath = new Map(city.districts.map((d) => [d.path, d]))
const treeByPath = new Map()
const indexTree = (node) => {
  treeByPath.set(node.path, node)
  node.children.forEach(indexTree)
}
indexTree(city.tree)

// How far the rest of the city slides away from the focused folder, and how far it is squashed.
const GHOST_HEIGHT = 0.3
const GHOST_OPACITY = 0.15
const SPOT_DIM = 0.28
const OFFBOARD_DIM = 0.22
const focusGap = (d) => Math.max(4, Math.min(city.size * 0.15, Math.max(d.w, d.d) * 0.4))
const inFocus = (path) => !state.focus || path === state.focus || path.startsWith(`${state.focus}/`)

const towerHeight = (loc) => 0.4 + Math.pow(loc, 0.72) * 0.16
const nodeRadius = (loc) => 0.6 + Math.sqrt(loc) * 0.09
const stops = (t, list) => {
  const x = Math.min(0.999, Math.max(0, t)) * (list.length - 1)
  const i = Math.floor(x)
  return new THREE.Color(list[i]).lerp(new THREE.Color(list[i + 1]), x - i)
}
const COMMIT_STOPS = ['#4ecdc4', '#5c9ce6', '#ffe66d', '#f28f52', '#ff6b6b']
const commitColor = (i) => stops(i / Math.max(1, count - 1), COMMIT_STOPS)

const renderer = new THREE.WebGLRenderer({ canvas: $('scene'), antialias: true })
renderer.setPixelRatio(Math.min(devicePixelRatio, 2))
const scene = new THREE.Scene()
scene.background = new THREE.Color(theme.bg)
scene.fog = new THREE.FogExp2(theme.fog, 0.42 / city.size)

// Architectural studio lighting so matte Lambert blocks read with distinct top and side planes.
const hemiLight = new THREE.HemisphereLight(theme.hemiSky, theme.hemiGround, theme.hemiIntensity)
scene.add(hemiLight)
const keyLight = new THREE.DirectionalLight(theme.keyLight, theme.keyIntensity)
keyLight.position.set(1, 1.8, 1.1)
scene.add(keyLight)
const fillLight = new THREE.DirectionalLight(theme.fillLight, theme.fillIntensity)
fillLight.position.set(-1, 0.8, -0.8)
scene.add(fillLight)

const perspCamera = new THREE.PerspectiveCamera(55, 1, 0.1, city.size * 8)
// The orthographic frustum is fixed; zoom does the scaling, the way OrbitControls dollies it.
const ORTHO_HALF = city.size * 0.6
const orthoCamera = new THREE.OrthographicCamera(-ORTHO_HALF, ORTHO_HALF, ORTHO_HALF, -ORTHO_HALF, 0.1, city.size * 8)
let camera = perspCamera
const controls = new OrbitControls(camera, renderer.domElement)
controls.enableDamping = true
controls.dampingFactor = 0.08
controls.zoomToCursor = true
// Orbit everywhere except the top-down map, which drags like MapControls: left pans, right rotates.
// OrbitControls also swaps left between rotate and pan while Shift/Ctrl/Cmd is held.
const ORBIT_BUTTONS = { LEFT: THREE.MOUSE.ROTATE, MIDDLE: THREE.MOUSE.DOLLY, RIGHT: THREE.MOUSE.PAN }
const MAP_BUTTONS = { LEFT: THREE.MOUSE.PAN, MIDDLE: THREE.MOUSE.DOLLY, RIGHT: THREE.MOUSE.ROTATE }
const ORBIT_TOUCHES = { ONE: THREE.TOUCH.ROTATE, TWO: THREE.TOUCH.DOLLY_PAN }
const MAP_TOUCHES = { ONE: THREE.TOUCH.PAN, TWO: THREE.TOUCH.DOLLY_ROTATE }
controls.mouseButtons = ORBIT_BUTTONS
controls.touches = ORBIT_TOUCHES

const viewHelper = new ViewHelper(camera, renderer.domElement)
viewHelper.setLabels('X', 'Y', 'Z')
// Set while the gizmo's own axis animation runs, so its end can be handled once.
let gizmoMoving = false

const labels = new CSS2DRenderer()
labels.domElement.style.cssText = 'position:fixed;inset:0;pointer-events:none'
document.body.appendChild(labels.domElement)

const makeFloor = (t) => {
  const g = new THREE.GridHelper(city.size * 3, 90, t.gridMajor, t.gridMinor)
  g.material.transparent = true
  g.material.opacity = t.gridOpacity
  g.position.y = -0.02
  return g
}
let floor = makeFloor(theme)
scene.add(floor)

const unitBox = new THREE.BoxGeometry(1, 1, 1).translate(0, 0.5, 0)
const unitEdges = new THREE.EdgesGeometry(unitBox)
const octa = new THREE.OctahedronGeometry(1)
const octaEdges = new THREE.EdgesGeometry(octa)

const groups = {
  city: new THREE.Group(),
  graph: new THREE.Group(),
  strata: new THREE.Group(),
  links: new THREE.Group(),
}
Object.values(groups).forEach((g) => scene.add(g))

const tint = (file, material, kind) => file.mats.push({ material, kind })
const makeMaterials = () => ({
  edge: new THREE.LineBasicMaterial({ transparent: true }),
  // Matte shaded faces with polygon offset so crisp ink edges never z-fight.
  fill: new THREE.MeshLambertMaterial({
    transparent: true,
    opacity: 0.96,
    depthWrite: true,
    polygonOffset: true,
    polygonOffsetFactor: 1,
    polygonOffsetUnits: 1,
  }),
})

files.forEach((file) => {
  file.mats = []
  // off/squash animate the focus push-apart: x/z slide and a height multiplier for ghosted files.
  file.vis = { h: 0, target: 0, r: 0, rTarget: 0, node: new THREE.Vector3(), off: { x: 0, z: 0 }, squash: 1 }
  file.focus = { off: { x: 0, z: 0 }, squash: 1, ghost: false }

  const tower = new THREE.Group()
  const tm = makeMaterials()
  const fill = new THREE.Mesh(unitBox, tm.fill)
  const edges = new THREE.LineSegments(unitEdges, tm.edge)
  const capMat = new THREE.MeshLambertMaterial({
    transparent: true,
    opacity: 0.96,
    depthWrite: true,
    polygonOffset: true,
    polygonOffsetFactor: 0.5,
    polygonOffsetUnits: 0.5,
  })
  const cap = new THREE.Mesh(unitBox, capMat)
  cap.visible = false
  fill.userData.file = file
  tower.add(fill, cap, edges)
  tower.position.set(file.pos.x, 0, file.pos.z)
  tint(file, tm.fill, 'fill')
  tint(file, capMat, 'cap')
  tint(file, tm.edge, 'edge')
  groups.city.add(tower)
  file.tower = { group: tower, pick: fill, cap, capMat }

  const nm = makeMaterials()
  const nodeGroup = new THREE.Group()
  const nodeFill = new THREE.Mesh(octa, nm.fill)
  nodeFill.userData.file = file
  nodeGroup.add(nodeFill, new THREE.LineSegments(octaEdges, nm.edge))
  nodeGroup.position.set(file.graphPos.x, file.graphPos.y, file.graphPos.z)
  file.vis.node.copy(nodeGroup.position)
  tint(file, nm.fill, 'fill')
  tint(file, nm.edge, 'edge')
  groups.graph.add(nodeGroup)
  file.node = { group: nodeGroup, pick: nodeFill }

  const strata = new THREE.Group()
  strata.position.set(file.pos.x, 0, file.pos.z)
  let y = 0
  file.slabs = file.events.map((ev) => {
    const h = 0.2 + Math.sqrt(ev.add + ev.del) * 0.28
    const sm = makeMaterials()
    const slab = new THREE.Group()
    const fillMesh = new THREE.Mesh(unitBox, sm.fill)
    fillMesh.userData.file = file
    fillMesh.userData.commit = ev.commit
    slab.add(fillMesh, new THREE.LineSegments(unitEdges, sm.edge))
    slab.scale.set(file.pos.w, h, file.pos.d)
    slab.position.y = y
    y += h + 0.04
    strata.add(slab)
    return { ev, group: slab, pick: fillMesh, mats: sm }
  })
  groups.strata.add(strata)
  file.strata = { group: strata }
})

// Each district animates its box (vis) toward target: siblings slide, ancestors of the focus stretch.
city.districts.forEach((d) => {
  d.vis = { x: d.x, z: d.z, w: d.w, d: d.d }
  d.target = { ...d.vis }
})

const districtLabels = city.districts.map((d) => {
  const el = document.createElement('div')
  el.className = 'label dir'
  el.textContent = d.depth === 1 ? `/${d.name}` : d.name
  el.title = `focus ${d.path}`
  el.addEventListener('click', () => setFocus(d.path))
  el.addEventListener('mouseenter', () => highlightDistrict(d.path))
  el.addEventListener('mouseleave', () => highlightDistrict(null))
  const obj = new CSS2DObject(el)
  scene.add(obj)
  d.label = el
  return { obj, district: d }
})

// District borders are screen-space quads, not GL lines: a GL line is 1px wide and unsmoothed on many
// GPUs even with MSAA, so it crawls while the map pans. These get a shader-antialiased width instead.
const unitOutline = new LineSegmentsGeometry().setPositions([-0.5, 0, -0.5, 0.5, 0, -0.5, 0.5, 0, -0.5, 0.5, 0, 0.5, 0.5, 0, 0.5, -0.5, 0, 0.5, -0.5, 0, 0.5, -0.5, 0, -0.5])
const OUTLINE_GAIN = 0.9
const outlineMats = []
const floorOutlines = new THREE.Group()
city.districts.forEach((d) => {
  const base = new THREE.Color(d.depth === 1 ? theme.districtTop : theme.districtSub)
  const mat = new LineMaterial({ color: base, transparent: true, opacity: OUTLINE_GAIN, linewidth: d.depth === 1 ? 2 : 1 })
  outlineMats.push(mat)
  const line = new LineSegments2(unitOutline, mat)
  floorOutlines.add(line)
  d.outline = { line, mat, base }
})
scene.add(floorOutlines)

const graphEdges = (() => {
  const positions = new Float32Array(graph.edges.length * 6)
  const colors = new Float32Array(graph.edges.length * 6)
  const geo = new THREE.BufferGeometry()
  geo.setAttribute('position', new THREE.BufferAttribute(positions, 3))
  geo.setAttribute('color', new THREE.BufferAttribute(colors, 3))
  const lines = new THREE.LineSegments(geo, new THREE.LineBasicMaterial({ vertexColors: true, transparent: true, opacity: 0.7 }))
  groups.graph.add(lines)
  return { lines, positions, colors }
})()

const beam = new THREE.Line(
  new THREE.BufferGeometry().setFromPoints([new THREE.Vector3(), new THREE.Vector3(0, 60, 0)]),
  new THREE.LineBasicMaterial({ color: theme.beam, transparent: true, opacity: 0.85 }),
)
beam.visible = false
scene.add(beam)

const selLabelEl = document.createElement('div')
selLabelEl.className = 'label sel'
const selLabel = new CSS2DObject(selLabelEl)
selLabel.visible = false
scene.add(selLabel)

const currentPosition = (file) => {
  if (state.view === 'graph') return file.vis.node.clone()
  const h = state.view === 'strata' ? file.strata.group.userData.height ?? 0 : file.vis.h
  return new THREE.Vector3(file.pos.x + file.vis.off.x, h * file.vis.squash, file.pos.z + file.vis.off.z)
}

function colorForAuthor(name) {
  const info = name ? model.authorByName.get(name) : null
  return authorColor(theme, info ? info.colorIndex : -1)
}

function lensColor(file, k) {
  const st = stateAt(file, k, count)
  if (state.lens === 'change') return new THREE.Color(theme.stateColors[st] ?? theme.cleanFill)
  if (state.lens === 'language') return new THREE.Color(theme.langColors[file.lang] ?? theme.langColors.text)
  if (state.lens === 'churn') {
    const done = file.events.filter((e) => e.commit <= Math.min(k, count - 1))
    const churn = done.reduce((s, e) => s + e.add + e.del, 0)
    return stops(Math.log1p(churn) / Math.log1p(maxChurn), theme.churnStops)
  }
  if (state.lens === 'ownership') {
    if (state.mutedAuthors.size > 0 && file.offboardExposed) return new THREE.Color(theme.offboardingExposed)
    return new THREE.Color(colorForAuthor(file.ownership?.primaryAuthor))
  }
  if (state.lens === 'busfactor') {
    return stops(file.ownership?.busFactorRisk ?? 0, theme.busFactorStops)
  }
  const last = file.events.filter((e) => e.commit <= Math.min(k, count - 1)).at(-1)
  const age = last ? Math.min(k, count - 1) - last.commit : count
  return stops(1 - Math.min(1, age / Math.max(1, count - 1)), theme.ageStops)
}
const maxChurn = Math.max(1, ...files.map((f) => f.events.reduce((s, e) => s + e.add + e.del, 0)))

const DELETED_GHOST_HEIGHT = 0.45
const DELETED_GHOST_FILL_OPACITY = 0.16

function stopLabel(idx) {
  if (idx >= count) return 'WT'
  return commits[idx]?.short ?? String(idx)
}

function fmtSigned(n) {
  if (n > 0) return `+${n}`
  if (n < 0) return `−${Math.abs(n)}`
  return '±0'
}

function pinCompareBase(idx = state.k) {
  if (state.playing) setPlaying(false)
  state.compareBase = Math.max(0, Math.min(count, idx))
  applyState()
  if (state.selected) renderPanel()
  toast(`Base A pinned at ${stopLabel(state.compareBase)} — scrub timeline to compare`)
}

function clearCompareBase() {
  if (state.compareBase === null) return
  state.compareBase = null
  state.rangeDelta = null
  applyState()
  if (state.selected) renderPanel()
}

function toggleCompareBase() {
  if (state.compareBase !== null) clearCompareBase()
  else pinCompareBase(state.k)
}

function compareWholePR() {
  if (!model.data.pull || count === 0) return
  if (state.playing) setPlaying(false)
  const targetB = count > 1 ? count - 1 : count
  if (state.compareBase === 0 && state.k === targetB) {
    clearCompareBase()
    return
  }
  state.compareBase = 0
  setCommit(targetB)
  toast(`Comparing PR #${model.data.pull.number}: ${stopLabel(0)} → ${stopLabel(targetB)}`)
}

function applyState() {
  const k = state.k
  const offboarding = state.lens === 'ownership' && state.mutedAuthors.size > 0
  const rd = state.compareBase !== null ? computeRangeDelta(model, state.compareBase, k) : null
  state.rangeDelta = rd
  computeFocus()
  const blast = activeSceneBlast()
  const hasAnalysisOverlay = state.showCycles || !!blast
  const OVERLAY_DIM = 0.32
  files.forEach((file) => {
    const spotted = !!state.spotlight?.has(file)
    const spot = state.spotlight && !spotted ? SPOT_DIM : 1
    const ghost = (file.focus.ghost ? GHOST_OPACITY : 1) * spot

    if (rd) {
      const fd = rd.byFile.get(file)
      const st = fd.status
      const exists = st !== 'absent'
      const isDeletedGhost = st === 'deleted'
      const baseH = isDeletedGhost ? DELETED_GHOST_HEIGHT : towerHeight(Math.max(fd.locB, 1))
      file.st = st
      file.delta = fd
      file.exists = exists
      file.vis.target = exists ? baseH : 0
      file.vis.rTarget = exists ? (isDeletedGhost ? 0.55 : nodeRadius(Math.max(fd.locB, 1))) : 0

      const isChangeLens = state.lens === 'change'
      file.color =
        isChangeLens || isDeletedGhost
          ? new THREE.Color(theme.deltaColors[st] ?? theme.cleanFill)
          : lensColor(file, rd.toIndex)
      const lit = !isChangeLens || (st !== 'unchanged' && st !== 'absent')
      file.lit = lit
      const dimmed = file.focus.ghost || (!!state.spotlight && !spotted) || isDeletedGhost
      file.edgeColor = new THREE.Color(
        isDeletedGhost ? theme.deltaColors.deleted : lit || spotted ? theme.activeEdge : theme.cleanEdge,
      )

      const showCap = isChangeLens && (st === 'grew' || st === 'shrank')
      if (showCap) {
        const hA = towerHeight(Math.max(fd.locA, 1))
        const hB = baseH
        const rawFrac =
          st === 'grew' ? (hB - hA) / Math.max(0.01, hB) : (hA - hB) / Math.max(0.01, Math.max(hA, hB))
        const capFrac = Math.min(0.45, Math.max(0.14, rawFrac))
        file.tower.cap.visible = true
        file.tower.cap.scale.set(1.008, capFrac + 0.002, 1.008)
        file.tower.cap.position.y = 1 - capFrac
        file.tower.capMat.color.set(theme.deltaCapColors[st])
        file.tower.capMat.userData.base = dimmed ? 0.96 * ghost : 0.96
        file.tower.capMat.depthWrite = !dimmed
      } else {
        file.tower.cap.visible = false
      }

      file.mats.forEach(({ material, kind }) => {
        if (kind === 'fill') {
          material.color.copy(file.color)
          material.userData.base = isDeletedGhost ? DELETED_GHOST_FILL_OPACITY * ghost : dimmed ? 0.96 * ghost : 0.96
          material.depthWrite = !dimmed
        } else if (kind === 'edge') {
          material.color.copy(file.edgeColor)
          material.userData.base = (isDeletedGhost || lit || spotted ? 1 : 0.72) * ghost
        }
      })

      const maxCommit = Math.min(rd.toIndex, count - 1)
      file.slabs.forEach((slab) => {
        const shown = slab.ev.commit <= maxCommit
        slab.group.visible = shown && state.view === 'strata'
        const hot = slab.ev.commit > rd.fromIndex && slab.ev.commit <= maxCommit
        const color = commitColor(slab.ev.commit)
        slab.mats.edge.color.set(hot ? theme.activeEdge : theme.cleanEdge)
        slab.mats.fill.color.copy(color)
        slab.mats.fill.opacity = (hot ? 0.96 : 0.55) * ghost
        slab.mats.fill.depthWrite = !dimmed
        slab.mats.edge.opacity = (hot ? 1 : 0.5) * ghost
      })
      const shownSlabs = file.slabs.filter((s) => s.ev.commit <= maxCommit)
      file.strata.group.userData.height = shownSlabs.reduce((s, sl) => s + sl.group.scale.y + 0.04, 0)
      return
    }

    file.delta = null
    file.tower.cap.visible = false
    const st = stateAt(file, k, count)
    const exists = existsAt(file, k, count) || st === 'deleted'
    const loc = st === 'deleted' ? file.locAt[Math.max(0, k - 1)] : locAt(file, k, count)
    file.st = st
    file.exists = exists
    if (offboarding) {
      const impact = offboardingImpact(file, state.mutedAuthors)
      file.offboardExposed = impact.exposed
      file.offboardLost = impact.lostShare
    } else {
      file.offboardExposed = false
      file.offboardLost = 0
    }
    file.vis.target = exists ? towerHeight(Math.max(loc, 1)) : 0
    file.vis.rTarget = exists ? nodeRadius(Math.max(loc, 1)) : 0
    const isCyclic = state.showCycles && cycles.files.has(file.path)
    const blastHop = blast?.distances.get(file.path) ?? 0
    const isBlastOrigin = !!blast && file === state.selected
    if (isCyclic) {
      file.color = new THREE.Color(theme.cycleFill)
    } else if (blastHop > 0) {
      file.color = new THREE.Color(blastHopColor(blastHop))
    } else {
      file.color = lensColor(file, k)
    }
    const lit = offboarding ? file.offboardExposed : state.lens !== 'change' || st !== 'clean'
    const overlayHit = isCyclic || blastHop > 0 || isBlastOrigin
    file.lit = lit || overlayHit
    // A guide step spotlights some files: those read as lit, everything else fades back.
    const overlayMuted = hasAnalysisOverlay && !overlayHit && file !== state.selected
    const offboardDim = offboarding && !file.offboardExposed && !overlayHit
    const dimmed = file.focus.ghost || (!!state.spotlight && !spotted) || overlayMuted || offboardDim
    const overlayFade = overlayMuted ? OVERLAY_DIM : 1
    const offboardFade = offboardDim ? OFFBOARD_DIM : 1
    const finalGhost = ghost * overlayFade * offboardFade
    if (isCyclic) {
      file.edgeColor = new THREE.Color(theme.cycleEdge)
    } else {
      file.edgeColor = new THREE.Color(lit || spotted || overlayHit ? theme.activeEdge : theme.cleanEdge)
    }
    file.mats.forEach(({ material, kind }) => {
      if (kind === 'fill') {
        material.color.copy(file.color)
        material.userData.base = dimmed ? 0.96 * finalGhost : 0.96
        material.depthWrite = !dimmed
      } else if (kind === 'edge') {
        material.color.copy(file.edgeColor)
        material.userData.base = (lit || spotted || overlayHit ? 1 : 0.72) * finalGhost
      }
    })
    file.slabs.forEach((slab) => {
      const shown = slab.ev.commit <= Math.min(k, count - 1)
      slab.group.visible = shown && state.view === 'strata'
      const hot = slab.ev.commit === k
      const color = isCyclic
        ? new THREE.Color(theme.cycleFill)
        : blastHop > 0
          ? new THREE.Color(blastHopColor(blastHop))
          : commitColor(slab.ev.commit)
      slab.mats.edge.color.set(isCyclic ? theme.cycleEdge : hot || overlayHit ? theme.activeEdge : theme.cleanEdge)
      slab.mats.fill.color.copy(color)
      slab.mats.fill.opacity = (hot || overlayHit ? 0.96 : 0.88) * finalGhost
      slab.mats.fill.depthWrite = !dimmed
      slab.mats.edge.opacity = (hot || overlayHit ? 1 : 0.75) * finalGhost
    })
    const shownSlabs = file.slabs.filter((s) => s.ev.commit <= Math.min(k, count - 1))
    file.strata.group.userData.height = shownSlabs.reduce((s, sl) => s + sl.group.scale.y + 0.04, 0)
  })
  updateGraphEdges()
  refreshHud()
  refreshSelection()
}

function updateGraphEdges() {
  const { positions, colors, lines } = graphEdges
  const bg = scene.background
  const bgRgb = [bg.r, bg.g, bg.b]
  const blast = activeSceneBlast()
  const blastEdgeMap = blast ? new Map(blast.edges.map((e) => [`${e.from}\0${e.to}`, e.depth])) : null
  graph.edges.forEach(([from, to], i) => {
    const visible = from.exists && to.exists
    const a = from.vis.node
    const b = to.vis.node
    const key = `${from.path}\0${to.path}`
    const isCycleEdge = state.showCycles && cycleEdgeSet.has(key)
    const blastDepth = blastEdgeMap?.get(key) ?? 0
    const hot = from.lit && to.lit && state.lens === 'change'
    positions.set(visible ? [a.x, a.y, a.z, b.x, b.y, b.z] : [0, -999, 0, 0, -999, 0], i * 6)
    let from_c = hot ? theme.graphEdgeHot : theme.graphEdgeQuiet
    let to_c = hot ? theme.graphEdgeHotTo : theme.graphEdgeQuietTo
    let dim = from.focus.ghost || to.focus.ghost ? GHOST_OPACITY : 1
    if (isCycleEdge) {
      from_c = theme.graphEdgeCycle
      to_c = theme.graphEdgeCycle
      dim = 1
    } else if (blastDepth > 0) {
      const c = new THREE.Color(blastArcColor(blastDepth))
      from_c = [c.r, c.g, c.b]
      to_c = [c.r, c.g, c.b]
      dim = Math.max(0.45, 1 - (blastDepth - 1) * 0.18)
    } else if (state.showCycles || blast) {
      dim *= 0.28
    }
    // Blend dimmed edges toward the scene background so they recede in both Light and Dark modes.
    colors.set(
      [...from_c, ...to_c].map((c, idx) => bgRgb[idx % 3] + (c - bgRgb[idx % 3]) * dim),
      i * 6,
    )
  })
  lines.geometry.attributes.position.needsUpdate = true
  lines.geometry.attributes.color.needsUpdate = true
}

function rebuildLinks() {
  // Rebuilt every frame while the focus layout is moving, so free the old arcs' geometry.
  groups.links.children.forEach((line) => {
    line.geometry.dispose()
    line.material.dispose()
  })
  groups.links.clear()
  const arc = (a, b, color, opacity = 0.95) => {
    const mid = a.clone().lerp(b, 0.5)
    mid.y += 3 + a.distanceTo(b) * 0.25
    const pts = new THREE.QuadraticBezierCurve3(a, mid, b).getPoints(32)
    const line = new THREE.Line(
      new THREE.BufferGeometry().setFromPoints(pts),
      new THREE.LineBasicMaterial({ color, transparent: true, opacity }),
    )
    groups.links.add(line)
  }
  const selfLoopArc = (p, color, opacity = 0.95) => {
    const r = 1.6
    const pts = []
    for (let i = 0; i <= 24; i++) {
      const a = (i / 24) * Math.PI * 2
      pts.push(new THREE.Vector3(p.x + Math.sin(a) * r, p.y + 0.3 + (1 - Math.cos(a)) * r * 0.85, p.z + Math.sin(a) * r * 0.45))
    }
    const line = new THREE.Line(
      new THREE.BufferGeometry().setFromPoints(pts),
      new THREE.LineBasicMaterial({ color, transparent: true, opacity }),
    )
    groups.links.add(line)
  }

  // Circular import arcs in bold coral when Cycles mode is enabled.
  if (state.showCycles && cycles.edges.length) {
    const MAX_CYCLE_ARCS = 300
    let drawn = 0
    for (const edge of cycles.edges) {
      if (drawn >= MAX_CYCLE_ARCS) break
      const from = model.byPath.get(edge.from)
      const to = model.byPath.get(edge.to)
      if (!from?.exists || !to?.exists) continue
      if (from === to) selfLoopArc(currentPosition(from), theme.cycleArc, 0.95)
      else arc(currentPosition(from), currentPosition(to), theme.cycleArc, 0.95)
      drawn++
    }
  }

  const spotlit = state.spotlight ? [...state.spotlight] : []
  const file = state.selected ?? (spotlit.length === 1 ? spotlit[0] : null)
  if (!file && spotlit.length < 2) return
  if (!file) {
    // Several spotlit files: draw how they import one another, which is the flow a step points at.
    spotlit.forEach((a) =>
      a.cur?.imports.forEach((p) => {
        const b = model.byPath.get(p)
        if (a.exists && b?.exists && state.spotlight.has(b)) arc(currentPosition(a), currentPosition(b), theme.arcOut)
      }),
    )
    return
  }
  if (!file.cur) {
    // Even deleted files can have temporal coupling bridges to files that still exist at commit k.
    if (state.showCoupling && file.coupled?.length) addCouplingArcs(file)
    return
  }
  const from = currentPosition(file)
  file.cur.imports.forEach((p) => {
    const other = model.byPath.get(p)
    if (other?.exists && other !== file) arc(from, currentPosition(other), theme.arcOut)
  })

  const blast = activeSceneBlast()
  if (blast) {
    // Draw shortest-hop BFS spanning edges colored by depth, tapering opacity so deep waves stay readable.
    const MAX_BLAST_ARCS = 240
    const hopOpacities = [0.95, 0.8, 0.65, 0.5]
    let drawn = 0
    for (const edge of blast.edges) {
      if (drawn >= MAX_BLAST_ARCS) break
      const src = model.byPath.get(edge.from)
      const dst = model.byPath.get(edge.to)
      if (!src?.exists || !dst?.exists) continue
      const op = hopOpacities[Math.min(edge.depth - 1, hopOpacities.length - 1)]
      arc(currentPosition(src), currentPosition(dst), blastArcColor(edge.depth), op)
      drawn++
    }
    return
  }

  files
    .filter((f) => f.cur?.imports.includes(file.path) && f.exists && f !== file)
    .forEach((f) => arc(currentPosition(f), from, theme.arcIn))
  if (state.showCoupling && file.coupled?.length) addCouplingArcs(file)
}

function addCouplingArcs(file) {
  const from = currentPosition(file)
  const positions = []
  for (const neighbor of file.coupled) {
    const other = neighbor.file
    if (!other?.exists) continue
    const to = currentPosition(other)
    const chord = from.distanceTo(to)
    if (chord < 0.05) continue
    // Lift slightly above solid static import arcs so overlapping pairs stay legible.
    const mid = from.clone().lerp(to, 0.5)
    mid.y += 4.5 + chord * 0.32
    const curve = new THREE.QuadraticBezierCurve3(from, mid, to)
    const dashes = Math.max(7, Math.min(22, Math.round(chord * 0.45)))
    const step = 1 / dashes
    for (let d = 0; d < dashes; d++) {
      const t0 = d * step + step * 0.12
      const t1 = d * step + step * 0.72
      const tm = (t0 + t1) * 0.5
      const p0 = curve.getPoint(t0)
      const pm = curve.getPoint(tm)
      const p1 = curve.getPoint(t1)
      positions.push(p0.x, p0.y, p0.z, pm.x, pm.y, pm.z, pm.x, pm.y, pm.z, p1.x, p1.y, p1.z)
    }
  }
  if (!positions.length) return
  const geo = new LineSegmentsGeometry().setPositions(positions)
  const mat = new LineMaterial({
    color: theme.arcCoupling,
    linewidth: 2.2,
    transparent: true,
    opacity: 0.95,
  })
  mat.resolution.set(innerWidth, innerHeight)
  groups.links.add(new LineSegments2(geo, mat))
}

// Guide spotlight tags: a small callout over each lit block, so a phone (no hover card) can read
// what it is without a tap. One per spotlit file; the selected file already has its own label.
const spotTags = []
function syncSpotTags(anchors = []) {
  spotTags.splice(0).forEach((t) => (scene.remove(t.obj), t.el.remove()))
  const seen = new Set()
  anchors.forEach((a) => {
    const { path, symbol } = splitAnchor(a)
    const file = model.byPath.get(path)
    if (!file || seen.has(file)) return
    seen.add(file)
    const el = document.createElement('div')
    el.className = 'label spot'
    const base = file.path.split('/').at(-1)
    el.textContent = symbol ? `${base}#${symbol}` : base
    const obj = new CSS2DObject(el)
    scene.add(obj)
    spotTags.push({ file, obj, el })
  })
}
function placeSpotTags() {
  spotTags.forEach(({ file, obj }) => {
    const p = currentPosition(file)
    obj.position.set(p.x, p.y + 1.2, p.z)
    obj.visible = file.exists && file !== state.selected
  })
}

// File name tags: with no hover on a touch screen, the way to find a file is to read the blocks.
// Once the camera is close enough, the nearest files in view get their name over the tower. A small
// pool of labels is reused (a repo can have thousands of files) and a greedy screen-space pass drops
// any tag that would sit on top of a nearer one.
const NAME_TAGS = 40
const nameTags = Array.from({ length: NAME_TAGS }, () => {
  const el = document.createElement('div')
  el.className = 'label name'
  const obj = new CSS2DObject(el)
  obj.visible = false
  scene.add(obj)
  return { el, obj, file: null }
})
const _tagPos = new THREE.Vector3()
let tagTick = 0
function updateNameTags() {
  if (tagTick++ % 4) return
  const hide = () => nameTags.forEach((t) => ((t.obj.visible = false), (t.file = null)))
  // Perspective: judged per file by its own distance (zooming toward the cursor leaves the orbit
  // target far away). Orthographic has no distance, so the view's span stands in.
  const ortho = camera.isOrthographicCamera
  if (state.view === 'graph' || (ortho && ORTHO_HALF / camera.zoom >= city.size * 0.4)) return hide()
  const reach2 = (city.size * 1.2) ** 2
  const cov = covered() // keep tags out from under the dock, timeline and file panel
  // The label layer paints over the HUD, so skip any tag that would land on a visible HUD box.
  const huds = ['hud-tree', 'hud-cycles', 'hud-views', 'hud-camera', 'hud-legend', 'hud-timeline', 'guide']
    .map((id) => $(id))
    .filter((e) => e && e.getClientRects().length)
    .map((e) => e.getBoundingClientRect())
  const spot = new Set(spotTags.map((t) => t.file))
  const halfW = innerWidth / 2
  const halfH = innerHeight / 2
  const cand = []
  files.forEach((file) => {
    if (!file.exists || file === state.selected || spot.has(file) || !inFocus(file.path)) return
    const p = currentPosition(file)
    p.y += 1.2
    const d2 = p.distanceToSquared(camera.position)
    if (!ortho && d2 > reach2) return
    if (!ortho && d2 > reach2) return
    _tagPos.copy(p).project(camera)
    if (_tagPos.z > 1 || Math.abs(_tagPos.x) > 1 || Math.abs(_tagPos.y) > 1) return
    const px = (_tagPos.x + 1) * halfW
    const py = (1 - _tagPos.y) * halfH
    if (px < 40 || px > innerWidth - cov.right - 40 || py < cov.top + 12 || py > innerHeight - cov.bottom - 12) return
    if (huds.some((r) => px > r.left - 30 && px < r.right + 30 && py > r.top - 8 && py < r.bottom + 8)) return
    cand.push({ file, p, d2, sx: px, sy: py })
  })
  cand.sort((a, b) => a.d2 - b.d2)
  const taken = []
  let n = 0
  for (const c of cand) {
    if (n >= NAME_TAGS) break
    const name = c.file.path.split('/').at(-1)
    const w = name.length * 6.5 + 12
    const hit = taken.some((r) => Math.abs(r.sx - c.sx) < (r.w + w) / 2 && Math.abs(r.sy - c.sy) < 16)
    if (hit) continue
    taken.push({ sx: c.sx, sy: c.sy, w })
    const t = nameTags[n++]
    if (t.file !== c.file) {
      t.file = c.file
      t.el.textContent = name
    }
    t.obj.position.copy(c.p)
    t.obj.visible = true
  }
  for (; n < NAME_TAGS; n++) (nameTags[n].obj.visible = false), (nameTags[n].file = null)
}

function refreshSelection() {
  const file = state.selected
  beam.visible = selLabel.visible = !!file
  if (!file) return rebuildLinks()
  const p = currentPosition(file)
  beam.position.set(p.x, 0, p.z)
  if (state.view === 'graph') beam.position.y = p.y
  else beam.position.y = 0
  selLabel.position.set(p.x, p.y + 1.2, p.z)
  selLabelEl.textContent = file.path
  rebuildLinks()
}

function setView(id) {
  state.view = id
  groups.city.visible = id === 'city'
  groups.graph.visible = id === 'graph'
  groups.strata.visible = id === 'strata'
  floorOutlines.visible = id !== 'graph'
  floor.visible = id !== 'graph'
  buildButtons()
  applyState()
  frameView()
}

function setLens(id) {
  state.lens = id
  buildButtons()
  applyState()
}

function setCommit(k) {
  state.k = Math.max(0, Math.min(count, k))
  $('timeline').value = state.k
  applyState()
  if (state.selected && (state.tab !== 'code' || state.compareBase !== null)) renderPanel()
}

// Directions from the target toward the camera. TOP leans a hair toward +z so OrbitControls keeps
// north up instead of hitting its straight-down singularity.
const PRESETS = {
  top: new THREE.Vector3(0, 1, 0.0001).normalize(),
  iso: new THREE.Vector3(0.9, 0.8, 1.0).normalize(),
  front: new THREE.Vector3(0, 0.35, 1).normalize(),
  side: new THREE.Vector3(1, 0.35, 0).normalize(),
}

let tween = null
// Swings the camera around the moving target (direction slerps, distance lerps) rather than
// cutting a straight line through the city, which matters most going to and from TOP.
function flyTo(position, target, { seconds = 0.9, zoom = camera.zoom, onDone = null } = {}) {
  const fromOffset = camera.position.clone().sub(controls.target)
  const toOffset = position.clone().sub(target)
  const toDir = toOffset.clone().normalize()
  const fromDir = fromOffset.lengthSq() > 1e-9 ? fromOffset.clone().normalize() : toDir
  tween = {
    t: 0,
    seconds,
    fromTarget: controls.target.clone(),
    toTarget: target,
    fromDir,
    turn: new THREE.Quaternion().setFromUnitVectors(fromDir, toDir),
    fromDist: fromOffset.length(),
    toDist: toOffset.length(),
    fromZoom: camera.zoom,
    toZoom: zoom,
    onDone,
  }
}

function stepTween(dt) {
  tween.t = Math.min(1, tween.t + dt / tween.seconds)
  const e = 1 - Math.pow(1 - tween.t, 3)
  controls.target.lerpVectors(tween.fromTarget, tween.toTarget, e)
  const dir = tween.fromDir.clone().applyQuaternion(new THREE.Quaternion().slerp(tween.turn, e))
  const dist = THREE.MathUtils.lerp(tween.fromDist, tween.toDist, e)
  camera.position.copy(controls.target).addScaledVector(dir, dist)
  if (camera.isOrthographicCamera) {
    camera.zoom = THREE.MathUtils.lerp(tween.fromZoom, tween.toZoom, e)
    camera.updateProjectionMatrix()
  }
  if (tween.t < 1) return
  const done = tween.onDone
  tween = null
  done?.()
}

const viewDir = () => camera.position.clone().sub(controls.target).normalize()

// Camera placement that fits box when looking along dir (target -> camera) with the current camera.
function fitView(box, dir, margin = 1.12) {
  const center = box.getCenter(new THREE.Vector3())
  const up0 = Math.abs(dir.y) > 0.99 ? new THREE.Vector3(0, 0, -1) : new THREE.Vector3(0, 1, 0)
  const right = new THREE.Vector3().crossVectors(up0, dir).normalize()
  const up = new THREE.Vector3().crossVectors(dir, right)
  let halfW = 0
  let halfH = 0
  let depth = 0
  for (const x of [box.min.x, box.max.x])
    for (const y of [box.min.y, box.max.y])
      for (const z of [box.min.z, box.max.z]) {
        const v = new THREE.Vector3(x, y, z).sub(center)
        halfW = Math.max(halfW, Math.abs(v.dot(right)))
        halfH = Math.max(halfH, Math.abs(v.dot(up)))
        depth = Math.max(depth, v.dot(dir))
      }
  halfW = Math.max(halfW * margin, 1)
  halfH = Math.max(halfH * margin, 1)
  // Fit into the part of the screen the code panel doesn't cover.
  const cov = covered()
  const aspect = (innerWidth - cov.right) / innerHeight
  const tall = (innerHeight - cov.top - cov.bottom) / innerHeight // share of the height left free (phone sheets)
  if (camera.isOrthographicCamera) {
    // Distance only has to clear the tallest thing in the box; zoom sets the size.
    const zoom = Math.min((ORTHO_HALF * aspect) / halfW, (ORTHO_HALF * tall) / halfH)
    return { position: center.clone().addScaledVector(dir, Math.max(city.size * 0.8, depth + 10)), target: center, zoom }
  }
  const tan = Math.tan(THREE.MathUtils.degToRad(perspCamera.fov / 2))
  const dist = depth + Math.max(halfH / (tan * tall), halfW / (tan * aspect))
  return { position: center.clone().addScaledVector(dir, dist), target: center, zoom: 1 }
}

// Height of a file as it will settle (not mid-animation), for framing.
const settledTop = (f) =>
  (state.view === 'strata' ? f.strata.group.userData.height ?? 0 : f.vis.target) * f.focus.squash

// What the camera presets frame: the focused folder, or the whole repo.
function scopeBox() {
  const scoped = files.filter((f) => f.exists && inFocus(f.path))
  const box = new THREE.Box3()
  if (state.view === 'graph') {
    scoped.forEach((f) => box.expandByPoint(new THREE.Vector3(f.graphPos.x, f.graphPos.y, f.graphPos.z)))
    if (box.isEmpty()) files.forEach((f) => box.expandByPoint(new THREE.Vector3(f.graphPos.x, f.graphPos.y, f.graphPos.z)))
    return box.expandByScalar(2)
  }
  const d = districtByPath.get(state.focus)
  const half = city.size / 2
  box.min.set(d ? d.x - d.w / 2 : -half, 0, d ? d.z - d.d / 2 : -half)
  box.max.set(d ? d.x + d.w / 2 : half, 1, d ? d.z + d.d / 2 : half)
  scoped.forEach((f) => (box.max.y = Math.max(box.max.y, settledTop(f))))
  return box
}

function fileBox(file) {
  if (state.view === 'graph') {
    const p = file.vis.node
    return new THREE.Box3().setFromCenterAndSize(p, new THREE.Vector3(10, 10, 10))
  }
  const x = file.pos.x + file.focus.off.x
  const z = file.pos.z + file.focus.off.z
  return new THREE.Box3(new THREE.Vector3(x - 5, 0, z - 5), new THREE.Vector3(x + 5, Math.max(4, settledTop(file)), z + 5))
}

function flyToFit(box, dir, opts = {}) {
  const { position, target, zoom } = fitView(box, dir)
  flyTo(position, target, { zoom, ...opts })
}

function viewFrom(name, box = scopeBox()) {
  if (state.fly) setFly(false)
  if (state.orthoAuto && name !== 'top') setOrtho(false)
  const toOrtho = name === 'top' && !camera.isOrthographicCamera
  // Fly in perspective, then flatten once looking straight down: the swap keeps the framing.
  flyToFit(box, PRESETS[name], { onDone: toOrtho ? () => setOrtho(true, { auto: true }) : null })
}

function frameView() {
  flyToFit(scopeBox(), viewDir())
}

function frameSelection() {
  if (state.fly) setFly(false)
  if (state.selected) focusFile(state.selected)
  else frameView()
}

function focusFile(file) {
  flyToFit(fileBox(file), viewDir())
}

function resetView() {
  setFocus('', { frame: false })
  if (camera.isOrthographicCamera) setOrtho(false)
  viewFrom('iso')
}

// Swap between the perspective and orthographic cameras without the picture jumping: the
// visible height at the orbit target is kept.
function setOrtho(on, { auto = false } = {}) {
  state.orthoAuto = on && auto
  $('cam-ortho').classList.toggle('active', on)
  if (on === camera.isOrthographicCamera) return
  if (on && state.fly) setFly(false)
  const target = controls.target
  const offset = camera.position.clone().sub(target)
  const dir = offset.clone().normalize()
  const tan = Math.tan(THREE.MathUtils.degToRad(perspCamera.fov / 2))
  const next = on ? orthoCamera : perspCamera
  if (on) {
    orthoCamera.zoom = ORTHO_HALF / Math.max(0.5, offset.length() * tan)
    orthoCamera.position.copy(target).addScaledVector(dir, Math.max(offset.length(), city.size * 0.8))
  } else {
    perspCamera.position.copy(target).addScaledVector(dir, ORTHO_HALF / orthoCamera.zoom / tan)
  }
  next.quaternion.copy(camera.quaternion)
  next.updateProjectionMatrix()
  camera = next
  controls.object = camera
  viewHelper.camera = camera
  controls.update()
}

const idleCursor = () => (state.mapMode ? 'grab' : 'default')

function setMapMode(on) {
  state.mapMode = on
  controls.mouseButtons = on ? MAP_BUTTONS : ORBIT_BUTTONS
  controls.touches = on ? MAP_TOUCHES : ORBIT_TOUCHES
  $('cam-hint').innerHTML = on ? 'drag <b>pan</b> · right-drag <b>rotate</b>' : 'drag <b>orbit</b> · right-drag <b>pan</b>'
  if (!mouse.down) renderer.domElement.style.cursor = state.hovered ? 'pointer' : idleCursor()
}

// Rigid block that a path moves with when the focus pushes things apart: the child of the deepest
// folder it shares with the focus. Moving whole sibling folders keeps each one intact.
function blockRect(path) {
  const focusParts = state.focus.split('/')
  const parts = path.split('/')
  let i = 0
  while (i < focusParts.length && parts[i] === focusParts[i]) i++
  const block = parts.slice(0, i + 1).join('/')
  const d = districtByPath.get(block)
  if (d) return rectOf(d)
  const f = model.byPath.get(block).pos
  return { minX: f.x - f.w / 2, maxX: f.x + f.w / 2, minZ: f.z - f.d / 2, maxZ: f.z + f.d / 2 }
}

const rectOf = (d) => ({ minX: d.x - d.w / 2, maxX: d.x + d.w / 2, minZ: d.z - d.d / 2, maxZ: d.z + d.d / 2 })

// Opens a gap around the focus box: anything wholly to one side slides that way by gap. The shift
// only depends on which side a block sits, so blocks that didn't overlap still don't.
const EPS = 1e-6
function shiftOf(r, box, gap) {
  return {
    x: r.minX >= box.maxX - EPS ? gap : r.maxX <= box.minX + EPS ? -gap : 0,
    z: r.minZ >= box.maxZ - EPS ? gap : r.maxZ <= box.minZ + EPS ? -gap : 0,
  }
}

function districtTarget(d, focused) {
  if (!focused || inFocus(d.path)) return { x: d.x, z: d.z, w: d.w, d: d.d }
  const box = rectOf(focused)
  const gap = focusGap(focused)
  if (state.focus.startsWith(`${d.path}/`)) {
    // An ancestor of the focus holds blocks on several sides, so it stretches instead of moving.
    const r = rectOf(d)
    const minX = r.minX - (r.minX < box.minX - EPS ? gap : 0)
    const maxX = r.maxX + (r.maxX > box.maxX + EPS ? gap : 0)
    const minZ = r.minZ - (r.minZ < box.minZ - EPS ? gap : 0)
    const maxZ = r.maxZ + (r.maxZ > box.maxZ + EPS ? gap : 0)
    return { x: (minX + maxX) / 2, z: (minZ + maxZ) / 2, w: maxX - minX, d: maxZ - minZ }
  }
  const s = shiftOf(blockRect(d.path), box, gap)
  return { x: d.x + s.x, z: d.z + s.z, w: d.w, d: d.d }
}

function computeFocus() {
  const focused = districtByPath.get(state.focus) ?? null
  // In the graph there is no layout to push apart; keep the focus's direct imports lit instead.
  const near = new Set()
  if (state.view === 'graph' && focused)
    graph.edges.forEach(([a, b]) => {
      if (inFocus(a.path)) near.add(b)
      if (inFocus(b.path)) near.add(a)
    })
  files.forEach((f) => {
    const inside = inFocus(f.path)
    f.focus.ghost = !inside && !near.has(f)
    f.focus.squash = inside ? 1 : GHOST_HEIGHT
    f.focus.off = inside || !focused ? { x: 0, z: 0 } : shiftOf(blockRect(f.path), rectOf(focused), focusGap(focused))
  })
  city.districts.forEach((d) => (d.target = districtTarget(d, focused)))
}

function setFocus(path, { frame = true } = {}) {
  state.focus = path
  applyState()
  if (frame) frameView()
  renderUpButton()
}

// Phone-only (CSS hides it elsewhere): the map has no Esc or Backspace there, so a visible way out
// of a focused folder, labelled with where it goes.
function renderUpButton() {
  const up = $('up-button')
  up.hidden = !state.focus
  if (!state.focus) return
  const parent = state.focus.includes('/') ? state.focus.slice(0, state.focus.lastIndexOf('/')) : ''
  up.textContent = `↑ ${parent ? parent.split('/').at(-1) : repoName.split('/').at(-1)}`
}
$('up-button').onclick = focusUp

function focusUp() {
  if (!state.focus) return
  setFocus(state.focus.includes('/') ? state.focus.slice(0, state.focus.lastIndexOf('/')) : '')
}

let hotDistrict = null
function highlightDistrict(path) {
  hotDistrict = path ? districtByPath.get(path) ?? null : null
}

const raycaster = new THREE.Raycaster()
const pointer = new THREE.Vector2()
function pickables() {
  if (state.view === 'city') return files.filter((f) => f.exists).map((f) => f.tower.pick)
  if (state.view === 'graph') return files.filter((f) => f.exists).map((f) => f.node.pick)
  return files.flatMap((f) => f.slabs.filter((s) => s.group.visible).map((s) => s.pick))
}

function pickAt(x, y) {
  pointer.set((x / innerWidth) * 2 - 1, -(y / innerHeight) * 2 + 1)
  raycaster.setFromCamera(pointer, camera)
  groups.city.updateMatrixWorld(true)
  groups.graph.updateMatrixWorld(true)
  groups.strata.updateMatrixWorld(true)
  return raycaster.intersectObjects(pickables(), false)[0]?.object.userData.file ?? null
}

// File panel size. Phone: a bottom sheet that snaps to peek / half / full by dragging the grip (or
// double-tapping it); a markdown file opens at 72% (the scene stays visible above it), until the user
// has picked a height themselves. Desktop: the grip on the left edge drags the width.
const SHEET_SNAPS = [0.34, 0.55, 0.72, 0.9]
const sheet = { frac: SHEET_SNAPS[1], picked: false }
function setSheet(frac) {
  sheet.frac = frac
  const el = $('panel')
  el.style.setProperty('--panel-h', `${Math.round(frac * 100)}vh`)
  el.classList.toggle('peek', frac <= SHEET_SNAPS[0] + 0.01)
}
function initPanelResize() {
  const el = $('panel')
  const grip = $('panel-grip')
  let drag = null
  grip.addEventListener('pointerdown', (e) => {
    grip.setPointerCapture(e.pointerId)
    drag = { phone: phoneMq.matches, moved: false }
    el.classList.add('dragging')
    e.preventDefault()
  })
  grip.addEventListener('pointermove', (e) => {
    if (!drag) return
    drag.moved = true
    if (drag.phone) {
      setSheet(Math.min(0.95, Math.max(0.2, (innerHeight - e.clientY) / innerHeight)))
    } else {
      document.documentElement.style.setProperty('--panel-w', `${Math.round(Math.min(innerWidth * 0.8, Math.max(320, innerWidth - e.clientX)))}px`)
    }
  })
  const end = () => {
    if (!drag) return
    el.classList.remove('dragging')
    if (drag.phone && drag.moved) {
      const near = SHEET_SNAPS.reduce((a, b) => (Math.abs(b - sheet.frac) < Math.abs(a - sheet.frac) ? b : a))
      setSheet(near)
      sheet.picked = true
    }
    drag = null
  }
  grip.addEventListener('pointerup', end)
  grip.addEventListener('pointercancel', end)
  grip.addEventListener('dblclick', () => {
    if (phoneMq.matches) {
      const i = SHEET_SNAPS.findIndex((f) => Math.abs(f - sheet.frac) < 0.02)
      setSheet(SHEET_SNAPS[(i + 1) % SHEET_SNAPS.length])
      sheet.picked = true
    } else document.documentElement.style.removeProperty('--panel-w')
  })
}
initPanelResize()

function select(file, { focus = false } = {}) {
  const prevBlastActive = !!activeSceneBlast()
  state.selected = file
  state.historyFocusCommit = null
  if (file) {
    renderPanel()
    if (phoneMq.matches && !sheet.picked) setSheet(state.tab === 'read' ? SHEET_SNAPS[2] : SHEET_SNAPS[1])
    $('panel').classList.remove('closed')
    document.body.classList.add('panel-open')
    setPop('')
    if (focus) focusFile(file)
  } else {
    $('panel').classList.add('closed')
    document.body.classList.remove('panel-open')
  }
  if (prevBlastActive || activeSceneBlast()) applyState()
  else {
    refreshSelection()
    renderTree()
    renderLegend()
    if (state.showCycles) renderCyclesPanel()
  }
}

function setBlastDepth(depth) {
  state.blastDepth = depth
  if (depth > 1) state.blastOn = true
  else if (!state.blastOn) state.blastOn = true
  applyState()
  if (state.selected) renderPanel()
}

function toggleBlast() {
  state.blastOn = !state.blastOn
  if (!state.blastOn) state.blastDepth = 1
  applyState()
  if (state.selected) renderPanel()
}

function toggleCycles(force = null) {
  state.showCycles = force === null ? !state.showCycles : !!force
  applyState()
  renderCyclesPanel()
}

function renderCyclesPanel() {
  const btn = $('cycles-toggle')
  const badge = $('cycles-badge')
  const panel = $('hud-cycles')
  badge.textContent = String(cycles.groups.length)
  badge.classList.toggle('has-cycles', cycles.groups.length > 0)
  btn.classList.toggle('active', state.showCycles)
  btn.title = cycles.groups.length
    ? `${cycles.groups.length} circular import ${cycles.groups.length === 1 ? 'cycle' : 'cycles'} (${cycles.files.size} files)`
    : 'no circular import cycles detected'
  panel.hidden = !state.showCycles
  if (!state.showCycles) return
  $('cycles-title').textContent = cycles.groups.length
    ? `CYCLES · ${cycles.groups.length} (${cycles.files.size} files)`
    : 'CYCLES · NONE'
  const list = $('cycles-list')
  if (!cycles.groups.length) {
    list.innerHTML = '<div class="dim">No circular import cycles detected.</div>'
    return
  }
  list.innerHTML = cycles.groups
    .map((group, idx) => {
      const label = group.length === 1 ? `SELF-LOOP #${idx + 1}` : `CYCLE #${idx + 1} · ${group.length} files`
      const rows = group
        .map((p) => {
          const sel = state.selected?.path === p ? ' sel' : ''
          return `<button class="cycle-row${sel}" data-cycle-path="${esc(p)}" title="${esc(p)}"><span class="cycle-dot"></span><span class="nm">${esc(p)}</span></button>`
        })
        .join('')
      return `<div class="cycle-group"><div class="cycle-group-head">${label}</div>${rows}</div>`
    })
    .join('')
  list.querySelectorAll('[data-cycle-path]').forEach((el) => {
    el.onclick = () => {
      const target = model.byPath.get(el.dataset.cyclePath)
      if (target) select(target, { focus: true })
    }
  })
>>>>>>> 7ef01c8 (feat: add transitive blast radius and import cycle detection)
}

function fmtTooltip(file) {
  if (state.rangeDelta && file.delta) {
    const fd = file.delta
    const cls = DELTA_CLASSES[fd.status] ?? 'dim'
    const touches = fd.touchingCommits.length
    const wtNote = fd.dirtyInWorktree ? (touches ? ' + worktree' : 'worktree') : ''
    const touchText =
      touches || wtNote
        ? `${touches ? `${touches} commit${touches === 1 ? '' : 's'}` : ''}${wtNote} in range`
        : 'untouched in range'
    const churn = fd.addedLines || fd.deletedLines ? ` · <span class="add">+${fd.addedLines}</span> <span class="del">−${fd.deletedLines}</span>` : ''
    return `<div class="p">${esc(file.path)}</div>
      <div>${esc(file.lang)} · ${fd.locA} → ${fd.locB} lines (${fmtSigned(fd.deltaLoc)})${churn}</div>
      <div class="${cls}">${esc(fd.status.toUpperCase())}</div>
      <div class="dim">${esc(touchText)}</div>`
  }
  const st = file.st
  const last = file.events.at(-1)
  const lastCommit = last ? commits[last.commit] : null
  const own = file.ownership
  let extra = ''
  if (state.lens === 'ownership' && own?.primaryAuthor) {
    const pct = Math.round(own.topShare * 100)
    const exp =
      state.mutedAuthors.size > 0 && file.offboardExposed
        ? ` · <span class="del">EXPOSED (${Math.round(file.offboardLost * 100)}% lost)</span>`
        : ''
    extra = `<div>owner: <b>${esc(own.primaryAuthor)}</b> (${pct}% · ${own.source})${exp}</div>`
  } else if (state.lens === 'busfactor' && own) {
    const risk = Math.round(own.busFactorRisk * 100)
    const who = own.primaryAuthor ? ` · ${esc(own.primaryAuthor)} ${Math.round(own.topShare * 100)}%` : ''
    extra = `<div>bus factor risk: <b>${risk}%</b>${who}</div>`
  }
  return `<div class="p">${esc(file.path)}</div>
    <div>${esc(file.lang)} · ${locAt(file, state.k, count)} lines · ${file.events.length} commits</div>
    <div class="${st === 'clean' ? 'dim' : st === 'deleted' ? 'del' : st === 'modified' ? 'mod' : 'add'}">${esc(st.toUpperCase())}</div>
    ${extra}
    ${lastCommit ? `<div class="dim">last: ${esc(lastCommit.short)} ${esc(lastCommit.subject)}</div>` : ''}`
}

// Phone layout: the dock's buttons open one popover (views, files, camera, legend) at a time, and
// touching the map closes it. On desktop the dock is display:none and data-pop has no CSS effect.
function setPop(name) {
  if (name) document.body.dataset.pop = name
  else delete document.body.dataset.pop
  document.querySelectorAll('#hud-dock [data-pop]').forEach((b) => b.classList.toggle('active', b.dataset.pop === name))
}
document.querySelectorAll('#hud-dock [data-pop]').forEach((b) => {
  b.onclick = () => setPop(document.body.dataset.pop === b.dataset.pop ? '' : b.dataset.pop)
})

const mouse = { x: 0, y: 0, down: null, moved: false }
renderer.domElement.addEventListener('pointerdown', (e) => {
  setPop('')
  mouse.down = { x: e.clientX, y: e.clientY }
  if (state.mapMode && e.button === 0) renderer.domElement.style.cursor = 'grabbing'
})
renderer.domElement.addEventListener('pointermove', (e) => {
  mouse.x = e.clientX
  mouse.y = e.clientY
})
renderer.domElement.addEventListener('pointerup', (e) => {
  const d = mouse.down
  mouse.down = null
  renderer.domElement.style.cursor = state.hovered ? 'pointer' : idleCursor()
  if (!d || Math.hypot(e.clientX - d.x, e.clientY - d.y) > 5) return
  if (state.fly) {
    select(pickAt(innerWidth / 2, innerHeight / 2))
    return
  }
  if (overGizmo(e)) {
    // An axis click takes over from any camera flight still in progress.
    if (viewHelper.handleClick(e)) tween = null
    return
  }
  select(pickAt(e.clientX, e.clientY))
})
// First double-click focuses the file's folder; once that folder is focused it flies to the file.
renderer.domElement.addEventListener('dblclick', (e) => {
  if (overGizmo(e)) return
  const file = pickAt(e.clientX, e.clientY)
  if (!file) return
  if (state.view !== 'graph' && file.dir && file.dir !== state.focus) {
    select(file)
    setFocus(file.dir)
  } else select(file, { focus: true })
})

function overGizmo(e) {
  const r = $('gizmo').getBoundingClientRect()
  return e.clientX >= r.left && e.clientX <= r.right && e.clientY >= r.top && e.clientY <= r.bottom
}

let hoverTimer = 0
function updateHover(dt) {
  hoverTimer -= dt
  if (hoverTimer > 0 || mouse.down || $('menu').hidden === false) return
  hoverTimer = 0.05
  const at = state.fly ? [innerWidth / 2, innerHeight / 2] : [mouse.x, mouse.y]
  const file = pickAt(at[0], at[1])
  if (file !== state.hovered) {
    state.hovered = file
    renderer.domElement.style.cursor = file ? 'pointer' : idleCursor()
  }
  const tip = $('tooltip')
  tip.hidden = !file
  if (file) {
    tip.innerHTML = fmtTooltip(file)
    tip.style.left = `${Math.min(at[0] + 16, innerWidth - 380)}px`
    tip.style.top = `${Math.min(at[1] + 16, innerHeight - 120)}px`
  }
}

const keys = new Set()
const flyState = { yaw: 0, pitch: 0 }
function setFly(on) {
  if (on && camera.isOrthographicCamera) setOrtho(false)
  state.fly = on
  $('fly-toggle').classList.toggle('active', on)
  $('crosshair').hidden = !on
  controls.enabled = !on
  if (on) {
    const e = new THREE.Euler().setFromQuaternion(camera.quaternion, 'YXZ')
    flyState.yaw = e.y
    flyState.pitch = e.x
    renderer.domElement.requestPointerLock()
  } else {
    if (document.pointerLockElement) document.exitPointerLock()
    const forward = new THREE.Vector3(0, 0, -1).applyQuaternion(camera.quaternion)
    controls.target.copy(camera.position).add(forward.multiplyScalar(25))
    controls.update()
  }
}
document.addEventListener('pointerlockchange', () => {
  if (state.fly && !document.pointerLockElement) setFly(false)
})
document.addEventListener('mousemove', (e) => {
  if (!state.fly || !document.pointerLockElement) return
  flyState.yaw -= e.movementX * 0.0022
  flyState.pitch = Math.max(-1.5, Math.min(1.5, flyState.pitch - e.movementY * 0.0022))
  camera.quaternion.setFromEuler(new THREE.Euler(flyState.pitch, flyState.yaw, 0, 'YXZ'))
})

function stepFly(dt) {
  const speed = (keys.has('shift') ? 60 : 18) * dt
  const forward = new THREE.Vector3(0, 0, -1).applyQuaternion(camera.quaternion)
  const right = new THREE.Vector3(1, 0, 0).applyQuaternion(camera.quaternion)
  const move = new THREE.Vector3()
  if (keys.has('w')) move.add(forward)
  if (keys.has('s')) move.sub(forward)
  if (keys.has('d')) move.add(right)
  if (keys.has('a')) move.sub(right)
  if (keys.has('e')) move.y += 1
  if (keys.has('q')) move.y -= 1
  camera.position.addScaledVector(move, speed)
}

function buildButtons() {
  const make = (list, active) =>
    list
      .map((o) => `<button class="chip ${o.id === active ? 'active' : ''}" data-id="${o.id}" title="${o.hint}">${o.label}</button>`)
      .join('')
  const wire = (el, onPick) => el.querySelectorAll('button').forEach((b) => (b.onclick = () => onPick(b.dataset.id)))
  ;[
    [$('view-buttons'), VIEWS, state.view, setView],
    [$('lens-buttons'), LENSES, state.lens, setLens],
  ].forEach(([el, list, active, onPick]) => {
    el.innerHTML = make(list, active)
    wire(el, onPick)
  })
}

function refreshHud() {
  const k = state.k
  const rd = state.rangeDelta
  const dirty = files.filter((f) => f.cur && f.cur.status !== 'clean').length
  const historyNote = model.data.truncated ? ` · last ${count} commits` : ''
  const treeNote = model.data.treeTruncated ? ' · tree truncated' : ''
  $('repo-meta').textContent = `${model.data.repo} @ ${model.data.branch} · ${model.data.head} · ${files.length} files${historyNote}${treeNote}${dirty ? ` · ${dirty} dirty` : ''}`

  const pinBtn = $('pin-base')
  const wholePrBtn = $('whole-pr')
  const rangeBadge = $('range-badge')
  const rangeHighlight = $('range-highlight')
  const pinMarker = $('pin-marker')

  const prTargetB = count > 1 ? count - 1 : count
  wholePrBtn.hidden = !model.data.pull || count === 0
  wholePrBtn.classList.toggle('active', !!rd && state.compareBase === 0 && state.k === prTargetB)
  pinBtn.classList.toggle('active', rd !== null)

  const info = $('commit-info')
  if (rd) {
    const shortA = stopLabel(rd.fromIndex)
    const shortB = stopLabel(rd.toIndex)
    rangeBadge.hidden = false
    $('range-label').textContent = `${shortA} → ${shortB}`

    const pct = (idx) => (count > 0 ? (idx / count) * 100 : 0)
    const pinPct = pct(state.compareBase)
    pinMarker.hidden = false
    pinMarker.style.left = `calc(${pinPct}% + ${8 - (pinPct / 100) * 16}px)`

    const leftPct = pct(rd.fromIndex)
    const rightPct = pct(rd.toIndex)
    rangeHighlight.hidden = false
    rangeHighlight.style.left = `calc(${leftPct}% + ${8 - (leftPct / 100) * 16}px)`
    rangeHighlight.style.width = `max(2px, calc(${rightPct - leftPct}% - ${((rightPct - leftPct) / 100) * 16}px))`

    const s = rd.summary
    const parts = [
      s.added && `<span class="add">+${s.added} added</span>`,
      s.grew && `<span class="grew">↑${s.grew} grew</span>`,
      s.shrank && `<span class="shrank">↓${s.shrank} shrank</span>`,
      s.modified && `<span class="mod">~${s.modified} mod</span>`,
      s.deleted && `<span class="del">−${s.deleted} del</span>`,
    ].filter(Boolean)
    const deltaCls = s.totalDeltaLoc > 0 ? 'add' : s.totalDeltaLoc < 0 ? 'del' : 'dim'
    info.innerHTML = parts.length
      ? `<b>DELTA</b> ${parts.join(' · ')} <span class="dim">·</span> <span class="${deltaCls}">${fmtSigned(s.totalDeltaLoc)} LOC</span>`
      : `<b>DELTA</b> <span class="dim">no changes between ${esc(shortA)} and ${esc(shortB)}</span>`
  } else {
    rangeBadge.hidden = true
    rangeHighlight.hidden = true
    pinMarker.hidden = true
    if (k >= count) {
      info.innerHTML = `<b>WORKTREE</b> uncommitted changes vs HEAD — ${dirty} file${dirty === 1 ? '' : 's'}`
    } else {
      const c = commits[k]
      const add = c.files.reduce((s, f) => s + f.add, 0)
      const del = c.files.reduce((s, f) => s + f.del, 0)
      info.innerHTML = `<b>${esc(c.short)}</b> ${esc(c.subject)} <span class="dim">— ${esc(c.author)} ${esc(c.date.slice(0, 10))} · ${c.files.length} files <span class="add">+${add}</span> <span class="del">−${del}</span></span>`
    }
  }
  renderTree()
  renderLegend()
  renderCyclesPanel()
}

const CHANGE_TAGS = { added: '+', untracked: '?', modified: '~', staged: '●', deleted: '−' }
const CHANGE_CLASSES = { added: 'add', untracked: 'new', modified: 'mod', staged: 'add', deleted: 'del' }
const DELTA_TAGS = { added: '+', grew: '↑', shrank: '↓', modified: '~', deleted: '−' }
const DELTA_CLASSES = { added: 'add', grew: 'grew', shrank: 'shrank', modified: 'mod', deleted: 'del', unchanged: 'dim', absent: 'dim' }
const isChanged = (f) => (state.rangeDelta ? f.st in DELTA_TAGS : f.st in CHANGE_TAGS)
const isOpen = (path) => state.open.get(path) ?? state.changedOnly

// Folder tree rooted at the focused folder. Each folder row rolls up what changed beneath it at the
// current commit (or across the active A..B range); clicking its name focuses it, the caret only expands it.
function renderTree() {
  const k = state.k
  const rd = state.rangeDelta
  const tally = new Map()
  const countNode = (node) => {
    const t = { add: 0, mod: 0, del: 0, files: 0 }
    node.files.forEach((f) => {
      if (!f.exists) return
      t.files++
      if (rd) {
        if (f.st === 'added') t.add++
        else if (f.st === 'grew' || f.st === 'shrank' || f.st === 'modified') t.mod++
        else if (f.st === 'deleted') t.del++
      } else {
        if (f.st === 'added' || f.st === 'untracked') t.add++
        else if (f.st === 'modified' || f.st === 'staged') t.mod++
        else if (f.st === 'deleted') t.del++
      }
    })
    node.children.forEach((child) => {
      const c = countNode(child)
      t.add += c.add
      t.mod += c.mod
      t.del += c.del
      t.files += c.files
    })
    tally.set(node.path, t)
    return t
  }
  const root = treeByPath.get(state.focus) ?? city.tree
  const total = countNode(root)
  const changed = total.add + total.mod + total.del

  const rows = []
  const walk = (node, depth) => {
    ;[...node.children.values()]
      .sort((a, b) => a.name.localeCompare(b.name))
      .forEach((child) => {
        const t = tally.get(child.path)
        if (!t.files || (state.changedOnly && !(t.add + t.mod + t.del))) return
        const open = isOpen(child.path)
        const badges = [t.add && `<span class="add">+${t.add}</span>`, t.mod && `<span class="mod">~${t.mod}</span>`, t.del && `<span class="del">−${t.del}</span>`]
          .filter(Boolean)
          .join(' ')
        rows.push(
          `<div class="tree-row dir" data-dir="${esc(child.path)}" style="--depth:${depth}"><span class="caret" data-toggle="${esc(child.path)}">${open ? '▾' : '▸'}</span><span class="nm">${esc(child.name)}/</span><span class="dl">${badges || `<span class="dim">${t.files}</span>`}</span></div>`,
        )
        if (open) walk(child, depth + 1)
      })
    node.files
      .filter((f) => f.exists && (!state.changedOnly || isChanged(f)))
      .sort((a, b) => a.name.localeCompare(b.name))
      .forEach((f) => {
        let delta = ''
        let tagChar = ''
        let tagCls = ''
        if (rd && f.delta) {
          const fd = f.delta
          tagChar = DELTA_TAGS[fd.status] ?? ''
          tagCls = DELTA_CLASSES[fd.status] ?? ''
          if (fd.addedLines || fd.deletedLines) {
            delta = `<span class="add">+${fd.addedLines}</span> <span class="del">−${fd.deletedLines}</span>`
          } else if (fd.deltaLoc !== 0) {
            delta = `<span class="${fd.deltaLoc > 0 ? 'add' : 'del'}">${fmtSigned(fd.deltaLoc)}</span>`
          } else if (fd.dirtyInWorktree) {
            delta = '<span class="mod">WT</span>'
          }
        } else {
          const ev = f.events.find((e) => e.commit === k)
          delta = ev ? `<span class="add">+${ev.add}</span> <span class="del">−${ev.del}</span>` : ''
          tagChar = CHANGE_TAGS[f.st] ?? ''
          tagCls = CHANGE_CLASSES[f.st] ?? ''
        }
        const sel = f === state.selected ? ' sel' : ''
        rows.push(
          `<div class="tree-row file${sel}" data-path="${esc(f.path)}" style="--depth:${depth}"><span class="tag ${tagCls}">${tagChar}</span><span class="nm">${esc(f.name)}</span><span class="dl">${delta}</span></div>`,
        )
      })
  }
  walk(root, 0)

  $('tree-title').textContent = rd
    ? `${stopLabel(rd.fromIndex)} → ${stopLabel(rd.toIndex)} · ${changed} changed`
    : `${k >= count ? 'WORKTREE' : commits[k].short} · ${changed} changed`
  $('tree-filter').classList.toggle('active', state.changedOnly)
  const parts = state.focus ? state.focus.split('/') : []
  const crumbs = [['', `⌂ ${repoName.split('/').at(-1)}`], ...parts.map((p, i) => [parts.slice(0, i + 1).join('/'), p])]
  $('tree-crumbs').innerHTML = crumbs
    .map(([path, label]) => `<span data-crumb="${esc(path)}" class="${path === state.focus ? 'here' : ''}">${esc(label)}</span>`)
    .join(' / ')
  $('tree-crumbs').querySelectorAll('span').forEach((el) => {
    el.onclick = () => el.dataset.crumb !== state.focus && setFocus(el.dataset.crumb)
  })

  const list = $('tree-list')
  list.innerHTML = rows.join('') || `<div class="dim">${state.changedOnly ? 'nothing changed here' : 'empty'}</div>`
  list.querySelectorAll('.tree-row.file').forEach((row) => {
    row.onclick = () => select(model.byPath.get(row.dataset.path), { focus: true })
  })
  list.querySelectorAll('.tree-row.dir').forEach((row) => {
    const path = row.dataset.dir
    row.onclick = (e) => {
      if (e.target.dataset.toggle) {
        state.open.set(path, !isOpen(path))
        renderTree()
      } else setFocus(path)
    }
    row.onmouseenter = () => highlightDistrict(path)
    row.onmouseleave = () => highlightDistrict(null)
  })
}

$('tree-filter').onclick = () => {
  state.changedOnly = !state.changedOnly
  state.open.clear()
  renderTree()
}

function renderLegend() {
  const el = $('hud-legend')
  const rd = state.rangeDelta
  const extra =
    state.view === 'strata'
      ? '<div class="dim">slab height = lines changed; slab hue = commit</div>'
      : state.view === 'graph'
        ? '<div class="dim">node size = lines · edge brightens toward the imported file</div>'
        : '<div class="dim">height = lines · footprint = share of its folder</div>'

  if (state.lens === 'ownership') {
    const topAuthors = model.authors.slice(0, 10)
    const activeMuted = state.mutedAuthors.size > 0
    const exposedCount = activeMuted ? files.filter((f) => f.exists && f.offboardExposed).length : 0
    const totalExisting = files.filter((f) => f.exists).length
    const banner = activeMuted
      ? `<div class="legend-offboard"><i style="color:${theme.offboardingExposed}"></i><span class="offboard-msg"><b>${exposedCount}</b> / ${totalExisting} exposed</span><button type="button" id="offboard-clear" class="chip">CLEAR</button></div>`
      : `<div class="legend-hint">click author to simulate offboarding</div>`
    const rows = topAuthors
      .map((a) => {
        const color = authorColor(theme, a.colorIndex)
        const muted = state.mutedAuthors.has(a.name)
        return `<button type="button" class="legend-author${muted ? ' muted' : ''}" data-author="${esc(a.name)}" title="${muted ? 'restore ' : 'offboard '}${esc(a.name)}"><i style="color:${color}"></i><span class="nm">${esc(a.name)}</span><span class="cnt">${muted ? 'OFF' : `${a.fileCount}f`}</span></button>`
      })
      .join('')
    const overflow =
      model.authors.length > topAuthors.length
        ? `<div><i style="color:${theme.authorOverflow}"></i>+${model.authors.length - topAuthors.length} other authors</div>`
        : ''
    el.innerHTML =
      banner +
      (rows || '<div class="dim">no contributor history</div>') +
      overflow +
      extra
    el.querySelectorAll('.legend-author').forEach((btn) => {
      btn.onclick = () => {
        const name = btn.dataset.author
        if (!name) return
        if (state.mutedAuthors.has(name)) state.mutedAuthors.delete(name)
        else state.mutedAuthors.add(name)
        applyState()
        if (state.selected) renderPanel()
      }
    })
    const clearBtn = $('offboard-clear')
    if (clearBtn) {
      clearBtn.onclick = () => {
        state.mutedAuthors.clear()
        applyState()
        if (state.selected) renderPanel()
      }
    }
    return
  }

  const items =
    state.lens === 'change' && rd
      ? [
          ['added', theme.deltaColors.added, false],
          ['grew (teal cap)', theme.deltaColors.grew, false],
          ['shrank (red cap)', theme.deltaColors.shrank, false],
          ['modified (same LOC)', theme.deltaColors.modified, false],
          ['deleted (ghost)', theme.deltaColors.deleted, true],
          ['unchanged', theme.deltaColors.unchanged, false],
        ]
      : state.lens === 'change'
        ? [
            ['added / untracked', theme.stateColors.added, false],
            ['modified', theme.stateColors.modified, false],
            ['deleted', theme.stateColors.deleted, false],
            ['staged', theme.stateColors.staged, false],
            ['untouched', theme.stateColors.clean, false],
          ]
        : state.lens === 'language'
          ? Object.entries(theme.langColors)
              .filter(([l]) => files.some((f) => f.lang === l))
              .map(([l, c]) => [l, c, false])
          : state.lens === 'churn'
            ? [
                ['quiet', theme.churnStops[0], false],
                ['active', theme.churnStops[2], false],
                ['hot', theme.churnStops[4], false],
              ]
            : state.lens === 'busfactor'
              ? [
                  ['shared / low', theme.busFactorStops[0], false],
                  ['moderate', theme.busFactorStops[2], false],
                  ['elevated', theme.busFactorStops[3], false],
                  ['high solo risk', theme.busFactorStops[4], false],
                ]
              : [
                  ['stale', theme.ageStops[0], false],
                  ['recent', theme.ageStops[2], false],
                  ['just moved', theme.ageStops[4], false],
                ]
  const overlayItems = []
  if (state.showCycles) {
    overlayItems.push(['import cycle', theme.cycleFill, false])
  }
  if (activeSceneBlast()) {
    overlayItems.push(
      ['blast hop 1', theme.blastStops[0], false],
      ['blast hop 2', theme.blastStops[1], false],
      ['blast hop 3', theme.blastStops[2], false],
      ['blast hop 4+', theme.blastStops[3], false],
    )
  }
  const allItems = [...overlayItems, ...items]
  const couplingKey =
    state.showCoupling && state.selected?.coupled?.some((c) => c.file.exists)
      ? `<div class="legend-arc"><i class="dashed" style="color:${theme.arcCoupling}"></i>co-change bridge</div>`
      : ''
  el.innerHTML =
    allItems
      .map(([label, color, ghost]) => `<div><i${ghost ? ' class="ghost"' : ''} style="color:${color}"></i>${esc(label)}</div>`)
      .join('') +
    couplingKey +
    extra
}

let flashLine = null
function renderPanel() {
  const file = state.selected
  if (!file) return
  $('panel-path').textContent = file.path
  const add = file.events.reduce((s, e) => s + e.add, 0)
  const del = file.events.reduce((s, e) => s + e.del, 0)
  const authors = file.cur?.authors.join(', ') || '—'
  $('panel-meta').innerHTML = `<span><b>${esc(file.lang)}</b></span><span><b>${file.cur?.loc ?? 0}</b> lines</span><span><b>${file.events.length}</b> commits</span><span><span class="add">+${add}</span> <span class="del">−${del}</span></span><span>${esc(authors)}</span>${file.cur && file.cur.status !== 'clean' ? `<span class="mod">${esc(file.cur.status.toUpperCase())}</span>` : ''}${file.deleted ? '<span class="del">DELETED</span>' : ''}`

  const panelDelta = $('panel-delta')
  if (state.rangeDelta && file.delta) {
    const rd = state.rangeDelta
    const fd = file.delta
    const stCls = DELTA_CLASSES[fd.status] ?? 'dim'
    const deltaCls = fd.deltaLoc > 0 ? 'add' : fd.deltaLoc < 0 ? 'del' : 'dim'
    const commitRows = fd.touchingCommits
      .map((idx) => {
        const c = commits[idx]
        const ev = file.events.find((e) => e.commit === idx)
        const churn = ev ? `<span class="add">+${ev.add}</span> <span class="del">−${ev.del}</span>` : ''
        return `<button class="delta-commit" data-commit="${idx}"><span class="sha">${esc(c.short)}</span><span class="sub">${esc(c.subject)}</span><span class="dl">${churn}</span></button>`
      })
      .join('')
    const wtRow = fd.dirtyInWorktree
      ? `<button class="delta-commit" data-commit="${count}"><span class="sha">WT</span><span class="sub">uncommitted (${esc(file.cur?.status ?? 'modified')})</span><span class="dl mod">${file.cur?.dirtyLines.length ?? 0}L</span></button>`
      : ''
    panelDelta.hidden = false
    panelDelta.innerHTML = `<div class="delta-head">
        <span class="delta-range"><b>${esc(stopLabel(rd.fromIndex))} → ${esc(stopLabel(rd.toIndex))}</b></span>
        <span class="delta-pill ${stCls}">${esc(fd.status.toUpperCase())}</span>
        <span>${fd.locA} → ${fd.locB} LOC (<span class="${deltaCls}">${fmtSigned(fd.deltaLoc)}</span>)</span>
        <span><span class="add">+${fd.addedLines}</span> / <span class="del">−${fd.deletedLines}</span></span>
      </div>
      ${commitRows || wtRow ? `<div class="delta-commits">${commitRows}${wtRow}</div>` : '<div class="dim delta-empty">No commits touched this file in range.</div>'}`
    panelDelta.querySelectorAll('.delta-commit[data-commit]').forEach((btn) => {
      btn.onclick = () => {
        state.tab = 'history'
        state.historyFocusCommit = Number(btn.dataset.commit)
        renderPanel()
      }
    })
  } else {
    panelDelta.hidden = true
    panelDelta.innerHTML = ''
  }
  renderPanelOwnership(file)
  renderBlastBar(file)
  renderCoupledSection(file)
  document.querySelectorAll('#panel-tabs button').forEach((b) => b.classList.toggle('active', b.dataset.tab === state.tab))
  const body = $('panel-body')
  // Markdown files get a READ tab (rendered, with the diff marked). Opening one lands there; the
  // tab is remembered per session once the user picks another.
  const md = isMarkdownPath(file.path)
  $('tab-read').hidden = !md
  if (!md && state.tab === 'read') state.tab = 'code'
  if (md && state.mdFile !== file) {
    state.mdFile = file
    if (state.tab === 'code') state.tab = 'read'
  }
  document.querySelectorAll('#panel-tabs button').forEach((b) => b.classList.toggle('active', b.dataset.tab === state.tab))
  if (state.tab === 'read') body.replaceChildren(readView(file))
  else if (state.tab === 'code') body.replaceChildren(codeView(file))
  else if (state.tab === 'history') body.replaceChildren(historyView(file))
  else body.replaceChildren(symbolsView(file))
}

function renderCoupledSection(file) {
  const details = $('panel-coupling')
  const summary = $('panel-coupling-summary')
  const list = $('panel-coupling-list')
  const coupled = file.coupled ?? []
  const hiddenCount = coupled.filter((c) => !c.hasStaticImport).length
  details.open = state.couplingOpen !== null ? state.couplingOpen : coupled.length > 0 && !phoneMq.matches
  summary.innerHTML =
    `<span>COUPLED FILES (${coupled.length})</span>` +
    (hiddenCount ? `<span class="coupling-badge hidden">${hiddenCount} hidden</span>` : '')
  summary.onclick = () => {
    // Runs before <details> toggles its open attribute, so record the upcoming state.
    state.couplingOpen = !details.open
  }
  if (!coupled.length) {
    list.innerHTML = '<div class="coupling-empty dim">No strongly coupled files (≥3 shared commits, ≥40% co-change).</div>'
    return
  }
  list.innerHTML = coupled
    .map((c) => {
      const pct = Math.round(c.ratio * 100)
      const jaccardPct = Math.round(c.jaccard * 100)
      const badge = !c.hasStaticImport
        ? '<span class="coupling-badge hidden" title="Co-changes without a static import">HIDDEN</span>'
        : '<span class="coupling-badge static" title="Also statically imported">IMPORT</span>'
      const gone = c.file.deleted ? ' gone' : ''
      const tip = `${c.path} — ${c.sharedCommits} shared commits (${pct}% co-change, ${jaccardPct}% Jaccard)`
      return `<div class="coupling-row${gone}" data-path="${esc(c.path)}" title="${esc(tip)}"><span class="coupling-path">${esc(c.path)}</span>${badge}<span class="coupling-stats">${c.sharedCommits}c · ${pct}%</span></div>`
    })
    .join('')
  list.querySelectorAll('.coupling-row').forEach((row) => {
    row.onclick = () => {
      const target = model.byPath.get(row.dataset.path)
      if (target) select(target, { focus: true })
    }
  })
}

function renderBlastBar(file) {
  const bar = $('panel-blast')
  const blast = computeBlastRadius(model, file.path, state.blastDepth)
  const shadingOn = !!activeSceneBlast()
  const inCycle = cycles.files.has(file.path)
  const depthBtns = BLAST_DEPTHS.map((d) => {
    const active = state.blastDepth === d.value ? ' active' : ''
    const key = d.value === Infinity ? 'all' : String(d.value)
    return `<button class="chip blast-depth${active}" data-blast-depth="${key}" title="blast radius depth: ${d.label}">${d.label}</button>`
  }).join('')
  const filesWord = blast.fileCount === 1 ? 'file' : 'files'
  const districtsWord = blast.districtCount === 1 ? 'district' : 'districts'
  bar.innerHTML = `<div class="blast-controls"><button class="chip ${shadingOn ? 'active' : ''}" id="blast-toggle" title="shade downstream towers by hop distance">BLAST</button>${depthBtns}${inCycle ? '<button class="cycle-pill" id="blast-cycle-pill" title="this file is part of a circular import cycle — click to highlight">CYCLE</button>' : ''}</div><div class="blast-reach">Reaches <b>${blast.fileCount}</b> ${filesWord} · <b>${blast.districtCount}</b> ${districtsWord}</div>`
  $('blast-toggle').onclick = toggleBlast
  bar.querySelectorAll('[data-blast-depth]').forEach((b) => {
    b.onclick = () => setBlastDepth(b.dataset.blastDepth === 'all' ? Infinity : Number(b.dataset.blastDepth))
  })
  const pill = $('blast-cycle-pill')
  if (pill) pill.onclick = () => toggleCycles(true)
}

function renderPanelOwnership(file) {
  const el = $('panel-ownership')
  const own = file.ownership
  if (!own || !own.shares.length) {
    el.hidden = true
    el.innerHTML = ''
    return
  }
  el.hidden = false
  const impact = state.mutedAuthors.size > 0 ? offboardingImpact(file, state.mutedAuthors) : null
  const riskPct = Math.round(own.busFactorRisk * 100)
  const riskBadge = `<span class="own-badge">RISK ${riskPct}%</span>`
  const srcBadge = `<span class="own-badge dim">${own.source.toUpperCase()}</span>`
  const expBadge =
    impact && impact.exposed
      ? `<span class="own-badge exposed">EXPOSED · ${Math.round(impact.lostShare * 100)}% LOST</span>`
      : ''
  const barSegs = own.shares
    .map((s) => {
      const color = colorForAuthor(s.author)
      const pct = (s.share * 100).toFixed(1)
      return `<span class="own-seg" style="width:${pct}%;background:${color}" title="${esc(s.author)}: ${Math.round(s.share * 100)}%"></span>`
    })
    .join('')
  const unit = own.source === 'blame' ? 'L' : 'Δ'
  const shown = own.shares.slice(0, 5)
  const rows = shown
    .map((s) => {
      const color = colorForAuthor(s.author)
      const muted = state.mutedAuthors.has(s.author)
      return `<div class="own-row${muted ? ' muted' : ''}"><i style="color:${color}"></i><span class="nm">${esc(s.author)}</span><span class="pct">${Math.round(s.share * 100)}%</span><span class="cnt dim">${s.count}${unit}</span></div>`
    })
    .join('')
  const rest =
    own.shares.length > shown.length
      ? `<div class="own-row dim">+${own.shares.length - shown.length} more contributors</div>`
      : ''
  el.innerHTML = `<div class="own-head"><span class="own-title">OWNERSHIP</span>${srcBadge}${riskBadge}${expBadge}</div><div class="own-bar">${barSegs}</div><div class="own-list">${rows}${rest}</div>`
}

// Rendered markdown with changes marked. Patch source: the PR's whole diff when this is a PR load
// (SCOPE = PR), else the selected commit's patch for the file.
const md = { scope: 'pr', only: false, folded: new Set() }
function readView(file) {
  const wrap = document.createElement('div')
  wrap.className = 'md-wrap'
  if (file.cur?.text == null && remoteFetch && file.cur && !file.cur.binary) {
    wrap.innerHTML = '<div class="list-row dim">loading from GitHub…</div>'
    remoteFetch(file.cur).then(() => state.selected === file && renderPanel())
    return wrap
  }
  if (file.cur?.text == null) {
    wrap.innerHTML = `<div class="list-row dim">${file.deleted ? 'File no longer exists — see HISTORY for its last diffs.' : 'No text embedded.'}</div>`
    return wrap
  }
  const prPatch = model.data.pull?.patches?.[file.path]
  const commitPatch = file.events.find((ev) => ev.commit === state.k)?.patch.patch
  const usePr = prPatch !== undefined && (md.scope === 'pr' || commitPatch === undefined)
  const { html, changes } = renderMarkdown(file.cur.text, usePr ? prPatch : commitPatch)
  const bar = document.createElement('div')
  bar.className = 'md-bar'
  const btn = (label, on, fn, title = '') => {
    const b = document.createElement('button')
    b.className = `chip ${on ? 'on' : ''}`
    b.textContent = label
    b.title = title
    b.onclick = fn
    return b
  }
  const count = document.createElement('span')
  count.className = 'md-count dim'
  count.textContent = changes ? `${changes} change${changes === 1 ? '' : 's'}` : 'no changes here'
  bar.append(count)
  let cur = -1
  const jump = (d) => {
    const marks = [...wrap.querySelectorAll('.md-b.chg, .md-b.gone')].filter((e) => e.offsetParent)
    if (!marks.length) return
    cur = (cur + d + marks.length) % marks.length
    marks[cur].scrollIntoView({ block: 'center', behavior: 'smooth' })
    marks[cur].classList.add('flash')
    setTimeout(() => marks[cur]?.classList.remove('flash'), 1200)
    count.textContent = `${cur + 1} / ${marks.length}`
  }
  bar.append(btn('▲', false, () => jump(-1), 'previous change'), btn('▼', false, () => jump(1), 'next change'))
  bar.append(btn('CHANGES ONLY', md.only, () => ((md.only = !md.only), renderPanel())))
  if (prPatch !== undefined && commitPatch !== undefined) {
    bar.append(btn(usePr ? 'WHOLE PR' : 'THIS COMMIT', false, () => ((md.scope = usePr ? 'commit' : 'pr'), renderPanel()), 'switch which diff is marked'))
  }
  bar.append(btn('FOLD', false, () => {
    const heads = [...wrap.querySelectorAll('.md-b[data-t=h]')]
    const all = heads.every((h) => h.classList.contains('folded'))
    heads.forEach((h) => h.classList.toggle('folded', !all))
    applyFolds()
  }, 'fold or unfold every section'))
  const doc = document.createElement('div')
  doc.className = `md ${md.only ? 'only' : ''}`
  doc.innerHTML = html
  wrap.append(bar, doc)

  // Hide blocks under a folded heading (until a heading of the same or higher level), and in
  // CHANGES ONLY mode hide unchanged blocks, keeping headings that lead to a change.
  function applyFolds() {
    const kids = [...doc.children]
    let foldLevel = 0
    let hide = false
    kids.forEach((el, i) => {
      const isH = el.dataset.t === 'h'
      const level = isH ? Number(el.dataset.level) : 0
      if (foldLevel && isH && level <= foldLevel) foldLevel = 0
      hide = foldLevel > 0
      if (isH && el.classList.contains('folded') && !foldLevel) foldLevel = level
      let show = !hide
      if (md.only && show) {
        const changed = el.classList.contains('chg') || el.classList.contains('gone')
        if (isH) {
          let j = i + 1
          let lead = false
          for (; j < kids.length; j++) {
            if (kids[j].dataset.t === 'h' && Number(kids[j].dataset.level) <= level) break
            if (kids[j].classList.contains('chg') || kids[j].classList.contains('gone')) lead = true
          }
          show = changed || lead
        } else show = changed
      }
      el.hidden = !show
    })
  }
  doc.onclick = (e) => {
    const h = e.target.closest('.md-b[data-t=h]')
    if (!h) return
    h.classList.toggle('folded')
    applyFolds()
  }
  applyFolds()
  return wrap
}

function codeView(file) {
  const wrap = document.createElement('div')
  if (file.cur?.text == null && remoteFetch && file.cur && !file.cur.binary) {
    wrap.innerHTML = '<div class="list-row dim">loading from GitHub…</div>'
    remoteFetch(file.cur).then(() => state.selected === file && renderPanel())
    return wrap
  }
  if (file.cur?.text == null) {
    wrap.innerHTML = `<div class="list-row dim">${file.deleted ? 'File no longer exists — see HISTORY for its last diffs.' : 'Binary or oversized file — no text embedded.'}</div>`
    return wrap
  }
  const html = highlightLines(file.cur.text, file.cur.lang)
  const dirty = new Set(file.cur.dirtyLines)
  const blame = file.cur.blame
  const rows = html.map((line, i) => {
    const c = blame[i] ?? -1
    const bar = c >= 0 ? `border-right-color:#${commitColor(c).getHexString()}` : ''
    const title = c >= 0 ? `${commits[c].short} ${commits[c].subject}` : ''
    const classes = [dirty.has(i + 1) ? 'dirty' : '', c === state.k ? 'blame-sel' : ''].join(' ')
    return `<tr id="L${i + 1}" class="${classes}"><td class="ln" style="${bar}" title="${esc(title)}">${i + 1}</td><td class="src">${line || ' '}</td></tr>`
  })
  wrap.innerHTML = `<table class="code">${rows.join('')}</table>`
  return wrap
}

function patchHtml(patch) {
  const lines = patch.split('\n').map((l) => {
    const cls = l.startsWith('@@') ? 'h' : l.startsWith('+') ? 'a' : l.startsWith('-') ? 'd' : ''
    return `<div class="l ${cls}">${esc(l) || ' '}</div>`
  })
  return `<div class="patch">${lines.join('')}</div>`
}

function historyView(file) {
  const wrap = document.createElement('div')
  const rd = state.rangeDelta
  const maxRangeCommit = rd ? Math.min(rd.toIndex, count - 1) : -1
  const openCommit = rd && state.historyFocusCommit != null ? state.historyFocusCommit : state.k
  const rows = [...file.events].reverse().map((ev) => {
    const c = commits[ev.commit]
    const inRange = !!rd && ev.commit > rd.fromIndex && ev.commit <= maxRangeCommit
    const open = ev.commit === openCommit
    return `<div class="list-row ${open ? 'sel' : ''} ${inRange ? 'in-range' : ''}" data-commit="${ev.commit}"><span class="sha">${esc(c.short)}</span><span class="sub">${esc(c.subject)}<div class="dim">${esc(c.author)} · ${esc(c.date.slice(0, 10))}</div></span><span><span class="add">+${ev.add}</span> <span class="del">−${ev.del}</span></span></div>${open ? patchHtml(ev.patch.patch + (ev.patch.truncated ? '\n… truncated' : '')) : ''}`
  })
  if (file.cur && file.cur.status !== 'clean') {
    const wtInRange = !!rd && rd.toIndex === count && rd.fromIndex < count
    rows.unshift(`<div class="list-row ${openCommit >= count ? 'sel' : ''} ${wtInRange ? 'in-range' : ''}" data-commit="${count}"><span class="sha">WT</span><span class="sub">uncommitted — ${esc(file.cur.status)}</span><span class="mod">${file.cur.dirtyLines.length} lines</span></div>`)
  }
  wrap.innerHTML = rows.join('') || '<div class="list-row dim">No history.</div>'
  wrap.querySelectorAll('.list-row[data-commit]').forEach((row) => {
    row.onclick = () => {
      const idx = Number(row.dataset.commit)
      if (state.rangeDelta) {
        state.historyFocusCommit = idx
        renderPanel()
      } else {
        setCommit(idx)
      }
    }
  })
  return wrap
}

function symbolsView(file) {
  const wrap = document.createElement('div')
  const symbols = file.cur?.symbols ?? []
  const blast = computeBlastRadius(model, file.path, state.blastDepth)
  const symHtml =
    symbols
      .map((s) => `<div class="list-row symrow" style="--depth:${s.parent ? 1 : 0}" data-line="${s.line}"><span class="symkind">${s.kind}</span><span class="sub">${esc(s.name)}</span><span class="dim">${s.line}${s.end ? `–${s.end}` : ''}</span></div>`)
      .join('') || '<div class="list-row dim">No symbols parsed for this file type.</div>'
  const downstream = [...blast.distances.entries()].sort((a, b) =>
    a[1] !== b[1] ? a[1] - b[1] : a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0,
  )
  const blastHtml = downstream.length
    ? `<div class="blast-section-head">BLAST RADIUS (${downstream.length})</div>` +
      downstream
        .map(([p, hop]) => {
          const cls = `h${Math.min(hop, 4)}`
          return `<div class="list-row blast-dep-row" data-dep-path="${esc(p)}"><span class="blast-hop-badge ${cls}">H${hop}</span><span class="sub">${esc(p)}</span></div>`
        })
        .join('')
    : ''
  wrap.innerHTML = symHtml + blastHtml
  wrap.querySelectorAll('.symrow').forEach((row) => {
    row.onclick = () => {
      state.tab = 'code'
      renderPanel()
      const tr = $(`L${row.dataset.line}`)
      tr?.scrollIntoView({ block: 'center' })
      flashLine?.classList.remove('flash')
      flashLine = tr
      tr?.classList.add('flash')
      setTimeout(() => tr?.classList.remove('flash'), 1800)
    }
  })
  wrap.querySelectorAll('.blast-dep-row').forEach((row) => {
    row.onclick = () => {
      const target = model.byPath.get(row.dataset.depPath)
      if (target) select(target, { focus: true })
    }
  })
  return wrap
}

document.querySelectorAll('#panel-tabs button').forEach((b) => {
  b.onclick = () => {
    state.tab = b.dataset.tab
    renderPanel()
  }
})
$('panel-close').onclick = () => select(null)

const tl = $('timeline')
tl.max = count
tl.value = state.k
tl.oninput = () => setCommit(Number(tl.value))
$('ticks').innerHTML = Array.from({ length: count + 1 }, (_, i) => `<i style="left:calc(${(i / count) * 100}% + ${8 - (i / count) * 16}px)"></i>`).join('')
let playTimer = 0
function setPlaying(on) {
  state.playing = on
  $('play').textContent = on ? '❚❚' : '▶'
  clearInterval(playTimer)
  if (on) {
    if (state.k >= count) setCommit(0)
    playTimer = setInterval(() => {
      if (state.k >= count) return setPlaying(false)
      setCommit(state.k + 1)
    }, Math.max(80, Math.min(1100, 15000 / count)))
  }
}
$('play').onclick = () => setPlaying(!state.playing)
$('pin-base').onclick = toggleCompareBase
$('clear-compare').onclick = clearCompareBase
$('whole-pr').onclick = compareWholePR
$('fly-toggle').onclick = () => setFly(!state.fly)
function setShowCoupling(on) {
  state.showCoupling = on
  $('coupling-toggle').classList.toggle('active', on)
  rebuildLinks()
  renderLegend()
}
$('coupling-toggle').onclick = () => setShowCoupling(!state.showCoupling)
$('cycles-toggle').onclick = () => toggleCycles()
$('cycles-close').onclick = () => toggleCycles(false)

function toast(msg) {
  const el = $('toast')
  el.textContent = msg
  el.hidden = false
  setTimeout(() => (el.hidden = true), 2200)
}

$('current-name').textContent = repoName
const pull = model.data.pull
$('current-meta').textContent = pull
  ? `PR #${pull.number} ${pull.title} · ${pull.head} → ${pull.base} · ${files.length} files · ${count} commits`
  : `${model.data.branch} @ ${model.data.head} · ${files.length} files · ${count} commits${model.data.truncated ? ' (latest)' : ''}`
if (ghCtx || model.data.source === 'local') $('rescan').hidden = true

// The filter only appears once the list is long enough to need it.
const REPO_FILTER_MIN = 7
$('repo-filter').hidden = manifest.length < REPO_FILTER_MIN
function renderRepos() {
  const q = $('repo-filter').value.trim().toLowerCase()
  const shown = manifest.filter((m) => !q || (m.label ?? m.name).toLowerCase().includes(q))
  $('menu-repos').innerHTML =
    shown
      .map((m) => {
        const current = m.name === repoName ? ' current' : ''
        const demo = m.base === '/demo/' ? '<span class="tag">DEMO</span>' : ''
        return `<a class="repo-row${current}" href="?repo=${encodeURIComponent(m.name)}"><span class="nm">${esc(m.label ?? m.name)}</span>${demo}<span class="dim">${m.files}f · ${m.commits}c</span></a>`
      })
      .join('') || '<div class="dim">no match</div>'
}
renderRepos()
$('repo-filter').addEventListener('input', renderRepos)
$('repo-filter').addEventListener('keydown', (e) => {
  const first = $('menu-repos').querySelector('a')
  if (e.key === 'Enter' && first) first.click()
})

$('gh-signin').hidden = !OAUTH_CLIENT_ID || !!token
$('gh-signin').onclick = startOAuth
$('gh-token').placeholder = token ? 'token set for this tab' : 'token (optional, private repos + higher limits)'
$('gh-clear').hidden = !token
$('gh-clear').onclick = () => {
  sessionStorage.removeItem(TOKEN_KEY)
  location.reload()
}
$('gh-load').onclick = () => {
  const target = $('gh-input').value.trim()
  if (!target) return
  const typed = $('gh-token').value.trim()
  if (typed) sessionStorage.setItem(TOKEN_KEY, typed)
  location.search = `?gh=${encodeURIComponent(target)}&n=${$('gh-limit').value}`
}
// Lists open PRs for the typed repo (or the one on screen). Picking one reloads as that PR.
$('gh-prs').onclick = async () => {
  const typed = $('gh-input').value.trim()
  const list = $('gh-pr-list')
  try {
    const spec = parseRepoSpec(typed || (model.data.owner ? `${model.data.owner}/${model.data.repo}` : ''))
    const typedToken = $('gh-token').value.trim()
    if (typedToken) sessionStorage.setItem(TOKEN_KEY, typedToken)
    list.textContent = 'loading…'
    const pulls = await listPulls(spec, sessionStorage.getItem(TOKEN_KEY) ?? '')
    const base = `${spec.owner}/${spec.repo}`
    list.innerHTML = pulls.length
      ? pulls
          .map((p) => `<a class="repo-row" href="?gh=${encodeURIComponent(base)}&pr=${p.number}&n=${$('gh-limit').value}"><span class="nm">#${p.number} ${esc(p.title)}</span><span class="dim">${esc(p.author)}${p.draft ? ' · draft' : ''}</span></a>`)
          .join('')
      : '<div class="dim note">No open pull requests.</div>'
  } catch (error) {
    list.innerHTML = `<div class="dim note">${esc(error.message)}</div>`
  }
}
$('gh-input').addEventListener('keydown', (e) => e.key === 'Enter' && $('gh-load').click())
$('local-open').onclick = () => (location.search = `?local&n=${$('local-limit').value}`)

function toggleMenu(open) {
  $('menu').hidden = !open
  if (!open) return
  $('repo-filter').value = ''
  renderRepos()
  if (!$('repo-filter').hidden) $('repo-filter').focus()
}
// The links are plain anchors (target=_blank, noopener): a form would hit `form-action 'none'`,
// but following a link is not restricted by the CSP. The href is rebuilt whenever the user is about
// to use it, so it reflects the current view, lens and camera.
function refreshFeedback() {
  const href = feedbackUrl({
    version: typeof __APP_VERSION__ === 'string' ? __APP_VERSION__ : '',
    view: state.view,
    camera: camera.isOrthographicCamera ? 'orthographic' : 'perspective',
    lens: state.lens,
    repo: source.publicName,
    userAgent: navigator.userAgent,
  })
  document.querySelectorAll('a.feedback').forEach((a) => (a.href = href))
}
document.querySelectorAll('a.feedback').forEach((a) => {
  for (const type of ['pointerdown', 'focus', 'click', 'contextmenu']) a.addEventListener(type, refreshFeedback)
})
refreshFeedback()

function toggleKeys(open) {
  $('keys').hidden = !open
}
$('menu-open').onclick = () => toggleMenu(true)
$('menu-resume').onclick = () => toggleMenu(false)
$('keys-open').onclick = () => toggleKeys(true)
$('menu-keys').onclick = () => {
  toggleMenu(false)
  toggleKeys(true)
}
// Clicking the dimmed backdrop (not the card) closes an overlay.
$('menu').addEventListener('click', (e) => e.target === $('menu') && toggleMenu(false))
$('keys').addEventListener('click', (e) => e.target === $('keys') && toggleKeys(false))
$('rescan').onclick = async () => {
  $('rescan-status').textContent = 'scanning…'
  try {
    const res = await (await fetch(`/api/rescan?repo=${encodeURIComponent(repoName)}`)).json()
    $('rescan-status').textContent = res.message
    if (res.ok) location.reload()
  } catch {
    $('rescan-status').textContent = 'rescan needs the dev server (npm run dev)'
  }
}

const search = { open: false, results: [], index: 0 }
function openSearch(on) {
  search.open = on
  $('search').hidden = !on
  if (on) {
    $('search-input').value = ''
    $('search-input').focus()
    renderSearch()
  } else {
    $('search-input').blur()
  }
}
function renderSearch() {
  const q = $('search-input').value.toLowerCase()
  const fuzzy = (path) => {
    let i = 0
    for (const ch of path.toLowerCase()) if (ch === q[i]) i++
    return i === q.length
  }
  search.results = files.filter((f) => f.cur && (!q || fuzzy(f.path))).slice(0, 12)
  search.index = Math.min(search.index, Math.max(0, search.results.length - 1))
  $('search-results').innerHTML = search.results
    .map((f, i) => `<div class="list-row ${i === search.index ? 'sel' : ''}" data-i="${i}"><span class="sub">${esc(f.path)}</span><span class="dim">${f.lang}</span></div>`)
    .join('')
  $('search-results').querySelectorAll('.list-row').forEach((row) => {
    row.onclick = () => chooseSearch(Number(row.dataset.i))
  })
}
function chooseSearch(i) {
  const file = search.results[i]
  openSearch(false)
  if (file) select(file, { focus: true })
}
$('search-input').addEventListener('input', () => {
  search.index = 0
  renderSearch()
})

// ---- Guides -------------------------------------------------------------------------------------
// Ordered walkthroughs (see guide.js). They come from .codemap/guides/*.yaml in the tree being
// viewed (durable, committed with the code) and, for a PR, from a marked PR comment (ephemeral,
// never committed). Guide text is untrusted: it only ever reaches the DOM through esc().
let guides = []
const guideUi = { picker: false }

// Anchors resolve against the loaded model. A symbol is only checked when the file's text has been
// read, since GitHub loads fetch text lazily and an unread file has no symbol list yet.
const guideLookup = (path) => {
  const f = model.byPath.get(path)
  if (!f) return null
  return { symbols: f.cur?.text != null && parsesSymbols(f.lang) ? f.cur.symbols : null }
}

async function loadGuides() {
  const found = []
  for (const f of files.filter((x) => x.cur && GUIDE_FILE.test(x.path))) {
    let text = f.cur.text
    if (text == null && ghCtx) {
      try {
        text = await fetchText(ghCtx, { path: f.path, sha: f.cur.sha })
      } catch {
        text = null
      }
    }
    if (text) found.push({ id: f.name.replace(/\.ya?ml$/, ''), label: f.path, text })
  }
  if (ghCtx && pull) {
    const posted = await fetchPullGuide(ghCtx, pull.number)
    if (posted) found.push({ id: 'pr', label: `PR comment by @${posted.author}`, text: posted.text })
  }
  // ?guideurl= pulls one guide from raw.githubusercontent.com, so a repo you don't own can be walked
  // through. The CSP only allows that host; it is checked here too so a bad link fails with a reason.
  const remote = params.get('guideurl')
  if (remote) {
    try {
      const url = new URL(remote)
      if (url.protocol !== 'https:' || url.hostname !== 'raw.githubusercontent.com') throw new Error('only raw.githubusercontent.com links')
      const res = await fetch(url, { credentials: 'omit' })
      if (!res.ok) throw new Error(`HTTP ${res.status}`)
      const text = await res.text()
      found.push({ id: 'url', label: `${url.pathname.split('/').slice(1, 3).join('/')} (guideurl)`, text })
    } catch (error) {
      toast(`guideurl: ${error.message}`)
    }
  }
  const shas = commits.map((c) => c.sha)
  return found.map((entry) => {
    const { guide, errors, warnings } = parseGuide(entry.text)
    const problems = guide ? validateGuide(guide, { lookup: guideLookup, folders: districtByPath, shas }) : []
    return { ...entry, guide, errors, warnings, problems }
  })
}

function renderGuide() {
  const el = $('guide')
  const g = state.guide
  el.hidden = !g && !guideUi.picker
  $('guide-open').classList.toggle('active', !el.hidden)
  $('dock-guide').classList.toggle('active', !el.hidden)
  document.body.classList.toggle('guide-on', !el.hidden)
  if (el.hidden) return
  const body = $('guide-body')
  if (g) {
    const { entry, i } = g
    const steps = entry.guide.steps
    const step = steps[i]
    const bad = entry.problems.filter((p) => p.step === i)
    $('guide-title').textContent = entry.guide.title
    // The phone layout hides the timeline while a guide is open, so say which commit the step shows.
    const at = state.k >= count ? 'worktree' : `${commits[state.k].short} ${commits[state.k].subject}`
    $('guide-src').textContent = `${entry.label} · at ${at}`
    body.innerHTML = `<div class="guide-step">${i + 1}. ${esc(step.title)}</div>
      ${step.note ? `<p>${esc(step.note)}</p>` : ''}
      ${step.focus.length ? `<div class="guide-anchors">${step.focus.map((a) => `<button class="chip" data-path="${esc(splitAnchor(a).path)}">${esc(a)}</button>`).join('')}</div>` : ''}
      ${bad.length ? `<div class="guide-warn">⚠ ${bad.map((p) => esc(p.message)).join(' · ')}</div>` : ''}`
    body.querySelectorAll('[data-path]').forEach((b) => {
      b.onclick = () => {
        const file = model.byPath.get(b.dataset.path)
        if (file?.exists) select(file, { focus: true })
        else toast(`${b.dataset.path} isn't in the map at this commit`)
      }
    })
    $('guide-pos').textContent = `${i + 1} / ${steps.length}`
    $('guide-prev').disabled = i === 0
    $('guide-next').textContent = i === steps.length - 1 ? 'DONE' : 'NEXT ▶'
    $('guide-nav').hidden = false
    return
  }
  $('guide-title').textContent = 'GUIDES'
  $('guide-src').textContent = ''
  $('guide-nav').hidden = true
  body.innerHTML = guides
    .map((e, n) => {
      const note = e.errors.length
        ? `<span class="guide-warn">invalid: ${esc(e.errors[0])}</span>`
        : `${e.guide.steps.length} steps${e.problems.length ? ` · <span class="guide-warn">⚠ ${e.problems.length} unresolved</span>` : ''}`
      return `<button class="chip wide guide-entry" data-n="${n}"><b>${esc(e.guide?.title ?? e.id)}</b><span class="dim">${note} · ${esc(e.label)}</span></button>`
    })
    .join('')
  body.querySelectorAll('[data-n]').forEach((b) => {
    b.onclick = () => {
      const entry = guides[Number(b.dataset.n)]
      if (entry.guide) openGuide(entry)
      else toast(`${entry.label}: ${entry.errors[0]}`)
    }
  })
}

function openGuide(entry, i = 0) {
  guideUi.picker = false
  state.guide = { entry, i }
  showStep(i)
}

function closeGuide() {
  guideUi.picker = false
  state.guide = null
  state.spotlight = null
  syncSpotTags()
  applyState()
  renderGuide()
}

function toggleGuide() {
  if (!guides.length) return
  if (state.guide || guideUi.picker) return closeGuide()
  if (guides.length === 1 && guides[0].guide) return openGuide(guides[0])
  guideUi.picker = true
  renderGuide()
}

function stepGuide(delta) {
  const g = state.guide
  if (!g) return
  const last = g.entry.guide.steps.length - 1
  if (delta > 0 && g.i === last) return closeGuide()
  showStep(g.i + delta)
}

// One step = one scene: it sets view, lens, commit and folder, spotlights its files and flies the
// camera to them. view, lens and commit carry over to later steps when a step leaves them out;
// folder and focus do not.
function showStep(i) {
  const g = state.guide
  g.i = Math.max(0, Math.min(g.entry.guide.steps.length - 1, i))
  const step = g.entry.guide.steps[g.i]
  if (state.fly) setFly(false)
  if (state.playing) setPlaying(false)
  if (step.view && step.view !== state.view) setView(step.view)
  if (step.lens && step.lens !== state.lens) {
    state.lens = step.lens
    buildButtons()
  }
  const k = commitIndexOf(step.commit, commits.map((c) => c.sha), count)
  if (k !== null) {
    state.k = Math.max(0, Math.min(count, k))
    $('timeline').value = state.k
  }
  state.focus = step.folder && districtByPath.has(step.folder) ? step.folder : ''
  renderUpButton()
  if (state.selected) select(null)
  const spot = step.focus.map((a) => model.byPath.get(splitAnchor(a).path)).filter(Boolean)
  state.spotlight = spot.length ? new Set(spot) : null
  syncSpotTags(step.focus)
  applyState()
  renderGuide()

  let box = scopeBox()
  const boxes = spot.filter((f) => f.exists).map(fileBox)
  if (boxes.length) {
    box = new THREE.Box3()
    boxes.forEach((b) => box.union(b))
  }
  if (step.camera) viewFrom(step.camera, box)
  else flyToFit(box, viewDir())
}

async function initGuides() {
  guides = await loadGuides()
  $('guide-open').hidden = !guides.length
  $('dock-guide').hidden = !guides.length
  const want = params.get('guide')
  if (!want) return
  const entry = guides.find((e) => e.id === want)
  if (entry?.guide) openGuide(entry, Math.max(0, Number(params.get('step') ?? 1) - 1 || 0))
  else toast(entry ? `${entry.label}: ${entry.errors[0]}` : `no guide "${want}" in this tree`)
}

$('guide-open').onclick = toggleGuide
$('dock-guide').onclick = () => {
  setPop('')
  toggleGuide()
}
$('guide-close').onclick = closeGuide
$('guide-fold').onclick = () => {
  const folded = document.body.classList.toggle('guide-folded')
  $('guide-fold').textContent = folded ? '▴' : '▾'
}
$('guide-prev').onclick = () => stepGuide(-1)
$('guide-next').onclick = () => stepGuide(1)

window.addEventListener('keydown', (e) => {
  const key = e.key.toLowerCase()
  if (search.open) {
    if (key === 'escape') openSearch(false)
    else if (key === 'arrowdown') search.index = Math.min(search.results.length - 1, search.index + 1)
    else if (key === 'arrowup') search.index = Math.max(0, search.index - 1)
    else if (key === 'enter') return chooseSearch(search.index)
    else return
    e.preventDefault()
    renderSearch()
    return
  }
  if (!$('keys').hidden) {
    if (key === 'escape' || key === '?') toggleKeys(false)
    return
  }
  if (key === 'escape') {
    if (!$('menu').hidden) toggleMenu(false)
    else if (state.selected) select(null)
    else if (state.guide || guideUi.picker) closeGuide()
    else if (state.focus) focusUp()
    else toggleMenu(true)
    return
  }
  if (!$('menu').hidden) return
  keys.add(key)
  if (key === '/') {
    e.preventDefault()
    openSearch(true)
  } else if (key === '?') toggleKeys(true)
  else if (key === 'f') setFly(!state.fly)
  else if (key === 'b') setShowCoupling(!state.showCoupling)
  else if (key === 'g') toggleGuide()
  else if (key === '[') stepGuide(-1)
  else if (key === ']') stepGuide(1)
  else if (key === '1') setView('city')
  else if (key === '2') setView('graph')
  else if (key === '3') setView('strata')
  else if (key === 'l') setLens(LENSES[(LENSES.findIndex((l) => l.id === state.lens) + 1) % LENSES.length].id)
  else if (key === 'c') toggleCycles()
  else if (key === 'arrowleft') setCommit(state.k - 1)
  else if (key === 'arrowright') setCommit(state.k + 1)
  else if (key === ' ') {
    e.preventDefault()
    setPlaying(!state.playing)
  } else if (key === 'p') toggleCompareBase()
  else if (key === 'home') resetView()
  else if (key === 't') viewFrom('top')
  else if (key === 'i') viewFrom('iso')
  else if (key === '.') frameSelection()
  else if (key === 'o') setOrtho(!camera.isOrthographicCamera)
  else if (key === 'backspace') {
    e.preventDefault()
    focusUp()
  }
})

document.querySelectorAll('#camera-buttons [data-preset]').forEach((b) => (b.onclick = () => viewFrom(b.dataset.preset)))
$('cam-frame').onclick = frameSelection
$('cam-ortho').onclick = () => setOrtho(!camera.isOrthographicCamera)
$('cam-reset').onclick = resetView
window.addEventListener('keyup', (e) => keys.delete(e.key.toLowerCase()))
window.addEventListener('blur', () => keys.clear())

function resize() {
  renderer.setSize(innerWidth, innerHeight, false)
  labels.setSize(innerWidth, innerHeight)
  outlineMats.forEach((m) => m.resolution.set(innerWidth, innerHeight))
  groups.links.children.forEach((o) => o.material?.resolution?.set(innerWidth, innerHeight))
  const aspect = innerWidth / innerHeight
  perspCamera.aspect = aspect
  orthoCamera.left = -ORTHO_HALF * aspect
  orthoCamera.right = ORTHO_HALF * aspect
  applyViewShift()
}

// What the HUD covers, in px per edge. Desktop: the code panel's width on the right (matches
// #panel's min(46vw, 760px)). Phone: the dock on top and, at the bottom, whichever sheet is up
// (file panel, guide, or just the timeline).
const phoneMq = matchMedia('(max-width: 720px)')
function covered() {
  if (!phoneMq.matches) return { right: state.selected ? $('panel').offsetWidth : 0, top: 0, bottom: 0 }
  const sheet = state.selected ? $('panel') : !$('guide').hidden ? $('guide') : $('hud-timeline')
  const bottom = state.selected ? $('panel').offsetHeight : innerHeight - sheet.getBoundingClientRect().top
  return { right: 0, top: $('hud-dock').getBoundingClientRect().bottom, bottom }
}

// Slides the projection centre by half of what's covered, so whatever the camera looks at sits
// in the middle of the uncovered area. Eased in frame() to follow the panel's slide.
let viewShift = 0
let viewShiftY = 0
function applyViewShift() {
  for (const cam of [perspCamera, orthoCamera]) {
    if (Math.abs(viewShift) > 0.5 || Math.abs(viewShiftY) > 0.5) cam.setViewOffset(innerWidth, innerHeight, viewShift, viewShiftY, innerWidth, innerHeight)
    else cam.clearViewOffset()
    cam.updateProjectionMatrix()
  }
}
window.addEventListener('resize', resize)

const clock = new THREE.Clock()
function frame() {
  const dt = Math.min(clock.getDelta(), 0.1)
  const time = clock.elapsedTime

  viewHelper.center.copy(controls.target)
  if (viewHelper.animating) {
    viewHelper.update(dt)
    gizmoMoving = true
  } else {
    if (tween) stepTween(dt)
    if (state.fly) stepFly(dt)
    else controls.update()
    if (gizmoMoving) {
      gizmoMoving = false
      // The gizmo's +Y axis is the same top-down map as TOP.
      if (viewDir().y > 0.999 && !camera.isOrthographicCamera) setOrtho(true, { auto: true })
    }
    if (state.orthoAuto && camera.isOrthographicCamera && !tween && controls.getPolarAngle() > 0.15) setOrtho(false)
    const mapMode = camera.isOrthographicCamera && controls.getPolarAngle() < 0.15
    if (mapMode !== state.mapMode) setMapMode(mapMode)
  }

  const pulse = 0.85 + 0.15 * Math.sin(time * 4)
  const ease = Math.min(1, dt * 6)
  const cov = covered()
  const shiftGoal = cov.right / 2
  const shiftGoalY = (cov.bottom - cov.top) / 2
  if (Math.abs(shiftGoal - viewShift) > 0.5 || Math.abs(shiftGoalY - viewShiftY) > 0.5) {
    viewShift += (shiftGoal - viewShift) * Math.min(1, dt * 12)
    viewShiftY += (shiftGoalY - viewShiftY) * Math.min(1, dt * 12)
    applyViewShift()
  } else if (viewShift !== shiftGoal || viewShiftY !== shiftGoalY) {
    viewShift = shiftGoal
    viewShiftY = shiftGoalY
    applyViewShift()
  }
  let graphMoved = false
  let layoutMoved = false
  files.forEach((file) => {
    const v = file.vis
    v.h += (v.target - v.h) * Math.min(1, dt * 7)
    v.r += (v.rTarget - v.r) * Math.min(1, dt * 7)
    const goalOff = file.focus.off
    const step = Math.abs(goalOff.x - v.off.x) + Math.abs(goalOff.z - v.off.z) + Math.abs(file.focus.squash - v.squash)
    if (step > 0.001) {
      v.off.x += (goalOff.x - v.off.x) * ease
      v.off.z += (goalOff.z - v.off.z) * ease
      v.squash += (file.focus.squash - v.squash) * ease
      file.tower.group.position.set(file.pos.x + v.off.x, 0, file.pos.z + v.off.z)
      file.strata.group.position.copy(file.tower.group.position)
      file.strata.group.scale.y = v.squash
      layoutMoved = true
    }

    const g = file.tower.group
    g.visible = v.h > 0.03
    g.scale.set(file.pos.w, Math.max(v.h * v.squash, 0.001), file.pos.d)

    const n = file.node.group
    n.visible = v.r > 0.05
    n.scale.setScalar(Math.max(v.r, 0.001))
    const goal = file.graphPos
    if (Math.abs(n.position.x - goal.x) + Math.abs(n.position.y - goal.y) > 0.001) {
      n.position.lerp(new THREE.Vector3(goal.x, goal.y, goal.z), 0.1)
      v.node.copy(n.position)
      graphMoved = true
    }

    const pulsing =
      state.lens === 'change' &&
      !state.rangeDelta &&
      ['modified', 'untracked', 'staged'].includes(file.st) &&
      state.k >= count
    const highlighted = file === state.selected || file === state.hovered
    file.mats.forEach(({ material, kind }) => {
      const base = material.userData.base ?? 1
      material.opacity = Math.min(1, base * (pulsing ? pulse : 1))
      if (kind === 'edge') {
        if (highlighted) {
          material.color.copy(activeEdgeColor)
          material.opacity = 1
        } else if (file.edgeColor) {
          material.color.copy(file.edgeColor)
        }
      }
    })
  })
  if (graphMoved) updateGraphEdges()
  if (layoutMoved && (state.selected || state.showCycles)) rebuildLinks()

  if (state.selected) {
    const file = state.selected
    const p = currentPosition(file)
    beam.position.set(p.x, state.view === 'graph' ? p.y : 0, p.z)
    selLabel.position.set(p.x, p.y + 1.2, p.z)
    beam.material.opacity = 0.55 + 0.35 * Math.sin(time * 3)
  }
  if (spotTags.length) placeSpotTags()
  updateNameTags()

  updateDistricts(ease)
  updateHover(dt)
  renderer.autoClear = true
  renderer.render(scene, camera)
  const gizmo = $('gizmo').getBoundingClientRect()
  viewHelper.location.right = innerWidth - gizmo.right
  viewHelper.location.bottom = innerHeight - gizmo.bottom
  // Draw the gizmo over the rendered frame instead of clearing it.
  renderer.autoClear = false
  renderer.clearDepth()
  viewHelper.render(renderer)
  renderer.autoClear = true
  labels.render(scene, camera)
  requestAnimationFrame(frame)
}

const focusColor = new THREE.Color(theme.districtFocus)
const hotColor = new THREE.Color(theme.districtHot)
const activeEdgeColor = new THREE.Color(theme.activeEdge)
function updateDistricts(ease) {
  const focusDepth = state.focus ? state.focus.split('/').length : 0
  // Deeper folder names appear once the camera is close (or zoomed in, when orthographic).
  const closeUp = (obj) =>
    camera.isOrthographicCamera ? ORTHO_HALF / camera.zoom < city.size * 0.2 : obj.position.distanceTo(camera.position) < city.size * 0.35
  districtLabels.forEach(({ obj, district: d }) => {
    const v = d.vis
    const t = d.target
    v.x += (t.x - v.x) * ease
    v.z += (t.z - v.z) * ease
    v.w += (t.w - v.w) * ease
    v.d += (t.d - v.d) * ease
    obj.position.set(v.x, 0.1, v.z - v.d / 2 + 0.4)
    d.outline.line.position.set(v.x, 0.01, v.z)
    d.outline.line.scale.set(v.w, 1, v.d)

    const inside = inFocus(d.path)
    const ancestor = state.focus.startsWith(`${d.path}/`)
    const hot = d === hotDistrict
    d.outline.mat.color.copy(hot ? hotColor : d.path === state.focus ? focusColor : d.outline.base)
    d.outline.mat.opacity =
      OUTLINE_GAIN * (hot || d.path === state.focus ? 1 : inside || ancestor ? (d.depth === 1 ? 0.9 : 0.7) : 0.7 * GHOST_OPACITY)
    d.label.classList.toggle('hot', hot)
    d.label.style.opacity = inside || ancestor ? '' : String(GHOST_OPACITY + 0.15)
    obj.visible =
      state.view !== 'graph' &&
      (inside ? d.depth <= focusDepth + 1 || closeUp(obj) : d.depth <= 1)
  })
}

function applyTheme(nextTheme) {
  theme = nextTheme
  scene.background.set(theme.bg)
  scene.fog.color.set(theme.fog)
  hemiLight.color.set(theme.hemiSky)
  hemiLight.groundColor.set(theme.hemiGround)
  hemiLight.intensity = theme.hemiIntensity
  keyLight.color.set(theme.keyLight)
  keyLight.intensity = theme.keyIntensity
  fillLight.color.set(theme.fillLight)
  fillLight.intensity = theme.fillIntensity
  const nextFloor = makeFloor(theme)
  nextFloor.visible = floor.visible
  scene.remove(floor)
  floor.geometry.dispose()
  floor.material.dispose()
  floor = nextFloor
  scene.add(floor)
  city.districts.forEach((d) => d.outline.base.set(d.depth === 1 ? theme.districtTop : theme.districtSub))
  focusColor.set(theme.districtFocus)
  hotColor.set(theme.districtHot)
  activeEdgeColor.set(theme.activeEdge)
  beam.material.color.set(theme.beam)
  applyState()
  if (state.selected) renderPanelOwnership(state.selected)
}
onSchemeChange(applyTheme)

resize()
buildButtons()
// Start pulled back so the opening frameView flies in.
camera.position.set(city.size * 0.9, city.size * 0.8, city.size * 1.0).multiplyScalar(1.6)
setView('city')
$('timeline').value = state.k
requestAnimationFrame(frame)

initGuides()
