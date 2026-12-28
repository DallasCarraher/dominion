import { useLayoutEffect, useRef } from 'react'
import { setOrb } from '@design/thread-icons.js'
import type { Status } from '@/threads'

// index keeps neighboring orbs out of step. Only a change of status redraws, so a working orb keeps its place in the loop.
export function Orb({ status, index }: { status: Status; index: number }) {
	const slot = useRef<HTMLSpanElement>(null), was = useRef<Status>(undefined)
	useLayoutEffect(() => {
		if (was.current === status) return
		setOrb(slot.current, status, index, was.current)
		was.current = status
	}, [status, index])
	return <span ref={slot} className="[&>svg]:block [&>svg]:size-[22px] [&>svg]:overflow-visible" />
}
