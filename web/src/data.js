export const LANG_COLORS = {
  python: '#4ecdc4',
  javascript: '#ffe66d',
  typescript: '#5c9ce6',
  swift: '#ff6b6b',
  html: '#f28f52',
  css: '#d96bb8',
  yaml: '#7bc96f',
  toml: '#9b87f5',
  markdown: '#dcdcdc',
  json: '#d4c259',
  shell: '#e05252',
  sql: '#38b2ac',
  text: '#b8b8b8',
}

export const TEMPORAL_COUPLING_DEFAULTS = {
  maxCommitFiles: 25,
  minSharedCommits: 3,
  minRatio: 0.4,
  maxNeighbors: 12,
}

export function computeTemporalCoupling(files, commits, resolve, opts = {}) {
  const maxCommitFiles = opts.maxCommitFiles ?? TEMPORAL_COUPLING_DEFAULTS.maxCommitFiles
  const minSharedCommits = opts.minSharedCommits ?? TEMPORAL_COUPLING_DEFAULTS.minSharedCommits
  const minRatio = opts.minRatio ?? TEMPORAL_COUPLING_DEFAULTS.minRatio
  const maxNeighbors = opts.maxNeighbors ?? TEMPORAL_COUPLING_DEFAULTS.maxNeighbors

  const byPathIndex = new Map(files.map((f, i) => [f.path, i]))
  const fileCommitCounts = new Array(files.length).fill(0)
  const pairCounts = new Map()

  for (const c of commits) {
    if (!c.files || c.files.length > maxCommitFiles) continue
    const uniqueSet = new Set()
    for (const cf of c.files) {
      const idx = byPathIndex.get(resolve(cf.path))
      if (idx !== undefined) uniqueSet.add(idx)
    }
    if (uniqueSet.size === 0) continue
    const unique = [...uniqueSet].sort((a, b) => a - b)
    for (const idx of unique) fileCommitCounts[idx]++
    for (let i = 0; i < unique.length; i++) {
      const a = unique[i]
      for (let j = i + 1; j < unique.length; j++) {
        const b = unique[j]
        const key = `${a}:${b}`
        pairCounts.set(key, (pairCounts.get(key) ?? 0) + 1)
      }
    }
  }

  const staticImports = files.map((f) => {
    const set = new Set()
    for (const p of f.cur?.imports ?? []) {
      const idx = byPathIndex.get(p)
      if (idx !== undefined && idx !== f.index) set.add(idx)
    }
    return set
  })

  const buckets = Array.from({ length: files.length }, () => [])
  for (const [key, sharedCommits] of pairCounts.entries()) {
    if (sharedCommits < minSharedCommits) continue
    const sep = key.indexOf(':')
    const a = Number(key.slice(0, sep))
    const b = Number(key.slice(sep + 1))
    const countA = fileCommitCounts[a]
    const countB = fileCommitCounts[b]
    const minCount = Math.min(countA, countB)
    if (minCount <= 0) continue
    const ratio = sharedCommits / minCount
    if (ratio + 1e-9 < minRatio) continue
    const unionCount = countA + countB - sharedCommits
    const jaccard = unionCount > 0 ? sharedCommits / unionCount : 0
    const hasStaticImport = staticImports[a].has(b) || staticImports[b].has(a)

    buckets[a].push({
      path: files[b].path,
      file: files[b],
      sharedCommits,
      ratio,
      jaccard,
      hasStaticImport,
    })
    buckets[b].push({
      path: files[a].path,
      file: files[a],
      sharedCommits,
      ratio,
      jaccard,
      hasStaticImport,
    })
  }

  const cmp = (x, y) => {
    if (y.sharedCommits !== x.sharedCommits) return y.sharedCommits - x.sharedCommits
    if (Math.abs(y.ratio - x.ratio) > 1e-12) return y.ratio - x.ratio
    if (Math.abs(y.jaccard - x.jaccard) > 1e-12) return y.jaccard - x.jaccard
    return x.path < y.path ? -1 : x.path > y.path ? 1 : 0
  }

  const byPath = new Map()
  files.forEach((f, i) => {
    const list = buckets[i].sort(cmp).slice(0, maxNeighbors)
    f.coupled = list
    byPath.set(f.path, list)
  })
  return byPath
}

