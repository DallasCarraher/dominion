// A scripted stand-in for the agent service. Nothing here runs code or calls a model.
import type { Answer, Entry, Thread, Threads } from './threads'

const user = (text: string): Entry => ({ kind: 'user', text })
const say = (text: string): Entry => ({ kind: 'say', text })
const tool = (verb: string, target: string, result: string): Entry => ({ kind: 'tool', verb, target, result })
const edit = (verb: string, file: string, diff: string): Entry => ({ kind: 'edit', verb, file, diff })
const done = (title: string, next: string[] = ['Open a pull request']): Entry => ({ kind: 'done', title, next })

let threads: Thread[] = [
	{ id: 'cards', title: 'Retry failed card payments', project: 'checkout-web', branch: 'retry-timeouts', status: 'working', activity: 'Running the card tests',
		log: [user('Customers hit an error when a card times out. Retry once before we show it.'), say('The timeout surfaces in one place, so one retry there covers web and mobile checkout. I reuse the same payment key, so nobody can be charged twice.'),
			edit('Edited', 'src/payments/charge.ts', ' export async function charge(card, amount) {\n-  return gateway.charge(card, amount)\n+  const key = crypto.randomUUID()\n+  try {\n+    return await gateway.charge(card, amount, { key })\n+  } catch (error) {\n+    if (!(error instanceof GatewayTimeout)) throw error\n+    return gateway.charge(card, amount, { key })\n+  }\n }')] },
	{ id: 'gift', title: 'Add gift cards to checkout', project: 'checkout-web', branch: 'gift-cards', status: 'done', activity: '',
		log: [user('Let people pay with a gift card.'), edit('Edited', 'src/checkout/methods.ts', "-export const methods = ['card']\n+export const methods = ['card', 'gift-card']"), tool('Ran', 'pnpm test checkout', '63 passed'), done('Gift cards work at checkout.', ['Open a pull request', 'Allow a gift card plus a card'])] },
	{ id: 'orders', title: 'Rename the orders table', project: 'orders-api', branch: 'orders-to-purchases', status: 'asks', activity: '',
		log: [user('Rename orders to purchases everywhere, without downtime.'), say('I split it into two steps, so old and new code can run side by side. The first step only adds; nothing is removed until you have shipped the second.'),
			edit('Wrote', 'migrations/0142_purchases.sql', '+create table purchases (like orders including all);\n+insert into purchases select * from orders;'), edit('Edited', 'src/db/orders.ts', "-const table = 'orders'\n+const table = 'purchases'"),
			{ kind: 'question', status: 'asks', title: 'Run migration 0142 on staging?', detail: 'It copies 14,200 rows into a new table and keeps the old one. Production is not touched.', actions: [{ answer: 'yes', label: 'Run on staging' }, { answer: 'no', label: 'Not now' }] }] },
	{ id: 'search', title: 'Trace the slow search query', project: 'orders-api', branch: 'slow-search', status: 'working', activity: 'Reading the query plan',
		log: [user('Order search takes 4 seconds for some customers. Find out why.'), tool('Ran', 'explain analyze', 'sequential scan on orders'), say('Customers with over 50,000 orders skip the index. I am finding out why before I change anything.')] },
	{ id: 'invoices', title: 'Import last year’s invoices', project: 'orders-api', branch: 'import-invoices', status: 'lost', activity: '',
		log: [user('Load the 2025 invoices into the new table.'), edit('Wrote', 'scripts/import.ts', "+for (const file of await readdir('invoices/2025')) {\n+  await insertInvoice(parse(file))\n+}"), tool('Ran', 'pnpm import', 'stopped at 6,120 of 9,400'),
			{ kind: 'question', status: 'lost', title: 'This orb broke and cannot be restarted.', detail: 'Your last saved copy is from 14:02. Two edits after that are gone, and this conversation is safe.', actions: [{ answer: 'restore', label: 'Start a new orb from 14:02' }] }] },
	{ id: 'receipts', title: 'Send receipts in Spanish', project: 'emails', branch: 'spanish-receipts', status: 'stuck', activity: '',
		log: [user('Customers in Mexico should get their receipts in Spanish.'), edit('Wrote', 'src/receipts/es.json', '+{\n+  "subject": "Tu recibo",\n+  "total": "Total pagado"\n+}'),
			{ kind: 'question', status: 'stuck', title: 'The test mail server is not answering.', detail: 'I tried three times over ten minutes. The translation is saved, but I cannot send a sample.', actions: [{ answer: 'retry', label: 'Try again' }] }] },
	{ id: 'node', title: 'Upgrade to Node 24', project: 'billing-jobs', branch: 'node-24', status: 'asleep', activity: '',
		log: [user('Move billing jobs to Node 24.'), edit('Edited', 'package.json', ' "engines": {\n-  "node": "22"\n+  "node": "24"\n }'), tool('Ran', 'pnpm test', '318 passed'), done('Billing jobs run on Node 24.', [])] },
]

