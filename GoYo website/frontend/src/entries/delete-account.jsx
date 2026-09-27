import { createRoot } from 'react-dom/client'
import Root from '../components/Root.jsx'
import LegalPage from '../pages/LegalPage.jsx'

createRoot(document.getElementById('root')).render(
  <Root>
    <LegalPage docId="delete-account" />
  </Root>
)
