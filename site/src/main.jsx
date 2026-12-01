import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App.jsx'
import Docs from './pages/Docs.jsx'
import './index.css'

function useHashRoute() {
  const [hash, setHash] = React.useState(window.location.hash)
  React.useEffect(() => {
    const on = () => setHash(window.location.hash)
    window.addEventListener('hashchange', on)
    return () => window.removeEventListener('hashchange', on)
  }, [])
  return hash
}

function Router() {
  const hash = useHashRoute()
  const isDocs = hash.startsWith('#/docs')

  React.useEffect(() => {
    if (isDocs) window.scrollTo(0, 0)
  }, [isDocs])

  return isDocs ? <Docs /> : <App />
}

ReactDOM.createRoot(document.getElementById('root')).render(
  <React.StrictMode>
    <Router />
  </React.StrictMode>
)
