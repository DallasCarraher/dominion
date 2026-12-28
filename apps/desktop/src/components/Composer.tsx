import { useState } from 'react'
import { Button } from '@/components/ui/button'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'

const models = ['Opus 5.6', 'Sonnet 5.6', 'Haiku 5.5']

export function Composer({ mode, autoFocus, onSend, onStop }: { mode: 'new' | 'busy' | 'idle'; autoFocus: boolean; onSend(text: string): void; onStop(): void }) {
	const [text, setText] = useState(''), typed = text.trim(), stops = mode === 'busy' && !typed
	const submit = () => { if (stops) return onStop(); if (!typed) return; setText(''); onSend(typed) }
	return (
		<form onSubmit={(e) => { e.preventDefault(); submit() }} className="border border-input bg-card focus-within:outline-2 focus-within:outline-ring">
			<textarea autoFocus={autoFocus} rows={1} aria-label="Message" value={text} placeholder={{ new: 'Describe a task', busy: 'Add something while he works', idle: 'Reply' }[mode]}
				onChange={(e) => setText(e.target.value)}
				onKeyDown={(e) => { if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) { e.preventDefault(); if (typed) submit() } }}
				className="block field-sizing-content max-h-45 min-h-12 w-full resize-none px-3.5 pt-3 pb-1 outline-none select-text placeholder:text-muted-foreground" />
			<div className="flex items-center justify-between py-1.5 pr-1.5 pl-1">
				<Select defaultValue={models[0]}>
					<SelectTrigger size="sm" aria-label="Model" className="border-0 px-2.5 text-[13px] text-muted-foreground shadow-none dark:bg-transparent"><SelectValue /></SelectTrigger>
					<SelectContent position="popper" side="top" align="start">{models.map((m) => <SelectItem key={m} value={m}>{m}</SelectItem>)}</SelectContent>
				</Select>
				<Button type="submit" size="sm" variant={typed ? 'default' : 'outline'}>{stops ? 'Stop' : mode === 'new' ? 'Start' : 'Send'}</Button>
			</div>
		</form>
	)
}
