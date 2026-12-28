import { useState } from 'react'
import { cn } from 'cn'
import { Folder, Plus, SquarePen } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { needsYou, statusName, summary, type Thread } from '@/threads'
import { Orb } from './Orb'

type Props = { open: boolean; projects: string[]; threads: Thread[]; current: string | null; onOpen(id: string): void; onNew(project?: string): void; onSignOut(): void }

export function Sidebar({ open, projects, threads, current, onOpen, onNew, onSignOut }: Props) {
	const [folded, setFolded] = useState<string[]>([])
	const ordered = projects.flatMap((p) => threads.filter((t) => t.project === p)), waiting = ordered.filter(needsYou)
	const next = () => { const i = ordered.findIndex((t) => t.id === current) + 1; onOpen([...ordered.slice(i), ...ordered.slice(0, i)].find(needsYou)!.id) }
	return (
		<aside aria-label="Threads" inert={!open} className={cn('flex w-70 shrink-0 flex-col overflow-y-auto border-r px-2.5 pb-2.5 transition-[margin,visibility] duration-[220ms] ease-out', !open && 'invisible -ml-70')}>
			<div data-tauri-drag-region className="sticky top-0 z-1 flex h-11.5 shrink-0 items-center justify-end bg-background">
				<Button variant="ghost" size="icon-sm" aria-label="New thread" title="New thread (⌘N)" onClick={() => onNew()}><SquarePen strokeWidth={1.5} /></Button>
			</div>
			{waiting.length > 0 && <button onClick={next} className="my-1 flex shrink-0 gap-1.5 border px-2.5 py-1.5 text-sm font-medium hover:bg-card"><b className="font-semibold text-primary">{waiting.length}</b> {waiting.length === 1 ? 'needs' : 'need'} you<span className="ml-auto font-normal text-muted-foreground">Next</span></button>}
			{projects.map((project) => {
				const shut = folded.includes(project)
				return (
					<section key={project} className="group mt-3.5">
						<header className="flex items-center gap-2 pl-2.5 text-muted-foreground">
							<button aria-expanded={!shut} onClick={() => setFolded(shut ? folded.filter((p) => p !== project) : [...folded, project])} className="flex items-center gap-2 py-0.5 text-[13px] font-medium hover:text-foreground"><Folder className="size-4" strokeWidth={1.5} />{project}{shut && <span className="font-normal">(hidden)</span>}</button>
							<hr className="flex-1" />
							<Button variant="ghost" size="icon-sm" className="opacity-0 group-hover:opacity-100 focus-visible:opacity-100" aria-label={`New thread in ${project}`} title={`New thread in ${project}`} onClick={() => onNew(project)}><Plus strokeWidth={1.5} /></Button>
						</header>
						{!shut && threads.filter((t) => t.project === project).map((t) => (
							<button key={t.id} aria-current={t.id === current || undefined} aria-label={`${t.title}. ${statusName[t.status]}. ${summary(t)}`} onClick={() => onOpen(t.id)} className="grid w-full grid-cols-[22px_1fr] gap-2.5 px-2.5 py-1.5 text-left hover:bg-card aria-[current]:bg-secondary">
								<Orb status={t.status} index={ordered.indexOf(t)} />
								<span className="min-w-0"><b className={cn('block truncate text-sm font-medium', needsYou(t) && 'font-semibold')}>{t.title}</b><small className="block truncate text-[13px] text-muted-foreground">{summary(t)}</small></span>
							</button>
						))}
					</section>
				)
			})}
			<button onClick={onSignOut} className="mt-auto self-start px-2.5 py-1.5 text-[13px] text-muted-foreground hover:underline">Sign out</button>
		</aside>
	)
}
