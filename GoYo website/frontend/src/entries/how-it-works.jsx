import { createRoot } from 'react-dom/client'
import Root from '../components/Root.jsx'
import HowItWorksPage from '../pages/HowItWorksPage.jsx'

createRoot(document.getElementById('root')).render(
  <Root>
    <HowItWorksPage />
  </Root>
)
