import { createRoot } from 'react-dom/client'
import Root from '../components/Root.jsx'
import AboutPage from '../pages/AboutPage.jsx'

createRoot(document.getElementById('root')).render(
  <Root>
    <AboutPage />
  </Root>
)
