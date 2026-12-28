import tailwindcss from '@tailwindcss/vite'
import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

const at = (path: string) => new URL(path, import.meta.url).pathname

export default defineConfig({
	plugins: [react(), tailwindcss()],
	resolve: { alias: { '@design': at('../../design'), '@': at('./src') } },
	clearScreen: false,
	server: { port: Number(process.env.PORT) || 1420, strictPort: true, allowedHosts: true, fs: { allow: ['../..'] } },
	build: { target: 'safari16' },
})
