import type { ReactNode } from 'react'
import { cn } from 'cn'
import ask from '@design/art/ask.webp'
import bow from '@design/art/bow.webp'
import lost from '@design/art/lost.webp'
import sleep from '@design/art/sleep.webp'
import stuck from '@design/art/stuck.webp'

const looks = {
	asks: { art: ask, alt: 'The wizard raises a finger to ask', plate: 'bg-plate-needs-you', live: 'border-primary' },
	stuck: { art: stuck, alt: 'The wizard scratches his hat over a map, the orb at his feet', plate: 'bg-plate-stuck', live: 'border-destructive' },
	lost: { art: lost, alt: 'The wizard scratches his hat over a cracked, smoking orb', plate: 'bg-plate-stuck', live: 'border-destructive' },
	done: { art: bow, alt: 'The wizard takes a deep bow with the orb held high', plate: 'bg-plate-done', live: '' },
	asleep: { art: sleep, alt: 'The wizard asleep under his hat with a dark orb', plate: 'bg-plate-asleep', live: '' },
}

export function Card({ status, title, detail, live, children, className }: { status: keyof typeof looks; title: string; detail: string; live?: boolean; children?: ReactNode; className?: string }) {
	const look = looks[status]
	return (
		<div className={cn('grid grid-cols-[7.5rem_1fr] border', live && look.live, className)}>
			<div className={cn('hatch flex min-h-34 items-end px-1.5 pt-2.5 pb-2.5', look.plate)}><img src={look.art} alt={look.alt} className="h-29 w-full object-contain object-bottom" /></div>
			<div className="self-center px-4.5 py-4">
				<p className="font-serif text-lg leading-snug font-medium">{title}</p>
				<p className="mt-0.5 text-sm text-muted-foreground">{detail}</p>
				{children && <div className="mt-3 flex flex-wrap gap-2">{children}</div>}
			</div>
		</div>
	)
}
