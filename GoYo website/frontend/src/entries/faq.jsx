import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import '../styles/index.css'
import FaqPage from '../pages/FaqPage.jsx'

createRoot(document.getElementById('root')).render(
  <StrictMode>
    <FaqPage />
  </StrictMode>
)