export function buildModel(data) {
  const alias = new Map()
  data.commits.forEach((c) => c.files.forEach((f) => f.old && alias.set(f.old, f.path)))
  const resolve = (path) => {
    for (let hops = 0; alias.has(path) && hops < 20; hops++) path = alias.get(path)
    return path
  }

  const entries = new Map()
  const ensure = (path) => {
    if (!entries.has(path)) {
      entries.set(path, { path, cur: null, events: [], deleted: false })
    }
    return entries.get(path)
  }
  data.files.forEach((f) => (ensure(f.path).cur = f))
  data.commits.forEach((c, idx) =>
    c.files.forEach((f) =>
      ensure(resolve(f.path)).events.push({ commit: idx, add: f.add, del: f.del, isNew: f.status === 'added', patch: f }),
    ),
  )

  const count = data.commits.length
  const files = [...entries.values()].map((e) => {
    e.deleted = !e.cur
    e.lang = e.cur?.lang ?? 'text'
    e.dir = e.path.includes('/') ? e.path.slice(0, e.path.lastIndexOf('/')) : ''
    e.name = e.path.slice(e.path.lastIndexOf('/') + 1)
    e.binary = !!e.cur && (e.cur.binary ?? e.cur.text === null)
    const added = e.events.find((ev) => ev.isNew)
    const fallback = data.truncated ? -1 : e.events.length ? e.events[0].commit : count
    e.firstCommit = added ? added.commit : fallback
    const delta = (k) => e.events.filter((ev) => ev.commit === k).reduce((s, ev) => s + ev.add - ev.del, 0)
    e.locAt = new Array(count + 1).fill(0)
    if (e.cur) {
      let loc = e.cur.loc
      e.locAt[count] = loc
      for (let k = count - 1; k >= 0; k--) {
        e.locAt[k] = Math.max(0, loc)
        loc -= delta(k)
      }
    } else {
      let running = 0
      for (let k = 0; k < count; k++) {
        running += delta(k)
        e.locAt[k] = Math.max(0, running)
      }
    }
    e.maxLoc = Math.max(1, ...e.locAt)
    return e
  })
  files.sort((a, b) => a.path.localeCompare(b.path))
  files.forEach((f, i) => (f.index = i))
  const byPath = new Map(files.map((f) => [f.path, f]))
  const couplingByPath = computeTemporalCoupling(files, data.commits, resolve)
  const { authors, authorByName } = computeOwnership(files, data.commits)

  // Reverse import adjacency: path -> sorted unique list of files that import it.
  const importedBy = new Map()
  files.forEach((f) => {
    const seen = new Set()
    for (const target of f.cur?.imports ?? []) {
      if (target === f.path || !byPath.has(target) || seen.has(target)) continue
      seen.add(target)
      if (!importedBy.has(target)) importedBy.set(target, [])
      importedBy.get(target).push(f.path)
    }
  })
  importedBy.forEach((list) => list.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0)))

  const model = {
    data,
    files,
    count,
    commits: data.commits,
    byPath,
    couplingByPath,
    importedBy,
    authors,
    authorByName,
  }
  model.cycles = computeImportCycles(model)
  return model
}

