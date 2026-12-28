import { useLayoutEffect, useRef } from 'react'
import { cn } from 'cn'
import { Button } from '@/components/ui/button'
import { changedLines, edits, isBusy, type Answer, type Entry, type Thread } from '@/threads'
import { Card } from './Card'

type Props = { thread: Thread; onAnswer(answer: Answer): void; onFile(file: string): void }

const isTool = (e?: Entry) => e?.kind === 'tool' || e?.kind === 'edit'

// Give it key={thread.id}: entries present when a thread opens stay still, and later ones rise in
export function Conversation({ thread, onAnswer, onFile }: Props) {
	const box = useRef<HTMLDivElement>(null), atEnd = useRef(true), opened = useRef(thread.log.length)
	useLayoutEffect(() => { if (atEnd.current) box.current!.scrollTop = box.current!.scrollHeight }, [thread])
	return (
		<div ref={box} onScroll={(e) => { const b = e.currentTarget; atEnd.current = b.scrollHeight - b.scrollTop - b.clientHeight < 60 }} className="min-h-0 flex-1 overflow-y-auto select-text">
			<div role="log" className="mx-auto flex max-w-184 flex-col gap-4 px-6 pt-7 pb-4">
				{thread.log.map((entry, i) => <div key={i} className={cn(i >= opened.current && 'animate-message', isTool(entry) && isTool(thread.log[i - 1]) && '-mt-2.5')}><Item entry={entry} thread={thread} onAnswer={onAnswer} onFile={onFile} /></div>)}
				{thread.status === 'asleep' && <Card status="asleep" title="This orb is asleep." detail="Its files are kept. Send a message and it wakes where it stopped." />}
				{isBusy(thread) && <p className="dots text-[13px] text-muted-foreground">{thread.activity}</p>}
			</div>
		</div>
	)
}

function Item({ entry: e, thread, onAnswer, onFile }: Props & { entry: Entry }) {
	switch (e.kind) {
		case 'user': return <p className="ml-auto w-fit max-w-[85%] bg-secondary px-3.5 py-2 whitespace-pre-wrap">{e.text}</p>
		case 'say': return <p className="font-serif text-[17px] leading-[1.55]">{e.text}</p>
		case 'note': return <p className="text-[13px] text-muted-foreground">{e.text}</p>
		case 'tool': return <p className="text-[13px] text-muted-foreground">{e.verb} <code className="font-mono text-foreground">{e.target}</code> {e.result}</p>
		case 'edit': return <button onClick={() => onFile(e.file)} className="group text-left text-[13px] text-muted-foreground">{e.verb} <code className="font-mono text-foreground underline-offset-4 group-hover:underline">{e.file}</code> {changedLines([e])}</button>
		case 'question': return (
			<Card status={e.status} title={e.title} detail={e.outcome ?? e.detail} live={!e.outcome}>
				{!e.outcome && e.actions.map((a, i) => <Button key={a.answer} variant={i ? 'outline' : 'default'} onClick={() => onAnswer(a.answer)}>{a.label}</Button>)}
			</Card>
		)
		case 'done': {
			const list = edits(thread), files = new Set(list.map((x) => x.file)).size
			return <Card status="done" title={e.title} detail={files ? `${files} ${files === 1 ? 'file' : 'files'} changed, ${changedLines(list)}` : 'No files changed'} />
		}
	}
}
