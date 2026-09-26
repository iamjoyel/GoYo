import { createRoot } from 'react-dom/client'
import Root from '../components/Root.jsx'
import FaqPage from '../pages/FaqPage.jsx'

createRoot(document.getElementById('root')).render(
  <Root>
    <FaqPage />
  </Root>
)