// Bounded BFS over reverse imports (`importedBy`) from `filePath`.
// Shortest hop distance wins on diamond graphs; `maxDepth` accepts 1, 2, 3, or Infinity.
export function computeBlastRadius(model, filePath, maxDepth = Infinity) {
  const limit = maxDepth == null ? Infinity : maxDepth
  const distances = new Map()
  const edges = []
  const districts = new Set()
  if (!filePath || !model?.byPath?.has(filePath) || limit <= 0) {
    return { origin: filePath, maxDepth: limit, distances, edges, fileCount: 0, districtCount: 0, districts }
  }

  let importedBy = model.importedBy
  if (!importedBy) {
    importedBy = new Map()
    for (const f of model.files ?? []) {
      const seen = new Set()
      for (const target of f.cur?.imports ?? []) {
        if (target === f.path || !model.byPath.has(target) || seen.has(target)) continue
        seen.add(target)
        if (!importedBy.has(target)) importedBy.set(target, [])
        importedBy.get(target).push(f.path)
      }
    }
  }

  const visited = new Set([filePath])
  const queue = [[filePath, 0]]
  let head = 0
  while (head < queue.length) {
    const [current, depth] = queue[head++]
    if (depth >= limit) continue
    const importers = importedBy.get(current) ?? []
    for (const importer of importers) {
      if (visited.has(importer)) continue
      visited.add(importer)
      const nextDepth = depth + 1
      distances.set(importer, nextDepth)
      edges.push({ from: importer, to: current, depth: nextDepth })
      const file = model.byPath.get(importer)
      if (file?.dir) districts.add(file.dir)
      queue.push([importer, nextDepth])
    }
  }

  return {
    origin: filePath,
    maxDepth: limit,
    distances,
    edges,
    fileCount: distances.size,
    districtCount: districts.size,
    districts,
  }
}

// Iterative Tarjan's strongly connected components over directed `files[].imports`.
// Returns every SCC with > 1 file or an explicit self-loop (`a -> a`), sorted deterministically.
export function computeImportCycles(model) {
  const files = model?.files ?? []
  const byPath = model?.byPath ?? new Map(files.map((f) => [f.path, f]))
  const n = files.length
  const indexByPath = new Map()
  files.forEach((f, i) => indexByPath.set(f.path, i))

  const adj = Array.from({ length: n }, () => [])
  const hasSelfLoop = new Uint8Array(n)
  for (let i = 0; i < n; i++) {
    const seen = new Set()
    for (const target of files[i].cur?.imports ?? []) {
      if (!byPath.has(target)) continue
      const targetIdx = indexByPath.get(target)
      if (targetIdx === undefined) continue
      if (targetIdx === i) {
        hasSelfLoop[i] = 1
        continue
      }
      if (!seen.has(targetIdx)) {
        seen.add(targetIdx)
        adj[i].push(targetIdx)
      }
    }
    adj[i].sort((a, b) => a - b)
  }

  let nextIndex = 0
  const indices = new Int32Array(n).fill(-1)
  const lowlink = new Int32Array(n)
  const onStack = new Uint8Array(n)
  const tarjanStack = []
  const callStack = []
  const rawGroups = []

  for (let start = 0; start < n; start++) {
    if (indices[start] !== -1) continue
    indices[start] = lowlink[start] = nextIndex++
    tarjanStack.push(start)
    onStack[start] = 1
    callStack.push({ v: start, edgeIdx: 0 })

    while (callStack.length > 0) {
      const frame = callStack[callStack.length - 1]
      const v = frame.v
      const neighbors = adj[v]
      if (frame.edgeIdx < neighbors.length) {
        const w = neighbors[frame.edgeIdx++]
        if (indices[w] === -1) {
          indices[w] = lowlink[w] = nextIndex++
          tarjanStack.push(w)
          onStack[w] = 1
          callStack.push({ v: w, edgeIdx: 0 })
        } else if (onStack[w]) {
          if (indices[w] < lowlink[v]) lowlink[v] = indices[w]
        }
      } else {
        callStack.pop()
        if (callStack.length > 0) {
          const parent = callStack[callStack.length - 1].v
          if (lowlink[v] < lowlink[parent]) lowlink[parent] = lowlink[v]
        }
        if (lowlink[v] === indices[v]) {
          const component = []
          for (;;) {
            const w = tarjanStack.pop()
            onStack[w] = 0
            component.push(w)
            if (w === v) break
          }
          if (component.length > 1 || (component.length === 1 && hasSelfLoop[component[0]])) {
            const paths = component.map((idx) => files[idx].path).sort((a, b) => (a < b ? -1 : a > b ? 1 : 0))
            rawGroups.push(paths)
          }
        }
      }
    }
  }

  const groups = rawGroups.sort((a, b) =>
    a.length !== b.length ? b.length - a.length : a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0,
  )
  const cyclicFiles = new Set()
  const fileToGroup = new Map()
  groups.forEach((group, groupIdx) => {
    for (const path of group) {
      cyclicFiles.add(path)
      fileToGroup.set(path, groupIdx)
    }
  })

  // Include only directed edges whose endpoints belong to the same cycle group (plus self-loops).
  const edges = []
  for (let i = 0; i < n; i++) {
    const fromPath = files[i].path
    const groupIdx = fileToGroup.get(fromPath)
    if (groupIdx === undefined) continue
    if (hasSelfLoop[i]) edges.push({ from: fromPath, to: fromPath })
    for (const targetIdx of adj[i]) {
      const toPath = files[targetIdx].path
      if (fileToGroup.get(toPath) === groupIdx) {
        edges.push({ from: fromPath, to: toPath })
      }
    }
  }
  edges.sort((a, b) =>
    a.from !== b.from ? (a.from < b.from ? -1 : 1) : a.to < b.to ? -1 : a.to > b.to ? 1 : 0,
  )

  return { files: cyclicFiles, groups, edges, fileToGroup }
}

