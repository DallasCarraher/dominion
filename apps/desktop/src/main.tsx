import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { CLIP } from '@design/thread-icons.js'
import { App } from './App'
import './index.css'

document.body.insertAdjacentHTML('beforeend', CLIP) // the shape every orb icon clips to
createRoot(document.getElementById('root')!).render(<StrictMode><App /></StrictMode>)
