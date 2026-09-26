import { createRoot } from 'react-dom/client'
import Root from './components/Root.jsx'
import './styles/phone.css'
import './styles/chatbot.css'
import App from './App.jsx'

createRoot(document.getElementById('root')).render(
  <Root>
    <App />
  </Root>,
)