const compareText = (a, b) => (a < b ? -1 : a > b ? 1 : 0)

function concentrationScore(topShare, authorCount) {
  if (!authorCount || topShare <= 0) return 0
  if (topShare < 0.5) return (topShare / 0.5) * 0.15
  if (topShare < 0.75) return 0.15 + ((topShare - 0.5) / 0.25) * 0.4
  return 0.55 + ((Math.min(1, topShare) - 0.75) / 0.25) * 0.45
}

export function computeFileOwnership(file, commits, { maxLocRepo = 1, maxChurnRepo = 1 } = {}) {
  const weights = new Map()
  let source = 'commits'
  const blame = file.cur?.blame
  if (Array.isArray(blame) && blame.length) {
    let blamedTotal = 0
    for (let i = 0; i < blame.length; i++) {
      const idx = blame[i]
      if (Number.isInteger(idx) && idx >= 0 && idx < commits.length) {
        const author = String(commits[idx]?.author ?? '').trim()
        if (author) {
          weights.set(author, (weights.get(author) ?? 0) + 1)
          blamedTotal++
        }
      }
    }
    if (blamedTotal > 0) source = 'blame'
  }

  if (weights.size === 0) {
    for (const ev of file.events) {
      if (ev.commit >= 0 && ev.commit < commits.length) {
        const author = String(commits[ev.commit]?.author ?? '').trim()
        if (author) {
          const w = Math.max(1, (ev.add ?? 0) + (ev.del ?? 0))
          weights.set(author, (weights.get(author) ?? 0) + w)
        }
      }
    }
    if (weights.size === 0 && Array.isArray(file.cur?.authors)) {
      for (const raw of file.cur.authors) {
        const author = String(raw ?? '').trim()
        if (author && !weights.has(author)) weights.set(author, 1)
      }
    }
    source = 'commits'
  }

  let total = 0
  for (const w of weights.values()) total += w
  const shares = [...weights.entries()]
    .sort((a, b) => b[1] - a[1] || compareText(a[0], b[0]))
    .map(([author, count]) => ({ author, count, share: total > 0 ? count / total : 0 }))

  const primaryAuthor = shares[0]?.author ?? null
  const topShare = shares[0]?.share ?? 0
  const authorCount = shares.length

  const loc = Math.max(0, file.cur ? file.cur.loc : file.maxLoc)
  const churn = file.events.reduce((s, e) => s + (e.add ?? 0) + (e.del ?? 0), 0)
  const conc = concentrationScore(topShare, authorCount)
  const sizeNorm = Math.log1p(loc) / Math.log1p(Math.max(maxLocRepo, 250))
  const churnNorm = Math.log1p(churn) / Math.log1p(Math.max(maxChurnRepo, 100))
  const rawImpact = 0.55 * sizeNorm + 0.45 * churnNorm
  const mass = Math.min(1, Math.pow(Math.max(0, loc + churn * 0.5) / 60, 0.7))
  const impact = rawImpact * (0.35 + 0.65 * mass)
  const busFactorRisk = Math.min(1, Math.max(0, conc * impact))

  return {
    primaryAuthor,
    topShare,
    authorCount,
    shares,
    source,
    busFactorRisk,
  }
}