const answers: Record<Answer, { outcome: string; script: Entry[] }> = {
	yes: { outcome: 'You approved this', script: [tool('Ran', 'migrate --env staging', '14,200 rows in 3.1 s'), done('Staging now reads and writes purchases.')] },
	no: { outcome: 'You said not now', script: [] },
	retry: { outcome: 'You asked him to try again', script: [tool('Sent', 'receipt-es.html', 'delivered in 0.8 s'), done('Receipts now go out in Spanish.')] },
	restore: { outcome: 'You started a new orb from 14:02', script: [say('I am back on a new orb with the copy from 14:02. I will redo the two missing edits first.'), tool('Ran', 'pnpm import', '9,400 of 9,400'), done('All of last year’s invoices are in.')] },
}

const listeners = new Set<() => void>()
const timers = new Map<string, number>()
let created = 0

const find = (id: string) => threads.find((t) => t.id === id)!
function update(id: string, change: Partial<Thread>) {
	threads = threads.map((t) => (t.id === id ? { ...t, ...change } : t))
	listeners.forEach((changed) => changed())
}
function play(id: string, script: Entry[], gap = 1500) {
	clearTimeout(timers.get(id))
	const [entry, ...rest] = script
	if (!entry) return
	timers.set(id, window.setTimeout(() => {
		const finished = entry.kind === 'done'
		update(id, { log: [...find(id).log, entry], status: finished ? 'done' : 'working', activity: finished ? '' : entry.kind === 'tool' ? 'Reading the result' : 'Working on it' })
		play(id, rest)
	}, gap))
}
function wake(id: string, script: Entry[]) {
	clearTimeout(timers.get(id))
	update(id, { status: 'waking', activity: 'Starting the orb' })
	timers.set(id, window.setTimeout(() => { update(id, { status: 'working', activity: 'Reading the code' }); play(id, script) }, 900))
}
const settled = (id: string, outcome: string) => find(id).log.map((e) => (e.kind === 'question' && !e.outcome ? { ...e, outcome } : e))

export const demo: Threads = {
	projects: ['checkout-web', 'orders-api', 'emails', 'billing-jobs'],
	all: () => threads,
	subscribe(changed) { listeners.add(changed); return () => listeners.delete(changed) },
	create(project, text) {
		const n = ++created, id = `new-${n}`
		threads = [{ id, title: text.length > 40 ? text.slice(0, 39).trimEnd() + '…' : text, project, branch: `thread-${n}`, status: 'waking', activity: '', log: [user(text)] }, ...threads]
		wake(id, [say('I have the repo open. First I am finding where this happens.'), tool('Searched', 'src/', '3 likely files'), edit('Edited', 'src/index.ts', '-// TODO\n+start()'), tool('Ran', 'pnpm test', 'all passed'), done('Finished, and the tests pass.')])
		return id
	},
	reply(id, text) {
		update(id, { log: [...settled(id, 'You replied instead'), user(text)] })
		wake(id, text === 'Open a pull request'
			? [tool('Pushed', find(id).branch, 'up to date'), done('The pull request is open.', [])]
			: [say('Understood. I am changing that now.'), tool('Ran', 'pnpm test', 'all passed'), done('Updated, and the tests pass.')])
	},
	answer(id, answer) {
		const { outcome, script } = answers[answer], log = settled(id, outcome)
		if (answer === 'no') return update(id, { status: 'asleep', log: [...log, say('I left staging alone. The migration is ready in the branch when you want it.')] })
		update(id, { log })
		if (answer === 'restore') return wake(id, script)
		update(id, { status: 'working', activity: 'Working on it' }); play(id, script)
	},
	stop(id) {
		clearTimeout(timers.get(id))
		update(id, { status: 'asleep', activity: '', log: [...find(id).log, { kind: 'note', text: 'You stopped him.' }] })
	},
}

play('cards', [edit('Edited', 'src/payments/charge.test.ts', "+test('retries a timeout once with the same key', async () => {\n+  gateway.failOnce(new GatewayTimeout())\n+  await charge(card, 4200)\n+  expect(gateway.keys()).toEqual([key, key])\n+})"), tool('Ran', 'pnpm test charge', '41 passed'), say('Tests pass. I am checking the same path in a real browser with a card that always times out.'), tool('Opened', '/checkout?card=timeout', 'recovered on second try'), done('Checkout now retries a timed-out card once.', ['Open a pull request', 'Log each retry too'])], 8000)
play('search', [tool('Read', 'src/db/search.ts', '118 lines'), tool('Ran', 'explain analyze', 'same plan without the date filter'), say('The date filter casts the column, so the index cannot be used. I am testing the query without the cast.'), done('Search now takes 40 ms for the largest customer.', ['Open a pull request', 'Check other queries for this'])], 16000)
