// The docs' light/dark switch. theme.js applied the choice before the first paint.
;(() => {
  'use strict'
  const root = document.documentElement
  const button = document.querySelector('[data-toggle-theme]')
  const show = () => {
    const dark = root.dataset.theme === 'dark'
    button.setAttribute('aria-pressed', String(dark))
    button.setAttribute('aria-label', dark ? 'Switch to light appearance' : 'Switch to dark appearance')
  }
  button.addEventListener('click', () => {
    root.dataset.theme = root.dataset.theme === 'dark' ? 'light' : 'dark'
    try {
      localStorage.setItem('petal-theme', root.dataset.theme)
    } catch {}
    show()
  })
  show()
})()