export function computeOwnership(files, commits) {
  let maxLocRepo = 1
  let maxChurnRepo = 1
  for (const f of files) {
    const loc = f.cur ? f.cur.loc : f.maxLoc
    if (loc > maxLocRepo) maxLocRepo = loc
    const churn = f.events.reduce((s, e) => s + (e.add ?? 0) + (e.del ?? 0), 0)
    if (churn > maxChurnRepo) maxChurnRepo = churn
  }

  const stats = new Map()
  const ensureAuthor = (name) => {
    if (!stats.has(name)) stats.set(name, { name, fileCount: 0, totalWeight: 0, colorIndex: 0 })
    return stats.get(name)
  }

  for (const f of files) {
    f.ownership = computeFileOwnership(f, commits, { maxLocRepo, maxChurnRepo })
    if (!f.cur) continue
    if (f.ownership.primaryAuthor) ensureAuthor(f.ownership.primaryAuthor).fileCount++
    for (const s of f.ownership.shares) ensureAuthor(s.author).totalWeight += s.count
  }

  const authors = [...stats.values()].sort(
    (a, b) => b.fileCount - a.fileCount || b.totalWeight - a.totalWeight || compareText(a.name, b.name),
  )
  authors.forEach((a, i) => (a.colorIndex = i))
  return { authors, authorByName: new Map(authors.map((a) => [a.name, a])) }
}

export function offboardingImpact(file, mutedAuthors) {
  if (!mutedAuthors || !mutedAuthors.size || !file?.ownership?.shares?.length) {
    return { lostShare: 0, exposed: false }
  }
  let lostShare = 0
  for (const s of file.ownership.shares) {
    if (mutedAuthors.has(s.author)) lostShare += s.share
  }
  lostShare = Math.min(1, Math.max(0, lostShare))
  const primaryMuted = file.ownership.primaryAuthor !== null && mutedAuthors.has(file.ownership.primaryAuthor)
  return { lostShare, exposed: lostShare >= 0.5 || primaryMuted }
>>>>>>> 82e8bbe (feat: add ownership, bus factor, and offboarding simulation lenses)
}

export function existsAt(f, k, count) {
  if (k >= count) return !!f.cur
  if (f.firstCommit > k) return false
  return f.locAt[k] > 0 || f.binary
}

export function stateAt(f, k, count) {
  if (k >= count) {
    if (!f.cur) return 'gone'
    return f.cur.status === 'clean' ? 'clean' : f.cur.status
  }
  const hits = f.events.filter((ev) => ev.commit === k)
  if (!hits.length) return existsAt(f, k, count) ? 'clean' : 'gone'
  if (f.firstCommit === k) return 'added'
  return f.locAt[k] === 0 && !f.binary ? 'deleted' : 'modified'
}

export function locAt(f, k, count) {
  const loc = f.locAt[Math.min(k, count)]
  return f.binary ? 1 : loc
}

