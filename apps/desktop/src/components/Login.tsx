import type { Ref } from 'react'
import night from '@design/art/night.webp'
import logo from '@design/logos/logo.svg'
import { Button } from '@/components/ui/button'

export function Login({ scene, onSignIn }: { scene: Ref<HTMLImageElement>; onSignIn(): void }) {
	return (
		<section aria-label="Log in" className="absolute inset-0">
			<img ref={scene} src={night} alt="A tall wizard with glowing blue eyes under his hat holds a lantern and looks down a valley path toward a mountain" className="absolute size-full object-cover object-[50%_60%]" />
			<div data-tauri-drag-region className="absolute inset-x-0 top-0 h-11.5" />
			<div className="absolute top-[11%] left-[37%] w-108 max-w-[58%] [text-shadow:0_0_14px_#191919,0_1px_3px_#191919]">
				<img src={logo} alt="Dominion" className="h-[clamp(4rem,11vh,6.5rem)] max-w-full" />
				<h1 className="mt-7 font-serif text-[28px] leading-tight tracking-[-0.025em]">A wizard is never late.</h1>
				<Button size="lg" className="mt-6 w-76 max-w-full text-[15px]" onClick={onSignIn}>Open the demo</Button>
				<p className="mt-3 text-[13px]">These threads are scripted. Sign-in comes with the real agent.</p>
			</div>
		</section>
	)
}
