// Loaded in <head>, before anything is drawn, so nothing flashes once the page is up: light or dark, the visitor's
// choice, else their system's.
;(() => {
  let chosen = null
  try {
    chosen = localStorage.getItem('petal-theme')
  } catch {}
  document.documentElement.dataset.theme =
    chosen === 'light' || chosen === 'dark' ? chosen : matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'
})()