export function computeRangeDelta(model, fromIndex, toIndex) {
  const count = model.count
  const clamp = (n) => Math.max(0, Math.min(count, Math.trunc(Number.isFinite(n) ? n : 0)))
  let a = clamp(fromIndex)
  let b = clamp(toIndex)
  if (a > b) [a, b] = [b, a]

  const includeWorktree = b === count && a < count
  const maxCommit = Math.min(b, count - 1)
  const byFile = new Map()
  const files = []
  const summary = {
    added: 0,
    deleted: 0,
    grew: 0,
    shrank: 0,
    modified: 0,
    unchanged: 0,
    absent: 0,
    changed: 0,
    totalDeltaLoc: 0,
    totalAddedLines: 0,
    totalDeletedLines: 0,
  }

  for (const f of model.files) {
    // Untracked files with no commit events exist only in the working tree even when history is truncated.
    const untrackedOnly = !!f.cur && f.cur.status === 'untracked' && f.events.length === 0
    const existsA = a < count && untrackedOnly ? false : existsAt(f, a, count)
    const existsB = b < count && untrackedOnly ? false : existsAt(f, b, count)
    const locA = existsA ? locAt(f, a, count) : 0
    const locB = existsB ? locAt(f, b, count) : 0
    const deltaLoc = locB - locA

    let addedLines = 0
    let deletedLines = 0
    const touchingSet = new Set()
    if (a < b) {
      for (const ev of f.events) {
        if (ev.commit > a && ev.commit <= maxCommit) {
          addedLines += ev.add
          deletedLines += ev.del
          touchingSet.add(ev.commit)
        }
      }
    }
    const touchingCommits = [...touchingSet].sort((x, y) => x - y)
    const dirtyInWorktree = includeWorktree && !!f.cur && f.cur.status !== 'clean'
    const touched = touchingCommits.length > 0 || dirtyInWorktree

    let status
    if (!existsA && !existsB) {
      status = 'absent'
    } else if (!existsA && existsB) {
      status = 'added'
    } else if (existsA && !existsB) {
      status = 'deleted'
    } else if (!touched) {
      status = 'unchanged'
    } else if (locB > locA) {
      status = 'grew'
    } else if (locB < locA) {
      status = 'shrank'
    } else {
      status = 'modified'
    }

    const entry = {
      file: f,
      path: f.path,
      status,
      locA,
      locB,
      deltaLoc,
      addedLines,
      deletedLines,
      touchingCommits,
      dirtyInWorktree,
    }
    files.push(entry)
    byFile.set(f, entry)

    summary[status]++
    if (status !== 'unchanged' && status !== 'absent') summary.changed++
    summary.totalDeltaLoc += deltaLoc
    summary.totalAddedLines += addedLines
    summary.totalDeletedLines += deletedLines
  }

  return { fromIndex: a, toIndex: b, files, byFile, summary }
}

function weight(f) {
  return Math.pow(Math.max(f.maxLoc, 8), 0.7)
}

export function buildTree(files) {
  const root = { name: '', path: '', depth: 0, children: new Map(), files: [] }
  files.forEach((f) => {
    let node = root
    f.dir
      .split('/')
      .filter(Boolean)
      .forEach((part) => {
        if (!node.children.has(part)) {
          const path = node.path ? `${node.path}/${part}` : part
          node.children.set(part, { name: part, path, depth: node.depth + 1, children: new Map(), files: [] })
        }
        node = node.children.get(part)
      })
    node.files.push(f)
  })
  return root
}

export function layoutCity(files) {
  const root = buildTree(files)

  const total = (node) =>
    node.files.reduce((s, f) => s + weight(f), 0) + [...node.children.values()].reduce((s, c) => s + total(c), 0)

  const districts = []
  const place = (node, path, x, z, w, d, depth) => {
    const items = [
      ...node.files.map((f) => ({ file: f, w: weight(f) })),
      ...[...node.children.values()].map((c) => ({ node: c, w: total(c) })),
    ].sort((a, b) => b.w - a.w)
    const sum = items.reduce((s, i) => s + i.w, 0) || 1
    if (path) districts.push({ path, name: node.name, x: x + w / 2, z: z + d / 2, w, d, depth })

    const pad = Math.min(1.1, Math.min(w, d) * 0.08)
    slice(items, sum, x + pad, z + pad, w - pad * 2, d - pad * 2, depth, path)
  }
  const slice = (items, sum, x, z, w, d, depth, path) => {
    if (!items.length) return
    if (items.length === 1) return cell(items[0], x, z, w, d, depth, path)
    const half = sum / 2
    let acc = 0
    let split = 0
    while (split < items.length - 1 && acc + items[split].w <= half) acc += items[split++].w
    split = Math.max(1, split)
    const left = items.slice(0, split)
    const right = items.slice(split)
    const leftSum = left.reduce((s, i) => s + i.w, 0)
    const ratio = leftSum / sum
    if (w >= d) {
      slice(left, leftSum, x, z, w * ratio, d, depth, path)
      slice(right, sum - leftSum, x + w * ratio, z, w * (1 - ratio), d, depth, path)
    } else {
      slice(left, leftSum, x, z, w, d * ratio, depth, path)
      slice(right, sum - leftSum, x, z + d * ratio, w, d * (1 - ratio), depth, path)
    }
  }
  const cell = (item, x, z, w, d, depth, path) => {
    if (item.file) {
      item.file.pos = { x: x + w / 2, z: z + d / 2, w: Math.max(0.5, w * 0.78), d: Math.max(0.5, d * 0.78) }
    } else {
      place(item.node, path ? `${path}/${item.node.name}` : item.node.name, x, z, w, d, depth + 1)
    }
  }

  const side = Math.max(48, Math.sqrt(total(root)) * 2.4)
  place(root, '', -side / 2, -side / 2, side, side, 0)
  return { districts, size: side, tree: root }
}

