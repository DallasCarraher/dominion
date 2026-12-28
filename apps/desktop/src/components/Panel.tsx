import { cn } from 'cn'
import { X } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { changedLines, edits, statusName, type Thread } from '@/threads'

const tint: Record<string, string> = { '+': 'bg-diff-add', '-': 'bg-diff-delete' }
const tab = 'h-full flex-none px-0 after:bottom-0! dark:data-[state=active]:bg-transparent'

export function Panel({ thread, open, tab: current, onTab, onClose }: { thread?: Thread; open: boolean; tab: string; onTab(tab: string): void; onClose(): void }) {
	const list = thread ? edits(thread) : []
	const facts = thread && { Status: statusName[thread.status], Power: thread.status === 'lost' ? 'Gone' : thread.status === 'asleep' ? 'Off, files kept' : 'On', Project: thread.project, Branch: thread.branch }
	return (
		<aside aria-label="Changes and orb" inert={!open} className={cn('w-100 shrink-0 border-l bg-background transition-[margin,visibility] duration-[220ms] ease-out max-[1180px]:absolute max-[1180px]:inset-y-0 max-[1180px]:right-0 max-[1180px]:z-3', !open && 'invisible -mr-100')}>
			<Tabs value={current} onValueChange={onTab} className="h-full gap-0">
				<div data-tauri-drag-region className="flex h-11.5 shrink-0 items-center border-b pr-2 pl-4">
					<TabsList variant="line" className="h-full! gap-5 p-0"><TabsTrigger value="changes" className={tab}>Changes</TabsTrigger><TabsTrigger value="orb" className={tab}>Orb</TabsTrigger></TabsList>
					<Button variant="ghost" size="icon-sm" className="ml-auto" aria-label="Close panel" onClick={onClose}><X strokeWidth={1.5} /></Button>
				</div>
				<TabsContent value="changes" className="min-h-0 overflow-y-auto p-4 select-text">
					{list.length === 0 && <p className="text-muted-foreground">Nothing changed yet. Files appear here as he edits them.</p>}
					{list.map((e, i) => (
						<div key={i} data-file={e.file} className="mb-4 border">
							<header className="flex justify-between gap-4 border-b px-3 py-1.5 text-[13px]"><b className="min-w-0 font-semibold wrap-anywhere">{e.file}</b><span className="whitespace-nowrap text-muted-foreground">{changedLines([e])}</span></header>
							<pre tabIndex={0} className="overflow-x-auto py-1.5 font-mono text-[13px] leading-[1.6]">{e.diff.split('\n').map((l, n) => <code key={n} className={cn('block w-max min-w-full px-3', tint[l[0]])}>{l}</code>)}</pre>
						</div>
					))}
				</TabsContent>
				<TabsContent value="orb" className="p-4">
					{facts && <dl className="grid grid-cols-[6rem_1fr] *:border-b *:py-2.5">{Object.entries(facts).flatMap(([k, v]) => [<dt key={k} className="text-muted-foreground">{k}</dt>, <dd key={k + v}>{v}</dd>])}</dl>}
				</TabsContent>
			</Tabs>
		</aside>
	)
}
