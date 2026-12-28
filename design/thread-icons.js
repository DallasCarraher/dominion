// ---------- Thread icons: a glass orb, 24 units, shown at 22px. icons.css moves it. ----------
// While he works a line carves a spiral as the orb rolls. When he stops, only the color and the engraving are left.
const TONE = { waking: ['#8b877e', '#5f5c55'], working: ['#a5a198', '#6b675f'], asks: ['#c77d58', '#8c5136'], stuck: ['#c0686f', '#7f3f45'], lost: ['#45292c', '#2b1b1d'], done: ['#86a58e', '#56705f'], asleep: ['#2c2c2b', '#212120'] }
const INK = '#191919', PALE = '#f2f1ec'
const CLIP = '<svg width="0" height="0" style="position:absolute" aria-hidden="true"><clipPath id="in-orb"><circle cx="12" cy="12" r="8.700"/></clipPath></svg>'
const inside = (s) => `<g clip-path="url(#in-orb)">${s}</g>`
const line = (d, c = INK, w = 1.8, cls = '') => `<path class="${cls}" d="${d}" pathLength="100" fill="none" stroke="${c}" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"/>`
const glass = (st) => `<circle cx="12" cy="12" r="9" fill="${TONE[st][1]}"/><circle cx="10.300" cy="9.900" r="8.400" fill="${TONE[st][0]}"/>`
const ringOf = (st) => (st === 'asleep' ? '#706e67' : st === 'lost' ? '#c0686f' : '#ceccc5')
const pane = (st) => (st === 'asleep' ? line('M6.300 10.300a6 6 0 0 1 4-4', '#706e67', 1.3) : `<path d="M5.700 10.200Q6.600 7 9.700 5.700L10.400 7.500Q8.200 8.500 7.500 10.800Z" fill="${PALE}"/>`)
const arcs = (c = INK) => `<g fill="none" stroke="${c}" stroke-linecap="round" stroke-width="1"><path d="M19.300 11.200a7.300 7.300 0 0 1-8.100 8.100M17.200 11.700a5.300 5.300 0 0 1-5.500 5.500M15.100 12.200a3.200 3.200 0 0 1-2.900 2.900"/></g>`
const spiral = (turns, r) => 'M12 12' + Array.from({ length: turns * 40 }, (_, i) => { const u = (i + 1) / (turns * 40), a = u * turns * 2 * Math.PI; return `L${(12 + Math.cos(a) * u * r).toFixed(2)} ${(12 + Math.sin(a) * u * r).toFixed(2)}` }).join('')
const etching = (st) => arcs(st === 'asleep' ? '#706e67' : INK) + pane(st)
const working = `<g class="l-roll">${line(spiral(3, 7.6), INK, 1.2, 'l-carve')}</g>` + pane('working')
const change = (st) => `<g class="c-over">${line(spiral(3, 9), TONE[st][0], 3.8, 'c-carve')}</g><g class="c-late">${glass(st)}</g>`
// from is the status it is leaving: pass it only when the change should be seen
function icon(st, n, from) {
	const moved = from && from !== st, still = st !== 'working'
	const face = st === 'lost' ? line('M13.500 3.200l-2.700 5 3.600 2.800-4.200 3.500 2.200 6', '#e08d93', 1.5, 'crack') + pane(st) : still ? etching(st) : working
	const body = inside(moved ? glass(from) + change(st) : glass(st)) + `<g class="face">${face}</g><circle cx="12" cy="12" r="10.400" fill="none" stroke="${ringOf(st)}" stroke-width="1.100"/>`
	return `<svg class="orb ${moved ? 'moved to-' + st : ''}" style="--d:${-(((n || 0) * 0.7) % 2.4)}s" viewBox="0 0 24 24" aria-hidden="true">${moved && st === 'done' ? `<circle class="halo" cx="12" cy="12" r="10.400" fill="none" stroke="${TONE.done[0]}" stroke-width="1.500"/>` : ''}<g class="body"><g class="settle"><g class="${still ? '' : 'l-rock'}">${body}</g></g></g></svg>`
}
// Swap the icon in el. A rolling orb is off center, so it glides from where it was instead of jumping.
const offset = (el) => { const r = el.querySelector('.l-rock'); return r ? new DOMMatrix(getComputedStyle(r).transform).e : 0 }
function setOrb(el, ...args) {
	const was = el.firstChild && offset(el), calm = matchMedia('(prefers-reduced-motion: reduce)').matches
	el.innerHTML = icon(...args)
	if (was === null || calm) return
	const by = was - offset(el), slow = parseFloat(getComputedStyle(el).getPropertyValue('--k')) || 1
	if (by) el.querySelector('.settle').animate([{ transform: `translateX(${by}px)` }, { transform: 'none' }], { duration: 300 * slow, easing: 'cubic-bezier(0.23, 1, 0.32, 1)' })
}

export { CLIP, setOrb }
