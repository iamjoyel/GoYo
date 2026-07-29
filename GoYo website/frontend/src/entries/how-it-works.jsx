import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import '../styles/index.css'
import HowItWorksPage from '../pages/HowItWorksPage.jsx'

createRoot(document.getElementById('root')).render(
  <StrictMode>
    <HowItWorksPage />
  </StrictMode>
)
