// Canonical Architectural Maquette 3D scene palettes (Light: Drafting Paper, Dark: Ink Blueprint).
// Kept in lockstep with joellithgow-design-system and the native JRLDesktop palette.

export const THEMES = {
  light: {
    bg: '#f8f8f8',
    fog: '#f8f8f8',
    gridMajor: '#9a9a9a',
    gridMinor: '#dcdcdc',
    gridOpacity: 0.65,
    hemiSky: '#ffffff',
    hemiGround: '#b8b8b8',
    hemiIntensity: 1.15,
    keyLight: '#ffffff',
    keyIntensity: 0.75,
    fillLight: '#ffffff',
    fillIntensity: 0.35,
    cleanFill: '#ffffff',
    cleanEdge: '#111111',
    activeEdge: '#111111',
    districtTop: '#111111',
    districtSub: '#9a9a9a',
    districtFocus: '#ff6b6b',
    districtHot: '#14706a',
    beam: '#ff6b6b',
    arcOut: '#14706a',
    arcIn: '#b42a2a',
    arcCoupling: '#9a5600',
    blastStops: ['#ff6b6b', '#f5a07a', '#ffe66d', '#f3ecc8'],
    blastArcStops: ['#b42a2a', '#d96543', '#d49b2a', '#9a8255'],
    cycleFill: '#c81e1e',
    cycleEdge: '#111111',
    cycleArc: '#c81e1e',
    graphEdgeQuiet: [0.65, 0.65, 0.65],
    graphEdgeQuietTo: [0.25, 0.25, 0.25],
    graphEdgeHot: [0.95, 0.42, 0.42],
    graphEdgeHotTo: [0.08, 0.44, 0.42],
    graphEdgeCycle: [0.78, 0.12, 0.12],
    stateColors: {
      added: '#4ecdc4',
      modified: '#ffe66d',
      deleted: '#c81e1e',
      untracked: '#4ecdc4',
      staged: '#111111',
      clean: '#ffffff',
      gone: '#dcdcdc',
    },
    deltaColors: {
      added: '#4ecdc4',
      deleted: '#c81e1e',
      grew: '#7bc96f',
      shrank: '#f28f52',
      modified: '#ffe66d',
      unchanged: '#ffffff',
      absent: '#dcdcdc',
    },
    deltaCapColors: {
      grew: '#14706a',
      shrank: '#c81e1e',
    },
    churnStops: ['#e8e8e8', '#7fe0d9', '#ffe66d', '#ff6b6b', '#b42a2a'],
    ageStops: ['#dcdcdc', '#9a9a9a', '#4ecdc4', '#ffe66d', '#ff6b6b'],
    busFactorStops: ['#e8e8e8', '#7fe0d9', '#ffe66d', '#f28f52', '#c81e1e'],
    authorColors: [
      '#4ecdc4',
      '#5c9ce6',
      '#ffe66d',
      '#f28f52',
      '#9b87f5',
      '#7bc96f',
      '#d96bb8',
      '#e07a5f',
      '#38b2ac',
      '#d4c259',
      '#81b29a',
      '#6c8ead',
    ],
    authorOverflow: '#b8b8b8',
    authorUnknown: '#dcdcdc',
    offboardingExposed: '#ff6b6b',
    langColors: {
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
    },
  },
  dark: {
    bg: '#111111',
    fog: '#111111',
    gridMajor: '#555555',
    gridMinor: '#2a2a2a',
    gridOpacity: 0.55,
    hemiSky: '#ffffff',
    hemiGround: '#222222',
    hemiIntensity: 1.05,
    keyLight: '#ffffff',
    keyIntensity: 0.78,
    fillLight: '#d8e0e8',
    fillIntensity: 0.35,
    cleanFill: '#1b1b1b',
    cleanEdge: '#555555',
    activeEdge: '#f8f8f8',
    districtTop: '#ff6b6b',
    districtSub: '#555555',
    districtFocus: '#4ecdc4',
    districtHot: '#f8f8f8',
    beam: '#ff6b6b',
    arcOut: '#4ecdc4',
    arcIn: '#ff6b6b',
    arcCoupling: '#f5b841',
    blastStops: ['#ff6b6b', '#e88b5a', '#d6b85a', '#6e5d3b'],
    blastArcStops: ['#ff6b6b', '#f28f52', '#ffe66d', '#a89658'],
    cycleFill: '#ff6b6b',
    cycleEdge: '#f8f8f8',
    cycleArc: '#ff6b6b',
    graphEdgeQuiet: [0.25, 0.25, 0.25],
    graphEdgeQuietTo: [0.45, 0.45, 0.45],
    graphEdgeHot: [1.0, 0.42, 0.42],
    graphEdgeHotTo: [0.31, 0.80, 0.77],
    graphEdgeCycle: [1.0, 0.42, 0.42],
    stateColors: {
      added: '#4ecdc4',
      modified: '#ffe66d',
      deleted: '#ff6b6b',
      untracked: '#4ecdc4',
      staged: '#f8f8f8',
      clean: '#1b1b1b',
      gone: '#111111',
    },
    deltaColors: {
      added: '#4ecdc4',
      deleted: '#ff6b6b',
      grew: '#7bc96f',
      shrank: '#f28f52',
      modified: '#ffe66d',
      unchanged: '#1b1b1b',
      absent: '#111111',
    },
    deltaCapColors: {
      grew: '#4ecdc4',
      shrank: '#ff6b6b',
    },
    churnStops: ['#242424', '#14706a', '#4ecdc4', '#ffe66d', '#ff6b6b'],
    ageStops: ['#222222', '#555555', '#4ecdc4', '#ffe66d', '#ff6b6b'],
    busFactorStops: ['#242424', '#14706a', '#ffe66d', '#f28f52', '#ff6b6b'],
    authorColors: [
      '#4ecdc4',
      '#5c9ce6',
      '#ffe66d',
      '#f28f52',
      '#9b87f5',
      '#7bc96f',
      '#d96bb8',
      '#e07a5f',
      '#38b2ac',
      '#d4c259',
      '#81b29a',
      '#6c8ead',
    ],
    authorOverflow: '#5e5e5e',
    authorUnknown: '#2a2a2a',
    offboardingExposed: '#ff6b6b',
    langColors: {
      python: '#4ecdc4',
      javascript: '#ffe66d',
      typescript: '#5c9ce6',
      swift: '#ff6b6b',
      html: '#f28f52',
      css: '#d96bb8',
      yaml: '#7bc96f',
      toml: '#9b87f5',
      markdown: '#8a8a8a',
      json: '#d4c259',
      shell: '#e05252',
      sql: '#38b2ac',
      text: '#4a4a4a',
    },
  },
}

const darkMq = typeof window !== 'undefined' && window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null

export function resolveScheme() {
  const forced = typeof document !== 'undefined' ? document.documentElement.dataset.scheme : undefined
  if (forced === 'light' || forced === 'dark') return forced
  return darkMq?.matches ? 'dark' : 'light'
}

export function getTheme() {
  return THEMES[resolveScheme()]
}

export function authorColor(theme, colorIndex) {
  if (colorIndex == null || colorIndex < 0) return theme.authorUnknown
  return colorIndex < theme.authorColors.length ? theme.authorColors[colorIndex] : theme.authorOverflow
}

export function onSchemeChange(callback) {
  let current = resolveScheme()
  const notify = () => {
    const next = resolveScheme()
    if (next === current) return
    current = next
    callback(THEMES[next], next)
  }
  window.addEventListener('jrl-scheme-change', notify)
  darkMq?.addEventListener('change', notify)
  return () => {
    window.removeEventListener('jrl-scheme-change', notify)
    darkMq?.removeEventListener('change', notify)
  }
}
