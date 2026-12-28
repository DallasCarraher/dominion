// What the client knows about threads, and the only way it can act on them.
// demo.ts implements Threads with a script. The real agent service will replace it.
export type Status = 'waking' | 'working' | 'asks' | 'stuck' | 'lost' | 'done' | 'asleep'
export type Answer = 'yes' | 'no' | 'retry' | 'restore'

export type Entry =
	| { kind: 'user' | 'say' | 'note'; text: string }
	| { kind: 'tool'; verb: string; target: string; result: string }
	| { kind: 'edit'; verb: string; file: string; diff: string }
	| { kind: 'question'; status: 'asks' | 'stuck' | 'lost'; title: string; detail: string; actions: { answer: Answer; label: string }[]; outcome?: string }
	| { kind: 'done'; title: string; next: string[] }

export type Thread = { id: string; title: string; project: string; branch: string; status: Status; activity: string; log: Entry[] }

export interface Threads {
	projects: string[]
	all(): Thread[]
	subscribe(changed: () => void): () => void
	create(project: string, text: string): string
	reply(id: string, text: string): void
	answer(id: string, answer: Answer): void
	stop(id: string): void
}

export const statusName: Record<Status, string> = { waking: 'Waking', working: 'Working', asks: 'Needs you', stuck: 'Stuck', lost: 'Orb lost', done: 'Done', asleep: 'Asleep' }
export const needsYou = (t: Thread) => t.status === 'asks' || t.status === 'stuck' || t.status === 'lost'
export const isBusy = (t: Thread) => t.status === 'working' || t.status === 'waking'

export type Edit = Extract<Entry, { kind: 'edit' }>
export const edits = (t: Thread) => t.log.filter((e): e is Edit => e.kind === 'edit')
export function changedLines(list: Edit[]) {
	const lines = list.flatMap((e) => e.diff.split('\n'))
	return `+${lines.filter((l) => l[0] === '+').length} −${lines.filter((l) => l[0] === '-').length}`
}

export function summary(t: Thread) {
	if (isBusy(t)) return t.activity
	const last = t.log.at(-1)
	if (t.status === 'asleep' || !last) return statusName[t.status]
	return 'title' in last ? last.title : 'text' in last ? last.text : statusName[t.status]
}