export function layoutGraph(files) {
  let seed = 7
  const rand = () => ((seed = (seed * 16807) % 2147483647) / 2147483647) - 0.5
  const nodes = files.map((f) => ({
    f,
    x: (f.pos?.x ?? 0) * 0.8 + rand() * 4,
    y: rand() * 20,
    z: (f.pos?.z ?? 0) * 0.8 + rand() * 4,
    vx: 0,
    vy: 0,
    vz: 0,
  }))
  const byPath = new Map(nodes.map((n) => [n.f.path, n]))
  const edges = files.flatMap((f) =>
    (f.cur?.imports ?? []).filter((p) => byPath.has(p)).map((p) => [byPath.get(f.path), byPath.get(p)]),
  )
  const degree = new Map()
  edges.forEach(([a, b]) => {
    degree.set(a, (degree.get(a) ?? 0) + 1)
    degree.set(b, (degree.get(b) ?? 0) + 1)
  })

  for (let iter = 0; iter < 400; iter++) {
    const cool = 1 - iter / 400
    nodes.forEach((a, i) => {
      for (let j = i + 1; j < nodes.length; j++) {
        const b = nodes[j]
        const dx = a.x - b.x
        const dy = a.y - b.y
        const dz = a.z - b.z
        const d2 = dx * dx + dy * dy + dz * dz + 0.5
        const force = 60 / d2
        const d = Math.sqrt(d2)
        a.vx += (dx / d) * force
        a.vy += (dy / d) * force
        a.vz += (dz / d) * force
        b.vx -= (dx / d) * force
        b.vy -= (dy / d) * force
        b.vz -= (dz / d) * force
      }
    })
    edges.forEach(([a, b]) => {
      const dx = b.x - a.x
      const dy = b.y - a.y
      const dz = b.z - a.z
      const d = Math.sqrt(dx * dx + dy * dy + dz * dz) + 0.01
      const pull = (d - 7) * 0.04
      a.vx += (dx / d) * pull
      a.vy += (dy / d) * pull
      a.vz += (dz / d) * pull
      b.vx -= (dx / d) * pull
      b.vy -= (dy / d) * pull
      b.vz -= (dz / d) * pull
    })
    nodes.forEach((n) => {
      const orphan = !degree.has(n)
      n.vx -= n.x * (orphan ? 0.05 : 0.004)
      n.vy -= n.y * 0.01
      n.vz -= n.z * (orphan ? 0.05 : 0.004)
      n.x += n.vx * 0.5 * cool
      n.y += n.vy * 0.5 * cool
      n.z += n.vz * 0.5 * cool
      n.vx *= 0.6
      n.vy *= 0.6
      n.vz *= 0.6
    })
  }
  nodes.forEach((n) => (n.f.graphPos = { x: n.x, y: n.y + 12, z: n.z }))
  return { edges: edges.map(([a, b]) => [a.f, b.f]) }
}
