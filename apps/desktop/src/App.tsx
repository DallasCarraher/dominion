import { useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore } from 'react'
import { cn } from 'cn'
import { PanelLeft } from 'lucide-react'
import wake from '@design/art/wake.webp'
import { Button } from '@/components/ui/button'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { Composer } from '@/components/Composer'
import { Conversation } from '@/components/Conversation'
import { Login } from '@/components/Login'
import { Panel } from '@/components/Panel'
import { Sidebar } from '@/components/Sidebar'
import { demo as agent } from './demo'
import { changedLines, edits, isBusy, needsYou } from './threads'

const wide = matchMedia('(width > 1180px)') // below this the panel covers the conversation, so it starts closed

export function App() {
	const [inside, setInside] = useState(false), [leaving, setLeaving] = useState(false)
	const scene = useRef<HTMLImageElement>(null), client = useRef<HTMLDivElement>(null)

	// The client opens as a circle out of the lantern, which sits at 481, 497 in the 1536 by 1024 picture
	useLayoutEffect(() => {
		if (!leaving) return
		const { width: w, height: h } = scene.current!.getBoundingClientRect(), s = Math.max(w / 1536, h / 1024)
		const x = w / 2 + (481 - 768) * s, y = 497 * s - (1024 * s - h) * 0.6, far = Math.hypot(Math.max(x, w - x), Math.max(y, h - y))
		const opening = client.current!.animate([{ clipPath: `circle(18px at ${x}px ${y}px)` }, { clipPath: `circle(${far}px at ${x}px ${y}px)` }], { duration: 520, easing: 'cubic-bezier(0.65, 0, 0.2, 1)' })
		opening.onfinish = () => setLeaving(false)
		return () => opening.cancel()
	}, [leaving])

	return (
		<>
			{(!inside || leaving) && <Login scene={scene} onSignIn={() => { setInside(true); setLeaving(!matchMedia('(prefers-reduced-motion: reduce)').matches) }} />}
			{inside && <div ref={client} className="absolute inset-0 bg-background"><Client onSignOut={() => setInside(false)} /></div>}
		</>
	)
}

function Client({ onSignOut }: { onSignOut(): void }) {
	const threads = useSyncExternalStore(agent.subscribe, agent.all)
	const [current, setCurrent] = useState<string | null>('orders'), [project, setProject] = useState(agent.projects[0])
	const [side, setSide] = useState(true), [panel, setPanel] = useState(wide.matches), [tab, setTab] = useState('changes')
	const thread = threads.find((t) => t.id === current)
	const startNew = (p?: string) => { if (p) setProject(p); setCurrent(null) }
	const showFile = (file: string) => { setTab('changes'); setPanel(true); requestAnimationFrame(() => document.querySelector(`[data-file="${CSS.escape(file)}"]`)?.scrollIntoView({ block: 'nearest' })) }

	useEffect(() => {
		const press = (e: KeyboardEvent) => {
			if (!(e.metaKey || e.ctrlKey) || e.shiftKey || e.altKey) return
			if (e.key === 'b') { e.preventDefault(); setSide((s) => !s) }
			if (e.key === 'n') { e.preventDefault(); setCurrent(null) }
		}
		const resized = () => setPanel(wide.matches)
		addEventListener('keydown', press); wide.addEventListener('change', resized)
		return () => { removeEventListener('keydown', press); wide.removeEventListener('change', resized) }
	}, [])

	const last = thread?.log.at(-1), next = thread?.status === 'done' && last?.kind === 'done' ? last.next : []
	return (
		<div className="relative flex h-full overflow-hidden">
			<Button variant="ghost" size="icon-sm" className="absolute top-[7px] left-19.5 z-4" aria-label="Toggle sidebar" title="Toggle sidebar (⌘B)" onClick={() => setSide(!side)}><PanelLeft strokeWidth={1.5} /></Button>
			<Sidebar open={side} projects={agent.projects} threads={threads} current={current} onOpen={setCurrent} onNew={startNew} onSignOut={onSignOut} />
			<main className="flex min-w-0 flex-1 flex-col">
				<header data-tauri-drag-region className={cn('flex h-11.5 shrink-0 items-center gap-4 border-b pr-3 pl-5 transition-[padding] duration-[220ms] ease-out', !side && 'pl-30')}>
					<div className="pointer-events-none flex min-w-0 flex-1 items-baseline gap-3 whitespace-nowrap"><h1 className="truncate font-serif text-[17px] tracking-[-0.01em]">{thread?.title ?? 'New thread'}</h1>{thread && <span className="truncate text-[13px] text-muted-foreground">{thread.project} / {thread.branch}</span>}</div>
					{thread && <Button variant="outline" size="sm" className="h-7.5 text-[13px]" aria-expanded={panel} onClick={() => setPanel(!panel)}>Changes {edits(thread).length > 0 && changedLines(edits(thread))}</Button>}
				</header>
				{thread ? <Conversation key={thread.id} thread={thread} onAnswer={(a) => agent.answer(thread.id, a)} onFile={showFile} /> : (
					<div className="flex min-h-0 flex-1 flex-col items-center justify-end gap-3 px-6 pb-8">
						<div className="hatch w-96 max-w-full bg-plate-working px-4 pt-5"><img src={wake} alt="The wizard sits up and lifts his brim as a spark lights in the orb" className="mb-4 h-[min(15rem,30vh)] w-full object-contain object-bottom" /></div>
						<h2 className="mt-3 font-serif text-4xl tracking-[-0.025em]">What should he work on?</h2>
						<Select value={project} onValueChange={setProject}><SelectTrigger aria-label="Project"><SelectValue /></SelectTrigger><SelectContent position="popper">{agent.projects.map((p) => <SelectItem key={p} value={p}>{p}</SelectItem>)}</SelectContent></Select>
					</div>
				)}
				<div className="mx-auto w-full max-w-184 shrink-0 px-6 pt-1 pb-5">
					{thread && next.length > 0 && <div className="mb-2.5 flex flex-wrap gap-2">{next.map((text) => <Button key={text} variant="outline" size="sm" className="text-[13px]" onClick={() => agent.reply(thread.id, text)}>{text}</Button>)}</div>}
					<Composer key={current ?? 'new'} autoFocus={!thread || !needsYou(thread)} mode={!thread ? 'new' : isBusy(thread) ? 'busy' : 'idle'} onStop={() => thread && agent.stop(thread.id)} onSend={(text) => (thread ? agent.reply(thread.id, text) : setCurrent(agent.create(project, text)))} />
				</div>
			</main>
			<Panel thread={thread} open={panel && !!thread} tab={tab} onTab={setTab} onClose={() => setPanel(false)} />
		</div>
	)
}
